import assert from 'node:assert/strict';
import { build } from 'esbuild';
import { Miniflare, convertV4MiniflareOptions } from 'miniflare';
import { appleFixture, migrate, origin } from './apple-fixture.mjs';
import { sha256 } from '../server/validation.mjs';

// Compile the real Worker entry and its routing, legacy providers, native
// Apple and application handlers. SSR isn't part of these API requests.
const fixture = await appleFixture(Date.now);
const output = await build({
  stdin: { contents: `
    import worker from './worker/index.ts';
    import { AUTH_ORIGIN } from './server/identity.mjs';
    export default { async fetch(request,env,ctx) {
      const local = new URL(request.url), headers = new Headers(request.headers);
      headers.set('host', new URL(AUTH_ORIGIN).host);
      const adapted = new Request(AUTH_ORIGIN + local.pathname + local.search, new Request(request, {headers}));
      return worker.fetch(adapted,env,ctx);
    }};
  `, resolveDir: process.cwd(), sourcefile: 'apple-isolated-runtime.mjs' },
  plugins: [{ name: 'no-renderer', setup(builder) {
    builder.onResolve({ filter: /\/renderer\/server$/ }, () => ({ path: 'renderer', namespace: 'no-renderer' }));
    builder.onLoad({ filter: /.*/, namespace: 'no-renderer' }, () => ({
      contents: 'export function renderRequest() { throw new Error("Unexpected SSR call") }',
    }));
  } }],
  bundle: true, format: 'esm', platform: 'neutral', mainFields: ['module','main'], target: 'es2022', external: ['node:*'], write: false,
});

const mf = new Miniflare(convertV4MiniflareOptions({
  modules: true, script: output.outputFiles[0].text,
  compatibilityDate: '2026-05-15', compatibilityFlags: ['nodejs_compat'],
  d1Databases: ['DB'], r2Buckets: ['BUCKET'], bindings: fixture.credentials,
  outboundService: fixture.intercept,
}));

let checked = 0;
async function call(path, { body, headers = {}, expected = 200 } = {}) {
  const response = await mf.dispatchFetch(origin + path, {
    ...(body ? { method: 'POST', body: JSON.stringify(body) } : {}), redirect: 'manual',
    headers: { 'content-type': 'application/json', ...headers },
  });
  const data = await response.json();
  fixture.check();
  assert.equal(response.status, expected, data.error?.code ?? path);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.equal(response.headers.has('set-cookie'), false);
  checked++;
  return data;
}
async function signIn(purpose) {
  const { challenge } = await call('/api/auth/apple/challenge', { body: { purpose } });
  const body = await fixture.proof(purpose, challenge, 'isolated-worker-user', {
    claims: { email: 'relay@privaterelay.appleid.com', email_verified: 'true' },
    exchange: { nonce: undefined, c_hash: undefined },
  });
  const result = await call('/api/auth/apple/session', { body });
  await call('/api/auth/apple/session', { body, expected: 401 });
  return result;
}

try {
  const db = await mf.getD1Database('DB');
  await migrate(db);
  const status = await call('/api/auth/status');
  assert.equal(status.account, null);
  assert.deepEqual(Object.keys(status.providers).sort(), ['google', 'linkedin']);
  const signed = await signIn('login');
  assert.match(signed.pairingCode, /^[A-Z2-9]{4}(-[A-Z2-9]{4}){3}$/);
  const session = await call('/api/apply/session', { body: { pairingCode: signed.pairingCode },
    headers: { 'X-Career-Read-Version': '2' } });
  // The deployed entry's identity-header filter removes X-Career-Read-Version
  // before application routing. The iOS client also accepts this legacy frame.
  // The direct application-handler test separately exercises v2.
  assert.deepEqual(Object.keys(session).sort(), ['expiresAt','ok','profile','sessionToken','workspaceId']);
  assert.equal(session.workspaceId, signed.workspaceId);
  assert.match(session.sessionToken, /^[a-f0-9]{64}$/);
  const headers = { Authorization: 'Bearer ' + session.sessionToken };
  const workspace = await call('/api/apply/workspace', { headers });
  assert.equal(workspace.workspaceId, signed.workspaceId);
  assert.equal(workspace.profile.email, '');
  await call('/api/account', { headers, expected: 401 });
  const controls = await signIn('account');
  assert.deepEqual(Object.keys(controls).sort(), ['accountLabel', 'accountTicket', 'ok', 'workspaceId']);
  assert.equal(controls.workspaceId, signed.workspaceId);
  const account = (action, fields = {}, expected = 200, headers = {}) => call('/api/auth/apple/account', {
    body: { action, expectedWorkspaceId: controls.workspaceId, accountTicket: controls.accountTicket, ...fields },
    expected, headers,
  });
  await account('overview', {}, 403, headers);
  await account('overview', {}, 403, { cookie: 'synthetic=guest' });
  await account('delete', {}, 422);
  const overview = await account('overview');
  assert.equal(overview.sessions.length, 1);
  assert.equal(overview.sessions[0].reference,
    sha256('career-apple-session-v1:' + controls.workspaceId + ':' + sha256(session.sessionToken)));
  assert.equal(overview.canRecover, false);
  const records = await account('export');
  assert.equal(records.includesPDFBytes, false);
  assert.equal(records.workspaceId, signed.workspaceId);
  assert.deepEqual(records.profile, workspace.profile);
  assert.deepEqual(await account('recover'), { ok: true, recovered: 0, retryRequired: 0 });
  assert.deepEqual(await account('disconnect', { sessionId: overview.sessions[0].id }), { ok: true, disconnected: true });
  assert.equal((await account('overview')).sessions.length, 0);
  await call('/api/apply/workspace', { headers, expected: 401 });
  const managed = await signIn('manage');
  assert.equal(managed.workspaceId, signed.workspaceId);
  assert.equal(managed.accountLabel, 'relay@privaterelay.appleid.com');
  const body = { deletionTicket: managed.deletionTicket, expectedWorkspaceId: signed.workspaceId, confirmation: 'DELETE' };
  const erased = await call('/api/auth/apple/delete', { body });
  assert.deepEqual(erased, { ok: true, deleted: true, revoked: true });
  assert.equal(fixture.revoked.length, 1);
  await account('overview', {}, 401);
  await call('/api/auth/apple/delete', { body, expected: 401 });
  await call('/api/apply/workspace', { headers, expected: 401 });
  assert.equal((await call('/api/auth/status')).account, null);
  console.log(JSON.stringify({ result: 'PASS', actualWorkerdRequests: checked, syntheticAppleRequests: fixture.requests.length, realProviderRequests: 0 }));
} finally { await mf.dispose(); }
