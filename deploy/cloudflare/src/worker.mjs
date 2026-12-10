import { AuthError, authRoute, hasSession, verifySession } from './auth.mjs';
const MAX_BODY = 16384;
const FIELDS = ['latitude', 'longitude', 'recorded_at', 'speed_kmh', 'altitude_m',
  'battery_percent', 'signal_dbm', 'satellites'];
const PUBLIC_COLUMNS = 'id, recorded_at, latitude, longitude, speed_kmh, altitude_m, battery_percent, signal_dbm, satellites';
class ApiError extends Error {
  constructor(status, message, code) { super(message); this.status = status; this.code = code; }
}
function fail(message) { throw new ApiError(400, message); }

export function timestamp(value) {
  if (typeof value !== 'string') fail('La fecha debe incluir zona horaria.');
  const m = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,6}))?(Z|[+-]\d{2}:\d{2})$/i.exec(value);
  if (!m) fail('Fecha ISO 8601 inválida.');
  const [y, mo, day, h, min, sec] = m.slice(1, 7).map(Number);
  const leap = y % 4 === 0 && (y % 100 !== 0 || y % 400 === 0);
  const days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  if (y < 1 || mo < 1 || mo > 12 || day < 1 || day > days[mo - 1] || h > 23 || min > 59 || sec > 59 ||
      (m[8].length > 1 && (Number(m[8].slice(1, 3)) > 23 || Number(m[8].slice(4)) > 59))) fail('Fecha fuera de rango.');
  const date = new Date(value);
  if (!Number.isFinite(date.getTime()) || date.getUTCFullYear() < 1 || date.getUTCFullYear() > 9999) fail('Fecha inválida.');
  return date.toISOString().slice(0, 19) + '.' + (m[7] || '').padEnd(6, '0') + 'Z';
}

export function validatePosition(data) {
  if (!data || typeof data !== 'object' || Array.isArray(data) || Object.keys(data).some(k => !FIELDS.includes(k))) fail('El cuerpo debe ser un objeto con campos GPS conocidos.');
  function number(key, min = -Infinity, max = Infinity, fallback = null) {
    const value = data[key];
    if (value == null && key !== 'latitude' && key !== 'longitude') return fallback;
    if (typeof value !== 'number' || !Number.isFinite(value) || value < min || value > max) fail(`${key} fuera de rango.`);
    return value;
  }
  const result = {
    latitude: number('latitude', -90, 90), longitude: number('longitude', -180, 180),
    recorded_at: timestamp(data.recorded_at), speed_kmh: number('speed_kmh', 0, Infinity, 0),
    altitude_m: number('altitude_m'), battery_percent: number('battery_percent', 0, 100),
    signal_dbm: number('signal_dbm', -150, 0), satellites: number('satellites', 0, 100),
  };
  if (result.satellites != null && !Number.isInteger(result.satellites)) fail('satellites debe ser entero.');
  return result;
}

async function readBody(request) {
  if (request.headers.get('content-type')?.split(';')[0].trim().toLowerCase() !== 'application/json') throw new ApiError(415, 'Usa application/json.');
  if (Number(request.headers.get('content-length')) > MAX_BODY) throw new ApiError(413, 'JSON demasiado grande.');
  if (!request.body) fail('El cuerpo está vacío.');
  const reader = request.body.getReader();
  let size = 0;
  const chunks = [];
  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      size += value.length;
      if (size > MAX_BODY) { await reader.cancel(); throw new ApiError(413, 'JSON demasiado grande.'); }
      chunks.push(value);
    }
  } finally { reader.releaseLock(); }
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
  try {
    const text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
    // Detect duplicate top-level keys, including escaped spellings, before JSON.parse loses them.
    let depth = 0;
    const keys = new Set();
    for (let i = 0; i < text.length; i++) {
      if (text[i] === '"') {
        const start = i++;
        while (i < text.length && text[i] !== '"') { if (text[i] === '\\') i++; i++; }
        let after = i + 1;
        while (/\s/.test(text[after] || '') && after < text.length) after++;
        if (depth === 1 && text[after] === ':') {
          const key = JSON.parse(text.slice(start, i + 1));
          if (keys.has(key)) fail('Claves JSON repetidas.');
          keys.add(key);
        }
      } else if (text[i] === '{' || text[i] === '[') depth++;
      else if (text[i] === '}' || text[i] === ']') depth--;
    }
    return JSON.parse(text);
  } catch { fail('JSON UTF-8 inválido o con claves repetidas.'); }
}

