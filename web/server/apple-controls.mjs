import { randomUUID } from 'node:crypto';
import { ACCOUNT_INTENT, accountTicketHash } from './apple-account.mjs';
import { LIMITS, retainedResumeSQL, retireUpload } from './applications.mjs';
import { displayName, exportAppleRecords } from './apple-export.mjs';
import { assertReadablePDF } from './pdf-readability.mjs';
import { ApplicationError, fail, object, sha256 } from './validation.mjs';

const UUID = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/;
const HASH = /^[0-9a-f]{64}$/;
const valid = (pattern, value) => typeof value === 'string' && pattern.test(value);
const invalid = () => fail('invalid_ticket', 'Verify your Apple Account again.', 401);
const changed = () => fail('document_changed', 'This PDF changed. Review the latest list before continuing.', 409);
const unavailable = () => fail('file_unavailable', 'The exact saved PDF could not be verified.', 503);
const inUse = () => fail('resume_in_use', 'This PDF is still in use. Refresh and review its references first.', 409);
const iso = time => new Date(time).toISOString();
const DOCUMENT_ACTIONS = ['document', 'remove'];
const ACTIONS = [...DOCUMENT_ACTIONS, 'overview', 'disconnect', 'recover', 'export'];

export function validateAccountAction(body) {
  if (!ACTIONS.includes(body.action)) fail('invalid_action', 'Choose an available account action.');
  const extra = DOCUMENT_ACTIONS.includes(body.action) ? ['sha256'] : body.action === 'disconnect' ? ['sessionId'] : [];
  object(body, ['action', 'accountTicket', 'expectedWorkspaceId', ...extra]);
  if (!valid(HASH, body.accountTicket) || !valid(UUID, body.expectedWorkspaceId)) invalid();
  if (extra[0] === 'sha256' && !valid(HASH, body.sha256) || extra[0] === 'sessionId' && !valid(UUID, body.sessionId))
    fail('invalid_identifier', 'Choose a listed item in this workspace.');
  return body;
}

// Issuance was a fresh native Apple proof. Every subsequent operation rechecks
// that exact account, identity, workspace and lifecycle in D1. A new proof
// supersedes the old grant. No account request can extend its lifetime.
const grantSQL = 'SELECT t.verifier FROM oauth_transactions t ' +
  'JOIN auth_accounts a ON a.owner_id=t.owner_id AND a.generation=t.account_generation ' +
  'JOIN auth_identities i ON i.owner_id=a.owner_id AND i.subject_hash=t.browser_hash ' +
  'JOIN workspaces w ON w.owner_id=a.owner_id AND w.id=t.return_to ' +
  'JOIN account_lifecycles l ON l.owner_hash=t.lifecycle_key AND l.generation=t.lifecycle_generation ' +
  "WHERE t.provider='apple' AND i.provider='apple' AND a.origin_method='apple' AND t.intent=? " +
  'AND t.state_hash=? AND t.return_to=? AND t.claim IS NULL AND t.expires_at>? AND w.deleting_at IS NULL ' +
  'AND (l.deleted_at IS NULL OR l.deleted_at<t.created_at)';

function accountScope(env, body, clock) {
  const db = env.DB, workspace = body.expectedWorkspaceId, hash = accountTicketHash(body.accountTicket);
  const args = () => [ACCOUNT_INTENT, hash, workspace, clock()];
  const stmt = (sql, ...values) => db.prepare(sql).bind(...values);
  // Every mutation includes the same live grant in the statement itself.
  const guarded = (sql, ...values) => stmt(sql + ' AND EXISTS(' + grantSQL + ')', ...values, ...args());
  async function check() {
    const grant = await stmt(grantSQL, ...args()).first();
    if (!grant) invalid();
    return grant;
  }
  async function batch(...queries) {
    const [grant, ...results] = await db.batch([stmt(grantSQL, ...args()), ...queries]);
    if (!grant.results.length) invalid();
    return results;
  }
  return { db, workspace, hash, clock, stmt, guarded, check, batch, bucket: env.BUCKET };
}

function documentList(scope) {
  return scope.stmt('SELECT hash,name,bytes,state,object_key,upload_claim,lease_expires_at,(' +
    retainedResumeSQL + ') AS retained FROM resumes WHERE workspace_id=? ORDER BY created_at DESC,id LIMIT 5',
  iso(scope.clock()), scope.workspace);
}

function describeDocument(row) {
  if (!valid(HASH, row.hash) || !Number.isSafeInteger(row.bytes) || row.bytes <= 0 || row.bytes > LIMITS.maxResumeBytes)
    unavailable();
  return { name: displayName(row.name), sha256: row.hash, bytes: row.bytes, available: row.state === 'ready',
    removable: !row.retained && ['ready', 'failed', 'deleting'].includes(row.state) };
}

const version = row => sha256(JSON.stringify([row.hash, row.object_key, row.upload_claim]));
const recoverable = (row, now) => row.state === 'failed' ||
  row.state === 'uploading' && row.lease_expires_at && row.lease_expires_at <= iso(now);

