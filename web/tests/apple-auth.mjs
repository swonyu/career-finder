import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { Miniflare, convertV4MiniflareOptions } from 'miniflare';
import { createAppleAuthHandler } from '../server/apple-auth.mjs';
import { createHostedApplicationHandler, LIMITS } from '../server/applications.mjs';
import { sha256 } from '../server/validation.mjs';
import { appleFixture, bundle, migrate, origin } from './apple-fixture.mjs';

// Real D1, R2 and signed synthetic credentials. Only the provider transport,
// time, and explicit failure cases are injected. No live account or key.
const mf = new Miniflare(convertV4MiniflareOptions({
  modules: true, script: 'export default {fetch() {return new Response("isolated apple test")}}',
  compatibilityDate: '2026-05-15', d1Databases: ['DB'], r2Buckets: ['BUCKET'],
}));
let time = Date.now(), groups = 0, env, db, handler;
const clock = () => time, fixture = await appleFixture(clock);
const application = createHostedApplicationHandler({ clock });
const relay = 'synthetic@privaterelay.appleid.com';
const emailProof = { email: relay, email_verified: 'true', is_private_email: 'true' };
const sql = (text, ...args) => args.length ? db.prepare(text).bind(...args) : db.prepare(text);
const row = (text, ...args) => sql(text, ...args).first();
const count = async table => (await row('SELECT COUNT(*) AS n FROM ' + table)).n;
const run = (text, ...args) => sql(text, ...args).run();

async function group(name, action) {
  time += 61_000;
  handler = createAppleAuthHandler({ clock, fetchImpl: fixture.fetchImpl });
  fixture.override = null;
  await action();
  fixture.check();
  groups++;
  console.log('PASS', name);
}

async function call(route, body, options = {}) {
  const url = (options.origin ?? origin) + '/api/auth/apple/' + route;
  const request = new Request(url, {
    method: options.method ?? 'POST', headers: { 'content-type': 'application/json', ...options.headers },
    ...(body !== undefined ? { body: typeof body === 'string' ? body : JSON.stringify(body) } : {}),
  });
  const result = await handler(request, options.env ?? env);
  assert.equal(result.headers.get('Cache-Control'), 'no-store');
  assert.equal(result.headers.has('Set-Cookie'), false);
  const data = await result.json();
  fixture.check();
  if (options.code) {
    assert.equal(data.ok, false);
    assert.equal(data.error.code, options.code);
    assert.equal(/synthetic-|privaterelay|BEGIN PRIVATE|eyJ/.test(JSON.stringify(data)), false);
  } else if (!options.any) {
    assert.equal(result.status, 200, data.error?.code);
    assert.equal(data.ok, true);
  }
  return data;
}

async function proof(purpose, subject, options = {}) {
  const { challenge } = await call('challenge', { purpose });
  assert.match(challenge, /^[0-9a-f]{64}$/);
  return fixture.proof(purpose, challenge, subject, options);
}
const login = async (sub, options) => call('session', await proof('login', sub, options));
const manage = async (sub, options) => call('session', await proof('manage', sub, options));
const confirm = m => ({ expectedWorkspaceId: m.workspaceId, deletionTicket: m.deletionTicket, confirmation: 'DELETE' });
const erase = (m, options) => call('delete', confirm(m), options);
async function redeem(pairingCode, expected = 200) {
  const response = await application(new Request(origin + '/api/apply/session', {
    method: 'POST', headers: { 'content-type': 'application/json', 'X-Career-Read-Version': '2' },
    body: JSON.stringify({ pairingCode }),
  }), env);
  const data = await response.json();
  assert.equal(response.status, expected, data.error?.code);
  if (expected === 200) {
    assert.equal(response.headers.get('X-Career-Read-Version'), '2');
    assert.deepEqual(Object.keys(data.operation).sort(), ['accountId','acknowledged','expiresAt','kind','sessionToken','workspaceId']);
    assert.equal(data.operation.kind, 'session');
    assert.equal(data.operation.acknowledged, true);
    assert.match(data.operation.sessionToken, /^[a-f0-9]{64}$/);
  }
  return data.operation;
}