async function authorized(request, secret) {
  const token = /^Bearer ([\x21-\x7e]{32,256})$/i.exec(request.headers.get('authorization') || '')?.[1];
  if (!token) throw new ApiError(401, 'Se requiere un token Bearer válido.');
  const enc = new TextEncoder();
  const hashes = await Promise.all([token, secret].map(t => crypto.subtle.digest('SHA-256', enc.encode(t))));
  const a = new Uint8Array(hashes[0]), b = new Uint8Array(hashes[1]);
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  if (diff) throw new ApiError(401, 'Se requiere un token Bearer válido.');
}

function config(env) {
  if (![env.INGEST_TOKEN, env.READ_TOKEN].every(t => typeof t === 'string' && /^[\x21-\x7e]{32,256}$/.test(t)) ||
      env.INGEST_TOKEN === env.READ_TOKEN || !/^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$/.test(env.DEVICE_ID || '')) throw new ApiError(503, 'Falta configurar el servidor.');
  const retentionDays = Number(env.RETENTION_DAYS || '30');
  if (!Number.isInteger(retentionDays) || retentionDays < 1 || retentionDays > 90) throw new ApiError(503, 'Retención inválida.');
  return new Date(Date.now() - retentionDays * 86400000).toISOString().slice(0, 10) + 'T00:00:00.000000Z';
}
function publicRow(row) { return Object.fromEntries(PUBLIC_COLUMNS.split(', ').map(k => [k, row[k]])); }

async function listPositions(url, env, cutoff) {
  const query = url.searchParams;
  for (const key of query.keys()) {
    if (!['limit', 'since', 'cursor', 'epoch'].includes(key) || query.getAll(key).length !== 1) fail('Parámetros desconocidos o repetidos.');
  }
  const limitText = query.get('limit') ?? '1000';
  if (!/^\d{1,4}$/.test(limitText) || Number(limitText) < 1 || Number(limitText) > 1000) fail('limit debe estar entre 1 y 1000.');
  const limit = Number(limitText);
  const delta = query.has('cursor');
  if (query.has('epoch') !== delta || (delta && query.has('since'))) fail('Usa cursor y epoch juntos, sin since.');
  const cursor = query.get('cursor');
  if (delta && (!/^\d{1,16}$/.test(cursor) || !Number.isSafeInteger(Number(cursor)) || !/^[a-f0-9]{32}$/.test(query.get('epoch')))) fail('Cursor inválido.');
  let statement;
  if (delta) {
    statement = env.DB.prepare(`SELECT ${PUBLIC_COLUMNS}, revision FROM positions
      WHERE device_id=? AND revision>? AND recorded_at>=? ORDER BY revision ASC LIMIT ?`)
      .bind(env.DEVICE_ID, Number(cursor), cutoff, limit + 1);
  } else {
    const since = query.has('since') ? timestamp(query.get('since')) : null;
    statement = env.DB.prepare(`SELECT ${PUBLIC_COLUMNS}, revision FROM positions
      WHERE device_id=? AND recorded_at>=? ${since ? 'AND recorded_at>?' : ''}
      ORDER BY recorded_at DESC LIMIT ?`).bind(...[env.DEVICE_ID, cutoff, ...(since ? [since] : []), limit]);
  }
  // D1 batch gives the rows and their high-water mark one transactional snapshot.
  const [stateResult, rowsResult] = await env.DB.batch([
    env.DB.prepare('SELECT epoch, revision FROM sync_state WHERE singleton=1'), statement,
  ]);
  const state = stateResult.results[0];
  if (delta && (state.epoch !== query.get('epoch') || Number(cursor) > state.revision)) throw new ApiError(409, 'Vuelve a cargar el historial.', 'sync_reset');
  const hasMore = delta && rowsResult.results.length > limit;
  const rows = rowsResult.results.slice(0, limit);
  const nextCursor = hasMore ? rows.at(-1).revision : state.revision;
  rows.sort((a, b) => (a.recorded_at < b.recorded_at ? -1 : a.recorded_at > b.recorded_at ? 1 : a.id - b.id));
  return { device_id: env.DEVICE_ID, positions: rows.map(publicRow),
    sync: { epoch: state.epoch, cursor: nextCursor, mode: delta ? 'delta' : 'snapshot',
      has_more: Boolean(hasMore), retained_since: cutoff } };
}