async function overview(scope) {
  const { workspace, stmt, clock } = scope;
  const [phones, files] = await scope.batch(
    stmt('SELECT id,created_at,expires_at,token_hash FROM native_sessions WHERE workspace_id=? AND expires_at>? ' +
      'ORDER BY created_at DESC,id LIMIT 10', workspace, iso(clock())),
    documentList(scope));
  const sessions = phones.results.map(row => {
    if (!valid(UUID, row.id) || !valid(HASH, row.token_hash)) invalid();
    return { id: row.id, createdAt: row.created_at, expiresAt: row.expires_at,
      reference: sha256('career-apple-session-v1:' + workspace + ':' + row.token_hash) };
  });
  const documents = files.results.map(describeDocument);
  const canRecover = files.results.some(row => recoverable(row, clock()));
  // Bind the next explicit removal to a removable object the user saw. A
  // detached copy uploaded later can have the very same bytes and SHA-256.
  const displayed = files.results.filter((_, index) => documents[index].removable).map(version);
  const saved = await scope.guarded('UPDATE oauth_transactions SET verifier=? WHERE state_hash=?',
    JSON.stringify(displayed), scope.hash).run();
  if (saved.meta.changes !== 1) invalid();
  return { ok: true, sessions, documents, canRecover };
}

async function disconnect(scope, id) {
  await scope.guarded('DELETE FROM native_sessions WHERE workspace_id=? AND id=?', scope.workspace, id).run();
  await scope.check();
  return { ok: true, disconnected: true };
}

async function readDocument(bucket, row) {
  describeDocument(row);
  const found = await bucket.get(row.object_key);
  if (!found || found.size !== row.bytes) {
    await found?.body?.cancel().catch(() => {});
    return null;
  }
  const bytes = new Uint8Array(await found.arrayBuffer());
  if (bytes.length !== row.bytes || sha256(bytes) !== row.hash) return null;
  try { await assertReadablePDF(bytes); }
  catch (error) {
    if (error instanceof ApplicationError) return null;
    throw error;
  }
  return bytes;
}

async function download(scope, digest) {
  const lookup = () => scope.guarded("SELECT hash,bytes,object_key,upload_claim FROM resumes WHERE workspace_id=? " +
    "AND hash=? AND state='ready'", scope.workspace, digest).first();
  const row = await lookup();
  if (!row) {
    await scope.check();
    fail('file_not_found', 'Choose an available PDF in this account.', 404);
  }
  const bytes = await readDocument(scope.bucket, row);
  if (!bytes) unavailable();
  const latest = await lookup();
  if (!latest || version(latest) !== version(row)) { await scope.check(); changed(); }
  return new Response(bytes, { headers: {
    'Content-Type': 'application/pdf', 'Content-Disposition': 'attachment; filename="career-finder-cv.pdf"',
    'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer',
  } });
}

async function remove(scope, digest) {
  const { workspace, stmt, guarded, clock } = scope;
  const grant = await scope.check();
  const row = await guarded('SELECT id,hash,object_key,upload_claim,state,(' + retainedResumeSQL +
    ') AS retained FROM resumes WHERE workspace_id=? AND hash=?', iso(clock()), workspace, digest).first();
  if (!row) { await scope.check(); return { ok: true, removed: true }; }
  if (row.retained || row.state === 'uploading') inUse();
  if (!grant.verifier || !JSON.parse(grant.verifier).includes(version(row))) changed();

  // D1 snapshots all keys at the same moment as the guarded lock. A second
  // request may complete removal and the owner may upload identical bytes
  // while the first request is waiting on R2. Never re-read that newer set.
  const match = 'id=? AND workspace_id=? AND object_key=? AND upload_claim IS ?';
  const identity = [row.id, workspace, row.object_key, row.upload_claim];
  const [locked, keys] = await scope.batch(
    guarded("UPDATE resumes SET state='deleting',lease_expires_at=NULL WHERE " + match +
      " AND state IN ('ready','failed','deleting') AND NOT (" + retainedResumeSQL + ')' +
      ' AND EXISTS(SELECT 1 FROM oauth_transactions WHERE state_hash=? AND verifier=?)',
    ...identity, iso(clock()), scope.hash, grant.verifier),
    stmt('SELECT object_key FROM resume_uploads WHERE workspace_id=? AND resume_id=? LIMIT 20', workspace, row.id));
  if (locked.meta.changes !== 1) { await scope.check(); changed(); }

  const stillLocked = match + " AND state='deleting'";
  for (const key of new Set([row.object_key, ...keys.results.map(item => item.object_key)])) {
    if (!await guarded('SELECT 1 FROM resumes WHERE ' + stillLocked, ...identity).first()) {
      await scope.check();
      changed();
    }
    await retireUpload(scope.bucket, key);
  }
  const [, removed] = await scope.batch(
    guarded('DELETE FROM resume_uploads WHERE workspace_id=? AND resume_id=? ' +
      'AND EXISTS(SELECT 1 FROM resumes WHERE ' + stillLocked + ')', workspace, row.id, ...identity),
    guarded('DELETE FROM resumes WHERE ' + stillLocked, ...identity));
  if (removed.meta.changes !== 1) {
    await scope.check();
    if (await stmt('SELECT 1 FROM resumes WHERE workspace_id=? AND hash=?', workspace, digest).first()) changed();
  }
  return { ok: true, removed: true };
}

