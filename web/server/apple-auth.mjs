import { createHmac } from 'node:crypto';
import { AUTH_ORIGIN, opaqueToken } from './identity.mjs';
import { ApplicationError, fail, object, sha256 } from './validation.mjs';
import { checkAppleConfiguration, createAppleProvider } from './apple-provider.mjs';
import { APPLE_LIFETIME, appleIdentity, deleteAppleWorkspace, issueAccountTicket, issueApplePairing, issueDeletionTicket } from './apple-account.mjs';
import { appleAccountAction, validateAccountAction } from './apple-controls.mjs';

const BASE = '/api/auth/apple/';
const ROUTES = new Map([
  ['challenge', ['purpose']],
  ['session', ['purpose', 'challenge', 'identityToken', 'authorizationCode']],
  ['delete', ['deletionTicket', 'expectedWorkspaceId', 'confirmation']],
  ['account', ['accountTicket', 'expectedWorkspaceId', 'action', 'sha256', 'sessionId']],
]);
const invalidChallenge = () => fail('invalid_challenge', 'This Apple sign-in attempt is invalid, expired or already used. Start again.', 401);
const hashChallenge = challenge => sha256('apple-challenge\0' + challenge);
const reply = (status, body) => Response.json(body, {
  status, headers: { 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer', 'X-Content-Type-Options': 'nosniff' },
});

async function requestBody(request, route) {
  if (!/^application\/json(?:\s*;\s*charset=utf-8)?$/i.test(request.headers.get('content-type') ?? ''))
    fail('json_required', 'Use application/json.', 415);
  const max = route === 'session' ? 24_576 : 1024;
  const length = Number(request.headers.get('content-length') ?? 0);
  const tooLarge = () => fail('body_too_large', 'The Apple request is too large.', 413);
  if (!Number.isSafeInteger(length) || length < 0 || length > max) tooLarge();
  const reader = request.body?.getReader();
  if (!reader) fail('invalid_json', 'A JSON request is required.', 400);
  const chunks = [];
  let size = 0, data;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > max) { void reader.cancel().catch(() => {}); tooLarge(); }
      chunks.push(value);
    }
    data = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(Buffer.concat(chunks)));
  } catch (error) {
    if (error instanceof ApplicationError) throw error;
    fail('invalid_json', 'The Apple request is not valid JSON.', 400);
  } finally { reader.releaseLock(); }
  const body = object(data, ROUTES.get(route));
  if (route === 'account') return validateAccountAction(body);
  if (route !== 'delete' && !['login', 'manage', 'account'].includes(body.purpose))
    fail('invalid_purpose', 'Choose an Apple sign-in action.', 400);
  return body;
}

async function limitRequest(db, request, route, now) {
  const minute = Math.floor(now / 60_000);
  // Short-lived keyed rate buckets. Do not write IPs, tokens or codes to D1.
  const [,salt] = await db.batch([
    db.prepare("INSERT OR IGNORE INTO meta(key,value) VALUES('auth_fence_salt',?)").bind(opaqueToken()),
    db.prepare("SELECT value FROM meta WHERE key='auth_fence_salt'"),
  ]);
  const key = salt.results[0].value;
  const bucket = createHmac('sha256', key).update('apple-rate\0' + minute + '\0' +
    (request.headers.get('cf-connecting-ip') ?? 'unknown')).digest('hex');
  const add = id => db.prepare(`INSERT INTO auth_rates(key,window,count) VALUES(?,?,1)
    ON CONFLICT(key) DO UPDATE SET window=excluded.window,
    count=CASE WHEN auth_rates.window=excluded.window THEN auth_rates.count+1 ELSE 1 END RETURNING count`)
    .bind('apple:' + route + ':' + id, minute);
  const [global, client] = await db.batch([
    add('global'), add(bucket),
    db.prepare('DELETE FROM auth_rates WHERE window<?').bind(minute - 5),
    db.prepare('DELETE FROM oauth_transactions WHERE expires_at<=?').bind(now),
    db.prepare('DELETE FROM auth_deletion_fences WHERE expires_at<=?').bind(now),
  ]);
  if (global.results[0].count > 60 || client.results[0].count > (route === 'account' ? 30 : 10))
    fail('rate_limited', 'Too many Apple requests. Try again in one minute.', 429);
  return key;
}

