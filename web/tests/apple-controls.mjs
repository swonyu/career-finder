import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { PDFDocument } from 'pdf-lib';
import { Miniflare, convertV4MiniflareOptions } from 'miniflare';
import { createAppleAuthHandler } from '../server/apple-auth.mjs';
import { createHostedApplicationHandler, LIMITS } from '../server/applications.mjs';
import { sha256 } from '../server/validation.mjs';
import { appleFixture, migrate, origin } from './apple-fixture.mjs';

const mf = new Miniflare(convertV4MiniflareOptions({
  modules: true, script: 'export default {fetch() {throw Error("no network")}}',
  compatibilityDate: '2026-05-15', d1Databases: ['DB'], r2Buckets: ['BUCKET'],
  outboundService: async () => { throw Error('No network in account tests'); },
}));
let time = Date.now(), groups = 0, env, db, bucket;
const clock = () => time;
const fixture = await appleFixture(clock);
const auth = createAppleAuthHandler({ clock, fetchImpl: fixture.fetchImpl });
const application = createHostedApplicationHandler({ clock });
const stamp = (offset = 0) => new Date(time + offset).toISOString();
const sql = (text, ...args) => args.length ? db.prepare(text).bind(...args) : db.prepare(text);
const one = (text, ...args) => sql(text, ...args).first();
const run = (text, ...args) => sql(text, ...args).run();
const keys = (value, expected) => assert.deepEqual(Object.keys(value).sort(), expected.split(' ').sort());
const relay = 'fixture@privaterelay.appleid.com';

async function group(name, test) {
  time += 61_000;
  await test();
  fixture.check();
  groups++;
  console.log('PASS', name);
}

