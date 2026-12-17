package org.example.careerfinder

import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import java.time.Instant

/** Public search data only. This is intentionally separate from the 200-row display cache. */
data class FrozenCurrentSearch(
    val filters: DiscoveryFilters,
    val generatedAt: String,
    val jobs: List<DiscoveredJob>,
    val totalMatches: Int,
    val duplicateResults: Int,
    val searchGeneration: Long = -1
)

data class CurrentSearchSelection(
    val eligible: List<DiscoveredJob>,
    val tracked: Int,
    val uncertain: Int,
    val stale: Int,
    val unsupported: Int
)

/** Transient consent context; the server owns every prepared review and receipt. */
data class CurrentSearchRun(
    val id: String = java.util.UUID.randomUUID().toString(),
    val frozen: FrozenCurrentSearch,
    val selection: CurrentSearchSelection,
    val privateScope: String,
    val connection: Connection,
    val profile: ProfileDraft,
    val reviewGeneration: Long,
    val nextIndex: Int = 0,
    val batchPlanId: String? = null,
    val batchEnd: Int = 0,
    val paused: Boolean = false,
    val preparedPlanIds: Set<String> = emptySet()
)

/** Exact server counts, since recoverablePlans is deliberately limited to 20 rows. */
data class WorkspaceUsage(val jobs: Int, val plans: Int, val attempts: Int, val remainingServiceAttempts: Int) {
    init {
        require(jobs in 0..200 && plans in 0..100 && attempts in 0..500 && remainingServiceAttempts in 0..500)
    }
    companion object {
        fun fromJson(value: org.json.JSONObject): WorkspaceUsage {
            fun count(key: String, max: Int): Int {
                val raw = value.opt(key)
                require(raw is Number && raw.toDouble().isFinite() && raw.toDouble() == raw.toInt().toDouble() &&
                    raw.toInt() in 0..max) { "Workspace capacity could not be verified. Refresh before preparing reviews." }
                return raw.toInt()
            }
            return WorkspaceUsage(count("jobs", 200), count("plans", 100), count("attempts", 500),
                count("remainingServiceAttempts", 500))
        }
    }
}

data class CurrentSearchCapacity(
    val requiredJobs: Int, val availableJobs: Int,
    val requiredPlans: Int, val availablePlans: Int,
    val requiredAttempts: Int, val availableAttempts: Int,
    val requiredGlobalAttempts: Int, val availableGlobalAttempts: Int
) {
    val enough: Boolean get() = requiredJobs <= availableJobs && requiredPlans <= availablePlans &&
        requiredAttempts <= availableAttempts && requiredGlobalAttempts <= availableGlobalAttempts
}

/** All pages must refer to the same board snapshot; a partial fetch never becomes consent. */
object CurrentSearchAutoApply {
    private const val MAX_RESULTS = 2_000
    private const val MAX_PAGES = 40
    private const val PAGE_SIZE = 50

    private fun sourceVersion(page: DiscoveryPage) = page.sources.map { source ->
        listOf(source.id, (source.status in setOf("stale", "unavailable")).toString(), source.checkedAt.orEmpty(), source.availableCount.toString(),
            source.matchedCount.toString(), source.limited.toString(), source.error.orEmpty())
    }

    suspend fun freeze(filters: DiscoveryFilters, displayed: DiscoveryPage? = null,
        fetch: suspend (String?) -> DiscoveryPage): FrozenCurrentSearch {
        suspend fun read(cursor: String?): DiscoveryPage {
            var retries = 0
            while (true) {
                try { return fetch(cursor) }
                catch (error: DiscoveryFailure) {
                    if (error.status != 429 || retries++ >= 2) throw error
                    delay((error.retryAfterSeconds ?: 60).coerceIn(1, 65) * 1_000L)
                    currentCoroutineContext().ensureActive()
                }
            }
        }
        val first = read(null)
        require(first.status == "complete" && !first.limited && first.sources.all {
            it.status in setOf("fresh", "cached") && !it.limited && it.error == null
        }) { "This search is incomplete. Retry it before reviewing applications." }
        require(first.totalMatches in 0..MAX_RESULTS && first.jobs.size <= PAGE_SIZE) {
            "This search exceeds the results that can be verified. Narrow it and search again."
        }
        val referenceVersion = sourceVersion(first)
        require(displayed == null || displayed.totalMatches == first.totalMatches &&
            displayed.status == first.status && sourceVersion(displayed) == referenceVersion) {
            "These search results changed. Search again before reviewing applications."
        }
        val ids = HashSet<String>()
        val rowsByID = HashMap<String, DiscoveredJob>()
        val identities = LinkedHashMap<String, DiscoveredJob>()
        val cursors = HashSet<String>()
        var duplicateResults = 0
        var rows = 0
        var pages = 0
        var page = first
        while (true) {
            currentCoroutineContext().ensureActive()
            require(page.status == first.status && page.limited == first.limited &&
                page.totalMatches == first.totalMatches && sourceVersion(page) == referenceVersion &&
                page.jobs.size <= PAGE_SIZE && (page.jobs.isNotEmpty() || page.nextCursor == null)) {
                "This search changed while checking all results. Search again before reviewing applications."
            }
            for (job in page.jobs) {
                require(ids.add(job.id)) {
                    "This search returned a repeated result. Search again before reviewing applications."
                }
                rowsByID[job.id] = job
                val identity = BoundaryPolicy.jobIdentity(job.url)
                if (identities.putIfAbsent(identity, job) != null) duplicateResults++
            }
            rows += page.jobs.size
            require(rows <= MAX_RESULTS && rows <= first.totalMatches) {
                "This search returned too many results. Narrow it and search again."
            }
            val cursor = page.nextCursor ?: break
            require(cursors.add(cursor) && ++pages < MAX_PAGES) {
                "This search could not be completed safely. Search again before reviewing applications."
            }
            page = read(cursor)
        }
        require(rows == first.totalMatches) {
            "This search returned fewer results than reported. Search again before reviewing applications."
        }
        require(displayed == null || displayed.jobs.all { shown ->
            rowsByID[shown.id]?.copy(autoApplySupported = false) == shown.copy(autoApplySupported = false)
        }) { "These search results changed. Search again before reviewing applications." }
        return FrozenCurrentSearch(filters.cleaned(), first.generatedAt, identities.values.toList(), rows, duplicateResults)
    }

