import { randomBytes, randomUUID } from 'node:crypto';
import { AUTH_LIMITS, opaqueToken, providerSubjectHash } from './identity.mjs';
import { LIMITS, emptyHostedProfile, eraseHostedWorkspace, newPairingCode } from './applications.mjs';
import { ApplicationError, fail, sha256 } from './validation.mjs';

export const APPLE_LIFETIME = 300_000;
const DELETE_INTENT = 'native-delete';
export const ACCOUNT_INTENT = 'native-controls';
export const accountTicketHash = ticket => sha256('apple-account\0' + ticket);
const ticketHash = ticket => sha256('apple-delete\0' + ticket);
const changed = () => fail('account_changed', 'Your account changed. Sign in with Apple again.', 409);
const invalidTicket = () => fail('invalid_ticket', 'Confirm your Apple account again before deleting this workspace.', 401);
const ISO = t => new Date(t).toISOString();

// Stateless Workers can move between instances. The only AES key is a random
// 256-bit confirmation ticket held by the phone, never the hash stored in D1.
// Bind the ciphertext to the exact identity and account being removed.
async function ticketKey(ticket, usage) {
  return crypto.subtle.importKey('raw', Buffer.from(ticket, 'hex'), 'AES-GCM', false, [usage]);
}

function cipherParams(iv, record) {
  const context = [record.owner_id, record.account_generation, record.workspace_id, record.subject_hash, record.lifecycle_generation];
  return { name: 'AES-GCM', iv, additionalData: new TextEncoder().encode(JSON.stringify(context)) };
}

async function seal(ticket, record, credential) {
  if (!credential) return null;
  const iv = randomBytes(12);
  const ciphertext = await crypto.subtle.encrypt(cipherParams(iv, record), await ticketKey(ticket, 'encrypt'),
    new TextEncoder().encode(JSON.stringify(credential)));
  return Buffer.concat([iv, Buffer.from(ciphertext)]).toString('base64url');
}

async function unseal(ticket, record) {
  if (!record.verifier) return null;
  try {
    const bytes = Buffer.from(record.verifier, 'base64url');
    const plaintext = await crypto.subtle.decrypt(cipherParams(bytes.subarray(0, 12), record),
      await ticketKey(ticket, 'decrypt'), bytes.subarray(12));
    return JSON.parse(new TextDecoder().decode(plaintext));
  } catch {
    // A failure to recover a revocation token must not prevent erasure.
    return null;
  }
}

export async function appleIdentity(db, salt, subject) {
  const subjectHash = providerSubjectHash('apple', subject, salt);
  const existing = await db.prepare(`SELECT a.owner_id,a.generation AS account_generation,a.origin_method,
      i.email,i.subject_hash,w.id AS workspace_id,w.deleting_at
    FROM auth_identities i JOIN auth_accounts a ON i.owner_id=a.owner_id
    LEFT JOIN workspaces w ON w.owner_id=a.owner_id
    WHERE i.provider='apple' AND i.subject=?`).bind(subject).first();
  if (!existing) return { subjectHash };
  if (existing.origin_method !== 'apple' || existing.subject_hash !== subjectHash || !existing.workspace_id) changed();
  const lifecycleKey = providerSubjectHash('owner', existing.owner_id, salt);
  const lifecycle = await db.prepare('SELECT generation FROM account_lifecycles WHERE owner_hash=?').bind(lifecycleKey).first();
  if (!lifecycle) changed();
  return { subjectHash, existing: { ...existing, lifecycle_key: lifecycleKey, lifecycle_generation: lifecycle.generation } };
}

// Claim validation is repeated after Apple's network round trips. No email,
// device-supplied user string, browser cookie or Sites identity selects an owner.
const activeProof = `provider='apple' AND state_hash=? AND claim=? AND expires_at>?
  AND NOT EXISTS(SELECT 1 FROM auth_deletion_fences WHERE subject_hash=?
    AND deleted_at>=oauth_transactions.created_at AND expires_at>?)`;
const currentAccount = `EXISTS(SELECT 1 FROM auth_accounts a
  JOIN auth_identities i ON a.owner_id=i.owner_id JOIN workspaces w ON w.owner_id=a.owner_id
  JOIN account_lifecycles l ON l.owner_hash=?
  WHERE a.owner_id=? AND a.generation=? AND a.origin_method='apple'
    AND i.provider='apple' AND i.subject_hash=? AND w.id=? AND l.generation=?
    AND (l.deleted_at IS NULL OR l.deleted_at<oauth_transactions.created_at))`;