async function call(route, body, { code, status, headers = {}, runtime = env, raw = false, method = 'POST' } = {}) {
  const request = new Request(origin + '/api/auth/apple/' + route, {
    method, headers: { 'Content-Type': 'application/json', ...headers },
    ...(method !== 'GET' ? { body: JSON.stringify(body) } : {}),
  });
  const response = await auth(request, runtime);
  fixture.check();
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.equal(response.headers.get('referrer-policy'), 'no-referrer');
  assert.equal(response.headers.get('x-content-type-options'), 'nosniff');
  assert.equal(response.headers.has('set-cookie'), false);
  if (raw && response.status === 200) return response;
  const data = await response.json();
  if (code) {
    assert.equal(data.ok, false, code);
    assert.equal(data.error.code, code);
    assert.doesNotMatch(JSON.stringify(data), /synthetic-|privaterelay|fixture@|BEGIN PRIVATE|eyJ|uploads\//);
  } else {
    assert.equal(response.status, 200, data.error?.code);
    assert.equal(data.ok, true);
  }
  if (status) assert.equal(response.status, status);
  return data;
}

async function proof(purpose, subject) {
  const response = await call('challenge', { purpose });
  return fixture.proof(purpose, response.challenge, subject, {
    claims: { email: relay, email_verified: true, is_private_email: true },
  });
}
const sign = async (purpose, subject, options) => call('session', await proof(purpose, subject), options);
const login = sub => sign('login', sub);
const control = sub => sign('account', sub);
const request = (ticket, action, fields) => ({
  accountTicket: ticket.accountTicket, expectedWorkspaceId: ticket.workspaceId, action, ...fields,
});
const act = (ticket, action, fields, options) => call('account', request(ticket, action, fields), options);
const erase = async sub => {
  const m = await sign('manage', sub);
  return call('delete', { expectedWorkspaceId: m.workspaceId, deletionTicket: m.deletionTicket, confirmation: 'DELETE' });
};

async function phone(route, token, body, method = 'POST') {
  const response = await application(new Request(origin + '/api/apply/' + route, {
    method, headers: { 'Content-Type': 'application/json', ...(token ? { Authorization: 'Bearer ' + token } : {}) },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  }), env);
  const data = await response.json();
  assert.equal(data.ok, true, data.error?.code);
  return data;
}
const pair = session => phone('session', null, { pairingCode: session.pairingCode });

async function pdf() {
  const file = await PDFDocument.create();
  file.addPage().drawText('Isolated synthetic document ' + randomUUID());
  return Buffer.from(await file.save({ useObjectStreams: false }));
}

async function addFile(workspace, { state = 'ready', contents, name = 'Sample.pdf', lease = -1,
  claims = 1, created = 0, missing = false } = {}) {
  const bytes = contents ?? await pdf();
  const hash = sha256(bytes), id = workspace + ':' + hash, claim = randomUUID(), key = 'uploads/' + randomUUID();
  if (!missing) await bucket.put(key, bytes);
  const steps = [
    sql('INSERT INTO resumes(id,workspace_id,hash,object_key,name,bytes,state,created_at,upload_claim,lease_expires_at) ' +
      'VALUES(?,?,?,?,?,?,?,?,?,?)', id, workspace, hash, key, name, bytes.length, state, stamp(created), claim,
    state === 'uploading' ? stamp(lease) : null),
    sql('INSERT INTO resume_uploads(id,resume_id,workspace_id,object_key,created_at) VALUES(?,?,?,?,?)',
      claim, id, workspace, key, stamp()),
  ];
  for (let i = 1; i < claims; i++) steps.push(sql(
    'INSERT INTO resume_uploads(id,resume_id,workspace_id,object_key,created_at) VALUES(?,?,?,?,?)',
    randomUUID(), id, workspace, 'uploads/' + randomUUID(), stamp(-i)));
  await db.batch(steps);
  return { bytes, hash, id, claim, key };
}
const document = (t, file, options = {}) => act(t, 'document', { sha256: file.hash }, { raw: true, ...options });
const remove = (t, file, options) => act(t, 'remove', { sha256: file.hash }, options);

function pause(method) {
  const entered = Promise.withResolvers(), release = Promise.withResolvers();
  const delayed = {
    async [method](...args) { entered.resolve(); await release.promise; return bucket[method](...args); },
  };
  for (const operation of ['put', 'get', 'head']) {
    if (operation !== method) delayed[operation] = (...args) => bucket[operation](...args);
  }
  return { runtime: { ...env, BUCKET: delayed }, entered: entered.promise, finish: release.resolve };
}

try {
  db = await mf.getD1Database('DB');
  bucket = await mf.getR2Bucket('BUCKET');
  env = { DB: db, BUCKET: bucket, ...fixture.credentials };
  await migrate(db);

  await group('Native account proof cannot pair, delete, create, link, disclose a token or authorize a browser', async () => {
    const sub = 'synthetic-controls';
    await sign('account', sub, { code: 'account_not_found' });
    assert.equal(await one('SELECT 1 FROM workspaces'), null);
    const session = await login(sub);
    const signed = await proof('account', sub);
    await call('session', { ...signed, purpose: 'login' }, { code: 'invalid_challenge' });
    const ticket = await call('session', signed);
    await call('session', signed, { code: 'invalid_challenge' });
    keys(ticket, 'ok workspaceId accountLabel accountTicket');
    assert.match(ticket.accountTicket, /^[a-f0-9]{64}$/);
    assert.equal(ticket.accountLabel, relay);
    const tx = await one("SELECT * FROM oauth_transactions WHERE intent='native-controls'");
    assert.equal(tx.verifier, null);
    assert.equal(tx.expires_at - tx.created_at, 300_000);
    for (const secret of [ticket.accountTicket, signed.authorizationCode, signed.identityToken, 'synthetic-refresh.',
      'synthetic-access.', relay]) assert(!JSON.stringify(tx).includes(secret));
    const viewer = await act(ticket, 'overview');
    assert.deepEqual(viewer, { ok: true, sessions: [], documents: [], canRecover: false });
    assert.equal((await pair(session)).workspaceId, ticket.workspaceId);
    await call('delete', { deletionTicket: ticket.accountTicket, expectedWorkspaceId: ticket.workspaceId,
      confirmation: 'DELETE' }, { code: 'invalid_ticket' });
    const before = fixture.requests.length;
    const query = request(ticket, 'overview');
    for (const action of ['delete', 'link', 'pair', 'send', 'submit', '', 3])
      await call('account', { ...query, action }, { code: 'invalid_action' });
    for (const fields of [{ sha256: 'a'.repeat(64) }, { sessionId: randomUUID() }, { confirmation: 'DELETE' },
      { expectedAccountId: 'ignored' }, { purpose: 'account' }])
      await call('account', { ...query, ...fields }, { code: 'unknown_field' });
    for (const [action, fields] of [['disconnect', {}], ['disconnect', { sessionId: 'a'.repeat(36) }],
      ['remove', { sha256: 'A'.repeat(64) }], ['document', { sha256: 'b'.repeat(63) }]])
      await act(ticket, action, fields, { code: 'invalid_identifier' });
    await call('account', { ...query, expectedWorkspaceId: randomUUID() }, { code: 'invalid_ticket' });
    await call('account', { ...query, accountTicket: 'Z'.repeat(64) }, { code: 'invalid_ticket' });
    await call('account?test=1', query, { code: 'host_denied' });
    await call('account', query, { code: 'method_not_allowed', method: 'GET' });
    await call('account', query, { code: 'origin_denied', headers: { cookie: 'fixture' } });
    await call('account', query, { code: 'origin_denied', headers: { authorization: 'Bearer ' + ticket.accountTicket } });
    await call('account', { ...query, extra: 'a'.repeat(1024) }, { code: 'body_too_large' });
    assert.equal(fixture.requests.length, before);
    const browser = await application(new Request(origin + '/api/account', {
      headers: { Authorization: 'Bearer ' + ticket.accountTicket },
    }), env);
    assert.equal(browser.status, 401);
    const management = await sign('manage', sub);
    await act({ ...ticket, accountTicket: management.deletionTicket }, 'overview', {}, { code: 'invalid_ticket' });
    assert.equal(fixture.revoked.length, 0);
  });

  await group('Exact account, generation and five-minute non-renewable expiry with replacement eviction', async () => {
    const sub = 'synthetic-expiring';
    await login(sub);
    const old = await control(sub), latest = await control(sub);
    await act(old, 'overview', {}, { code: 'invalid_ticket' });
    time += 299_999;
    await act(latest, 'overview');
    time++;
    await act(latest, 'overview', {}, { code: 'invalid_ticket', status: 401 });
    for (const table of ['auth_accounts', 'account_lifecycles']) {
      const active = await control(sub);
      const row = await one("SELECT * FROM oauth_transactions WHERE intent='native-controls' AND return_to=?", active.workspaceId);
      const key = table === 'auth_accounts' ? 'owner_id' : 'owner_hash';
      const id = table === 'auth_accounts' ? row.owner_id : row.lifecycle_key;
      const generation = table === 'auth_accounts' ? row.account_generation : row.lifecycle_generation;
      await run('UPDATE ' + table + ' SET generation=? WHERE ' + key + '=?', randomUUID(), id);
      await act(active, 'overview', {}, { code: 'invalid_ticket' });
      await run('UPDATE ' + table + ' SET generation=? WHERE ' + key + '=?', generation, id);
    }
    const active = await control(sub);
    await run('UPDATE workspaces SET deleting_at=? WHERE id=?', stamp(), active.workspaceId);
    await act(active, 'overview', {}, { code: 'invalid_ticket' });
    await sign('account', sub, { code: 'account_deleting' });
    assert.equal((await erase(sub)).deleted, true);
  });

  await group('Ten connections, nonsecret phone references and scoped idempotent lost-device disconnection', async () => {
    const sub = 'synthetic-full', peer = 'synthetic-different-same-email';
    const { workspaceId, sessionToken } = await pair(await login(sub));
    const other = await pair(await login(peer));
    const foreign = await one('SELECT id FROM native_sessions WHERE workspace_id=?', other.workspaceId);
    assert.notEqual(other.workspaceId, workspaceId);
    const more = Array.from({ length: LIMITS.maxSessions - 1 }, (_, i) => sql(
      'INSERT INTO native_sessions(token_hash,id,workspace_id,created_at,expires_at) VALUES(?,?,?,?,?)',
      sha256(randomUUID()), randomUUID(), workspaceId, stamp(-1000 - i), stamp(10_000)));
    await db.batch(more);
    await sign('login', sub, { code: 'session_limit' });
    const t = await control(sub);
    const view = await act(t, 'overview');
    keys(view, 'ok sessions documents canRecover');
    assert.equal(view.sessions.length, LIMITS.maxSessions);
    assert.equal(new Set(view.sessions.map(s => s.reference)).size, LIMITS.maxSessions);
    keys(view.sessions[0], 'id createdAt expiresAt reference');
    assert.equal(view.sessions[0].reference, sha256('career-apple-session-v1:' + workspaceId + ':' + sha256(sessionToken)));
    for (const secret of [sessionToken, sha256(sessionToken), other.sessionToken, relay, foreign.id, t.accountTicket])
      assert(!JSON.stringify(view).includes(secret));
    await act({ ...t, workspaceId: other.workspaceId }, 'overview', {}, { code: 'invalid_ticket' });
    await act(t, 'disconnect', { sessionId: foreign.id });
    assert.equal((await one('SELECT id FROM native_sessions WHERE workspace_id=?', other.workspaceId)).id, foreign.id);
    for (let i = 0; i < 2; i++) assert.deepEqual(await act(t, 'disconnect', { sessionId: view.sessions[0].id }),
      { ok: true, disconnected: true });
    assert.equal((await act(t, 'overview')).sessions.length, LIMITS.maxSessions - 1);
    assert.equal((await pair(await login(sub))).workspaceId, workspaceId);
    await act(t, 'overview', {}, { runtime: { ...env, CAREER_APPLE_PRIVATE_KEY: undefined } });
  });

  await group('Full five-PDF workspace protects profiles and active writes while recovering or reporting retry per file', async () => {
    const sub = 'synthetic-full-pdf';
    const { workspaceId, sessionToken } = await pair(await login(sub));
    const raw = await pdf();
    const current = await phone('profile', sessionToken, { expectedRevision: 0, profile: {
      firstName: 'Example', resume: { name: 'مستند.pdf', mime: 'application/pdf', dataBase64: raw.toString('base64') },
    } }, 'PUT');
    const exhausted = await addFile(workspaceId, { state: 'uploading', created: -5000, claims: 20 });
    const later = await addFile(workspaceId, { state: 'uploading', created: -4000 });
    const active = await addFile(workspaceId, { state: 'uploading', created: -3000, lease: 60_000 });
    const bad = await addFile(workspaceId, { state: 'failed', created: -2000, missing: true, name: '\u202Ebad.pdf' });
    const t = await control(sub);
    const list = await act(t, 'overview');
    assert.equal(list.documents.length, 5);
    assert.equal(list.canRecover, true);
    const inspect = (v, file) => v.documents.find(d => d.sha256 === file.hash);
    const attached = { hash: current.profile.resume.sha256 };
    assert.deepEqual(inspect(list, attached), { name: 'مستند.pdf', sha256: attached.hash, bytes: raw.length,
      available: true, removable: false });
    assert.equal(inspect(list, bad).name, 'career-finder-cv.pdf');
    for (const f of [attached, active, exhausted]) await remove(t, f, { code: 'resume_in_use' });
    assert.deepEqual(await act(t, 'recover'), { ok: true, recovered: 1, retryRequired: 2 });
    const final = await act(t, 'overview');
    assert.equal(inspect(final, exhausted).removable, true);
    assert.equal(inspect(final, later).available, true);
    assert.equal(inspect(final, active).available, false);
    assert.equal(inspect(final, active).removable, false);
    assert.equal((await one('SELECT upload_claim FROM resumes WHERE id=?', active.id)).upload_claim, active.claim);
    assert.equal((await one('SELECT COUNT(*) AS n FROM resume_uploads WHERE resume_id=?', exhausted.id)).n, 20);
    const recovered = await document(t, later);
    assert.deepEqual(Buffer.from(await recovered.arrayBuffer()), later.bytes);
    assert.equal((await bucket.head(later.key)).size, 0);
    assert.equal((await bucket.head(active.key)).size, active.bytes.length);
    await remove(t, exhausted);
    await remove(t, bad);
    assert.deepEqual(await act(t, 'recover'), { ok: true, recovered: 0, retryRequired: 0 });
    assert.equal((await act(t, 'overview')).canRecover, false);
  });

  await group('Verified PDF size, digest, readability, missing files and foreign documents', async () => {
    const sub = 'synthetic-document';
    const { workspaceId } = await login(sub);
    const stranger = await login('synthetic-stranger');
    const own = await addFile(workspaceId, { name: 'CV مقترح.pdf' });
    const foreign = await addFile(stranger.workspaceId);
    const corrupt = await addFile(workspaceId, { contents: Buffer.from('This is not a PDF') });
    const t = await control(sub);
    const r = await document(t, own);
    assert.equal(r.headers.get('content-type'), 'application/pdf');
    assert.equal(r.headers.get('content-disposition'), 'attachment; filename="career-finder-cv.pdf"');
    assert.deepEqual(Buffer.from(await r.arrayBuffer()), own.bytes);
    await document(t, foreign, { code: 'file_not_found' });
    await document(t, corrupt, { code: 'file_unavailable' });
    await bucket.put(own.key, Buffer.alloc(own.bytes.length, 0));
    await document(t, own, { code: 'file_unavailable' });
    await bucket.put(own.key, Buffer.alloc(1, 0));
    await document(t, own, { code: 'file_unavailable' });
    await bucket.delete(own.key);
    await document(t, own, { code: 'file_unavailable' });
    await remove(t, foreign);
    assert.equal((await bucket.head(foreign.key)).size, foreign.bytes.length);
  });

  await group('Records export includes profile, jobs, plan and attempt but excludes every authorization and PDF storage field', async () => {
    const sub = 'synthetic-export';
    const { sessionToken, workspaceId } = await pair(await login(sub));
    const bytes = await pdf();
    const saved = await phone('profile', sessionToken, { expectedRevision: 0, profile: {
      email: 'profile@example.com', firstName: 'اختبار', targetRoles: ['Example'],
      resume: { name: 'CV\uFEFF.pdf', mime: 'application/pdf', dataBase64: bytes.toString('base64') },
    } }, 'PUT');
    const { job } = await phone('jobs', sessionToken, {
      title: 'Sample role', company: 'Synthetic', location: 'Test', country: 'SA', url: 'https://example.org/sample-role',
    });
    const { plan } = await phone('prepare', sessionToken, { jobIds: [job.id], reviewSchema: 3 });
    const t = await control(sub);
    const view = await act(t, 'overview');
    assert.equal(view.documents[0].name, 'career-finder-cv.pdf');
    const stored = await one('SELECT * FROM workspaces WHERE id=?', workspaceId);
    const owner = stored.owner_id, injected = 'sensitive-injected-marker';
    const raw = JSON.parse(stored.profile_json);
    raw.accountTicket = injected;
    raw.resume.dataBase64 = injected;
    const snapshot = { job, profile: raw, profileRevision: saved.profile.revision, payloadSHA256: sha256('synthetic'),
      answers: { comments: 'sample answer', authorizationCode: injected },
      requirements: { revision: 'example', requiredFields: ['name'], secret: injected } };
    const attempt = randomUUID();
    await run('UPDATE workspaces SET profile_json=? WHERE id=?', JSON.stringify(raw), workspaceId);
    await run('INSERT INTO attempts(id,plan_id,workspace_id,applicant_hash,job_key,job_id,state,snapshot_json,created_at,claim_token) ' +
      "VALUES(?,?,?,?,?,?,'ready',?,?,?)", attempt, plan.id, workspaceId, sha256('sample'), job.key, job.id,
    JSON.stringify(snapshot), stamp(), injected);
    const receipt = await act(t, 'export', {}, { raw: true });
    assert.equal(receipt.headers.get('content-type'), 'application/json; charset=utf-8');
    assert.equal(receipt.headers.get('content-disposition'), 'attachment; filename="career-finder-records.json"');
    const body = await receipt.text();
    for (const secret of [injected, owner, sessionToken, sha256(sessionToken), relay, t.accountTicket, raw.resume.objectKey,
      'downloadPath', 'objectKey', 'dataBase64', '/api/account/', 'sessionToken', 'accountTicket', 'uploads/'])
      assert(!body.includes(secret), 'private fields must be omitted');
    const data = JSON.parse(body);
    keys(data, 'ok schemaVersion workspaceId exportedAt profile jobs plans attempts documents includesPDFBytes');
    assert.equal(data.workspaceId, workspaceId);
    assert.equal(data.exportedAt, stamp());
    assert.equal(data.includesPDFBytes, false);
    assert.equal(data.profile.firstName, 'اختبار');
    assert.equal(data.profile.resume.name, 'career-finder-cv.pdf');
    assert.deepEqual(data.documents, view.documents);
    assert.equal(data.jobs[0].id, job.id);
    assert.equal(data.plans[0].id, plan.id);
    assert.equal(data.attempts[0].id, attempt);
    assert.deepEqual(data.attempts[0].answers, { comments: 'sample answer' });
    assert.equal(data.attempts[0].submittedProfile.resume.sha256, sha256(bytes));
    // A detached PDF can still be required by a live review or dispatch.
    await run("UPDATE workspaces SET profile_json=json_set(profile_json,'$.resume',NULL) WHERE id=?", workspaceId);
    await run('UPDATE plans SET stopped=0,expires_at=? WHERE id=?', stamp(300_000), plan.id);
    const file = { hash: sha256(bytes) };
    assert.equal((await act(t, 'overview')).documents[0].removable, false);
    await remove(t, file, { code: 'resume_in_use' });
    await run('UPDATE plans SET stopped=1 WHERE id=?', plan.id);
    assert.equal((await act(t, 'overview')).documents[0].removable, true);
    await run("UPDATE attempts SET state='dispatching' WHERE id=?", attempt);
    await remove(t, file, { code: 'resume_in_use' });
    assert.equal((await act(t, 'overview')).documents[0].removable, false);
    await run("UPDATE attempts SET state='cancelled' WHERE id=?", attempt);
    await run("UPDATE jobs SET data_json='{}' WHERE workspace_id=?", workspaceId);
    await act(t, 'export', {}, { code: 'export_unavailable' });
  });

  await group('Replacement using identical PDF bytes requires a new removal decision and ignores stale cleanup', async () => {
    const sub = 'synthetic-replacement';
    const { workspaceId } = await login(sub);
    const t = await control(sub);
    const original = await addFile(workspaceId);
    await remove(t, original, { code: 'document_changed' });
    await act(t, 'overview');
    const gate = pause('put');
    const pending = remove(t, original, { runtime: gate.runtime, code: 'document_changed' });
    await Promise.race([gate.entered, pending.then(() => { throw Error('Removal never reached storage'); })]);
    let replacement;
    try {
      assert.deepEqual(await remove(t, original), { ok: true, removed: true });
      assert.deepEqual(await remove(t, original), { ok: true, removed: true });
      replacement = await addFile(workspaceId, { contents: original.bytes });
      await remove(t, original, { code: 'document_changed' });
    } finally { gate.finish(); }
    await pending;
    assert.equal((await one('SELECT object_key FROM resumes WHERE id=?', replacement.id)).object_key, replacement.key);
    assert.equal((await one('SELECT object_key FROM resume_uploads WHERE resume_id=?', replacement.id)).object_key,
      replacement.key);
    assert.equal((await bucket.head(replacement.key)).size, replacement.bytes.length);
    await act(t, 'overview');
    await remove(t, replacement);
    assert.equal((await bucket.head(replacement.key)).size, 0);
  });

  await group('Paused reads, replaced tickets, expired claims, interrupted storage and retry fail safely', async () => {
    const sub = 'synthetic-paused';
    const { workspaceId } = await login(sub);
    const t = await control(sub);
    const sharing = await addFile(workspaceId);
    const gate = pause('get');
    const pending = document(t, sharing, { runtime: gate.runtime, code: 'invalid_ticket' });
    await Promise.race([gate.entered, pending.then(() => { throw Error('Download never reached storage'); })]);
    let fresh;
    try { fresh = await control(sub); } finally { gate.finish(); }
    await pending;
    const failed = await addFile(workspaceId, { state: 'failed' });
    const storageFailure = { ...env, BUCKET: {
      get: (...args) => bucket.get(...args), put: async () => { throw Error('synthetic-storage'); },
    } };
    await act(fresh, 'recover', {}, { runtime: storageFailure, code: 'file_storage_unavailable' });
    assert.equal((await bucket.head(failed.key)).size, failed.bytes.length);
    assert.deepEqual(await act(fresh, 'recover'), { ok: true, recovered: 1, retryRequired: 0 });
    await act(fresh, 'overview');
    const removeGate = pause('put');
    const removing = remove(fresh, sharing, { runtime: removeGate.runtime, code: 'invalid_ticket' });
    await Promise.race([removeGate.entered, removing.then(() => { throw Error('Deletion never reached storage'); })]);
    time += 300_001;
    removeGate.finish();
    await removing;
    const after = await control(sub);
    await act(after, 'overview');
    await remove(after, sharing);
    assert.equal(await one('SELECT id FROM resumes WHERE id=?', sharing.id), null);
  });

  await group('Erasure while recovery is in flight cannot restore an old file into a new account', async () => {
    const sub = 'synthetic-deleted-while-recovering';
    const { workspaceId } = await login(sub);
    const previous = await addFile(workspaceId, { state: 'failed' });
    const ticket = await control(sub), gate = pause('get');
    const stale = act(ticket, 'recover', {}, { runtime: gate.runtime, code: 'invalid_ticket' });
    await Promise.race([gate.entered, stale.then(() => { throw Error('Recovery never reached storage'); })]);
    let fresh, newFile;
    try {
      assert.equal((await erase(sub)).deleted, true);
      time++;
      fresh = await login(sub);
      newFile = await addFile(fresh.workspaceId, { contents: previous.bytes });
    } finally { gate.finish(); }
    await stale;
    await act(ticket, 'overview', {}, { code: 'invalid_ticket' });
    assert.notEqual(fresh.workspaceId, workspaceId);
    assert.equal((await bucket.head(previous.key)).size, 0);
    assert.equal((await bucket.head(newFile.key)).size, previous.bytes.length);
    assert.equal((await act(await control(sub), 'overview')).documents[0].available, true);
  });

  await group('The real 5 MiB PDF boundary is readable and an oversized stored length is rejected before download', async () => {
    const sub = 'synthetic-pdf-bound';
    const { workspaceId } = await login(sub);
    const bytes = Buffer.alloc(LIMITS.maxResumeBytes, 32);
    (await pdf()).copy(bytes);
    bytes.write('\n%%EOF\n', bytes.length - 7);
    const file = await addFile(workspaceId, { contents: bytes });
    const t = await control(sub);
    const response = await document(t, file);
    assert.equal(sha256(Buffer.from(await response.arrayBuffer())), file.hash);
    await run('UPDATE resumes SET bytes=? WHERE id=?', LIMITS.maxResumeBytes + 1, file.id);
    let storageRead = false;
    await document(t, file, { code: 'file_unavailable', runtime: { ...env,
      BUCKET: { get: async () => { storageRead = true; return null; } } } });
    assert.equal(storageRead, false);
  });

  await group('Record limits fail closed rather than clipping and a new ticket cannot extend an older proof', async () => {
    const sub = 'synthetic-upper-bound';
    const { workspaceId } = await login(sub);
    const t = await control(sub);
    const job = JSON.stringify({ title: 'Bounded role', url: 'https://example.org/role', provider: 'manual' });
    await run('WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM n WHERE x<?) ' +
      'INSERT INTO jobs(id,workspace_id,job_key,data_json,created_at) ' +
      "SELECT 'row-'||x,?,'manual-'||x,?,? FROM n", LIMITS.maxJobs, workspaceId, job, stamp());
    const max = await act(t, 'export');
    assert.equal(max.jobs.length, LIMITS.maxJobs);
    await run('INSERT INTO jobs(id,workspace_id,job_key,data_json,created_at) VALUES(?,?,?,?,?)',
      randomUUID(), workspaceId, 'over-limit', job, stamp());
    await act(t, 'export', {}, { code: 'export_unavailable' });
    // Exercise the oversized aggregate branch without allocating a 32 MiB
    // service fixture. All actual grant checks and queries still use real D1.
    let bounded = false;
    const proxy = { prepare: text => db.prepare(text), async batch(statements) {
      const result = await db.batch(statements);
      const total = result.find(part => Number.isSafeInteger(part.results?.[0]?.bytes));
      if (total) { total.results[0].bytes = 32 * 1024 * 1024 + 1; bounded = true; }
      return result;
    } };
    await act(t, 'export', {}, { runtime: { ...env, DB: proxy }, code: 'export_too_large', status: 413 });
    assert.equal(bounded, true);
    const client = { headers: { 'cf-connecting-ip': '192.0.2.205' } };
    for (let i = 0; i < 30; i++) await act(t, 'overview', {}, client);
    await act(t, 'overview', {}, { ...client, code: 'rate_limited', status: 429 });
    assert.equal((await one("SELECT expires_at FROM oauth_transactions WHERE intent='native-controls' AND return_to=?",
      workspaceId)).expires_at, time + 300_000);
  });

  console.log(JSON.stringify({ result: 'PASS', groups, realProviderRequests: 0, realEmployerRequests: 0 }));
} finally { await mf.dispose(); }
