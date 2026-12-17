import { LIMITS, projectAttempt, projectPlan, publicProfile } from './applications.mjs';
import { ApplicationError, fail, profileFields } from './validation.mjs';

// A legacy filename must never make the entire account inaccessible. A name
// is display-only. No caller chooses a storage key or attachment path.
export function displayName(name) {
  if (typeof name !== 'string') return 'career-finder-cv.pdf';
  const clean = name.trim().normalize('NFC');
  return clean.length <= 180 && !clean.startsWith('.') && /\.pdf$/i.test(clean)
    && !/[/\\:\x00-\x1f\x7f-\x9f\u061c\u200e\u200f\u2028-\u202e\u2066-\u2069\ufeff\uD800-\uDFFF]/u.test(clean)
    ? clean : 'career-finder-cv.pdf';
}

const MAX_EXPORT_BYTES = 32 * 1024 * 1024;
const tooLarge = () => fail('export_too_large', 'This account exceeds the maximum size of one records file.', 413);
const invalid = () => fail('export_unavailable', 'The saved records could not be verified for export.', 503);
const jobFields = ['id', 'provider', 'key', 'url', 'title', 'company', 'location', 'country', 'region',
  'site', 'postingId', 'workMode', 'metadataHash'];
const answerFields = ['comments', 'consentStore', 'consentMarketing'];
const scalar = value => value === null || ['string', 'number', 'boolean'].includes(typeof value);

// Reuse the application projections, with a closed list for stored JSON
// fields. Even historical records must not add a storage path, a phone
// credential, a provider proof, document bytes or an authenticated PDF link.
function pick(source, fields) {
  if (!source || typeof source !== 'object' || Array.isArray(source)) invalid();
  const record = {};
  for (const field of fields) {
    const value = source[field];
    if (value === undefined) continue;
    if (!scalar(value) && !(Array.isArray(value) && value.every(scalar))) invalid();
    record[field] = value;
  }
  return record;
}
function resume(value) {
  if (value == null) return null;
  if (value.mime !== 'application/pdf' || !Number.isSafeInteger(value.size) || value.size < 1 ||
      value.size > LIMITS.maxResumeBytes || typeof value.sha256 !== 'string' || !/^[a-f0-9]{64}$/.test(value.sha256)) invalid();
  return { name: displayName(value.name), mime: value.mime, size: value.size, sha256: value.sha256 };
}
const profileKeys = [...profileFields.filter(field => field !== 'resume'), 'revision'];
const profileLists = ['skills', 'targetRoles', 'targetCountries', 'workModes'];
function profile(value) {
  const projected = pick(value, profileKeys);
  for (const field of profileKeys) {
    const item = projected[field];
    if (field === 'revision') {
      if (!Number.isSafeInteger(item) || item < 0) invalid();
    } else if (profileLists.includes(field)) {
      if (!Array.isArray(item) || item.some(word => typeof word !== 'string')) invalid();
    } else if (typeof item !== 'string') invalid();
  }
  return { ...projected, resume: resume(value.resume) };
}

function planRecord(row, attempts) {
  const plan = projectPlan(row, attempts);
  if (plan.items.length > LIMITS.maxSelectedJobs || !/^[0-9a-f]{64}$/.test(plan.digest)) invalid();
  plan.items = plan.items.map(item => ({
    ...pick(item, ['attemptId', 'jobId', 'title', 'company', 'state', 'reason', 'applicationId', 'retryAt',
      'privacyPolicyUrl', 'requirementsRevision']),
    job: pick(item.job, ['id', 'title', 'company', 'url', 'location', 'country']),
    payloadSummary: pick(item.payloadSummary, ['name', 'email', 'phone', 'website', 'linkedin', ...answerFields]),
    resume: resume(item.resume),
  }));
  return plan;
}

function attemptRecord(row) {
  const attempt = projectAttempt(row);
  if (attempt.resumeName) attempt.resumeName = displayName(attempt.resumeName);
  attempt.submittedProfile = profile(attempt.submittedProfile);
  attempt.answers = pick(attempt.answers, answerFields);
  attempt.requirements = pick(attempt.requirements, ['revision', 'reviewedAt', 'expiresAt',
    'hasCustomQuestions', 'requiredFields', 'privacyPolicyUrl']);
  return attempt;
}