async function newChallenge(db, purpose, now) {
  const challenge = opaqueToken();
  const result = await db.prepare(`INSERT INTO oauth_transactions
      (state_hash,browser_hash,provider,intent,nonce_hash,return_to,created_at,expires_at)
    SELECT ?,?,'apple',?,?, 'native',?,? WHERE (SELECT COUNT(*) FROM oauth_transactions) < 1000`)
    .bind(hashChallenge(challenge), sha256('native'), 'native-' + purpose, sha256(sha256(challenge)), now, now + APPLE_LIFETIME).run();
  if (!result.meta.changes) fail('rate_limited', 'Apple sign-in is busy. Please try again.', 429);
  return { ok: true, challenge };
}

async function session(env, body, provider, salt, clock) {
  const { purpose, challenge, identityToken, authorizationCode } = body;
  if (typeof challenge !== 'string' || !/^[a-f0-9]{64}$/.test(challenge)) invalidChallenge();
  if (typeof identityToken !== 'string' || !identityToken || identityToken.length > 16_384 ||
      typeof authorizationCode !== 'string' || !/^[\x21-\x7e]{1,4096}$/.test(authorizationCode))
    fail('invalid_credential', 'Apple did not provide a valid sign-in credential.', 400);
  const db = env.DB, nonce = sha256(challenge), hash = hashChallenge(challenge), claim = opaqueToken();
  const transaction = await db.prepare(`UPDATE oauth_transactions SET claim=?
    WHERE state_hash=? AND provider='apple' AND intent=? AND nonce_hash=?
    AND expires_at>? AND claim IS NULL RETURNING created_at`)
    .bind(claim, hash, 'native-' + purpose, sha256(nonce), clock()).first();
  if (!transaction) invalidChallenge();
  try {
    const signed = await provider.authenticate(env, {
      identityToken, authorizationCode, nonce, startedAt: transaction.created_at, manage: purpose === 'manage',
    });
    const identity = await appleIdentity(db, salt, signed.subject);
    const proof = { hash, claim };
    if (purpose === 'account') return await issueAccountTicket(db, proof, identity, clock());
    return purpose === 'manage'
      ? await issueDeletionTicket(db, proof, identity, signed.revocation, clock)
      : await issueApplePairing(db, proof, identity, signed, salt, clock());
  } catch (error) {
    // Claims are one-use even on a provider error, timeout or a cancelled login.
    await db.prepare('DELETE FROM oauth_transactions WHERE state_hash=? AND claim=?').bind(hash, claim).run().catch(() => {});
    throw error;
  }
}

export function createAppleAuthHandler({ fetchImpl = fetch, clock = Date.now } = {}) {
  const provider = createAppleProvider({ fetchImpl, clock });
  return async function handleAppleAuth(request, env) {
    const url = new URL(request.url);
    if (!url.pathname.startsWith(BASE)) return null;
    try {
      const route = url.pathname.slice(BASE.length);
      if (!ROUTES.has(route)) fail('not_found', 'This Apple sign-in route does not exist.', 404);
      if (request.method !== 'POST') fail('method_not_allowed', 'Use POST for this Apple request.', 405);
      if (url.origin !== AUTH_ORIGIN || request.headers.has('host') && request.headers.get('host') !== url.host ||
          url.search || url.hash || url.username || url.password)
        fail('host_denied', 'Use the configured Career Finder HTTPS address without query parameters.', 403);
      // This is a separate native proof, never an extension of ambient browser
      // identity. Do not accept cookies, a phone bearer or a Sites login as proof.
      if (request.headers.has('origin') && request.headers.get('origin') !== AUTH_ORIGIN ||
          request.headers.get('sec-fetch-site') === 'cross-site' ||
          request.headers.has('cookie') || request.headers.has('authorization'))
        fail('origin_denied', 'Start Apple sign-in from Career Finder.', 403);
      if (!env.DB || !env.BUCKET) fail('auth_unavailable', 'Hosted storage is unavailable.', 503);
      // A ticket already issued remains usable during revocation-key rotation.
      if (route === 'challenge' || route === 'session') checkAppleConfiguration(env);
      const body = await requestBody(request, route);
      const salt = await limitRequest(env.DB, request, route, clock());
      if (route === 'challenge') return reply(200, await newChallenge(env.DB, body.purpose, clock()));
      if (route === 'session') return reply(200, await session(env, body, provider, salt, clock));
      if (route === 'account') {
        const result = await appleAccountAction(env, body, clock);
        return result instanceof Response ? result : reply(200, result);
      }
      return reply(200, await deleteAppleWorkspace(env, body, provider, clock));
    } catch (error) {
      const known = error instanceof ApplicationError;
      return reply(known ? error.status : 503, { ok: false, error: {
        code: known ? error.code : 'auth_unavailable',
        message: known ? error.message : 'Apple sign-in is temporarily unavailable. Try again.',
      } });
    }
  };
}

export const handleAppleAuth = createAppleAuthHandler();
