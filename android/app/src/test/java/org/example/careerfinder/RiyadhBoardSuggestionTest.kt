package org.example.careerfinder

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Pure synthetic result states: a suggestion never changes a query by itself. */
class RiyadhBoardSuggestionTest {
    private val defaults = listOf("greenhouse:synthetic-a", "greenhouse:synthetic-b",
        "lever:global:synthetic-c", "greenhouse:synthetic-d")
    private val tamara = DiscoverySource("greenhouse:tamara", "Tamara", "greenhouse", "global", "tamara",
        "https://job-boards.greenhouse.io/tamara")
    private val catalog = DiscoveryCatalog(defaults, defaults.map { id ->
        val board = id.substringAfterLast(':')
        DiscoverySource(id, "Synthetic employer", if (id.startsWith("lever:")) "lever" else "greenhouse", "global", board,
            if (id.startsWith("lever:")) "https://jobs.lever.co/$board" else "https://job-boards.greenhouse.io/$board")
    } + tamara, 4, "Synthetic catalog")
    private val sources = catalog.sources.take(4).map { board ->
        DiscoverySourceStatus(board.id, board.name, board.provider, board.boardUrl, "fresh", "2026-12-02T00:00:00Z",
            1, 0, false, null)
    }
    private fun result(city: String) = DiscoveryUiState(catalog = catalog,
        filters = DiscoveryFilters(location = city, remoteOnly = true),
        displayedFilters = DiscoveryFilters(location = city, remoteOnly = true),
        status = "complete", sources = sources, totalMatches = 0)

    @Test fun blankRiyadhSearchOffersOnlyTheCatalogsSeparateTamaraBoard() {
        for (city in listOf("Riyadh", "riyadh", "الرياض")) {
            val state = result(city)
            assertTrue(RiyadhBoardSuggestion.completedDefaultSearchWithoutMatches(state))
            assertTrue(RiyadhBoardSuggestion.available(state))
            assertTrue(state.filters.sources.isEmpty())
            assertTrue(state.filters.remoteOnly)
        }
    }

    @Test fun typedKeywordRiyadhSearchAlsoOffersOnlyTheCatalogsSeparateTamaraBoard() {
        for (city in listOf("Riyadh", "الرياض")) {
            val state = result(city).let { it.copy(filters = it.filters.copy(query = "IT Manager"),
                displayedFilters = it.displayedFilters!!.copy(query = "IT Manager")) }
            assertTrue(RiyadhBoardSuggestion.completedDefaultSearchWithoutMatches(state))
            assertTrue(RiyadhBoardSuggestion.available(state))
            assertFalse(RiyadhBoardSuggestion.available(state.copy(filters = state.filters.copy(query = "changed"))))
        }
    }

    @Test fun savedExplicitIncompleteAndChangedResultsNeverOfferAReplacement() {
        val state = result("Riyadh")
        assertFalse(RiyadhBoardSuggestion.available(state.copy(catalog = null)))
        assertFalse(RiyadhBoardSuggestion.available(state.copy(catalog = catalog.copy(sources = catalog.sources.dropLast(1)))))
        assertFalse(RiyadhBoardSuggestion.available(state.copy(catalog = catalog.copy(defaults = defaults.reversed()))))
        assertFalse(RiyadhBoardSuggestion.available(state.copy(catalog = catalog.copy(defaults = defaults.dropLast(1) + tamara.id))))
        assertFalse(RiyadhBoardSuggestion.available(state.copy(catalog = catalog.copy(sources = catalog.sources.dropLast(1) +
            tamara.copy(boardUrl = "https://job-boards.greenhouse.io/another-board")))))
        assertFalse(RiyadhBoardSuggestion.available(state.copy(filters = state.filters.copy(sources = listOf(defaults[0])))))
        assertFalse(RiyadhBoardSuggestion.available(state.copy(filters = state.filters.copy(query = "engineer"))))
        assertFalse(RiyadhBoardSuggestion.available(state.copy(filters = state.filters.copy(location = "Jeddah"))))
        assertFalse(RiyadhBoardSuggestion.available(state.copy(restoredSearch = true)))
        assertFalse(RiyadhBoardSuggestion.available(state.copy(loading = true)))
        assertFalse(RiyadhBoardSuggestion.available(state.copy(error = "Search failed")))
        assertFalse(RiyadhBoardSuggestion.available(state.copy(status = "partial")))
        assertFalse(RiyadhBoardSuggestion.available(state.copy(sources = sources.map { it.copy(status = "stale") })))
        assertFalse(RiyadhBoardSuggestion.available(state.copy(totalMatches = 1)))
        assertFalse(RiyadhBoardSuggestion.available(state.copy(limited = true)))
    }
}
