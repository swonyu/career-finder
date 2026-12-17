import { createHash } from 'node:crypto';
import { createLocalJWKSet, importPKCS8, jwtVerify, SignJWT } from 'jose';
import { equalSecret } from './identity.mjs';
import { ApplicationError, fail } from './validation.mjs';

const APP = 'org.example.careerfinder';
const TEAM = 'WY272L3F3N';
const ISSUER = 'https://appleid.apple.com';
const MAX_TOKEN = 16_384;
const unavailable = () => fail('provider_unavailable', 'Apple sign-in is temporarily unavailable. Try again.', 503);
const invalid = () => fail('provider_identity_invalid', 'Apple could not confirm this sign-in. Start again.', 401);
const unconfigured = () => fail('provider_not_configured', 'Apple sign-in is not configured on this service.', 503);

export function checkAppleConfiguration(env) {
  const key = env.CAREER_APPLE_PRIVATE_KEY;
  if (typeof env.CAREER_APPLE_KEY_ID !== 'string' || !/^[A-Z0-9]{10}$/.test(env.CAREER_APPLE_KEY_ID)
      || typeof key !== 'string' || key.length > 4096 || !key.includes('BEGIN PRIVATE KEY')) unconfigured();
}

async function clientSecret(env, now) {
  checkAppleConfiguration(env);
  try {
    const key = await importPKCS8(env.CAREER_APPLE_PRIVATE_KEY.replace(/\\n/g, '\n').trim(), 'ES256');
    const issued = Math.floor(now / 1000);
    return await new SignJWT({})
      .setProtectedHeader({ alg: 'ES256', kid: env.CAREER_APPLE_KEY_ID })
      .setIssuer(TEAM).setSubject(APP).setAudience(ISSUER)
      .setIssuedAt(issued).setExpirationTime(issued + 300).sign(key);
  } catch { unconfigured(); }
}

function verifiedEmail(claims) {
  const email = claims.email;
  if (!(claims.email_verified === true || claims.email_verified === 'true') ||
      typeof email !== 'string' || email.length > 254 ||
      !/^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]{1,64}@[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?\.[A-Za-z]{2,63}$/.test(email)) return null;
  return email.toLowerCase();
}

function revocationCredential(tokens) {
  for (const type of ['refresh_token', 'access_token']) {
    const token = tokens[type];
    if (typeof token === 'string' && /^[\x21-\x7e]{1,8192}$/.test(token)) return { type, token };
  }
  return null;
}