const accountArgs = record => [record.lifecycle_key, record.owner_id, record.account_generation,
  record.subject_hash, record.workspace_id, record.lifecycle_generation];

export async function issueApplePairing(db, proof, identity, { subject, email }, salt, now) {
  const { existing, subjectHash } = identity;
  if (existing?.deleting_at) fail('account_deleting', 'This workspace is being deleted. Finish deletion in account settings.', 409);
  const owner = existing?.owner_id ?? 'career-' + randomUUID();
  const workspace = existing?.workspace_id ?? randomUUID();
  const generation = existing?.account_generation ?? randomUUID();
  const lifecycleKey = existing?.lifecycle_key ?? providerSubjectHash('owner', owner, salt);
  const lifecycleGeneration = existing?.lifecycle_generation ?? randomUUID();
  const stamp = ISO(now), { raw, expiresAt } = newPairingCode(now);
  const stmt = (sql, ...args) => db.prepare(sql).bind(...args);
  // The bind, new-account capacity tests, creation and issuance are one D1
  // transaction. A simultaneous first sign-in cannot create a second owner.
  const condition = existing ? currentAccount + ' AND EXISTS(SELECT 1 FROM workspaces WHERE id=? AND deleting_at IS NULL)'
    : "NOT EXISTS(SELECT 1 FROM auth_identities WHERE provider='apple' AND subject=?)";
  const args = existing ? [...accountArgs(existing), workspace] : [subject];
  const steps = [
    stmt(`UPDATE oauth_transactions SET owner_id=?,account_generation=?
      WHERE intent='native-login' AND ${activeProof} AND ${condition}`,
      owner, generation, proof.hash, proof.claim, now, subjectHash, now, ...args),
  ];
  const approved = `EXISTS(SELECT 1 FROM oauth_transactions WHERE state_hash=? AND claim=?
    AND owner_id=? AND account_generation=?)`;
  const binding = [proof.hash, proof.claim, owner, generation];
  const authorisedAccount = `${approved} AND EXISTS(SELECT 1 FROM auth_accounts WHERE owner_id=? AND generation=?)`;
  const boundAccount = [...binding, owner, generation];
  if (!existing) {
    steps.push(
      stmt(`INSERT INTO auth_accounts(owner_id,origin_method,generation,created_at)
        SELECT ?,'apple',?,? WHERE ${approved}
          AND (SELECT COUNT(*) FROM auth_accounts)<? AND (SELECT COUNT(*) FROM workspaces)<?`,
        owner, generation, now, ...binding, AUTH_LIMITS.maxAccounts, LIMITS.maxAccounts),
      stmt(`INSERT INTO account_lifecycles(owner_hash,generation,deleted_at)
        SELECT ?,?,NULL WHERE ${authorisedAccount}`, lifecycleKey, lifecycleGeneration, ...boundAccount),
      stmt(`INSERT INTO auth_identities(provider,subject,subject_hash,owner_id,connection_id,email,display_name,connected_at,updated_at)
        SELECT 'apple',?,?,?,?,?,'Apple',?,? WHERE ${authorisedAccount}`,
        subject, subjectHash, owner, opaqueToken(), email, stamp, stamp, ...boundAccount),
      stmt(`INSERT INTO workspaces(id,owner_id,owner_email,created_at,profile_json)
        SELECT ?,?,?,?,? WHERE ${authorisedAccount}`, workspace, owner, email ?? '', stamp, emptyHostedProfile(), ...boundAccount),
    );
  } else if (email) {
    // A verified address may be a private relay. A returning user may have no
    // address claim at all. Neither case populates the editable CV profile.
    steps.push(
      stmt(`UPDATE auth_identities SET email=?,updated_at=? WHERE provider='apple' AND owner_id=? AND ${approved}`,
        email, stamp, owner, ...binding),
      stmt(`UPDATE workspaces SET owner_email=?,revision=revision+1 WHERE id=? AND owner_email<>? AND ${approved}`,
        email, workspace, email, ...binding),
    );
  }
  steps.push(
    stmt("INSERT OR IGNORE INTO meta(key,value) VALUES('identity_salt',?)", opaqueToken()),
    stmt(`DELETE FROM native_sessions WHERE workspace_id=? AND expires_at<=? AND ${approved}`, workspace, stamp, ...binding),
    stmt(`DELETE FROM pairing_codes WHERE workspace_id=? AND ${approved}`, workspace, ...binding),
    stmt(`INSERT INTO pairing_codes(code_hash,workspace_id,created_at,expires_at)
      SELECT ?,id,?,? FROM workspaces WHERE id=? AND owner_id=? AND deleting_at IS NULL
      AND ${approved} AND (SELECT COUNT(*) FROM native_sessions WHERE workspace_id=?)<?`,
      sha256(raw), stamp, expiresAt, workspace, owner, ...binding, workspace, LIMITS.maxSessions),
    stmt('DELETE FROM oauth_transactions WHERE state_hash=? AND claim=?', proof.hash, proof.claim),
  );
  const result = await db.batch(steps);
  if (!result[0].meta.changes) changed();
  if (!existing && !result[1].meta.changes)
    fail('capacity_reached', 'The free service has reached its account limit. No new account was created.', 503);
  if (!result.at(-2).meta.changes)
    fail('session_limit', 'The phone connection limit was reached. Disconnect an older phone and try again.', 409);
  return { ok: true, pairingCode: raw.match(/.{4}/g).join('-'), workspaceId: workspace };
}