try {
  db = await mf.getD1Database('DB');
  env = { DB: db, BUCKET: await mf.getR2Bucket('BUCKET'), ...fixture.credentials };
  await migrate(db);

  await group('Fixed POST routes, exact origin, no ambient credential, bounded JSON, no secret fallback', async () => {
    assert.equal(await handler(new Request(origin + '/api/auth/status'), env), null);
    const body = { purpose: 'login' };
    for (const [route, value, code, options] of [
      ['challenge', body, 'host_denied', { origin: 'https://example.test' }],
      ['challenge', body, 'host_denied', { headers: { host: 'other.example.test' } }],
      ['challenge?test=untrusted', body, 'host_denied'],
      ['challenge', body, 'origin_denied', { headers: { origin: 'https://other.example.test' } }],
      ['challenge', body, 'origin_denied', { headers: { 'sec-fetch-site': 'cross-site' } }],
      ['challenge', body, 'origin_denied', { headers: { cookie: 'synthetic-cookie' } }],
      ['challenge', body, 'origin_denied', { headers: { authorization: 'Bearer synthetic-bearer' } }],
      ['challenge', undefined, 'method_not_allowed', { method: 'GET' }],
      ['unknown', body, 'not_found'],
      ['challenge', {}, 'invalid_purpose'],
      ['challenge', { ...body, subject: 'test' }, 'unknown_field'],
      ['challenge', 'invalid', 'invalid_json'],
      ['challenge', body, 'json_required', { headers: { 'content-type': 'text/plain' } }],
      ['challenge', body, 'body_too_large', { headers: { 'content-length': '34000' } }],
      ['session', 'a'.repeat(25_000), 'body_too_large'],
      ['challenge', body, 'provider_not_configured', { env: { ...env, CAREER_APPLE_KEY_ID: undefined } }],
      ['challenge', body, 'auth_unavailable', { env: { ...env, BUCKET: null } }],
    ]) await call(route, value, { code, ...options });
    assert.equal(await count('oauth_transactions'), 0);
    assert.equal(fixture.requests.length, 0);
  });

  await group('A nonce is bound to its signed challenge and action and is consumed exactly once', async () => {
    const user = 'synthetic-once';
    const signed = await proof('login', user);
    const tx = await row('SELECT * FROM oauth_transactions');
    assert.equal(JSON.stringify(tx).includes(signed.challenge), false);
    assert.equal(JSON.stringify(tx).includes(sha256(signed.challenge)), false);
    await call('session', { ...signed, purpose: 'manage' }, { code: 'invalid_challenge' });
    const both = await Promise.all([call('session', signed, { any: true }), call('session', signed, { any: true })]);
    assert.equal(both.filter(r => r.ok).length, 1);
    assert.equal(both.find(r => !r.ok).error.code, 'invalid_challenge');
    assert.equal(fixture.requests.filter(p => p === '/auth/token').length, 1);
    assert.equal(await count('oauth_transactions'), 0);
    const expiring = await proof('login', 'synthetic-expiry');
    time += 300_000;
    await call('session', expiring, { code: 'invalid_challenge' });
    assert.equal(await count('auth_accounts'), 1);
  });

  await group('Invalid signature, issuer, audience, timestamps, nonce, code hash or exchanged identity cannot create or manage an account', async () => {
    const past = Math.floor(time / 1000) - 1;
    const bad = [
      { invalid: true }, { invalidExchange: true },
      { claims: { iss: 'https://accounts.example.test' } }, { claims: { aud: 'different.bundle' } },
      { claims: { aud: [bundle, 'other'] } }, { claims: { exp: past } },
      { claims: { nonce: undefined } }, { claims: { nonce: 'unrelated' } }, { claims: { sub: '' } },
      { claims: { sub: 'bad\u0000subject' } }, { claims: { c_hash: 'wrong' } },
      { claims: { azp: 'other.app' } }, { exchange: { sub: 'synthetic-different' } },
      { exchange: { nonce: 'other' } }, { exchange: { aud: 'wrong' } },
      { claims: { email: relay, email_verified: true }, exchange: { email: 'other@example.com' } },
    ];
    for (const options of bad) {
      time += 61_000;
      const signed = await proof('login', 'synthetic-invalid', options);
      await call('session', signed, { code: 'provider_identity_invalid' });
      await call('session', signed, { code: 'invalid_challenge' });
    }
    const iat = Math.floor(time / 1000);
    for (const issued of [iat - 60, iat + 60])
      await call('session', await proof('manage', 'synthetic-once', { claims: { iat: issued } }), { code: 'provider_identity_invalid' });
    assert.equal(await count('auth_accounts'), 1);
    assert.equal(await count('oauth_transactions'), 0);
  });

  await group('Apple response failures fail closed including redirects, bad JSON and oversized keys', async () => {
    for (const response of [
      () => new Response(null, { status: 302, headers: { location: 'https://untrusted.example' } }),
      () => Response.json({ keys: [] }),
      () => Response.json({ keys: [], extra: 'a'.repeat(135_000) }),
      () => new Response('malformed', { headers: { 'content-type': 'application/json' } }),
      () => new Response('gone', { status: 503 }),
    ]) {
      fixture.override = () => response();
      await call('session', await proof('login', 'synthetic-bad-provider'), { code: 'provider_unavailable' });
    }
    fixture.override = request => request.url.endsWith('/auth/token') ? Response.json({}, { status: 400 }) : null;
    await call('session', await proof('login', 'synthetic-denied'), { code: 'provider_identity_invalid' });
    assert.equal(await count('auth_accounts'), 1);
  });

  await group('Private email, absent names, no auto-fill, no token persistence, one-use v2 redemption and repeat sign-in', async () => {
    const subject = 'synthetic-relay';
    const signed = await proof('login', subject, { claims: emailProof });
    const issued = await call('session', signed);
    assert.deepEqual(Object.keys(issued).sort(), ['ok','pairingCode','workspaceId']);
    const session = await redeem(issued.pairingCode);
    await redeem(issued.pairingCode, 401);
    const saved = await row('SELECT * FROM workspaces WHERE id=?', issued.workspaceId);
    assert.equal(saved.owner_id, session.accountId);
    assert.equal(saved.owner_email, relay);
    assert.equal(JSON.parse(saved.profile_json).email, '');
    assert.equal(JSON.parse(saved.profile_json).firstName, '');
    const repeat = await login(subject);
    assert.equal(repeat.workspaceId, issued.workspaceId);
    assert.equal((await row('SELECT owner_email FROM workspaces WHERE id=?', issued.workspaceId)).owner_email, relay);
    assert.equal(await count('browser_sessions'), 0);
    assert.equal(await count('oauth_transactions'), 0);
    assert.equal(await count('auth_identities'), 2);
    for (const table of ['auth_identities','auth_accounts','workspaces','native_sessions','meta','pairing_codes']) {
      const state = JSON.stringify((await sql('SELECT * FROM ' + table).all()).results);
      assert.equal(/synthetic-refresh|synthetic-access|synthetic-code|BEGIN PRIVATE KEY|eyJhbGci/.test(state), false);
    }
  });

  await group('Matching emails do not merge identities, management never creates a workspace, and unverified email stays empty', async () => {
    const first = await login('synthetic-relay');
    const second = await login('synthetic-same-email', { claims: emailProof });
    assert.notEqual(first.workspaceId, second.workspaceId);
    const other = await login('synthetic-no-email', { claims: { ...emailProof, email_verified: 'false' } });
    assert.equal((await row('SELECT owner_email FROM workspaces WHERE id=?', other.workspaceId)).owner_email, '');
    const before = await count('workspaces');
    await call('session', await proof('manage', 'synthetic-unknown', { claims: emailProof }), { code: 'account_not_found' });
    assert.equal(await count('workspaces'), before);
    const managed = await manage('synthetic-no-email');
    assert.equal(managed.accountLabel, '•••• ' + other.workspaceId.slice(-6));
    const confirmed = await manage('synthetic-relay');
    assert.equal(confirmed.accountLabel, relay);
    assert.equal(confirmed.workspaceId, first.workspaceId);
    assert.equal('pairingCode' in confirmed, false);
    assert.equal('sessionToken' in confirmed, false);
  });

  await group('Deletion requires a current encrypted ticket, the exact workspace and explicit confirmation', async () => {
    const sub = 'synthetic-delete';
    const signed = await login(sub), other = await login('synthetic-safe');
    const phone = await redeem(signed.pairingCode);
    const proofBody = await proof('manage', sub);
    const token = fixture.codes.get(proofBody.authorizationCode).refresh_token;
    const m = await call('session', proofBody);
    const stored = await row("SELECT * FROM oauth_transactions WHERE owner_id=? AND intent='native-delete'", phone.accountId);
    assert.ok(stored.verifier && stored.verifier.length > token.length);
    for (const value of [token,proofBody.authorizationCode,proofBody.identityToken,m.deletionTicket])
      assert.equal(JSON.stringify(stored).includes(value), false);
    await call('delete', { ...confirm(m), confirmation: 'not confirmed' }, { code: 'deletion_confirmation_required' });
    await call('delete', { ...confirm(m), expectedWorkspaceId: other.workspaceId }, { code: 'invalid_ticket' });
    await call('delete', { ...confirm(m), deletionTicket: '0'.repeat(64) }, { code: 'invalid_ticket' });
    const before = fixture.revoked.length;
    const outcomes = await Promise.all([erase(m, { any: true }), erase(m, { any: true })]);
    assert.ok(outcomes.some(r => r.deleted && r.revoked));
    assert.ok(outcomes.some(r => r.error?.code === 'invalid_ticket'));
    assert.equal(fixture.revoked.length, before + 1);
    assert.equal(fixture.revoked.at(-1).token, token);
    await erase(m, { code: 'invalid_ticket' });
    assert.equal(await row('SELECT 1 FROM native_sessions WHERE workspace_id=?', signed.workspaceId), null);
    assert.equal(await row('SELECT 1 FROM auth_accounts WHERE owner_id=?', phone.accountId), null);
    assert.equal(await row('SELECT 1 FROM oauth_transactions WHERE owner_id=?', phone.accountId), null);
    assert.ok(await row('SELECT 1 FROM workspaces WHERE id=?', other.workspaceId));
  });

  await group('Only the latest unexpired ticket is usable, and replaced account generations invalidate it', async () => {
    const sub = 'synthetic-new-ticket';
    await login(sub);
    const first = await manage(sub), replacement = await manage(sub);
    await erase(first, { code: 'invalid_ticket' });
    time += 300_000;
    await erase(replacement, { code: 'invalid_ticket' });
    const changed = await manage(sub);
    await run('UPDATE auth_accounts SET generation=? WHERE owner_id=(SELECT owner_id FROM workspaces WHERE id=?)',
      randomUUID(), changed.workspaceId);
    await erase(changed, { code: 'invalid_ticket' });
    assert.ok(await row('SELECT 1 FROM workspaces WHERE id=?', changed.workspaceId));
    assert.equal((await erase(await manage(sub))).revoked, true);
  });

  await group('Revocation failures or missing credentials still erase all service data and report manual fallback', async () => {
    for (const mode of ['no-token','corrupt','provider-reject','key-rotation']) {
      const sub = 'synthetic-manual-' + mode;
      await login(sub);
      const m = await manage(sub, mode === 'no-token' ? { tokens: { refresh_token: undefined, access_token: undefined } } : {});
      if (mode === 'corrupt') await run("UPDATE oauth_transactions SET verifier='corrupt' WHERE return_to=?", m.workspaceId);
      if (mode === 'provider-reject') fixture.override = request => request.url.endsWith('/auth/revoke') ? new Response('', { status: 503 }) : null;
      const result = await erase(m, mode === 'key-rotation' ? { env: { ...env, CAREER_APPLE_PRIVATE_KEY: undefined } } : {});
      fixture.override = null;
      assert.deepEqual(result, { ok: true, deleted: true, revoked: false });
      assert.equal(await row('SELECT 1 FROM workspaces WHERE id=?',m.workspaceId), null);
      assert.equal(await row('SELECT 1 FROM auth_identities WHERE subject=?',sub), null);
      assert.equal(await row('SELECT 1 FROM oauth_transactions WHERE return_to=?',m.workspaceId), null);
    }
    const sub = 'synthetic-access-token';
    await login(sub);
    const m = await manage(sub, { tokens: { refresh_token: undefined } });
    assert.equal((await erase(m)).revoked, true);
    assert.equal(fixture.revoked.at(-1).type, 'access_token');
  });

  async function addUpload(workspaceId) {
    const id = randomUUID(), key = 'uploads/' + randomUUID(), stamp = new Date(time).toISOString();
    await env.BUCKET.put(key, 'synthetic-private-PDF');
    await run(`INSERT INTO resumes(id,workspace_id,hash,object_key,name,bytes,state,created_at)
      VALUES(?,?,?,?,?,21,'ready',?)`, id, workspaceId, sha256(id), key, 'fixture.pdf', stamp);
    await run('INSERT INTO resume_uploads(id,resume_id,workspace_id,object_key,created_at) VALUES(?,?,?,?,?)',
      randomUUID(), id, workspaceId, key, stamp);
    return key;
  }

  await group('A dispatch blocks deletion, R2 failure keeps the account locked and a new management proof resumes full erasure', async () => {
    const sub = 'synthetic-resume', loginResult = await login(sub);
    const id = loginResult.workspaceId, plan = randomUUID(), attempt = randomUUID(), stamp = new Date(time).toISOString();
    const token = (await redeem(loginResult.pairingCode)).sessionToken;
    const key = await addUpload(id);
    await run("INSERT INTO jobs(id,workspace_id,job_key,data_json,created_at) VALUES(?,?,?,'{}',?)", randomUUID(), id, 'job-' + id, stamp);
    await run("INSERT INTO plans(id,workspace_id,digest,profile_revision,created_at,expires_at,items_json) VALUES(?,?,?,0,?,?,'[]')",
      plan, id, sha256(plan), stamp, new Date(time + 600_000).toISOString());
    await run(`INSERT INTO attempts(id,plan_id,workspace_id,applicant_hash,job_key,job_id,state,snapshot_json,created_at,lease_expires_at)
      VALUES(?,?,?,?,?,?,'dispatching','{}',?,?)`, attempt, plan, id, sha256(id), 'job-' + id, randomUUID(), stamp, new Date(time + 60_000).toISOString());
    const pre = fixture.revoked.length;
    const m = await manage(sub);
    await erase(m, { code: 'work_in_flight' });
    await erase(m, { code: 'invalid_ticket' });
    assert.equal(fixture.revoked.length, pre);
    assert.equal((await row('SELECT deleting_at FROM workspaces WHERE id=?', id)).deleting_at, null);
    time += 61_000;
    await erase(await manage(sub), { env: { ...env, BUCKET: { put: async () => { throw new Error('synthetic-storage-failure'); } } }, code: 'deletion_pending' });
    assert.equal(fixture.revoked.length, pre);
    assert.ok((await row('SELECT deleting_at FROM workspaces WHERE id=?', id)).deleting_at);
    await call('session', await proof('login', sub), { code: 'account_deleting' });
    const response = await application(new Request(origin + '/api/apply/workspace', { headers: { Authorization: 'Bearer ' + token } }), env);
    assert.equal((await response.json()).error.code, 'account_deleting');
    const result = await erase(await manage(sub));
    assert.equal(result.revoked, true);
    const head = await env.BUCKET.head(key);
    assert.equal(head.size, 0);
    assert.equal(head.customMetadata.purpose, 'retired-upload');
    for (const table of ['attempts','plans','jobs','resume_uploads','resumes','native_sessions','pairing_codes'])
      assert.equal(await row('SELECT 1 FROM ' + table + ' WHERE workspace_id=?', id), null);
  });

  await group('A stalled erasure cannot revoke a new Apple grant after the ticket expires and recovery completes', async () => {
    const sub = 'synthetic-slow-storage';
    const old = await login(sub);
    await addUpload(old.workspaceId);
    const original = await manage(sub);
    const before = fixture.revoked.length;
    const entered = Promise.withResolvers(), release = Promise.withResolvers();
    const paused = { ...env, BUCKET: {
      async put(...args) { entered.resolve(); await release.promise; return env.BUCKET.put(...args); },
      head: (...args) => env.BUCKET.head(...args),
    } };
    const pending = erase(original, { env: paused, any: true });
    await Promise.race([entered.promise, pending.then(() => { throw Error('Deletion did not reach storage'); })]);
    let replacement;
    try {
      await call('session', await proof('manage', sub), { code: 'account_changed' });
      time += 300_001;
      assert.equal((await erase(await manage(sub))).revoked, true);
      time += 1;
      replacement = await login(sub);
      assert.notEqual(replacement.workspaceId, old.workspaceId);
    } finally { release.resolve(); }
    assert.equal((await pending).error.code, 'invalid_ticket');
    assert.equal(fixture.revoked.length, before + 1);
    assert.equal((await redeem(replacement.pairingCode)).workspaceId, replacement.workspaceId);
  });

  await group('Login started before deletion cannot recreate an old account, but an explicit later request can', async () => {
    const sub = 'synthetic-delay';
    const old = await login(sub);
    const m = await manage(sub);
    const signed = await proof('login', sub);
    const entered = Promise.withResolvers(), release = Promise.withResolvers();
    fixture.override = async request => {
      if (request.url.endsWith('/auth/token')) { entered.resolve(); await release.promise; }
    };
    const delayed = call('session', signed, { any: true });
    await Promise.race([entered.promise, delayed.then(() => { throw Error('Login did not reach provider'); })]);
    try {
      time += 1;
      assert.equal((await erase(m)).deleted, true);
      time += 1;
    } finally { release.resolve(); }
    assert.equal((await delayed).error.code, 'account_changed');
    fixture.override = null;
    assert.equal(await row('SELECT 1 FROM auth_identities WHERE subject=?', sub), null);
    assert.notEqual((await login(sub)).workspaceId, old.workspaceId);
  });

  await group('A single client reaches a bounded challenge rate without recording any raw network address', async () => {
    const headers = { 'cf-connecting-ip': '192.0.2.19' };
    for (let i = 0; i < 10; i++) await call('challenge', { purpose: 'login' }, { headers });
    await call('challenge', { purpose: 'manage' }, { headers, code: 'rate_limited' });
    assert.equal(JSON.stringify((await sql('SELECT * FROM auth_rates').all()).results).includes('192.0.2.19'), false);
    time += 61_000;
    await call('challenge', { purpose: 'login' }, { headers });
  });

  await group('Concurrent first sign-ins share no accounts and issue no grants for an uncommitted owner', async () => {
    const sub = 'synthetic-concurrent';
    const [a, b] = await Promise.all([proof('login', sub), proof('login', sub)]);
    const before = await count('workspaces');
    const results = await Promise.all([call('session', a, { any: true }), call('session', b, { any: true })]);
    assert.ok(results.some(r => r.ok));
    assert.equal(await count('workspaces'), before + 1);
    const owner = await row('SELECT owner_id FROM auth_identities WHERE subject=?', sub);
    const workspace = await row('SELECT id FROM workspaces WHERE owner_id=?', owner.owner_id);
    for (const result of results) {
      if (result.ok) assert.equal(result.workspaceId, workspace.id);
      else assert.equal(result.error.code, 'account_changed');
    }
    assert.equal((await row('SELECT COUNT(*) AS n FROM auth_accounts a WHERE NOT EXISTS(SELECT 1 FROM auth_identities i WHERE i.owner_id=a.owner_id)')).n, 0);
  });

  await group('Pending and workspace caps cannot create orphan owners, and prior accounts remain usable', async () => {
    await run(`WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM n WHERE x<1000)
      INSERT INTO oauth_transactions(state_hash,browser_hash,provider,intent,nonce_hash,return_to,created_at,expires_at)
      SELECT 'test-'||x,'fixture','apple','native-login','n','native',?,? FROM n`, time, time + 300_000);
    await call('challenge', { purpose: 'login' }, { code: 'rate_limited' });
    time += 300_001;
    const remaining = LIMITS.maxAccounts - await count('workspaces');
    await run(`WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM n WHERE x<?)
      INSERT INTO workspaces(id,owner_id,owner_email,created_at,profile_json)
      SELECT 'workspace-'||x,'subject-'||x,'',?,'{}' FROM n`, remaining, new Date(time).toISOString());
    const before = await count('auth_accounts');
    await call('session', await proof('login', 'synthetic-over-capacity'), { code: 'capacity_reached' });
    assert.equal(await count('workspaces'), LIMITS.maxAccounts);
    assert.equal(await count('auth_accounts'), before);
    assert.ok((await login('synthetic-relay')).pairingCode);
  });

  console.log(JSON.stringify({ result: 'PASS', groups, realProviderRequests: 0, realEmployerRequests: 0 }));
} finally { await mf.dispose(); }
