package org.example.careerfinder

import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant

class CurrentSearchAutoApplyTest {
    private val filters = DiscoveryFilters(query = "engineer", sources = listOf("greenhouse:example"))
    private val source = DiscoverySourceStatus("greenhouse:example", "Example", "greenhouse",
        "https://job-boards.greenhouse.io/example", "fresh", "2026-12-02T12:00:00Z", 120, 120, false, null)
    private fun job(number: Int, url: String = "https://job-boards.greenhouse.io/example/jobs/$number") =
        DiscoveredJob("greenhouse:example:$number", source.id, source.name, source.provider,
            "Engineer $number", "Example", url, "Riyadh", "SA", false, "", null, null,
            "2026-12-02T12:00:00Z", false, true)
    private fun page(jobs: List<DiscoveredJob>, cursor: String?, total: Int, source: DiscoverySourceStatus = this.source) =
        DiscoveryPage("2026-12-02T12:00:01Z", "complete", jobs, listOf(source), cursor, total, false, "")

    @Test fun traversesEveryPageBeyondDisplayLimitAndCountsDuplicateIdentity() = runBlocking {
        val jobs = (1..251).map(::job)
        val cursors = mutableListOf<String?>()
        val frozen = CurrentSearchAutoApply.freeze(filters) { cursor ->
            cursors += cursor
            val offset = cursor?.toInt() ?: 0
            val slice = jobs.drop(offset).take(50).let { if (offset == 50) it.mapIndexed { index, value ->
                if (index == 0) value.copy(url = jobs.first().url) else value } else it }
            page(slice, (offset + 50).takeIf { it < jobs.size }?.toString(), jobs.size)
        }
        assertEquals(listOf(null, "50", "100", "150", "200", "250"), cursors)
        assertEquals(251, frozen.totalMatches)
        assertEquals(250, frozen.jobs.size)
        assertEquals(1, frozen.duplicateResults)
    }

    @Test fun changedBoardOrMissingCursorPageFailsBeforeConsent() = runBlocking {
        val first = page(listOf(job(1)), "next", 2)
        try {
            CurrentSearchAutoApply.freeze(filters) { cursor ->
                if (cursor == null) first else page(listOf(job(2)), null, 2,
                    source.copy(checkedAt = "2026-12-02T12:01:00Z"))
            }
            fail("A changed board snapshot was accepted")
        } catch (_: IllegalArgumentException) { }
        try {
            CurrentSearchAutoApply.freeze(filters) { cursor ->
                if (cursor == null) first else page(emptyList(), null, 2)
            }
            fail("A missing result was accepted")
        } catch (_: IllegalArgumentException) { }
    }

    @Test fun refetchMustMatchDisplayedSourceAndVisibleRowsWithoutUsingDisplayLimitAsSourceLimit() = runBlocking {
        val first = page(listOf(job(1), job(2)), "next", 3)
        val last = page(listOf(job(3)), null, 3)
        val displayed = page(first.jobs + last.jobs, null, 3).copy(limited = true)
        val valid = CurrentSearchAutoApply.freeze(filters, displayed) { cursor -> if (cursor == null) first else last }
        assertEquals(3, valid.jobs.size)
        for (changed in listOf(displayed.copy(sources = listOf(source.copy(checkedAt = "2026-12-02T12:01:00Z"))),
            displayed.copy(jobs = displayed.jobs.map { if (it.id == job(1).id) it.copy(title = "Older visible role") else it }))) {
            try {
                CurrentSearchAutoApply.freeze(filters, changed) { cursor -> if (cursor == null) first else last }
                fail("A different refetched search replaced the displayed results")
            } catch (_: IllegalArgumentException) { }
        }
    }

    @Test fun explicitConnectorFlagAndUncertainReceiptControlSelectionAndCapacity() {
        val jobs = listOf(job(1), job(2), job(3).copy(autoApplySupported = false), job(4).copy(stale = true))
        val frozen = FrozenCurrentSearch(filters, "2026-12-02T12:00:00Z", jobs, 4, 0)
        val uncertain = ApplicationReceipt("a", "Engineer 1", "Example", "uncertain", "", "", "", "live", "", "lever",
            url = jobs[0].url)
        val confirmed = ApplicationReceipt("b", "Engineer 2", "Example", "confirmed", "id", "", "", "live", "", "lever",
            url = jobs[1].url)
        val state = CareerUiState(receipts = listOf(uncertain, confirmed))
        val selected = CurrentSearchAutoApply.select(frozen, state)
        assertTrue(selected.eligible.isEmpty())
        assertEquals(1, selected.uncertain)
        assertEquals(1, selected.tracked)
        assertEquals(1, selected.unsupported)
        assertEquals(1, selected.stale)
        val candidate = listOf(job(10), job(11))
        val capacity = CurrentSearchAutoApply.capacity(candidate, CareerUiState(), WorkspaceUsage(199, 99, 499, 1))
        assertEquals(2, capacity.requiredJobs)
        assertEquals(1, capacity.availableJobs)
        assertFalse(capacity.enough)
    }

    @Test fun disabledLiveServiceNeverCountsAFlaggedPostingAsSendable() {
        val frozen = FrozenCurrentSearch(filters, "2026-12-02T12:00:00Z", listOf(job(1)), 1, 0)
        val unavailable = CurrentSearchAutoApply.select(frozen, CareerUiState(liveEnabled = false))
        assertTrue(unavailable.eligible.isEmpty())
        assertEquals(1, unavailable.unsupported)
        assertEquals(1, CurrentSearchAutoApply.select(frozen, CareerUiState(liveEnabled = true)).eligible.size)
        assertEquals(1, CurrentSearchAutoApply.select(frozen, CareerUiState(testService = true)).eligible.size)
    }