const rates = [30, 60, 120, 300];
const rateHeaders = rates.map(String);
const RESPONSE_ONLINE_SECONDS = 90;
const reportingBits = { stationary: 1, on_change: 2, performance: 4, led: 8 };

function reportingState(row, nowSeconds) {
  const desired = row?.desired ?? 120;
  const applied = row?.applied ?? null;
  const modes = row?.desired_modes ?? 0;
  const appliedModes = row?.applied_modes ?? null;
  const online = row?.checked_at != null && nowSeconds >= row.checked_at &&
    nowSeconds - row.checked_at <= RESPONSE_ONLINE_SECONDS;
  const traffic = row?.traffic_bytes ?? null;
  return {
    seconds: desired, applied_seconds: applied,
    stationary: Boolean(modes & 1), on_change: Boolean(modes & 2),
    performance: Boolean(modes & 4), led: Boolean(modes & 8),
    applied_stationary: appliedModes === null ? null : Boolean(appliedModes & 1),
    applied_on_change: appliedModes === null ? null : Boolean(appliedModes & 2),
    applied_performance: traffic === null || appliedModes === null ? null : Boolean(appliedModes & 4),
    applied_led: traffic === null || appliedModes === null ? null : Boolean(appliedModes & 8),
    traffic_bytes: traffic,
    traffic_requests: row?.traffic_requests ?? null,
    confirmed: desired === applied && (appliedModes === modes || (appliedModes === null && modes === 0)),
    device_online: online,
  };
}

async function reporting(request, env) {
  await verifySession(request, env);
  if (request.method === 'POST') {
    const body = await readBody(request);
    const keys = body && typeof body === 'object' && !Array.isArray(body) ? Object.keys(body) : [];
    if (!keys.length || keys.some(k => k !== 'seconds' && !Object.hasOwn(reportingBits, k)) ||
        (Object.hasOwn(body, 'seconds') && !rates.includes(body.seconds))) fail('Configuración de envío no admitida.');
    let change = 0, enabled = 0;
    for (const [key, bit] of Object.entries(reportingBits)) {
      if (!Object.hasOwn(body, key)) continue;
      if (typeof body[key] !== 'boolean') fail('Configuración de envío no admitida.');
      change |= bit;
      if (body[key]) enabled |= bit;
    }
    const seconds = body.seconds ?? null;
    // Apply the partial change atomically, so old apps cannot erase flags they don't know.
    await env.DB.prepare(`INSERT INTO reporting(device_id, desired, desired_modes) VALUES (?, COALESCE(?,120), ?)
      ON CONFLICT(device_id) DO UPDATE SET desired=COALESCE(?, reporting.desired),
        desired_modes=((reporting.desired_modes & ?) | ?)`)
      .bind(env.DEVICE_ID, seconds, enabled, seconds, 15 ^ change, enabled).run();
  }
  const row = await env.DB.prepare(`SELECT desired, applied, desired_modes, applied_modes, checked_at, traffic_bytes, traffic_requests
    FROM reporting WHERE device_id=?`).bind(env.DEVICE_ID).first();
  return reportingState(row, Math.floor(Date.now() / 1000));
}

