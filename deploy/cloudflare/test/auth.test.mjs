import { before, after, test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { Miniflare } from 'miniflare';
import { passwordHash, digest, authRoute } from '../src/auth.mjs';

const pepper = 'test-pepper-'.padEnd(48, 'p');
const password = 'Only-test-password-12345';
const account = { username: 'prototipo', salt: 'a'.repeat(32), iterations: 100000, version: 'b'.repeat(32) };
let mf, db;
const headers = { 'Content-Type': 'application/json' };
async function login(body = { username: 'prototipo', password }) {
  const r = await mf.dispatchFetch('https://gps.test/v1/auth/login', { method: 'POST', headers, body: JSON.stringify(body) });
  return { status: r.status, body: await r.json() };
}
before(async () => {
  account.hash = await passwordHash(password, account.salt, pepper);
  mf = new Miniflare({ modules: true, scriptPath: fileURLToPath(new URL('../src/worker.mjs', import.meta.url)),
    compatibilityDate: '2026-06-01', d1Databases: { DB: 'auth-test-db' },
    ratelimits: { LOGIN_LIMITER: { namespace_id: '1001', simple: { limit: 100, period: 60 } } },
    bindings: { DEVICE_ID: 'esp32-001', READ_TOKEN: 'r'.repeat(43), INGEST_TOKEN: 'w'.repeat(43),
      AUTH_ACCOUNT: JSON.stringify(account), AUTH_PEPPER: pepper, PAIRING_CODE: 'test-pairing-code-1234567890' } });
  db = await mf.getD1Database('DB');
  for (const file of ['0001_positions.sql', '0002_sessions.sql', '0003_users.sql', '0004_reporting.sql', '0005_reporting_modes.sql', '0006_reporting_performance_led_traffic.sql', '0007_reporting_requests.sql']) {
    const schema = await readFile(new URL('../migrations/' + file, import.meta.url), 'utf8');
    for (const sql of schema.split(';').filter(s => s.trim())) await db.prepare(sql).run();
  }
});
after(async () => { await mf?.dispose(); });

test('login creates a scoped session, never returns device secrets or password', async () => {
  const result = await login();
  assert.equal(result.status, 200);
  assert.match(result.body.token, /^sess_[a-f0-9]{64}$/);
  assert.equal(result.body.device_id, 'esp32-001');
  assert.deepEqual(Object.keys(result.body).sort(), ['device_id', 'expires_at', 'token', 'username']);
  const row = await db.prepare('SELECT * FROM sessions WHERE token_hash=?').bind(await digest(result.body.token)).first();
  assert.notEqual(row.token_hash, result.body.token);
  const auth = { Authorization: `Bearer ${result.body.token}` };
  assert.equal((await mf.dispatchFetch('https://gps.test/v1/devices/esp32-001/positions', { headers: auth })).status, 200);
  assert.equal((await mf.dispatchFetch('https://gps.test/v1/devices/esp32-001/positions', { method: 'POST', headers: { ...auth, ...headers }, body: '{}' })).status, 401);
  assert.equal((await mf.dispatchFetch('https://gps.test/v1/devices/other/positions', { headers: auth })).status, 404);
  assert.equal((await mf.dispatchFetch('https://gps.test/v1/auth/logout', { method: 'POST', headers: auth })).status, 204);
  assert.equal((await mf.dispatchFetch('https://gps.test/v1/devices/esp32-001/positions', { headers: auth })).status, 401);
});
test('wrong password and unknown user have the same error; invalid input rejected', async () => {
  const wrong = await login({ username: 'prototipo', password: 'wrong' });
  const missing = await login({ username: 'unknown', password });
  assert.deepEqual(wrong, missing);
  assert.equal(wrong.status, 401);
  assert.equal((await login({ username: 'prototipo', password, role: 'admin' })).status, 400);
  assert.equal((await login({ username: 'prototipo', password: 'x'.repeat(129) })).status, 400);
});
test('expiry and changed account version invalidate sessions', async () => {
  for (const sql of ['UPDATE sessions SET expires_at=0', "UPDATE sessions SET account_version='revoked'"]) {
    const { body } = await login();
    await db.prepare(sql).run();
    const result = await mf.dispatchFetch('https://gps.test/v1/devices/esp32-001/positions', { headers: { Authorization: `Bearer ${body.token}` } });
    assert.equal(result.status, 401);
  }
});
test('rate limit stops work before parsing or hashing a password', async () => {
  let parsed = false;
  await assert.rejects(authRoute(new Request('https://gps.test/v1/auth/login', { method: 'POST' }),
    { LOGIN_LIMITER: { limit: async () => ({ success: false }) } },
    async () => { parsed = true; }), e => e.status === 429);
  assert.equal(parsed, false);
});

async function register(username, code = 'test-pairing-code-1234567890', secret = password) {
  const response = await mf.dispatchFetch('https://gps.test/v1/auth/register', { method: 'POST', headers,
    body: JSON.stringify({ username, password: secret, pairing_code: code }) });
  return { status: response.status, body: await response.json() };
}

test('registration requires a private pairing code and stores only a password verifier', async () => {
  assert.equal((await register('unauthorized', 'wrong')).status, 403);
  assert.equal(await db.prepare('SELECT username FROM users WHERE username=?').bind('unauthorized').first(), null);
  assert.equal((await register('short-password', undefined, 'short')).status, 400);
  assert.equal((await register('invalid name')).status, 400);
  const created = await register(' Owner_1 ');
  assert.equal(created.status, 200);
  assert.equal(created.body.username, 'owner_1');
  assert.equal(created.body.device_id, 'esp32-001');
  const stored = await db.prepare('SELECT * FROM users WHERE username=?').bind('owner_1').first();
  assert.notEqual(stored.password_hash, password);
  assert.equal(stored.password_hash, await passwordHash(password, stored.salt, pepper));
  assert.equal(JSON.stringify(created.body).includes('pairing'), false);
  assert.equal((await register('owner_1')).status, 409);
  assert.equal((await register('prototipo')).status, 409);
  assert.equal((await login({ username: 'owner_1', password: 'bad' })).status, 401);
  assert.equal((await login({ username: 'owner_1', password })).status, 200);
});

test('different users retain independent sessions; revocation and device scope are enforced', async () => {
  const one = await register('family_one');
  const two = await register('family_two');
  await login(); // Legacy login must not revoke registered users.
  const fetch = token => mf.dispatchFetch('https://gps.test/v1/devices/esp32-001/positions',
    { headers: { Authorization: `Bearer ${token}` } });
  assert.equal((await fetch(one.body.token)).status, 200);
  assert.equal((await fetch(two.body.token)).status, 200);
  await db.prepare('UPDATE users SET version=? WHERE username=?').bind('revoked', 'family_one').run();
  assert.equal((await fetch(one.body.token)).status, 401);
  assert.equal((await fetch(two.body.token)).status, 200);
  await db.prepare('UPDATE users SET device_id=? WHERE username=?').bind('other-device', 'family_two').run();
  assert.equal((await fetch(two.body.token)).status, 401);
});

test('same account on two clients keeps the tracker without pairing again', async () => {
  const mobile = await register('shared_account');
  assert.equal(mobile.status, 200);
  const desktop = await login({ username: 'shared_account', password });
  assert.equal(desktop.status, 200);
  assert.equal(desktop.body.device_id, mobile.body.device_id);
  assert.notEqual(desktop.body.token, mobile.body.token);
  const auth = token => ({ Authorization: `Bearer ${token}` });
  const positions = 'https://gps.test/v1/devices/esp32-001/positions';
  assert.equal((await mf.dispatchFetch(positions, { headers: auth(desktop.body.token) })).status, 200);
  assert.equal((await mf.dispatchFetch('https://gps.test/v1/auth/logout',
    { method: 'POST', headers: auth(desktop.body.token) })).status, 204);
  assert.equal((await mf.dispatchFetch(positions, { headers: auth(desktop.body.token) })).status, 401);
  assert.equal((await mf.dispatchFetch(positions, { headers: auth(mobile.body.token) })).status, 200);
  const relogin = await login({ username: 'shared_account', password });
  assert.equal(relogin.body.device_id, mobile.body.device_id);
});

test('desktop and Android sessions see the same new fix and subsequent correction', async () => {
  const phone = await register('tracker_sync');
  const pc = await login({ username: 'tracker_sync', password });
  assert.equal(phone.status, 200);
  assert.equal(pc.status, 200);
  const url = 'https://gps.test/v1/devices/esp32-001/positions';
  const read = async (session, query = '') => {
    const r = await mf.dispatchFetch(url + query, { headers: { Authorization: 'Bearer ' + session.token } });
    assert.equal(r.status, 200);
    return r.json();
  };
  const newReading = { latitude: 19.4, longitude: -99.1, recorded_at: new Date(Date.now() - 3000).toISOString(),
    speed_kmh: 8, battery_percent: 72 };
  const send = body => mf.dispatchFetch(url, { method: 'POST', headers: {
    ...headers, Authorization: 'Bearer ' + 'w'.repeat(43) }, body: JSON.stringify(body) });
  const before = await read(pc.body);
  assert.equal((await send(newReading)).status, 201);
  const query = s => '?cursor=' + s.cursor + '&epoch=' + s.epoch;
  const pcFirst = await read(pc.body, query(before.sync));
  const phoneFirst = await read(phone.body);
  assert.deepEqual(pcFirst.positions.at(-1), phoneFirst.positions.at(-1));
  assert.equal((await send({ ...newReading, speed_kmh: 10 })).status, 200);
  const pcSecond = await read(pc.body, query(pcFirst.sync));
  const phoneSecond = await read(phone.body, query(phoneFirst.sync));
  assert.deepEqual(pcSecond.positions, phoneSecond.positions);
  assert.equal(pcSecond.positions.at(-1).speed_kmh, 10);
});


test('account created on Windows can enter the Android app without pairing again', async () => {
  const pc = await register('pc_then_android');
  assert.equal(pc.status, 200);
  const app = await login({ username: 'pc_then_android', password });
  assert.equal(app.status, 200);
  assert.equal(app.body.device_id, pc.body.device_id);
  assert.notEqual(app.body.token, pc.body.token);
  const url = 'https://gps.test/v1/devices/' + app.body.device_id + '/positions';
  const response = await mf.dispatchFetch(url, {
    headers: { Authorization: 'Bearer ' + app.body.token },
  });
  assert.equal(response.status, 200);
  assert.equal((await response.json()).device_id, pc.body.device_id);
});



const oldReporting = (seconds, applied_seconds) => ({
  seconds, applied_seconds, stationary: false, on_change: false,
  applied_stationary: null, applied_on_change: null,
  performance: false, led: false, applied_performance: null, applied_led: null, traffic_bytes: null, traffic_requests: null,
  confirmed: seconds === applied_seconds, device_online: false,
});

test('QR accounts can change shared settings; only authenticated device uploads acknowledge', async () => {
  const a = (await register('rate_first')).body;
  const b = (await register('rate_second')).body;
  const root = 'https://gps.test/v1/devices/esp32-001/';
  const auth = (token, more = {}) => ({...headers, Authorization: 'Bearer ' + token, ...more});
  const read = async token => {
    const r = await mf.dispatchFetch(root + 'reporting', { headers: auth(token) });
    return [r.status, await r.json()];
  };
  const change = (token, body) => mf.dispatchFetch(root + 'reporting', {
    method: 'POST', headers: auth(token), body: JSON.stringify(body) });
  const fix = { latitude: 19, longitude: -99, recorded_at: new Date().toISOString() };
  const send = (token, value) => mf.dispatchFetch(root + 'positions', { method: 'POST',
    body: JSON.stringify(fix), headers: auth(token, value ? {'X-Rastro-Applied': value} : {}) });
  assert.equal((await change('r'.repeat(43), { seconds: 30 })).status, 401);
  assert.equal((await change('w'.repeat(43), { seconds: 30 })).status, 401);
  for (const data of [{ seconds: 10 }, { seconds: '30' }, oldReporting(30, 30)]) {
    assert.equal((await change(a.token, data)).status, 400);
  }
  assert.equal((await change(a.token, { seconds: 30 })).status, 200);
  assert.deepEqual(await read(b.token), [200, oldReporting(30, null)]);
  assert.equal((await send(b.token, '30')).status, 401);
  assert.equal((await send('w'.repeat(43))).headers.get('X-Rastro-Rate'), null);
  assert.equal((await send('w'.repeat(43), '120')).headers.get('X-Rastro-Rate'), '30');
  assert.deepEqual(await read(a.token), [200, oldReporting(30, 120)]);
  assert.equal((await send('w'.repeat(43), '30')).headers.get('X-Rastro-Rate'), '30');
  assert.deepEqual(await read(b.token), [200, oldReporting(30, 30)]);
  assert.equal((await change(b.token, { seconds: 300 })).status, 200);
  assert.deepEqual(await read(a.token), [200, oldReporting(300, 30)]);
  await db.prepare('UPDATE users SET device_id=? WHERE username=?').bind('other-device', 'rate_second').run();
  assert.equal((await change(b.token, { seconds: 120 })).status, 401);
});


test('profile sync works without a GPS fix and rejects partial or spoofed acks', async () => {
  const { body: user } = await register('config_profile');
  const root = 'https://gps.test/v1/devices/esp32-001/';
  const writer = 'w'.repeat(43);
  const reader = 'r'.repeat(43);
  const options = token => ({ ...headers, Authorization: 'Bearer ' + token });
  const read = async () => {
    const r = await mf.dispatchFetch(root + 'reporting', { headers: options(user.token) });
    assert.equal(r.status, 200);
    return r.json();
  };
  const change = (body, token = user.token) => mf.dispatchFetch(root + 'reporting', {
    method: 'POST', headers: options(token), body: JSON.stringify(body),
  });
  const poll = (rate, modes, token = writer, query = '') => {
    const h = options(token);
    if (rate !== undefined) h['X-Rastro-Applied'] = rate;
    if (modes !== undefined) h['X-Rastro-Modes'] = modes;
    return mf.dispatchFetch(root + 'reporting' + query, { headers: h });
  };
  for (const bad of [{ seconds: 30, stationary: 1 }, { seconds: 30, on_change: 'true', stationary: false },
    { seconds: 30, stationary: true, on_change: false, confirmed: true }]) {
    assert.equal((await change(bad)).status, 400);
  }
  assert.equal((await change({ seconds: 30, stationary: true, on_change: true })).status, 200);
  assert.equal((await change({ seconds: 30, stationary: true, on_change: true }, writer)).status, 401);
  assert.equal((await poll('30', '3', reader)).status, 401);
  assert.equal((await poll('30', '3', user.token)).status, 401);
  assert.equal((await poll('120')).status, 400);
  assert.equal((await poll(undefined, '1')).status, 400);
  assert.equal((await poll('120', '4')).status, 400);
  assert.equal((await poll('120', '0', writer, '?coordinates=no')).status, 400);
  let state = await read();
  assert.equal(state.confirmed, false);
  assert.equal(state.device_online, false);
  assert.equal(state.applied_stationary, null);

  const before = await db.prepare('SELECT COUNT(*) AS n FROM positions').first();
  const reply = await poll('120', '0');
  assert.equal(reply.status, 200);
  assert.equal(reply.headers.get('X-Rastro-Rate'), '30');
  assert.equal(reply.headers.get('X-Rastro-Modes'), '3');
  assert.deepEqual(await reply.json(), {});
  state = await read();
  assert.equal(state.applied_seconds, 120);
  assert.equal(state.applied_stationary, false);
  assert.equal(state.applied_on_change, false);
  assert.equal(state.device_online, true);
  assert.equal(state.confirmed, false);

  assert.equal((await poll('30', '1')).status, 200);
  assert.equal((await read()).confirmed, false);
  assert.equal((await poll('30', '3')).status, 200);
  assert.deepEqual(await db.prepare('SELECT COUNT(*) AS n FROM positions').first(), before);
  assert.deepEqual(await read(), {seconds: 30, applied_seconds: 30, stationary: true, on_change: true,
    applied_stationary: true, applied_on_change: true, performance: false, led: false,
    applied_performance: null, applied_led: null, traffic_bytes: null, traffic_requests: null, confirmed: true, device_online: true});

  // A delayed old GPS upload cannot overwrite profile state.
  const timestamp = new Date(Date.now() - 2000).toISOString();
  const delayed = await mf.dispatchFetch(root + 'positions', {
    method: 'POST', headers: { ...options(writer), 'X-Rastro-Applied': '60' },
    body: JSON.stringify({ latitude: 19, longitude: -99, recorded_at: timestamp }),
  });
  assert.equal(delayed.status, 201);
  assert.equal(delayed.headers.get('X-Rastro-Rate'), '30');
  assert.equal((await read()).confirmed, true);

  assert.equal((await change({ seconds: 60 })).status, 200);
  state = await read();
  assert.equal(state.seconds, 60);
  assert.equal(state.stationary, true);
  assert.equal(state.on_change, true);
  assert.equal(state.confirmed, false);
  await db.prepare('UPDATE reporting SET checked_at=?').bind(Math.floor(Date.now() / 1000) - 100).run();
  assert.equal((await read()).device_online, false);
});


test('extended profile bits preserve legacy updates and the private counter is monotonic', async () => {
  const { body: user } = await register('config_traffic');
  const url = 'https://gps.test/v1/devices/esp32-001/reporting';
  const account = { headers: { ...headers, Authorization: 'Bearer ' + user.token } };
  const change = (value) => mf.dispatchFetch(url, { ...account, method: 'POST', body: JSON.stringify(value) });
  const read = async () => (await mf.dispatchFetch(url, account)).json();
  const poll = (mask, bytes, token = 'w'.repeat(43), requests) => mf.dispatchFetch(url, { headers: {
    Authorization: 'Bearer ' + token, 'X-Rastro-Applied': '30', 'X-Rastro-Modes': mask,
    ...(bytes === undefined ? {} : { 'X-Rastro-Bytes': bytes }),
    ...(requests === undefined ? {} : { 'X-Rastro-Requests': requests }),
  } });
  assert.equal((await change({performance: 'true'})).status, 400);
  assert.equal((await change({traffic_bytes: 100})).status, 400);
  assert.equal((await change({seconds:30, performance:true, led:true})).status, 200);
  assert.equal((await change({stationary:false, on_change:true})).status, 200);
  assert.equal((await change({seconds:30})).status, 200);
  let state = await read();
  assert.equal(state.performance, true);
  assert.equal(state.led, true);
  assert.equal(state.traffic_bytes, null);
  assert.equal(state.confirmed, false);
  assert.equal((await poll('2')).headers.get('X-Rastro-Modes'), '2');
  assert.equal((await read()).confirmed, false);
  assert.equal((await poll('14')).status, 400);
  assert.equal((await poll('0', '20', user.token)).status, 401);
  for (const bad of ['-1', '0.1', '010', '9007199254740992']) {
    assert.equal((await poll('0', bad)).status, 400);
  }
  let res = await poll('0', '0');
  assert.equal(res.status, 200);
  assert.equal(res.headers.get('X-Rastro-Modes'), '14');
  assert.deepEqual(await res.json(), {});
  state = await read();
  assert.equal(state.traffic_bytes, 0);
  assert.equal(state.confirmed, false);
  assert.equal(state.applied_performance, false);
  assert.equal(state.applied_led, false);
  assert.equal((await poll('14', '1234')).status, 200);
  state = await read();
  assert.equal(state.traffic_bytes, 1234);
  assert.equal(state.confirmed, true);
  assert.equal(state.applied_performance, true);
  assert.equal(state.applied_led, true);
  assert.equal((await poll('0')).status, 200);
  assert.equal((await read()).confirmed, true);
  assert.equal((await poll('14', '111')).status, 200);
  assert.equal((await read()).traffic_bytes, 1234);
  assert.equal((await poll('14', '9007199254740991')).status, 200);
  assert.equal((await read()).traffic_bytes, 9007199254740991);
  assert.equal((await read()).traffic_requests, null);
  const writer = 'w'.repeat(43);
  assert.equal((await poll('2', undefined, writer, '1')).status, 400);
  assert.equal((await poll('14', '1', user.token, '1')).status, 401);
  assert.equal((await change({traffic_requests: 1})).status, 400);
  for (const invalid of ['-1', '1.0', '003', '1, 2', '9007199254740992']) {
    assert.equal((await poll('14', '1', writer, invalid)).status, 400);
  }
  assert.equal((await poll('14', '1', writer, '0')).status, 200);
  assert.equal((await read()).traffic_requests, 0);
  assert.equal((await poll('14', '1', writer, '14')).status, 200);
  assert.equal((await poll('14', '2', writer, '3')).status, 200);
  assert.equal((await poll('14', '3', writer)).status, 200);
  assert.equal((await read()).traffic_requests, 14);
  assert.equal((await poll('14', '1', writer, '9007199254740991')).status, 200);
  assert.equal((await read()).traffic_requests, 9007199254740991);
});
