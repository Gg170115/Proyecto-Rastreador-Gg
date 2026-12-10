import { before, after, beforeEach, test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { Miniflare } from 'miniflare';
import { timestamp } from '../src/worker.mjs';

const READ = 'read-test-only-'.padEnd(48, 'r');
const WRITE = 'write-test-only-'.padEnd(48, 'w');
const route = 'http://localhost/v1/devices/esp32-001/positions';
let mf, db;
before(async () => {
  mf = new Miniflare({ modules: true, scriptPath: fileURLToPath(new URL('../src/worker.mjs', import.meta.url)),
    compatibilityDate: '2026-06-01', d1Databases: { DB: 'test-db' },
    bindings: { DEVICE_ID: 'esp32-001', RETENTION_DAYS: '30', READ_TOKEN: READ, INGEST_TOKEN: WRITE, CORS_ORIGINS: 'http://localhost:5173' } });
  db = await mf.getD1Database('DB');
  const schema = await readFile(new URL('../migrations/0001_positions.sql', import.meta.url), 'utf8');
  for (const sql of schema.split(';').filter(s => s.trim())) await db.prepare(sql).run();
});
after(async () => { await mf?.dispose(); });
beforeEach(async () => {
  await db.batch([db.prepare('DELETE FROM positions'), db.prepare('UPDATE sync_state SET revision=0 WHERE singleton=1')]);
});
function point(offset = 0, changes = {}) {
  return { latitude: 19.43, longitude: -99.13, recorded_at: new Date(Date.now() - 60000 + offset * 1000).toISOString(), speed_kmh: 2.5, ...changes };
}
async function get(query = '', token = READ) {
  const response = await mf.dispatchFetch(route + query, { headers: { Authorization: `Bearer ${token}` } });
  return { status: response.status, body: await response.json() };
}
async function post(data, token = WRITE) {
  const response = await mf.dispatchFetch(route, { method: 'POST', headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' }, body: JSON.stringify(data) });
  return { status: response.status, body: await response.json() };
}
function delta(sync, limit = 1000) { return `?cursor=${sync.cursor}&epoch=${sync.epoch}&limit=${limit}`; }

test('health, authorization and token separation', async () => {
  assert.equal((await mf.dispatchFetch('http://localhost/health')).status, 200);
  assert.equal((await get('', '')).status, 401);
  assert.equal((await get('', WRITE)).status, 401);
  assert.equal((await post(point(), READ)).status, 401);
  assert.equal((await mf.dispatchFetch('http://localhost/v1/devices/other/positions')).status, 404);
});
test('validation rejects invalid dates, coordinates, types and unknown fields', async () => {
  for (const patch of [{ latitude: true }, { longitude: 181 }, { satellites: 1.5 },
    { speed_kmh: -1 }, { battery_percent: 101 }, { unexpected: 1 },
    { recorded_at: '2026-02-30T12:00:00Z' }, { recorded_at: '2026-01-01T12:00:00' },
    { recorded_at: new Date(Date.now() + 600000).toISOString() }]) {
    assert.equal((await post(point(0, patch))).status, 400);
  }
});
test('normalizes timezones without losing microseconds', () => {
  assert.equal(timestamp('2026-10-22T10:00:00.123456-06:00'), '2026-10-22T16:00:00.123456Z');
});
test('snapshot chronological, empty delta succeeds, no full history on polling', async () => {
  await post(point(2)); await post(point(0));
  const initial = (await get()).body;
  assert.equal(initial.sync.mode, 'snapshot');
  assert.equal(initial.positions.length, 2);
  assert.ok(initial.positions[0].recorded_at < initial.positions[1].recorded_at);
  const idle = (await get(delta(initial.sync))).body;
  assert.deepEqual(idle.positions, []);
  assert.equal(idle.sync.mode, 'delta');
  assert.equal(idle.sync.cursor, initial.sync.cursor);
  assert.equal(idle.sync.has_more, false);
});
test('delta includes late-arriving fixes and corrected older points', async () => {
  const older = point(0), newer = point(30);
  const saved = await post(older); await post(newer);
  const initial = (await get()).body;
  const retry = await post({ ...older, speed_kmh: 18 });
  assert.equal(retry.status, 200);
  assert.equal(retry.body.position.id, saved.body.position.id);
  await post(point(-30));
  const changed = (await get(delta(initial.sync))).body;
  assert.equal(changed.positions.length, 2);
  assert.equal(changed.positions.find(p => p.id === saved.body.position.id).speed_kmh, 18);
});
test('concurrent duplicate ingest produces one row and one creation', async () => {
  const value = point();
  const responses = await Promise.all(Array.from({ length: 8 }, () => post(value)));
  assert.equal(responses.filter(r => r.status === 201).length, 1);
  assert.equal(responses.filter(r => r.status === 200).length, 7);
  assert.equal((await get()).body.positions.length, 1);
});
test('pagination never skips changes and invalid epoch resets sync', async () => {
  const initial = (await get()).body;
  await post(point(0)); await post(point(1)); await post(point(2));
  const first = (await get(delta(initial.sync, 2))).body;
  assert.equal(first.positions.length, 2);
  assert.equal(first.sync.has_more, true);
  const second = (await get(delta(first.sync, 2))).body;
  assert.equal(second.positions.length, 1);
  assert.equal(second.sync.has_more, false);
  const reset = await get(`?cursor=0&epoch=${'a'.repeat(32)}`);
  assert.equal(reset.status, 409);
  assert.equal(reset.body.code, 'sync_reset');
  assert.equal((await get(`?cursor=9999&epoch=${initial.sync.epoch}`)).status, 409);
});
test('retention blocks old ingestion and filters expired stored history', async () => {
  const old = new Date(Date.now() - 40 * 86400000).toISOString();
  assert.equal((await post(point(0, { recorded_at: old }))).status, 400);
  await db.prepare('INSERT INTO positions(device_id,recorded_at,latitude,longitude,revision) VALUES(?,?,?,?,?)').bind('esp32-001', old, 0, 0, 0).run();
  assert.equal((await get()).body.positions.length, 0);
});
test('JSON body bounds, duplicates including escaped keys, CORS', async () => {
  const headers = { Authorization: `Bearer ${WRITE}`, 'Content-Type': 'application/json' };
  for (const body of ['{"latitude":1,"latitude":2}', '{"latitude":1,"latit\\u0075de":2}', '{']) {
    assert.equal((await mf.dispatchFetch(route, { method: 'POST', headers, body })).status, 400);
  }
  assert.equal((await mf.dispatchFetch(route, { method: 'POST', headers, body: ' '.repeat(17000) })).status, 413);
  assert.equal((await mf.dispatchFetch(route, { headers: { Origin: 'https://bad.example' } })).status, 403);
  const preflight = await mf.dispatchFetch(route, { method: 'OPTIONS', headers: { Origin: 'http://localhost:5173', 'Access-Control-Request-Method': 'POST', 'Access-Control-Request-Headers': 'authorization,content-type' } });
  assert.equal(preflight.status, 204);
  assert.equal(preflight.headers.get('access-control-allow-origin'), 'http://localhost:5173');
});
test('rejects unbounded, duplicate and conflicting query parameters', async () => {
  for (const query of ['?limit=1001', '?limit=0', '?limit=1&limit=2', '?cursor=0', '?unknown=1', '?since=bad']) {
    assert.equal((await get(query)).status, 400);
  }
});


test('battery and mobile signal are preserved; unavailable values stay distinct from zero', async () => {
  const first = await post(point(0, { battery_percent: 0, signal_dbm: -113 }));
  const second = await post(point(30, { battery_percent: 63, signal_dbm: -91 }));
  const third = await post(point(45, { battery_percent: null, signal_dbm: null }));
  for (const result of [first, second, third]) assert.equal(result.status, 201);
  const { body } = await get();
  assert.deepEqual(body.positions.map(({battery_percent, signal_dbm}) => [battery_percent, signal_dbm]),
    [[0, -113], [63, -91], [null, null]]);
});