// A separate, non-renewable account capability. No phone session is required:
// the owner must still be able to disconnect a lost phone at the session cap.
// Only one such grant per Apple owner survives a successful proof.
export async function issueAccountTicket(db, proof, { existing }, now) {
  if (!existing) fail('account_not_found', 'No Career Finder workspace is connected to this Apple account.', 404);
  if (existing.deleting_at) fail('account_deleting', 'Verify your Apple Account to finish deletion first.', 409);
  const ticket = opaqueToken(), hash = accountTicketHash(ticket);
  const [granted] = await db.batch([
    db.prepare(`UPDATE oauth_transactions SET state_hash=?,intent=?,owner_id=?,account_generation=?,
        lifecycle_key=?,lifecycle_generation=?,browser_hash=?,return_to=?,created_at=?,expires_at=?,claim=NULL,verifier=NULL
      WHERE intent='native-account' AND ${activeProof} AND ${currentAccount}
        AND EXISTS(SELECT 1 FROM workspaces WHERE id=? AND deleting_at IS NULL)`)
      .bind(hash, ACCOUNT_INTENT, existing.owner_id, existing.account_generation, existing.lifecycle_key,
        existing.lifecycle_generation, existing.subject_hash, existing.workspace_id, now, now + APPLE_LIFETIME,
        proof.hash, proof.claim, now, existing.subject_hash, now, ...accountArgs(existing), existing.workspace_id),
    db.prepare(`DELETE FROM oauth_transactions WHERE owner_id=? AND provider='apple' AND intent=? AND state_hash<>?
      AND EXISTS(SELECT 1 FROM oauth_transactions WHERE state_hash=?)`)
      .bind(existing.owner_id, ACCOUNT_INTENT, hash, hash),
  ]);
  if (granted.meta.changes !== 1) changed();
  return { ok: true, accountTicket: ticket, workspaceId: existing.workspace_id,
    accountLabel: existing.email || '•••• ' + existing.workspace_id.slice(-6) };
}

export async function issueDeletionTicket(db, proof, { existing }, credential, clock) {
  if (!existing) fail('account_not_found', 'No Career Finder workspace is connected to this Apple account.', 404);
  const ticket = opaqueToken(), hash = ticketHash(ticket);
  const sealed = await seal(ticket, existing, credential);
  const now = clock();
  // A management proof never creates a workspace or phone session. A locked
  // workspace remains manageable so a failed R2 erasure can be resumed.
  const [updated] = await db.batch([
    db.prepare(`UPDATE oauth_transactions SET state_hash=?,intent=?,owner_id=?,account_generation=?,
      lifecycle_key=?,lifecycle_generation=?,browser_hash=?,return_to=?,verifier=?,created_at=?,expires_at=?,claim=NULL
      WHERE intent='native-manage' AND ${activeProof} AND ${currentAccount}
      AND NOT EXISTS(SELECT 1 FROM oauth_transactions t WHERE t.owner_id=? AND t.intent=?
        AND t.claim IS NOT NULL AND t.expires_at>?)`)
      .bind(hash, DELETE_INTENT, existing.owner_id, existing.account_generation, existing.lifecycle_key,
        existing.lifecycle_generation, existing.subject_hash, existing.workspace_id, sealed, now, now + APPLE_LIFETIME,
        proof.hash, proof.claim, now, existing.subject_hash, now, ...accountArgs(existing), existing.owner_id, DELETE_INTENT, now),
    db.prepare(`DELETE FROM oauth_transactions WHERE owner_id=? AND provider='apple' AND intent=? AND state_hash<>?
      AND claim IS NULL AND EXISTS(SELECT 1 FROM oauth_transactions t WHERE t.state_hash=?)`)
      .bind(existing.owner_id, DELETE_INTENT, hash, hash),
  ]);
  if (updated.meta.changes !== 1) changed();
  return { ok: true, deletionTicket: ticket, workspaceId: existing.workspace_id,
    accountLabel: existing.email || '•••• ' + existing.workspace_id.slice(-6) };
}