const interrupted = "(state='failed' OR (state='uploading' AND lease_expires_at<=?))";
async function recoverOne(scope, row) {
  const { bucket, clock, guarded, workspace } = scope;
  const bytes = await readDocument(bucket, row);
  const claim = randomUUID();
  const match = 'id=? AND workspace_id=? AND object_key=? AND upload_claim IS ? AND ' + interrupted;
  const identity = () => [row.id, workspace, row.object_key, row.upload_claim, iso(clock())];
  async function requireRetry() {
    // A missing or mismatched object cannot be reported as a recovered PDF.
    // Invalidate delayed writers and keep this row removable or retryable.
    const failed = await guarded("UPDATE resumes SET state='failed',upload_claim=?,lease_expires_at=NULL WHERE " + match,
      claim, ...identity()).run();
    if (!failed.meta.changes) { await scope.check(); changed(); }
    return false;
  }
  if (!bytes) return requireRetry();

  // Preserve the prior object until a fresh, conditional R2 write commits.
  // Promoting it in place is unsafe: its original writer may still retire it.
  const key = 'uploads/' + randomUUID(), stamp = iso(clock());
  const [locked, added] = await scope.batch(
    guarded("UPDATE resumes SET state='uploading',upload_claim=?,lease_expires_at=? WHERE " + match +
      ' AND (SELECT COUNT(*) FROM resume_uploads WHERE resume_id=?)<?',
    claim, iso(clock() + 60_000), ...identity(), row.id, LIMITS.maxUploadClaimsPerResume),
    guarded('INSERT INTO resume_uploads(id,resume_id,workspace_id,object_key,created_at) ' +
      'SELECT ?,id,workspace_id,?,? FROM resumes WHERE id=? AND workspace_id=? AND upload_claim=?',
    claim, key, stamp, row.id, workspace, claim));
  if (locked.meta.changes !== 1 || added.meta.changes !== 1) {
    await scope.check();
    const count = await scope.stmt('SELECT COUNT(*) AS n FROM resume_uploads WHERE resume_id=?', row.id).first();
    // A spent claim budget cannot be extended. Fence that old writer, keep
    // the row removable and continue recovery of other files in this batch.
    if (count.n >= LIMITS.maxUploadClaimsPerResume) return requireRetry();
    changed();
  }
  const pending = "id=? AND workspace_id=? AND upload_claim=? AND object_key=? AND state='uploading'";
  const current = [row.id, workspace, claim, row.object_key];
  try {
    const stored = await bucket.put(key, bytes, { onlyIf: { etagDoesNotMatch: '*' },
      httpMetadata: { contentType: 'application/pdf' }, customMetadata: { sha256: row.hash } });
    if (!stored) fail('upload_retired', 'This upload is no longer available for recovery.', 409);
    const saved = await guarded("UPDATE resumes SET state='ready',object_key=?,lease_expires_at=NULL WHERE " + pending,
      key, ...current).run();
    if (!saved.meta.changes) {
      await retireUpload(bucket, key);
      await scope.check();
      changed();
    }
  } catch (error) {
    // A failed acknowledgement may have committed. Only undo an outstanding
    // claim; never erase a new ready object based on an ambiguous failure.
    await guarded("UPDATE resumes SET state='failed',lease_expires_at=NULL WHERE " + pending, ...current)
      .run().catch(() => {});
    if (error instanceof ApplicationError) throw error;
    fail('file_storage_unavailable', 'Refresh your files before retrying recovery.', 503);
  }
  // A confirmed copy has a distinct immutable key. The earlier writer may
  // finish late and is fenced by the same tombstone as browser recovery.
  await retireUpload(bucket, row.object_key);
  return true;
}

async function recover(scope) {
  const [pending] = await scope.batch(scope.stmt(
    'SELECT id,hash,object_key,upload_claim,bytes FROM resumes WHERE workspace_id=? AND ' + interrupted +
    ' ORDER BY created_at,id LIMIT 5', scope.workspace, iso(scope.clock())));
  let recovered = 0, retryRequired = 0;
  for (const row of pending.results) {
    await scope.check();
    if (await recoverOne(scope, row)) recovered++;
    else retryRequired++;
  }
  await scope.check();
  return { ok: true, recovered, retryRequired };
}

export async function appleAccountAction(env, body, clock) {
  const scope = accountScope(env, body, clock);
  await scope.check();
  switch (body.action) {
    case 'overview': return overview(scope);
    case 'disconnect': return disconnect(scope, body.sessionId);
    case 'document': return download(scope, body.sha256);
    case 'remove': return remove(scope, body.sha256);
    case 'recover': return recover(scope);
    case 'export': return exportAppleRecords(scope, documentList(scope), describeDocument);
    default: fail('invalid_action', 'Choose an available account action.');
  }
}
