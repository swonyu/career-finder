package org.example.careerfinder

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.net.URI
import java.net.URLDecoder
import java.nio.charset.StandardCharsets
import java.time.Instant

class CVFeedPolicyTest {
    private val now = Instant.parse("2026-12-12T12:00:00Z")

    private fun row(number: Int) = JSONObject()
        .put("id", "headcount:sa:$number")
        .put("sourceId", "headcount:sa")
        .put("sourceName", "Headcount Labs")
        .put("provider", "headcount")
        .put("title", "Software Engineer")
        .put("company", "")
        .put("url", "https://jobs.example.org/postings/$number")
        .put("location", "Riyadh")
        .put("country", "SA")
        .put("remote", false)
        .put("summary", "")
        .put("publishedAt", now.minusSeconds(86_400).toString())
        .put("updatedAt", JSONObject.NULL)
        .put("checkedAt", now.toString())
        .put("stale", false)
        .put("autoApplySupported", false)

    private fun response(rows: List<JSONObject>, status: String = "complete", limited: Boolean = false) = JSONObject()
        .put("ok", true)
        .put("version", 1)
        .put("status", status)
        .put("jobs", JSONArray().also { array -> rows.forEach { array.put(it) } })
        .put("limited", limited)

    private fun rejected(block: () -> Unit) {
        try {
            block()
            fail("An unsafe CV feed value was accepted")
        } catch (_: IllegalArgumentException) { }
    }

    @Test fun reviewedTitlesAreTheOnlyOutgoingQueryValues() {
        val titles = CVTextProfileReader.reviewedTitles
        assertTrue("The reviewed title catalog must be present", titles.isNotEmpty())
        for (title in titles) {
            val url = URI(PublicDiscoveryService.saudiCVURL(listOf(title)))
            assertEquals("/api/discovery/saudi-cv", url.path)
            val pairs = url.rawQuery.split('&')
            assertEquals(1, pairs.size)
            assertEquals("title", pairs.single().substringBefore('='))
            assertEquals(title, URLDecoder.decode(pairs.single().substringAfter('='), StandardCharsets.UTF_8))
        }
        val selected = titles.take(6)
        val selectedPairs = URI(PublicDiscoveryService.saudiCVURL(selected)).rawQuery.split('&')
        assertEquals(selected.size, selectedPairs.size)
        assertTrue(selectedPairs.all { it.substringBefore('=') == "title" })
        assertEquals(selected, selectedPairs.map { URLDecoder.decode(it.substringAfter('='), StandardCharsets.UTF_8) })
        val broad = URI(PublicDiscoveryService.saudiCVURL(emptyList()))
        assertEquals("/api/discovery/saudi-cv", broad.path)
        assertNull(broad.rawQuery)
    }

    @Test fun identityUnknownDuplicateAndExcessTitlesStopAtUrlBoundary() {
        for (unsafe in listOf("Mira Quill", "mira.quill@example.test", "quillorbit", "Clinical Workflow Analyst")) {
            rejected { PublicDiscoveryService.saudiCVURL(listOf(unsafe)) }
        }
        val title = CVTextProfileReader.reviewedTitles.first()
        rejected { PublicDiscoveryService.saudiCVURL(listOf(title, title)) }
        rejected { PublicDiscoveryService.saudiCVURL(CVTextProfileReader.reviewedTitles.take(7)) }
    }

    @Test fun recentEmployerFreeHeadcountRowsAndUnconfiguredEmptyPageDecode() {
        val parsed = DiscoveryCodec.saudiCV(response((1..120).map(::row), limited = true), now)
        assertEquals(120, parsed!!.jobs.size)
        assertTrue(parsed.limited)
        assertTrue(parsed.jobs.all { it.provider == "headcount" && it.sourceId == "headcount:sa" &&
            it.country == "SA" && it.company.isEmpty() && it.summary.isEmpty() && !it.stale && !it.autoApplySupported })
        assertEquals("https://jobs.example.org/postings/1", parsed.jobs.first().url)
        assertNull(DiscoveryCodec.saudiCV(response(emptyList(), status = "unconfigured"), now))
        rejected { DiscoveryCodec.saudiCV(response(listOf(row(1)), status = "unconfigured"), now) }
    }

    @Test fun employerDetailsSourceAndPrivateLinksCannotEnterTheFeed() {
        val alterations = listOf<Pair<String, (JSONObject) -> Unit>>(
            "employer" to { it.put("company", "Fictional Studio") },
            "summary" to { it.put("summary", "Contact a recruiter") },
            "source" to { it.put("sourceId", "other:sa") },
            "provider" to { it.put("provider", "other") },
            "country" to { it.put("country", "AE") },
            "stale" to { it.put("stale", true) },
            "auto apply" to { it.put("autoApplySupported", true) },
            "missing date" to { it.remove("publishedAt") },
            "insecure link" to { it.put("url", "http://jobs.example.org/postings/1") },
            "private LinkedIn link" to { it.put("url", "https://www.linkedin.com/in/quillorbit") }
        )
        for ((name, change) in alterations) {
            val candidate = row(1).also(change)
            try {
                DiscoveryCodec.saudiCV(response(listOf(candidate)), now)
                fail("Accepted $name in a CV feed row")
            } catch (_: IllegalArgumentException) { }
        }
    }

    @Test fun duplicateOverflowAndInvalidTimesLeaveEarlierParsedPageIntact() {
        val originalJson = response(listOf(row(1)))
        val earlier = DiscoveryCodec.saudiCV(originalJson, now)!!
        val first = earlier.jobs.single()
        val malformed = listOf(
            response(listOf(row(1), row(1))),
            response((1..121).map(::row)),
            response(listOf(row(2).put("publishedAt", now.minusSeconds(31L * 86_400).toString()))),
            response(listOf(row(2).put("publishedAt", now.plusSeconds(1).toString()))),
            response(listOf(row(2).put("checkedAt", now.minusSeconds(2L * 86_400).toString()))),
            response(listOf(row(2).put("checkedAt", now.plusSeconds(301).toString())))
        )
        malformed.forEach { rejected { DiscoveryCodec.saudiCV(it, now) } }
        originalJson.getJSONArray("jobs").getJSONObject(0).put("title", "Changed after parsing")
        assertEquals(listOf(first), earlier.jobs)
        assertEquals("Software Engineer", earlier.jobs.single().title)
        assertFalse(earlier.limited)
    }
}