async function deviceReporting(request, env, headers) {
  await authorized(request, env.INGEST_TOKEN);
  const rate = request.headers.get('x-rastro-applied');
  const modes = request.headers.get('x-rastro-modes');
  const bytes = request.headers.get('x-rastro-bytes');
  const requests = request.headers.get('x-rastro-requests');
  // The byte counter doubles as an explicit capability marker. When missing, the
  // older firmware can only parse and attest to the first two profile flags.
  const modern = bytes !== null;
  const validCounter = value => /^(?:0|[1-9][0-9]{0,15})$/.test(value) && Number.isSafeInteger(Number(value));
  if (request.body || !rateHeaders.includes(rate) ||
      !(modern ? /^(?:[0-9]|1[0-5])$/ : /^[0-3]$/).test(modes ?? '') ||
      (modern && !validCounter(bytes)) || (requests !== null && (!modern || !validCounter(requests)))) {
    fail('Confirmación del dispositivo no válida.');
  }
  const applied = Number(rate);
  const checkedAt = Math.floor(Date.now() / 1000);
  const row = await env.DB.prepare(`INSERT INTO reporting(device_id, desired, applied, applied_modes, checked_at, traffic_bytes, traffic_requests)
    VALUES (?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(device_id) DO UPDATE SET
      applied=CASE WHEN excluded.traffic_bytes IS NOT NULL OR reporting.traffic_bytes IS NULL THEN excluded.applied ELSE reporting.applied END,
      applied_modes=CASE WHEN excluded.traffic_bytes IS NOT NULL OR reporting.traffic_bytes IS NULL THEN excluded.applied_modes ELSE reporting.applied_modes END,
      checked_at=CASE WHEN excluded.traffic_bytes IS NOT NULL OR reporting.traffic_bytes IS NULL THEN excluded.checked_at ELSE reporting.checked_at END,
      traffic_bytes=CASE WHEN excluded.traffic_bytes IS NULL THEN reporting.traffic_bytes
        ELSE MAX(COALESCE(reporting.traffic_bytes, 0), excluded.traffic_bytes) END,
      traffic_requests=CASE WHEN excluded.traffic_requests IS NULL THEN reporting.traffic_requests
        ELSE MAX(COALESCE(reporting.traffic_requests, 0), excluded.traffic_requests) END
    RETURNING desired, desired_modes`)
    .bind(env.DEVICE_ID, applied, applied, Number(modes), checkedAt,
      modern ? Number(bytes) : null, requests === null ? null : Number(requests)).first();
  headers['X-Rastro-Rate'] = String(row.desired);
  headers['X-Rastro-Modes'] = String(modern ? row.desired_modes : (row.desired_modes & 3));
}

async function insertPosition(request, env, cutoff) {
  const point = validatePosition(await readBody(request));
  if (point.recorded_at < cutoff || new Date(point.recorded_at).getTime() > Date.now() + 300000) fail('La posición está fuera del período admitido.');
  const columns = FIELDS.join(', ');
  const updates = FIELDS.filter(f => f !== 'recorded_at').map(f => `${f}=excluded.${f}`).join(', ');
  const results = await env.DB.batch([
    env.DB.prepare('SELECT id FROM positions WHERE device_id=? AND recorded_at=?').bind(env.DEVICE_ID, point.recorded_at),
    env.DB.prepare('UPDATE sync_state SET revision=revision+1 WHERE singleton=1'),
    env.DB.prepare(`INSERT INTO positions(device_id, ${columns}, revision)
      VALUES (?, ${FIELDS.map(() => '?').join(', ')}, (SELECT revision FROM sync_state WHERE singleton=1))
      ON CONFLICT(device_id, recorded_at) DO UPDATE SET ${updates}, revision=excluded.revision
      RETURNING ${PUBLIC_COLUMNS}`).bind(env.DEVICE_ID, ...FIELDS.map(f => point[f])),
  ]);
  const created = results[0].results.length === 0;
  return { status: created ? 201 : 200,
    body: { device_id: env.DEVICE_ID, position: publicRow(results[2].results[0]), created } };
}

