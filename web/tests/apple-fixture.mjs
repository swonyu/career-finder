import assert from 'node:assert/strict';
import { createHash, randomUUID } from 'node:crypto';
import { readFile, readdir } from 'node:fs/promises';
import { exportJWK, exportPKCS8, generateKeyPair, jwtVerify, SignJWT } from 'jose';
import { AUTH_ORIGIN } from '../server/identity.mjs';
import { sha256 } from '../server/validation.mjs';

export const origin = AUTH_ORIGIN;
export const bundle = 'org.example.careerfinder';
export const issuer = 'https://appleid.apple.com';

export async function migrate(db) {
  const directory = new URL('../drizzle/', import.meta.url);
  for (const file of (await readdir(directory)).filter(f => f.endsWith('.sql')).sort()) {
    const script = await readFile(new URL(file, directory), 'utf8');
    for (const sql of script.split('--> statement-breakpoint').map(s => s.trim()).filter(Boolean))
      await db.prepare(sql).run();
  }
}

export async function appleFixture(clock) {
  const key = await generateKeyPair('RS256'), wrong = await generateKeyPair('RS256');
  const signer = await generateKeyPair('ES256', { extractable: true });
  const keys = [{ ...await exportJWK(key.publicKey), alg: 'RS256', kid: 'local-key', use: 'sig' }];
  const credentials = { CAREER_APPLE_KEY_ID: 'SYNTHETIC1', CAREER_APPLE_PRIVATE_KEY: await exportPKCS8(signer.privateKey) };
  const codes = new Map(), requests = [], revoked = [];
  let override, errors = [];
  async function sign(claims, invalid = false, kid = 'local-key') {
    return new SignJWT(claims).setProtectedHeader({ alg: 'RS256', kid }).sign(invalid ? wrong.privateKey : key.privateKey);
  }
  async function proof(purpose, challenge, sub, options = {}) {
    const iat = Math.floor(clock() / 1000);
    const code = 'synthetic-code.' + randomUUID();
    const c_hash = createHash('sha256').update(code).digest().subarray(0, 16).toString('base64url');
    const claims = { iss: issuer, sub, aud: bundle, iat, exp: iat + 300, nonce: sha256(challenge), c_hash, ...options.claims };
    const identityToken = await sign(claims, options.invalid, options.kid);
    const id_token = await sign({ ...claims, ...options.exchange }, options.invalidExchange);
    const tokens = { id_token, refresh_token: 'synthetic-refresh.' + randomUUID(), access_token: 'synthetic-access.' + randomUUID(), ...options.tokens };
    codes.set(code, tokens);
    return { purpose, challenge, identityToken, authorizationCode: code };
  }

  async function intercept(request) {
    try {
      const url = new URL(request.url);
      assert.equal(url.origin, issuer);
      assert.equal(url.search, '');
      assert.equal(request.headers.has('cookie'), false);
      requests.push(url.pathname);
      if (override) {
        const result = await override(request.clone());
        if (result) return result;
      }
      if (url.pathname === '/auth/keys') {
        assert.equal(request.method, 'GET');
        return Response.json({ keys });
      }
      assert.equal(request.method, 'POST');
      assert.match(request.headers.get('content-type'), /^application\/x-www-form-urlencoded/);
      const form = new URLSearchParams(await request.text());
      assert.equal(form.get('client_id'), bundle);
      assert.equal(form.has('redirect_uri'), false);
      const { payload, protectedHeader } = await jwtVerify(form.get('client_secret'), signer.publicKey, {
        audience: issuer, subject: bundle, issuer: 'WY272L3F3N', algorithms: ['ES256'], currentDate: new Date(clock()),
      });
      assert.equal(protectedHeader.kid, credentials.CAREER_APPLE_KEY_ID);
      assert.equal(payload.exp - payload.iat, 300);
      if (url.pathname === '/auth/token') {
        assert.equal(form.get('grant_type'), 'authorization_code');
        const record = codes.get(form.get('code'));
        if (!record) return Response.json({ error: 'invalid_grant' }, { status: 400 });
        codes.delete(form.get('code'));
        return Response.json(record);
      }
      assert.equal(url.pathname, '/auth/revoke');
      const type = form.get('token_type_hint');
      assert.ok(['refresh_token', 'access_token'].includes(type));
      assert.equal(form.get('token').startsWith(type === 'refresh_token' ? 'synthetic-refresh.' : 'synthetic-access.'), true);
      revoked.push({ token: form.get('token'), type });
      return new Response(null, { status: 200 });
    } catch (error) {
      errors.push(error);
      return Response.json({ error: 'unexpected_synthetic_call' }, { status: 500 });
    }
  }
  const fetchImpl = (url, options) => {
    assert.equal(options.redirect, 'manual');
    assert.ok(options.signal instanceof AbortSignal);
    return intercept(new Request(url, options));
  };
  return {
    credentials, proof, codes, revoked, requests, fetchImpl, intercept,
    get override() { return override; }, set override(fn) { override = fn; },
    check: () => { if (errors.length) { const [error] = errors; errors = []; throw error; } },
  };
}
