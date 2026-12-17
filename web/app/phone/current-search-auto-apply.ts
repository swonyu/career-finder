import { discoveryPageSchema, jobIdentity, workspaceUsageSchema, type ApplicationRecord, type DiscoveryPage, type Filters, type Job, type Plan, type Workspace } from "./model";

export type SearchJob = DiscoveryPage["jobs"][number];
export type FrozenSearch = {
  filters: Filters;
  generatedAt: string;
  status: DiscoveryPage["status"];
  limited: boolean;
  totalMatches: number;
  sources: DiscoveryPage["sources"];
  jobs: SearchJob[];
  duplicateResults: number;
};
export type SearchSelection = {
  eligible: SearchJob[];
  stale: number;
  unavailable: number;
  alreadyTracked: number;
  uncertain: number;
  expiredReviews: number;
  dispositions: Array<{ job: SearchJob; kind: "eligible" | "expired" | "stale" | "unavailable" | "tracked" | "uncertain" }>;
};
export type SearchCapacity = {
  requiredJobs: number;
  availableJobs: number;
  requiredPlans: number;
  availablePlans: number;
  requiredAttempts: number;
  availableAttempts: number;
  availableServiceAttempts: number;
  enough: boolean;
};

const MAX_RESULTS = 2_000; // Four boards with at most 500 retained jobs each.
const PLAN_SIZE = 20;
const MAX_JOBS = 200, MAX_PLANS = 100, MAX_ATTEMPTS = 500;

function sourceVersion(page: DiscoveryPage): string {
  // Fresh can become cached with time. Stale and unavailable change what is
  // safe to review; checked timestamps and counts identify the returned set.
  return JSON.stringify(page.sources.map(source => [source.id, source.checkedAt, source.matchedCount,
    source.limited, source.status === "stale", source.status === "unavailable", source.error?.code ?? null]));
}

/** Follow the existing cursor snapshot. A changed board fails before a review exists. */
export async function freezeCurrentSearch(
  first: DiscoveryPage,
  filters: Filters,
  fetchPage: (cursor: string) => Promise<DiscoveryPage>,
  assertCurrent: () => void = () => {},
  onProgress: (checked: number, total: number) => void = () => {},
  displayed: DiscoveryPage | null = null,
): Promise<FrozenSearch> {
  first = discoveryPageSchema.parse(first);
  const version = sourceVersion(first), jobs = new Map<string, SearchJob>(), seenJobIds = new Set<string>();
  if (displayed && (displayed.totalMatches !== first.totalMatches || sourceVersion(displayed) !== version ||
      displayed.status !== first.status || displayed.limited !== first.limited)) {
    throw Error("The current search changed while checking all results. Search again before reviewing applications.");
  }
  const displayedById = new Map(displayed?.jobs.map(job => [job.id, job]));
  const postingFields = ["url", "title", "company", "location", "country", "remote", "summary", "sourceName", "checkedAt", "stale"] as const;
  let duplicateResults = 0, rawCount = 0, cursor = first.nextCursor, pages = 0;
  const add = (page: DiscoveryPage) => {
    for (const job of page.jobs) {
      if (seenJobIds.has(job.id)) throw Error("The current search changed while checking all results. Search again before reviewing applications.");
      seenJobIds.add(job.id);
      const identity = jobIdentity(job.url);
      const shown = displayedById.get(job.id);
      if (shown && postingFields.some(field => shown[field] !== job[field])) {
        throw Error("The current search changed while checking all results. Search again before reviewing applications.");
      }
      displayedById.delete(job.id);
      const saved = jobs.get(identity);
      if (saved) {
        duplicateResults++;
        saved.stale ||= job.stale;
        saved.autoApplySupported = saved.autoApplySupported === true && job.autoApplySupported === true
          && saved.title === job.title && saved.company === job.company
          && saved.location === job.location && saved.country === job.country;
      } else jobs.set(identity, { ...job });
      rawCount++;
    }
  };
  add(first);
  onProgress(jobs.size, first.totalMatches);
  const seen = new Set<string>();
  while (cursor) {
    assertCurrent();
    if (seen.has(cursor) || ++pages > MAX_RESULTS / 50) throw Error("The current search could not be completed safely. Search again before reviewing applications.");
    seen.add(cursor);
    const page = discoveryPageSchema.parse(await fetchPage(cursor));
    assertCurrent();
    if (page.totalMatches !== first.totalMatches || sourceVersion(page) !== version || page.status !== first.status || page.limited !== first.limited ||
        !page.jobs.length || rawCount + page.jobs.length > MAX_RESULTS) {
      throw Error("The current search changed while checking all results. Search again before reviewing applications.");
    }
    add(page); cursor = page.nextCursor; onProgress(jobs.size, first.totalMatches);
  }
  assertCurrent();
  if (rawCount !== first.totalMatches || displayedById.size > 0) {
    throw Error("The current search could not be completed safely. Search again before reviewing applications.");
  }
  return { filters: { ...filters, sources: [...filters.sources] }, generatedAt: first.generatedAt,
    status: first.status, limited: first.limited, totalMatches: first.totalMatches,
    sources: first.sources.map(source => ({ ...source })), jobs: [...jobs.values()],
    duplicateResults };
}

