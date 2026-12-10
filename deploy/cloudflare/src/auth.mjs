const enc = new TextEncoder();
export class AuthError extends Error {
  constructor(status, message) { super(message); this.status = status; }
}
const hex = bytes => Array.from(new Uint8Array(bytes), n => n.toString(16).padStart(2, '0')).join('');
export async function digest(value) {
  return hex(await crypto.subtle.digest('SHA-256', enc.encode(value)));
}
function account(env) {
  let a;
  try { a = JSON.parse(env.AUTH_ACCOUNT); } catch { /* fail closed */ }
  if (!a || !/^[a-z0-9_-]{3,40}$/.test(a.username) ||
      !/^[a-f0-9]{32}$/.test(a.salt) || !/^[a-f0-9]{64}$/.test(a.hash) ||
      !/^[a-f0-9]{32}$/.test(a.version) || a.iterations !== 100000 ||
      typeof env.AUTH_PEPPER !== 'string' || env.AUTH_PEPPER.length < 43) {
    throw new AuthError(503, 'El acceso aún no está configurado.');
  }
  return a;
}
export async function passwordHash(password, salt, pepper) {
  const pepperKey = await crypto.subtle.importKey('raw', enc.encode(pepper), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const prehash = await crypto.subtle.sign('HMAC', pepperKey, enc.encode(password));
  const key = await crypto.subtle.importKey('raw', prehash, 'PBKDF2', false, ['deriveBits']);
  return hex(await crypto.subtle.deriveBits({ name: 'PBKDF2', salt: enc.encode(salt), iterations: 100000, hash: 'SHA-256' }, key, 256));
}
function equal(a, b) {
  let mismatch = a.length ^ b.length;
  for (let i = 0; i < b.length; i++) mismatch |= (a.charCodeAt(i) || 0) ^ b.charCodeAt(i);
  return mismatch === 0;
}
function sessionToken(request) {
  const token = /^Bearer (sess_[a-f0-9]{64})$/i.exec(request.headers.get('authorization') || '')?.[1];
  if (!token) throw new AuthError(401, 'Vuelve a iniciar sesión.');
  return token;
}
export function hasSession(request) {
  return /^Bearer sess_/i.test(request.headers.get('authorization') || '');
}
export async function verifySession(request, env) {
  const a = account(env);
  const hash = await digest(sessionToken(request));
  const row = await env.DB.prepare('SELECT username, account_version FROM sessions WHERE token_hash=? AND expires_at>?')
    .bind(hash, Math.floor(Date.now() / 1000)).first();
  if (!row) throw new AuthError(401, 'La sesión terminó. Vuelve a entrar.');
  if (row.username === a.username && row.account_version === a.version) return row;
  const user = await env.DB.prepare('SELECT version FROM users WHERE username=? AND device_id=?').bind(row.username, env.DEVICE_ID).first();
  if (!user || row.account_version !== user.version) throw new AuthError(401, 'La sesión terminó. Vuelve a entrar.');
  return row;
}

async function createSession(env, a) {
  const token = 'sess_' + hex(crypto.getRandomValues(new Uint8Array(32)));
  const now = Math.floor(Date.now() / 1000);
  const expires = now + 30 * 86400;
  await env.DB.batch([
    env.DB.prepare('DELETE FROM sessions WHERE expires_at<=?').bind(now),
    env.DB.prepare('INSERT INTO sessions(token_hash,username,account_version,expires_at) VALUES(?,?,?,?)')
      .bind(await digest(token), a.username, a.version, expires),
  ]);
  return { status: 200, body: { token, username: a.username, device_id: env.DEVICE_ID,
    expires_at: new Date(expires * 1000).toISOString() } };
}

export async function authRoute(request, env, readBody) {
  const url = new URL(request.url);
  if (request.method !== 'POST') throw new AuthError(405, 'Método no permitido.');
  if (url.search) throw new AuthError(400, 'No se admiten parámetros.');
  if (url.pathname === '/v1/auth/logout') {
    await env.DB.prepare('DELETE FROM sessions WHERE token_hash=?').bind(await digest(sessionToken(request))).run();
    return { status: 204, body: null };
  }
  // Native rate limiting is checked before database work and password derivation.
  if (!env.LOGIN_LIMITER) throw new AuthError(503, 'El acceso aún no está configurado.');
  const ip = request.headers.get('CF-Connecting-IP') || 'local';
  const limited = await env.LOGIN_LIMITER.limit({ key: 'login:' + ip });
  if (!limited.success) throw new AuthError(429, 'Demasiados intentos. Espera un minuto.');
  const body = await readBody(request);
  const register = url.pathname === '/v1/auth/register';
  if (!body || Array.isArray(body) || typeof body !== 'object' ||
      Object.keys(body).some(k => !(register ? ['username', 'password', 'pairing_code'] : ['username', 'password']).includes(k)) ||
      typeof body.username !== 'string' || body.username.length > 40 ||
      typeof body.password !== 'string' || body.password.length < 1 || body.password.length > 128) {
    throw new AuthError(400, 'Escribe un usuario y contraseña válidos.');
  }
  const a = account(env);
  const username = body.username.trim().toLowerCase();
  if (register) {
    if (!/^[a-z0-9][a-z0-9_-]{2,39}$/.test(username) || body.password.length < 12) {
      throw new AuthError(400, 'Usa un usuario de 3 a 40 caracteres (letras, números, _ o -) y contraseña de 12 a 128 caracteres.');
    }
    if (typeof env.PAIRING_CODE !== 'string' || env.PAIRING_CODE.length < 20) {
      throw new AuthError(503, 'El registro aún no está habilitado. Contacta al propietario del rastreador.');
    }
    if (typeof body.pairing_code !== 'string' || body.pairing_code.length > 128 ||
        !equal(await digest(body.pairing_code.trim()), await digest(env.PAIRING_CODE))) {
      throw new AuthError(403, 'Código de vinculación incorrecto. Pídelo al propietario del rastreador.');
    }
    const user = { username, salt: hex(crypto.getRandomValues(new Uint8Array(16))),
      version: hex(crypto.getRandomValues(new Uint8Array(16))) };
    const hash = await passwordHash(body.password, user.salt, env.AUTH_PEPPER);
    if (username === a.username) throw new AuthError(409, 'Ese usuario ya existe. Elige otro o inicia sesión.');
    const result = await env.DB.prepare('INSERT INTO users(username,salt,password_hash,version,device_id,created_at) VALUES(?,?,?,?,?,?) ON CONFLICT(username) DO NOTHING')
      .bind(username, user.salt, hash, user.version, env.DEVICE_ID, Math.floor(Date.now() / 1000)).run();
    if (!result.meta.changes) throw new AuthError(409, 'Ese usuario ya existe. Elige otro o inicia sesión.');
    return createSession(env, user);
  }
  const saved = username === a.username ? a : await env.DB.prepare('SELECT username,salt,password_hash AS hash,version FROM users WHERE username=? AND device_id=?')
    .bind(username, env.DEVICE_ID).first();
  // Both existing and unknown usernames perform the same password derivation.
  const hash = await passwordHash(body.password, saved?.salt || a.salt, env.AUTH_PEPPER);
  if (!equal(hash, saved?.hash || a.hash) || !saved) {
    throw new AuthError(401, 'Usuario o contraseña incorrectos.');
  }
  return createSession(env, saved);
}