    @Test fun cappedReadyPlanListFailsClosedWhileKnownExpiredAndCompleteAbsenceCanRetry() {
        val target = job(1)
        val frozen = FrozenCurrentSearch(filters, "2026-12-02T12:00:00Z", listOf(target), 1, 0)
        val receipt = ApplicationReceipt("attempt", target.title, target.company, "ready", "", "", "", "live", "", "lever",
            planId = "hidden", url = target.url)
        val future = Instant.now().plusSeconds(1800).toString()
        val visible = (1..20).map { ReviewPlan("visible-$it", "digest", 1, future, emptyList()) }
        val state = CareerUiState(connection = Connection("https://example.com", "workspace", "token", future),
            workspaceUsage = WorkspaceUsage(0, 21, 1, 499), receipts = listOf(receipt),
            recoverablePlans = visible, liveEnabled = true)
        fun selection(value: CareerUiState) = CurrentSearchAutoApply.select(frozen, value)

        assertEquals(1, selection(state).tracked) // The 21st unapproved plan can be hidden by the server cap.
        assertTrue(selection(state).eligible.isEmpty())
        assertEquals(1, selection(state.copy(recoverablePlans = visible.dropLast(1), activePlans = listOf("hidden"))).tracked)
        assertEquals(1, selection(state.copy(recoverablePlans = visible.dropLast(1), workspaceUsage = null)).tracked)
        assertEquals(1, selection(state.copy(receipts = listOf(receipt.copy(planId = "")),
            recoverablePlans = visible.dropLast(1))).tracked)
        assertEquals(1, selection(state.copy(plan = ReviewPlan("hidden", "digest", 1, "invalid", emptyList()))).tracked)

        assertEquals(listOf(target), selection(state.copy(recoverablePlans = visible.dropLast(1))).eligible)
        val expired = ReviewPlan("hidden", "digest", 1, Instant.now().minusSeconds(60).toString(), emptyList())
        assertEquals(listOf(target), selection(state.copy(plan = expired)).eligible)
        assertEquals(1, selection(state.copy(receipts = emptyList(), importedReceipts = listOf(receipt),
            recoverablePlans = emptyList(), workspaceUsage = WorkspaceUsage(0, 21, 0, 499))).tracked)
    }

    @Test fun twentyOneJobsNeedTwoReviewsAndKeepTheFinalJobExplicit() {
        val jobs = (1..21).map(::job)
        val open = CurrentSearchAutoApply.capacity(jobs, CareerUiState(), WorkspaceUsage(179, 98, 479, 21))
        assertEquals(21, open.requiredJobs)
        assertEquals(2, open.requiredPlans)
        assertTrue(open.enough)
        assertFalse(CurrentSearchAutoApply.capacity(jobs, CareerUiState(), WorkspaceUsage(180, 98, 479, 21)).enough)
        assertFalse(CurrentSearchAutoApply.capacity(jobs, CareerUiState(), WorkspaceUsage(179, 99, 479, 21)).enough)
        assertFalse(CurrentSearchAutoApply.capacity(jobs, CareerUiState(), WorkspaceUsage(179, 98, 480, 21)).enough)
        assertFalse(CurrentSearchAutoApply.capacity(jobs, CareerUiState(), WorkspaceUsage(179, 98, 479, 20)).enough)
        val remainder = CurrentSearchAutoApply.capacity(listOf(job(21)), CareerUiState(), WorkspaceUsage(199, 99, 499, 1))
        assertEquals(1, remainder.requiredPlans)
        assertTrue(remainder.enough)
        assertFalse(CurrentSearchAutoApply.capacity(listOf(job(21)), CareerUiState(), WorkspaceUsage(200, 99, 499, 1)).enough)

        val frozen = FrozenCurrentSearch(filters, "2026-12-02T12:00:00Z", jobs, 21, 0)
        val confirmed = (1..20).map {
            ApplicationReceipt("confirmed-$it", "Engineer $it", "Example", "confirmed", "synthetic-$it", "", "", "test", "", "lever", url = job(it).url)
        }
        val kept = CurrentSearchAutoApply.select(frozen, CareerUiState(receipts = confirmed, liveEnabled = true))
        assertEquals(listOf(job(21)), kept.eligible)
        assertEquals(20, kept.tracked)
        val cancelled = confirmed.map { it.copy(state = "cancelled", applicationId = "") }
        assertEquals(21, CurrentSearchAutoApply.select(frozen, CareerUiState(receipts = cancelled, liveEnabled = true)).eligible.size)
        val uncertain = confirmed + ApplicationReceipt("uncertain-21", "Engineer 21", "Example", "uncertain", "", "", "", "test", "", "lever", url = job(21).url)
        val blocked = CurrentSearchAutoApply.select(frozen, CareerUiState(receipts = uncertain, liveEnabled = true))
        assertTrue(blocked.eligible.isEmpty())
        assertEquals(1, blocked.uncertain)
        val ready = ApplicationReceipt("ready-21", "Engineer 21", "Example", "ready", "", "", "", "test", "", "lever", planId = "batch-final", url = job(21).url)
        assertTrue(CurrentSearchAutoApply.select(frozen, CareerUiState(receipts = confirmed + ready, liveEnabled = true, activePlans = listOf("batch-final"))).eligible.isEmpty())
        val expired = ReviewPlan("batch-final", "digest", 1, Instant.now().minusSeconds(120).toString(), emptyList())
        val again = CurrentSearchAutoApply.select(frozen, CareerUiState(receipts = confirmed + ready, liveEnabled = true, plan = expired))
        assertEquals(listOf(job(21)), again.eligible)
        assertEquals(20, again.tracked)
    }
}