export function selectCurrentSearchJobs(
  frozen: FrozenSearch,
  records: ApplicationRecord[],
  workspace: Workspace | null,
  now = Date.now(),
): SearchSelection {
  const tracked = new Set(records.filter(record => record.appliedElsewhere).map(record => record.identity));
  const previous = new Map<string, "expired" | "tracked" | "uncertain">();
  const plans = new Map(workspace?.recoverablePlans.map(plan => [plan.id, plan]) ?? []);
  const activePlanIds = new Set(workspace?.activePlanIds ?? []);
  const reviewsMayBeOmitted = plans.size >= 20;
  const liveDisabled = workspace?.capabilities?.liveEnabled === false;
  const priority = { expired: 0, tracked: 1, uncertain: 2 };
  for (const attempt of workspace?.attempts ?? []) {
    const plan = plans.get(attempt.planId);
    const pendingReview = activePlanIds.has(attempt.planId)
      || (plan ? !plan.stopped && Date.parse(plan.expiresAt) > now : reviewsMayBeOmitted);
    const kind = attempt.state === "uncertain" ? "uncertain"
      : ["confirmed", "dispatching", "rate_limited"].includes(attempt.state) ? "tracked"
        : attempt.state === "ready" && pendingReview ? "tracked"
          : attempt.state === "ready" ? "expired" : null;
    if (!kind) continue;
    const identity = jobIdentity(attempt.url), earlier = previous.get(identity);
    if (!earlier || priority[kind] > priority[earlier]) previous.set(identity, kind);
  }
  const selection: SearchSelection = { eligible: [], stale: 0, unavailable: 0, alreadyTracked: 0, uncertain: 0, expiredReviews: 0, dispositions: [] };
  for (const job of frozen.jobs) {
    const identity = jobIdentity(job.url), prior = previous.get(identity);
    const kind = prior === "uncertain" ? "uncertain"
      : tracked.has(identity) || prior === "tracked" ? "tracked"
        : job.stale ? "stale"
          : liveDisabled || job.autoApplySupported !== true ? "unavailable"
            : prior === "expired" ? "expired" : "eligible";
    selection.dispositions.push({ job, kind });
    if (kind === "uncertain") selection.uncertain++;
    else if (kind === "tracked") selection.alreadyTracked++;
    else if (kind === "stale") selection.stale++;
    else if (kind === "unavailable") selection.unavailable++;
    else { selection.eligible.push(job); if (kind === "expired") selection.expiredReviews++; }
  }
  return selection;
}

export function currentSearchCapacity(eligible: SearchJob[], workspace: Workspace): SearchCapacity | null {
  const parsed = workspaceUsageSchema.safeParse(workspace.workspaceUsage);
  if (!parsed.success) return null;
  const usage = parsed.data;
  if (usage.jobs < workspace.jobs.length || usage.plans < workspace.recoverablePlans.length || usage.attempts < workspace.attempts.length) return null;
  const saved = new Set(workspace.jobs.map(job => jobIdentity(job.url)));
  const requiredJobs = eligible.filter(job => !saved.has(jobIdentity(job.url))).length;
  const availableJobs = Math.max(0, MAX_JOBS - usage.jobs);
  const requiredPlans = Math.ceil(eligible.length / PLAN_SIZE);
  const availablePlans = Math.max(0, MAX_PLANS - usage.plans);
  const requiredAttempts = eligible.length;
  const availableAttempts = Math.max(0, MAX_ATTEMPTS - usage.attempts);
  const availableServiceAttempts = usage.remainingServiceAttempts;
  return { requiredJobs, availableJobs, requiredPlans, availablePlans, requiredAttempts, availableAttempts, availableServiceAttempts,
    enough: requiredJobs <= availableJobs && requiredPlans <= availablePlans && requiredAttempts <= availableAttempts && requiredAttempts <= availableServiceAttempts };
}

export function currentSearchChunks<T>(items: T[]): T[][] {
  const chunks: T[][] = [];
  for (let index = 0; index < items.length; index += PLAN_SIZE) chunks.push(items.slice(index, index + PLAN_SIZE));
  return chunks;
}

/** Every job is resolved before the first immutable review is prepared. */
export async function prepareCurrentSearchChunks(
  eligible: SearchJob[],
  actions: {
    saveJob(job: SearchJob): Promise<Job>;
    prepareChunk(jobs: Job[]): Promise<Plan>;
    onSaved?(count: number, total: number): void;
    onPrepared?(plan: Plan): void;
    assertCurrent(): void;
  },
): Promise<{ jobs: Job[]; plans: Plan[] }> {
  const jobs: Job[] = [], plans: Plan[] = [];
  for (const job of eligible) {
    actions.assertCurrent();
    jobs.push(await actions.saveJob(job));
    actions.assertCurrent();
    actions.onSaved?.(jobs.length, eligible.length);
  }
  for (const chunk of currentSearchChunks(jobs)) {
    actions.assertCurrent();
    const plan = await actions.prepareChunk(chunk);
    actions.assertCurrent();
    plans.push(plan); actions.onPrepared?.(plan);
  }
  return { jobs, plans };
}