// The only outbound destinations are Apple's fixed production endpoints.
// Fetch injection is constructor-only for isolated tests, never a request binding.
export function createAppleProvider({ fetchImpl, clock }) {
  let keyCache;

  async function request(path, form) {
    const controller = new AbortController();
    let reader;
    const timer = setTimeout(() => {
      controller.abort();
      if (reader) void reader.cancel().catch(() => {});
    }, 6000);
    try {
      const response = await fetchImpl(ISSUER + path, {
        method: form ? 'POST' : 'GET', redirect: 'manual', signal: controller.signal,
        headers: form ? { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' } : { Accept: 'application/json' },
        ...(form ? { body: form.toString() } : {}),
      });
      const cancel = () => { if (response.body) void response.body.cancel().catch(() => {}); };
      // Apple's revoke success is HTTP 200 with no JSON body, even for an
      // already invalidated token. Never try to parse it like a token exchange.
      if (path === '/auth/revoke') { cancel(); return response.status === 200; }
      if (response.status !== 200) {
        cancel();
        if (path === '/auth/token' && response.status === 400) invalid();
        unavailable();
      }
      const maxBytes = path === '/auth/keys' ? 131_072 : 65_536;
      if (!/^application\/(?:json|jwk-set\+json)(?:\s*;|$)/i.test(response.headers.get('content-type') ?? '') ||
          Number(response.headers.get('content-length') ?? 0) > maxBytes || !response.body) {
        cancel();
        unavailable();
      }
      reader = response.body.getReader();
      const chunks = [];
      let size = 0;
      for (;;) {
        const { done, value } = await reader.read();
        if (controller.signal.aborted) unavailable();
        if (done) break;
        size += value.byteLength;
        if (size > maxBytes) { void reader.cancel().catch(() => {}); unavailable(); }
        chunks.push(value);
      }
      const data = JSON.parse(Buffer.concat(chunks).toString('utf8'));
      if (!data || typeof data !== 'object' || Array.isArray(data)) unavailable();
      return data;
    } catch (error) {
      if (error instanceof ApplicationError) throw error;
      unavailable();
    } finally {
      clearTimeout(timer);
      reader?.releaseLock();
    }
  }

  async function publicKeys(refresh = false) {
    const now = clock();
    if (keyCache && keyCache.loadedAt + (refresh ? 30_000 : 300_000) > now) return keyCache.keys;
    const { keys } = await request('/auth/keys');
    if (!Array.isArray(keys) || keys.length < 1 || keys.length > 20) unavailable();
    const signingKeys = keys.filter(key => key && key.kty === 'RSA' && key.alg === 'RS256' && key.use === 'sig' &&
      typeof key.kid === 'string' && key.kid.length > 0 && key.kid.length <= 250 && !('d' in key) &&
      typeof key.n === 'string' && key.n.length <= 1368 && typeof key.e === 'string' && key.e.length <= 8);
    if (!signingKeys.length) unavailable();
    keyCache = { keys: createLocalJWKSet({ keys: signingKeys }), loadedAt: now };
    return keyCache.keys;
  }

  async function verify(token, { nonce, code, startedAt, exchanged = false }) {
    if (typeof token !== 'string' || token.length > MAX_TOKEN || !/^[\w-]+\.[\w-]+\.[\w-]+$/.test(token)) invalid();
    async function verifyWithKeys(refresh) {
      const keys = await publicKeys(refresh);
      return jwtVerify(token, keys, {
        algorithms: ['RS256'], issuer: ISSUER, audience: APP, currentDate: new Date(clock()),
        requiredClaims: ['iss', 'aud', 'sub', 'iat', 'exp'],
      });
    }
    try {
      let result;
      try { result = await verifyWithKeys(false); }
      catch (error) {
        if (error.code !== 'ERR_JWKS_NO_MATCHING_KEY') throw error;
        result = await verifyWithKeys(true);
      }
      const { payload, protectedHeader } = result;
      if (typeof protectedHeader.kid !== 'string' || !protectedHeader.kid ||
          payload.aud !== APP || (payload.azp !== undefined && payload.azp !== APP) ||
          typeof payload.sub !== 'string' || !/^[\x21-\x7e]{1,255}$/.test(payload.sub) ||
          !Number.isSafeInteger(payload.iat) || !Number.isSafeInteger(payload.exp) || payload.exp <= payload.iat ||
          payload.iat * 1000 < startedAt - 30_000 || payload.iat * 1000 > clock() + 30_000 ||
          payload.exp * 1000 <= clock()) invalid();
      // Always require the nonce on the original native credential. A token
      // exchange may omit it, but must preserve it whenever Apple supplies it.
      if ((!exchanged || payload.nonce !== undefined) && !equalSecret(payload.nonce, nonce)) invalid();
      if (payload.c_hash !== undefined) {
        const hash = createHash('sha256').update(code).digest().subarray(0, 16).toString('base64url');
        if (!equalSecret(payload.c_hash, hash)) invalid();
      }
      return payload;
    } catch (error) {
      if (error instanceof ApplicationError) throw error;
      invalid();
    }
  }

  return {
    async authenticate(env, { identityToken, authorizationCode, nonce, startedAt, manage }) {
      const proof = { nonce, code: authorizationCode, startedAt };
      const original = await verify(identityToken, proof);
      const tokens = await request('/auth/token', new URLSearchParams({
        client_id: APP, client_secret: await clientSecret(env, clock()),
        grant_type: 'authorization_code', code: authorizationCode,
      }));
      const confirmed = await verify(tokens.id_token, { ...proof, exchanged: true });
      if (original.sub !== confirmed.sub || original.exp * 1000 <= clock()) invalid();
      const initialEmail = verifiedEmail(original), confirmedEmail = verifiedEmail(confirmed);
      if (initialEmail && confirmedEmail && initialEmail !== confirmedEmail) invalid();
      return {
        subject: original.sub, email: confirmedEmail ?? initialEmail,
        revocation: manage ? revocationCredential(tokens) : null,
      };
    },
    async revoke(env, credential) {
      if (!credential) return false;
      try {
        return await request('/auth/revoke', new URLSearchParams({
          client_id: APP, client_secret: await clientSecret(env, clock()),
          token: credential.token, token_type_hint: credential.type,
        }));
      } catch { return false; }
    },
  };
}