    fun select(frozen: FrozenCurrentSearch, state: CareerUiState): CurrentSearchSelection {
        val tracked = HashSet<String>()
        val uncertain = HashSet<String>()
        state.applicationRecords.values.filter(ApplicationRecordBundle::appliedElsewhere).forEach { tracked.add(it.identity) }
        state.jobs.filter { it.id in state.manualApplied }.forEach { tracked.add(BoundaryPolicy.jobIdentity(it.url)) }
        // The service returns only the newest 20 recoverable plans. A missing ID
        // proves expiry/stoppage only when that authenticated list is below its cap.
        val completeReviewList = state.connection != null && state.workspaceUsage?.attempts == state.receipts.size &&
            state.recoverablePlans.size < 20
        val knownPlans = state.recoverablePlans.associateBy(ReviewPlan::id)
        val now = Instant.now()
        fun provenExpired(plan: ReviewPlan): Boolean = runCatching { !Instant.parse(plan.expiresAt).isAfter(now) }.getOrDefault(false)
        for (receipt in state.receipts) {
            require(receipt.url.isNotBlank()) { "Refresh application receipts before checking this search." }
            val identity = BoundaryPolicy.jobIdentity(receipt.url)
            when (receipt.state) {
                "uncertain" -> uncertain.add(identity)
                "confirmed", "dispatching", "rate_limited" -> tracked.add(identity)
                "ready" -> {
                    val plan = knownPlans[receipt.planId] ?: state.plan?.takeIf { it.id == receipt.planId }
                    if (receipt.planId.isBlank() || receipt.planId in state.activePlans ||
                        (plan != null && !provenExpired(plan)) || (plan == null && !completeReviewList)) tracked.add(identity)
                }
            }
        }
        // Imported receipts are not part of the current workspace's complete review list.
        for (receipt in state.importedReceipts) {
            require(receipt.url.isNotBlank()) { "Refresh application receipts before checking this search." }
            val identity = BoundaryPolicy.jobIdentity(receipt.url)
            when (receipt.state) {
                "uncertain" -> uncertain.add(identity)
                "confirmed", "dispatching", "rate_limited", "ready" -> tracked.add(identity)
            }
        }
        state.recoverablePlans.forEach { plan ->
            if (!provenExpired(plan)) plan.items.filter { it.state == "ready" || it.state == "rate_limited" }.forEach { item ->
                tracked.add(BoundaryPolicy.jobIdentity(item.url))
            }
        }
        val eligible = ArrayList<DiscoveredJob>()
        var trackedCount = 0
        var uncertainCount = 0
        var staleCount = 0
        var unsupportedCount = 0
        for (job in frozen.jobs) {
            val identity = BoundaryPolicy.jobIdentity(job.url)
            when {
                identity in uncertain -> uncertainCount++
                identity in tracked -> trackedCount++
                job.stale -> staleCount++
                !(state.liveEnabled || state.testService) || !job.autoApplySupported -> unsupportedCount++
                else -> eligible.add(job)
            }
        }
        return CurrentSearchSelection(eligible, trackedCount, uncertainCount, staleCount, unsupportedCount)
    }

    fun capacity(eligible: List<DiscoveredJob>, state: CareerUiState, usage: WorkspaceUsage): CurrentSearchCapacity {
        val saved = state.jobs.filterNot(Opportunity::localOnly).map { BoundaryPolicy.jobIdentity(it.url) }.toSet()
        val newJobs = eligible.count { BoundaryPolicy.jobIdentity(it.url) !in saved }
        val plans = (eligible.size + 19) / 20
        return CurrentSearchCapacity(newJobs, 200 - usage.jobs, plans, 100 - usage.plans,
            eligible.size, 500 - usage.attempts, eligible.size, usage.remainingServiceAttempts)
    }
}