export async function deleteAppleWorkspace(env, body, provider, clock) {
  const { deletionTicket, expectedWorkspaceId, confirmation } = body;
  if (confirmation !== 'DELETE') fail('deletion_confirmation_required', 'Confirm deletion of this workspace.', 409);
  if (typeof deletionTicket !== 'string' || !/^[a-f0-9]{64}$/.test(deletionTicket) ||
      typeof expectedWorkspaceId !== 'string' || !/^[a-f0-9-]{36}$/.test(expectedWorkspaceId)) invalidTicket();
  const db = env.DB, hash = ticketHash(deletionTicket), claim = opaqueToken(), now = clock();
  // Prove the exact subject, generation and workspace again in the same write
  // that consumes the ticket. The claim also serializes management retries.
  const row = await db.prepare(`UPDATE oauth_transactions SET claim=?,expires_at=?
    WHERE provider='apple' AND intent=? AND state_hash=? AND return_to=? AND expires_at>? AND claim IS NULL
      AND EXISTS(SELECT 1 FROM auth_identities i
        JOIN auth_accounts a ON a.owner_id=i.owner_id JOIN workspaces w ON w.owner_id=a.owner_id
        JOIN account_lifecycles l ON l.owner_hash=oauth_transactions.lifecycle_key
        WHERE i.provider='apple' AND i.subject_hash=oauth_transactions.browser_hash
          AND a.origin_method='apple' AND a.owner_id=oauth_transactions.owner_id
          AND a.generation=oauth_transactions.account_generation AND w.id=oauth_transactions.return_to
          AND l.generation=oauth_transactions.lifecycle_generation)
    RETURNING *,return_to AS workspace_id,browser_hash AS subject_hash`)
    .bind(claim, now + APPLE_LIFETIME, DELETE_INTENT, hash, expectedWorkspaceId, now).first();
  if (!row) invalidTicket();
  let revoked = false;
  try {
    await eraseHostedWorkspace(env, {
      ownerId: row.owner_id, workspaceId: row.workspace_id, now: clock,
      lifecycle: { key: row.lifecycle_key, generation: row.lifecycle_generation }, expectedGeneration: row.account_generation,
      beforeCommit: async () => {
        const credential = await unseal(deletionTicket, row);
        // R2 may have outlived the claim. A retry can already have finished
        // erasure and the person may have signed in again. Never revoke that
        // newer consent. Renew the live claim for the bounded Apple request.
        const at = clock();
        const renewed = await db.prepare(`UPDATE oauth_transactions SET expires_at=?
          WHERE provider='apple' AND intent=? AND state_hash=? AND claim=? AND expires_at>?
            AND owner_id=? AND account_generation=? AND lifecycle_generation=? AND return_to=?
            AND ${currentAccount} AND EXISTS(SELECT 1 FROM workspaces WHERE id=? AND deleting_at IS NOT NULL)`)
          .bind(at + APPLE_LIFETIME, DELETE_INTENT, hash, claim, at,
            row.owner_id, row.account_generation, row.lifecycle_generation, row.workspace_id,
            ...accountArgs(row), row.workspace_id).run();
        if (renewed.meta.changes !== 1) invalidTicket();
        revoked = await provider.revoke(env, credential);
      },
    });
    return { ok: true, deleted: true, revoked };
  } catch (error) {
    await db.prepare('DELETE FROM oauth_transactions WHERE state_hash=? AND claim=?').bind(hash, claim).run().catch(() => {});
    if (error instanceof ApplicationError) throw error;
    fail('deletion_pending', 'Deletion is not confirmed. Verify your Apple account again to retry.', 503);
  }
}