export default {
  async fetch(request, env) {
    const headers = { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' };
    const json = (status, body) => new Response(body == null ? null : JSON.stringify(body), { status, headers });
    try {
      const origin = request.headers.get('origin');
      const origins = (env.CORS_ORIGINS || '').split(',').map(s => s.trim()).filter(Boolean);
      if (origin && !origins.includes(origin)) throw new ApiError(403, 'Origen web no autorizado.');
      if (origin) { headers['Access-Control-Allow-Origin'] = origin; headers.Vary = 'Origin'; }
      const cutoff = config(env);
      const url = new URL(request.url);
      if (url.pathname === '/health' && request.method === 'GET') return json(200, { status: 'ok' });
      if (['/v1/auth/login', '/v1/auth/logout', '/v1/auth/register'].includes(url.pathname)) {
        const result = await authRoute(request, env, readBody);
        return json(result.status, result.body);
      }
      const rateRoute = url.pathname === `/v1/devices/${env.DEVICE_ID}/reporting`;
      if (!rateRoute && url.pathname !== `/v1/devices/${env.DEVICE_ID}/positions`) throw new ApiError(404, 'Dispositivo o ruta no encontrados.');
      if (request.method === 'OPTIONS') {
        const method = request.headers.get('access-control-request-method') || 'GET';
        const requested = (request.headers.get('access-control-request-headers') || '').split(',').map(s => s.trim().toLowerCase()).filter(Boolean);
        if (!['GET', 'POST'].includes(method) || requested.some(h => !['authorization', 'content-type'].includes(h))) throw new ApiError(403, 'Solicitud CORS no permitida.');
        Object.assign(headers, { 'Access-Control-Allow-Methods': 'GET, POST, OPTIONS', 'Access-Control-Allow-Headers': 'Authorization, Content-Type' });
        return json(204, null);
      }
      if (!['GET', 'POST'].includes(request.method)) throw new ApiError(405, 'Método no permitido.');
      if (rateRoute) {
        if (url.search) fail('No se admiten parámetros.');
        if (request.method === 'GET' && (request.headers.has('x-rastro-applied') || request.headers.has('x-rastro-modes') || request.headers.has('x-rastro-bytes') || request.headers.has('x-rastro-requests'))) {
          await deviceReporting(request, env, headers);
          return json(200, {});
        }
        return json(200, await reporting(request, env));
      }
      if (request.method === 'GET' && hasSession(request)) await verifySession(request, env);
      else await authorized(request, request.method === 'GET' ? env.READ_TOKEN : env.INGEST_TOKEN);
      if (request.method === 'GET') return json(200, await listPositions(url, env, cutoff));
      if (url.search) fail('POST no admite parámetros.');
      const result = await insertPosition(request, env, cutoff);
      const applied = request.headers.get('x-rastro-applied');
      if (rateHeaders.includes(applied)) {
        try {
          const row = await env.DB.prepare(`INSERT INTO reporting(device_id, desired, applied) VALUES (?, ?, ?)
            ON CONFLICT(device_id) DO UPDATE SET
              applied=CASE WHEN reporting.applied_modes IS NULL THEN excluded.applied ELSE reporting.applied END
            RETURNING desired`)
            .bind(env.DEVICE_ID, Number(applied), Number(applied)).first();
          headers['X-Rastro-Rate'] = String(row.desired);
        } catch { /* A settings outage must not turn a saved fix into a failed upload. */ }
      }
      return json(result.status, result.body);
    } catch (error) {
      if (error instanceof ApiError || error instanceof AuthError) {
        if (error.status === 429) headers['Retry-After'] = '60';
        if (error.status === 401) headers['WWW-Authenticate'] = 'Bearer';
        return json(error.status, { message: error.message, ...(error.code ? { code: error.code } : {}) });
      }
      // No GPS, tokens, SQL statements or database errors in public responses/logs.
      return json(503, { message: 'El servicio no está disponible. Intenta más tarde.' });
    }
  },
  async scheduled(_event, env) {
    const cutoff = config(env);
    await env.DB.prepare('DELETE FROM positions WHERE recorded_at<?').bind(cutoff).run();
    await env.DB.prepare('DELETE FROM sessions WHERE expires_at<=?').bind(Math.floor(Date.now() / 1000)).run();
  },
};
