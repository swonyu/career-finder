# Hosted phone application service

[The application handler](applications.mjs#L118-L145) serves `/api/account` and its subroutes, `/api/phone/*`, `/api/apply/*` and `/api/health` on the configured HTTPS origin. It returns a JSON response for most requests, a file for downloads or `null` for unrelated paths. It requires `DB` (D1) and `BUCKET` (R2). See the [Drizzle schema](../db/schema.ts) and [numbered migrations](../drizzle).

[Discovery](discovery.mjs) handles `/api/discovery/*` separately. It uses D1 for rate limits and, in the legacy board tests, public snapshots and refresh leases. It reads no account, bearer token, cookie, applicant profile or private PDF. See the [public defaults and board contract](discovery-contract.json) and [synthetic board response](../tests/fixtures/discovery-search-v1.json).

The [SQLite companion](../../companion/README.md) runs independently. In the hosted API, `mode: "local"` identifies the non-test contract and `hosting: "managed-https"` identifies the hosting setup. There is no runtime test switch or configurable provider host. An empty `CAREER_CONNECTORS_JSON` keeps `liveEnabled` false. [Lever connectors](provider.mjs) refer to authorized keys by server-side secret name. Phones and exports never receive those keys. Reviewed posting requirements must be current and expire within seven days of review.

## Authentication and account API

[Browser identity](identity.mjs#L53-L80) comes from a Career Finder session for Google or LinkedIn, or from Sites when there is no session cookie. An invalid or expired cookie fails with HTTP 401. Only Sites may supply `oai-authenticated-user-id` and `oai-authenticated-user-email`. Verify that the deployed site strips caller-supplied identity headers. Never put a platform bypass credential in a phone app.

Browser changes require the exact service `Origin` and an `application/json` body. Read the current account first. The following [account routes](applications.mjs#L207-L289) check that a request still targets the account or workspace shown on screen. On HTTP 409 with `account_changed` or `workspace_changed`, reload and check the intended target before continuing.

| Route | What to send and expect |
| --- | --- |
| `GET /api/account` | Returns `accountId`, `workspaceId`, `email`, `confirmedEmail`, `emailUpdateRequired`, `createdAt`, `deleting`, `profile`, `sessions`, `documents`, `limits` and `usage`. Before creation, `workspaceId` is null. Reading creates no workspace. |
| `POST /api/account/pairing` | Send `expectedAccountId`. HTTP 201 returns `pairingCode`, `expiresAt`, `serverTime`, `workspaceId` and `origin`. A new code invalidates the unused previous code. |
| `POST /api/account/sessions/revoke` | Send `expectedWorkspaceId` and `sessionId`. Revocation leaves saved records intact. |
| `POST /api/account/uploads/recover` | Send `expectedWorkspaceId`. Check `recovered`, `retryRequired` and `message` for failed uploads and expired claims. |
| `POST /api/account/resumes/remove` | Send `expectedWorkspaceId` and `sha256`. A CV still in use returns HTTP 409 with `resume_in_use`. |
| `GET /api/account/export` | Supply one `expectedWorkspaceId` query parameter. Records include application profile and answer snapshots, PDF metadata and download paths. `includesPDFBytes` is false. |
| `GET /api/account/resumes/{sha256}` | Use the document’s `downloadPath`, including its `expectedWorkspaceId` query parameter. Only a ready document in an active workspace can be downloaded. |
| `DELETE /api/account` | Requires `expectedWorkspaceId` and `confirmation` set to `"DELETE"`. The service returns `deleted: true` only after successful removal. |

For an account with no workspace, export uses `expectedAccountId` alone. Deleting that account’s connection data requires the matching `expectedAccountId`, a null `expectedWorkspaceId` and the same confirmation. See the [Account panel](../app/account/AccountPanel.tsx) for both paths.

Sessions include `id`, `createdAt` and `expiresAt`. Documents include `sha256`, `name`, `size`, `createdAt`, `state`, `removable`, an optional `retentionReason` and `downloadPath`. States include `uploading`, `ready`, `failed` and `deleting`. Usage tracks `storedResumes`, `storedResumeBytes`, `jobs`, `plans` and `attempts`. The [limits](applications.mjs#L9) apply across clients.

### Browser and native clients

The [browser phone view](applications.mjs#L372-L411) uses the same browser identity. `POST /api/phone/workspace` with `expectedAccountId` explicitly opens or creates a workspace. Subsequent profile, job and review changes include `expectedWorkspaceId`. Profile writes also need `expectedRevision`.

Native clients exchange a single-use, five-minute pairing code at [`POST /api/apply/session`](applications.mjs#L413-L429). The resulting 256-bit bearer token expires after 30 days. Only its SHA-256 hash is stored in the native session table. A native token cannot authenticate the browser routes.

Automatic applications require the email confirmed for the workspace. This check establishes control of the account and says nothing about legal identity. Pairing or explicitly opening the browser workspace with a changed, nonempty account email updates the confirmation, advances the profile revision and invalidates old reviews. The saved profile email and local draft stay unchanged.

### Recover a missing response

With `X-Career-Read-Version: 2`, a write can succeed even if the updated view fails to load. Check `operation.acknowledged`, `read` and `readError` separately. When the server acknowledges the action but returns a read error, refresh the workspace before doing anything else. The [browser client](../app/phone/api.ts#L116-L146) follows signed cursors and can retry a changed or expired GET snapshot once. It never replays a POST or PUT to recover the view. The [server tests](../tests/read-transport.mjs) cover this case.

## Durable PDFs and interrupted upload recovery

The service stores PDFs up to 5 MiB in private R2 objects. D1 stores metadata and immutable references to those objects. Each upload reserves quota and an opaque random object key in D1 before it writes R2. A durable claim has a one-minute lease. Every R2 PDF write uses conditional-create semantics.

Retries or deliberate account recovery can replace an expired claim. Recovery verifies a completed object's length and SHA-256 before copying it under a fresh claim. A missing/incomplete object is fenced and marked for a new phone save. Original phone/PDF access is not needed to delete the account or recover already-written bytes. Recovery never attaches a document to a profile automatically.

The service overwrites each retired object with a **zero-byte tombstone**. This empty marker keeps the random object key occupied so a delayed upload cannot restore a deleted CV. The marker outlives the document and holds no PDF bytes, account ID, email, filename or résumé fingerprint.

Deletion locks new activity, fences every reserved upload key, verifies the empty markers, then transactionally removes workspace records, snapshots, phone sessions and owner-linked security counters. An active provider dispatch returns 409 until it finishes or its durable lease expires into uncertainty. A failed R2/D1 deletion returns an error, retains the deletion lock, and can be retried. It never returns `deleted:true` after a partial failure. Provider-held applications, phone-local data and managed infrastructure backups are outside this erasure operation. Removing a profile's current CV alone does not erase earlier immutable snapshots. Deleting a workspace also removes its duplicate checks against earlier submissions. Review existing applications before starting fresh.

## Approval and bounded continuation

The capability `dispatchContinuation: "client"` lets a native client continue an approved plan with `POST /api/apply/advance` and its `planId`. Use a fresh `activePlanIds` list from the server, send one request at a time and refresh the workspace afterward. Local selection cannot authorize an application. Never call `/submit` automatically. Legacy companion clients keep polling read-only when this capability is absent.

[Preparation](applications.mjs#L505-L508) stores the review digest with the plan. [Approval](applications.mjs#L510-L536) checks that digest. When the service records a new approval, it updates the approval timestamp, increments `approval_generation` and returns HTTP 202. [Advancing the plan](applications.mjs#L553-L591) processes at most one eligible attempt. The service first checks the posting and PDF, then records a 45-second claim in D1. Conditional writes and [unique indexes](../drizzle/0000_busy_plazm.sql#L29-L30) guard against duplicate claims across workers and workspaces.

The [adapter](provider.mjs#L60-L83) allows five seconds for the posting check and up to eight seconds for the provider POST. The operation targets 15 seconds, with storage latency affecting elapsed time. A `confirmed` receipt includes the application ID returned by the provider. Check `evidenceMode` to distinguish a test receipt from live delivery. Expired dispatch claims become `uncertain`. Check the existing application before considering a retry. The service never automatically resends uncertain attempts.

Account and application GET routes do not perform recovery or dispatch writes. Discovery GET requests can update separate public caches, rate counters and provider pause times.

Each plan retains its first approval and latest explicit approval timestamp. A 429 retry requires a later approval generation **and** an explicit approval timestamp at or after that attempt's cooldown. Reapproving other ready jobs during a cooldown cannot preauthorize its future retry. Stop and profile changes are checked atomically at claim time. Guarded review replacement refuses any approved/dispatched review.

## Bounded free preview

Each workspace allows five retained PDFs totaling 25 MiB, 200 opportunities, 100 reviews, 500 attempts, ten active phone sessions and twenty selected jobs per review. A file has at most twenty recoverable upload claims. Global application safeguards cap active accounts at 250, reserved PDF storage at 4 GiB, and attempts at 10,000. Quotas use conditional database mutations and are checked before object uploads. Hitting a limit preserves current records and does not enable a paid plan. Hosting providers may impose stricter limits. Availability can vary.

## Public employer-board discovery

General employer-board search is disabled in the public build while source display rights are under review. The default handler returns an empty catalog from `GET /api/discovery/sources` and HTTP 503 with `source_rights_limited` from `GET /api/discovery/search`. Users can still save job links manually.

The [Saudi CV feed](discovery.mjs#L126-L166) at `GET /api/discovery/saudi-cv` accepts up to six `title` parameters, each up to 120 characters. Only approved terms can reach Headcount Labs. Keep `CAREER_HEADCOUNT_API_KEY` in the service environment and follow the provider’s access and attribution terms.

A valid request without the server key returns HTTP 200 with `status: "unconfigured"` and no jobs. For `status: "complete"`, check `limited` before reporting coverage. A provider pause can return HTTP 429 with `headcount_rate_limited` and `Retry-After`. See the [fixture responses](../tests/rights-scoped-discovery.mjs).

### Synthetic discovery checks

Only the legacy test adapter exposes a starter catalog and general board search. The tests exercise the [Lever](https://github.com/lever/postings-api) and [Greenhouse](https://developers.greenhouse.io/job-board.html) adapter contracts using generated responses. The following limits describe that test path.

Keyword matching requires every entered word in the title, employer label or available summary. Location filtering uses the employer’s location text. Arabic and English names are interchangeable for Riyadh, Jeddah, Dammam, Khobar and Saudi Arabia. Results display the employer’s original wording. `country` is a recognized provider-supplied ISO alpha-2 code or `null`. The service never infers a country from Greenhouse location text. `remote` is `true` only for explicit provider remote data or a remote/home-based location label, `false` for explicit on-site/hybrid evidence, and otherwise `null`. A remote label does not establish geographic work eligibility. Publication and update timestamps stay distinct. Missing dates remain null. Greenhouse's public list has no description by default, so its summary may be empty.

Each response contains at most 50 jobs, fairly interleaved across selected sources. A cursor binds the filters to the source snapshot. A refresh invalidates it with `409 discovery_changed`. Clients must explicitly restart instead of combining different snapshots. Each source independently reports fresh/cached/stale/unavailable state, original observation time, counts, caps and errors. A failed source never becomes a successful empty board. A successful empty board remains distinguishable from an unavailable one.

Successful board snapshots are fresh for ten minutes and can be shown for at most twenty-four hours with a stale label after refresh failure. 404/410 clears all old postings for that board. Provider Retry-After is honored. Later requests remove expired cache entries and old rate counters. Refreshes run on demand. D1 leases prevent competing workers from overwriting newer results and survive a restart.

Each source allows 500 jobs and 512 KiB of serialized metadata. Each provider response can use up to 4 MiB. Fetching and reading the response must finish within five seconds, with a ten-second deadline for the source. At most 128 source rows are allowed, with a separate 96-row custom-source cap reserving catalog capacity. Requests are limited to 120/minute globally, 60/minute for searches including custom sources, and 20/minute per keyed client address. A missing address uses one shared six-request bucket. Outbound provider GETs are capped at 60/minute globally and 30/minute for custom sources, preserving catalog fetch capacity. Each client may initiate eight board refreshes/minute. Conditional SQL updates enforce quotas across processes.

Search words and location text are not saved in D1, linked to accounts or sent to employers. As GET parameters, they remain visible to the hosting request path and any ordinary platform HTTP logs. The application stores no raw IP address. It uses a keyed hash that rotates daily. Later requests remove counters older than ten minutes. These public-service counters are independent of account records. The shared cache holds public provider metadata only. Discovery never reads or copies an applicant profile, email, CV, token or saved opportunity into it.

Saving a discovered opportunity is a separate explicit authenticated call to the existing `/api/apply/jobs` endpoint. It does not approve or submit. The adapter rechecks Lever jobs on save. Greenhouse jobs remain manual links. Live Auto Apply stays disabled without the existing employer-authorized connector and current reviewed requirements.

## Executed checks

From `web` with Node.js 22.13 or newer, install dependencies with `npm ci`. These checks use synthetic data and provider responses. The hosted tests use Miniflare and workerd on loopback.

```sh
node tests/hosted-applications.mjs
node tests/hosted-phone.mjs
node tests/read-transport.mjs
node tests/phone-api.mjs
node tests/rights-scoped-discovery.mjs
node tests/hosted-discovery.mjs
```

- [Hosted applications](../tests/hosted-applications.mjs) runs migrations and tests D1 constraints, transactions, concurrent updates, full-size R2 PDFs, conditional writes, recovery, erasure and multipart requests. A successful run writes its groups and source hashes to `tests/hosted-verification.json`. [Hosted phone](../tests/hosted-phone.mjs) checks browser identity and workspace changes.
- [Read transport](../tests/read-transport.mjs) and [phone API](../tests/phone-api.mjs) cover failed reads after successful writes and receipt recovery.
- [Public discovery](../tests/rights-scoped-discovery.mjs) checks source restrictions and the Saudi feed. [Hosted discovery](../tests/hosted-discovery.mjs) uses the legacy test adapter for board cache, lease and quota checks. It also runs the bundled public handler inside workerd to verify that general board search remains disabled.

`npm test` includes these checks. They leave deployed HTTPS, identity headers, native devices, live provider acceptance and third-party display permissions unverified. [`GET /api/health`](applications.mjs#L142-L146) checks D1 and issues an R2 `head` request without returning account, bucket or key identifiers.