function packRecords(workspace, exportedAt, records, docs) {
  const [profiles, jobs, plans, attempts] = records;
  if (profiles.length !== 1 || jobs.length > LIMITS.maxJobs || plans.length > LIMITS.maxPlans ||
    attempts.length > LIMITS.maxAttempts || docs.length > LIMITS.maxResumes) invalid();
  const chunks = [], encoder = new TextEncoder();
  let size = 0;
  const write = text => {
    const bytes = encoder.encode(text);
    size += bytes.byteLength;
    if (size > MAX_EXPORT_BYTES) tooLarge();
    chunks.push(bytes);
  };
  const array = (name, rows, project) => {
    write(',"' + name + '":[');
    for (const [index, row] of rows.entries()) {
      write((index ? ',' : '') + JSON.stringify(project(row)));
      rows[index] = null;
    }
    write(']');
  };
  const saved = profiles[0];
  const start = { ok: true, schemaVersion: 1, workspaceId: workspace, exportedAt,
    profile: profile(publicProfile(JSON.parse(saved.profile_json), saved.revision)) };
  write(JSON.stringify(start).slice(0, -1));
  array('jobs', jobs, row => {
    const job = pick(JSON.parse(row.data_json), jobFields);
    if (typeof job.url !== 'string' || typeof job.title !== 'string') invalid();
    return { ...job, id: row.id };
  });
  array('plans', plans, row => planRecord(row, attempts));
  array('attempts', attempts, attemptRecord);
  write(',"documents":' + JSON.stringify(docs) + ',"includesPDFBytes":false}');
  // All data has been validated before any byte is returned. Stream existing
  // chunks instead of creating an additional full-size string and ArrayBuffer.
  let next = 0;
  return new Response(new ReadableStream({
    pull(controller) {
      if (next === chunks.length) controller.close();
      else controller.enqueue(chunks[next++]);
    },
  }), { headers: {
    'Content-Type': 'application/json; charset=utf-8', 'Content-Disposition': 'attachment; filename="career-finder-records.json"',
    'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer',
  } });
}

export async function exportAppleRecords(scope, documents, describeDocument) {
  const { stmt, workspace, clock } = scope;
  // Guard each D1 read with the same bound, in one consistent snapshot. An
  // oversize workspace returns a typed error, never a truncated export.
  const budget = 'WITH budget AS (SELECT ' +
    '(SELECT length(CAST(profile_json AS BLOB)) FROM workspaces WHERE id=?1) + ' +
    '(SELECT COALESCE(sum(length(CAST(data_json AS BLOB))),0) FROM jobs WHERE workspace_id=?1) + ' +
    '(SELECT COALESCE(sum(length(CAST(items_json AS BLOB))),0) FROM plans WHERE workspace_id=?1) + ' +
    '(SELECT COALESCE(sum(length(CAST(snapshot_json AS BLOB))),0) FROM attempts WHERE workspace_id=?1) AS bytes) ';
  const read = (fields, table, limit) => stmt(budget + 'SELECT ' + fields + ' FROM ' + table +
    ' WHERE workspace_id=?1 AND (SELECT bytes FROM budget)<=?2 ORDER BY created_at,id LIMIT ' + (limit + 1),
  workspace, MAX_EXPORT_BYTES);
  const [bounds, files, ...records] = await scope.batch(stmt(budget + 'SELECT bytes FROM budget', workspace), documents,
    stmt('SELECT profile_json,revision FROM workspaces WHERE id=? AND length(CAST(profile_json AS BLOB))<=?',
      workspace, MAX_EXPORT_BYTES),
    read('id,data_json', 'jobs', LIMITS.maxJobs),
    read('id,digest,profile_revision,created_at,expires_at,stopped,approved_at,approval_generation,items_json',
      'plans', LIMITS.maxPlans),
    read('id,plan_id,job_id,state,snapshot_json,created_at,dispatched_at,confirmed_at,application_id,response_hash,' +
      'error_code,error_message,retry_at,dispatch_count,mode', 'attempts', LIMITS.maxAttempts));
  if (bounds.results[0]?.bytes > MAX_EXPORT_BYTES) tooLarge();
  let response;
  try {
    response = packRecords(workspace, new Date(clock()).toISOString(),
      records.map(record => record.results), files.results.map(describeDocument));
  } catch (error) {
    if (error instanceof ApplicationError) throw error;
    invalid();
  }
  await scope.check();
  return response;
}
