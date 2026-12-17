package org.example.careerfinder

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** Fictional text and metadata only; no PDF, device, account, or service request. */
class CVProfileStateTest {
    private val firstHash = "a".repeat(64)
    private val secondHash = "b".repeat(64)
    private val firstText = """
        Full name: Ada Example
        Email: ada@example.test
        Phone: +966 501234567
        City: Riyadh
        Country: Saudi Arabia
        Professional headline: Software Engineer
    """.trimIndent()

    private fun readInto(text: String, profile: ProfileDraft = ProfileDraft(), state: CVProfileState = CVProfileState(),
                         hash: String = firstHash): Pair<ProfileDraft, CVProfileState> =
        state.applying(CVTextProfileReader.read(text), CVDocumentText(text, false), Resume("Fictional CV.pdf", 128, hash), profile)

    private fun rejects(value: JSONObject) {
        try { CVProfileState.decode(value); fail("Malformed CV provenance was accepted") }
        catch (_: IllegalArgumentException) { }
    }

    @Test fun emptyFactsFillWhileEnteredContactAndLocationStay() {
        val (blank, state) = readInto(firstText)
        assertEquals("Ada", blank.firstName)
        assertEquals("Example", blank.lastName)
        assertEquals("ada@example.test", blank.email)
        assertEquals("Riyadh", blank.city)
        assertEquals("SA", blank.country)
        assertEquals("Software Engineer", blank.headline)
        assertEquals(listOf("Software Engineer"), state.queryTitles)

        val entered = ProfileDraft(firstName = "My name", phone = "+971 501234567", city = "Dubai", country = "AE")
        val (merged, ownership) = readInto(firstText, entered)
        assertEquals("My name", merged.firstName)
        assertEquals("+971 501234567", merged.phone)
        assertEquals("Dubai", merged.city)
        assertEquals("AE", merged.country)
        assertEquals("Example", merged.lastName)
        assertEquals("ada@example.test", merged.email)
        assertFalse("Manual contact is not CV-owned", ownership.filled.containsKey("phone"))
    }

    @Test fun replacementUpdatesOnlyUnchangedOwnedFactsAndClearsMissingCity() {
        val (first, ownership) = readInto(firstText)
        val replacement = """
            Full name: Bea Example
            Email: bea@example.test
            Country: Saudi Arabia
            Professional headline: Data Analyst
        """.trimIndent()
        val (second, replaced) = readInto(replacement, first, ownership, secondHash)
        assertEquals("Bea", second.firstName)
        assertEquals("bea@example.test", second.email)
        assertEquals("", second.city)
        assertEquals("Data Analyst", second.headline)
        assertEquals(secondHash, second.resume?.sha256)
        assertFalse(replaced.filled.containsKey("city"))
        assertEquals(listOf("Data Analyst"), replaced.queryTitles)
        val (moved, _) = readInto("Country: United States", first, ownership, secondHash)
        assertEquals("", moved.city)
        assertEquals("US", moved.country)
    }

    @Test fun manuallyClearedFilledFieldStaysBlankAcrossReplacement() {
        val (first, ownership) = readInto(firstText)
        val cleared = first.copy(firstName = "")
        val edited = ownership.edited(first, cleared)
        assertTrue("An intentional clear becomes manual", "firstName" in edited.manualFields)
        val (second, replaced) = readInto("Full name: Bea Example\nEmail: bea@example.test", cleared, edited, secondHash)
        assertEquals("", second.firstName)
        assertEquals("bea@example.test", second.email)
        assertFalse(replaced.filled.containsKey("firstName"))
    }

    @Test fun choosingTheCurrentExperienceLevelKeepsItAcrossCVReplacement() {
        val blank = ProfileDraft()
        val chosen = CVProfileState().edited(blank, blank.copy(experienceLevel = "any"), setOf("experienceLevel"))
        val (merged, _) = readInto("Experience level: Senior", blank, chosen)
        assertEquals("any", merged.experienceLevel)

        val (first, ownership) = readInto("Experience level: Senior")
        val reconfirmed = ownership.edited(first, first, setOf("experienceLevel"))
        val (replacement, _) = readInto("Experience level: Entry", first, reconfirmed, secondHash)
        assertEquals("senior", replacement.experienceLevel)
    }

    @Test fun firstCVStillFillsUnknownPreferencesAfterAManualCity() {
        val blank = ProfileDraft()
        val entered = blank.copy(city = "Jeddah")
        val chosen = CVProfileState().edited(blank, entered, setOf("city"))
        val (merged, ownership) = readInto("City: Riyadh\nCountry: Saudi Arabia\nExperience level: Senior\nWork preferences: Hybrid", entered, chosen)
        assertEquals("Jeddah", merged.city)
        assertEquals("senior", merged.experienceLevel)
        assertEquals(setOf("hybrid"), merged.workModes)
        assertEquals(setOf("city"), ownership.manualFields)
        assertEquals(ownership, CVProfileState.decode(ownership.json()))
    }

    @Test fun conflictingSavedCountryCannotAcquirePdfCity() {
        val entered = ProfileDraft(country = "AE")
        val (merged, ownership) = readInto(firstText, entered)
        assertEquals("AE", merged.country)
        assertEquals("", merged.city)
        assertFalse(ownership.filled.containsKey("city"))

        val (cityOnly, cityOnlyState) = readInto("City: Riyadh", entered)
        assertEquals("AE", cityOnly.country)
        assertEquals("A known city cannot contradict the retained country", "", cityOnly.city)
        assertFalse(cityOnlyState.filled.containsKey("city"))
        val (compatible, _) = readInto("City: Riyadh", ProfileDraft(country = "SA"))
        assertEquals("Riyadh", compatible.city)
        val (noCountry, _) = readInto("City: Riyadh")
        assertEquals("Riyadh", noCountry.city)
        assertEquals("A city never supplies a missing country", "", noCountry.country)
    }

    @Test fun cvCountryOnlyFillsWhenRetainedManualCityIsCompatible() {
        val (dubai, dubaiState) = readInto(firstText, ProfileDraft(city = "Dubai"))
        assertEquals("Dubai", dubai.city)
        assertEquals("", dubai.country)
        assertFalse(dubaiState.filled.containsKey("country"))

        val (jeddah, jeddahState) = readInto(firstText, ProfileDraft(city = "Jeddah"))
        assertEquals("Jeddah", jeddah.city)
        assertEquals("SA", jeddah.country)
        assertEquals("SA", jeddahState.filled["country"])
        assertFalse(jeddahState.filled.containsKey("city"))

        val (unknown, unknownState) = readInto(firstText, ProfileDraft(city = "Fictional Bay"))
        assertEquals("Fictional Bay", unknown.city)
        assertEquals("", unknown.country)
        assertFalse(unknownState.filled.containsKey("country"))
    }

    @Test fun multiModeOwnershipSurvivesJsonAndSameHashMetadataResume() {
        val text = """
            Full name: Aya Vale
            Email: aya@example.test
            Target roles: Data Analyst
            Work preferences: remote, hybrid
        """.trimIndent()
        val (profile, ownership) = readInto(text)
        assertEquals(setOf("hybrid", "remote"), profile.workModes)
        assertEquals("hybrid, remote", ownership.filled["workModes"])
        val metadataOnly = profile.copy(resume = Resume("Cloud metadata.pdf", 128, firstHash))
        val restored = CVProfileState.decode(ownership.json()).reconciled(metadataOnly)
        assertEquals("hybrid, remote", restored.filled["workModes"])
        assertTrue("Same fingerprint remains eligible without local PDF bytes", restored.eligible(metadataOnly))
        val portable = metadataOnly.privateJson()
        for (key in listOf("queryTitles", "filled", "manualFields", "cvProfileState")) assertFalse(portable.has(key))
        assertEquals(profile.firstName, ProfileDraft.fromJson(portable).firstName)
    }

    @Test fun removedOrMismatchedResumeAndUnknownRevisionWithholdQueryAndBadCacheIsRejected() {
        val (profile, ownership) = readInto(firstText)
        assertTrue(ownership.eligible(profile))
        assertFalse(ownership.eligible(profile.copy(removeResume = true)))
        assertFalse(ownership.eligible(profile.copy(resume = Resume("Other.pdf", 128, secondHash))))
        val unknownRevision = CVProfileState.decode(ownership.copy(queryPrivacyRevision = 2).json())
        assertFalse(unknownRevision.eligible(profile))

        rejects(ownership.json().put("queryTitles", JSONArray(listOf("Unreviewed identity"))))
        rejects(ownership.json().put("filled", JSONObject().put("accountToken", "synthetic")))
        rejects(ownership.json().put("manualFields", JSONArray(listOf("firstName"))))
    }

    @Test fun reviewedOpeningTitleStaysWithItsAcceptedSourceAndBeforeReferences() {
        val printed = "Software Engineer | Python · Kotlin"
        val header = "MIRA QUILL\n$printed\nJeddah, Saudi Arabia\nintake@example.test | +966 501234567"
        fun merged(native: String, scanned: String) = CVDocumentText(native + "\n" + scanned, false, native, scanned).profile()

        assertEquals(listOf("Software Engineer"), merged("", header).queryTitles)
        val overridden = merged("Professional headline: Software and AI Engineer", header)
        assertEquals("Software and AI Engineer", overridden.facts["headline"])
        assertTrue(overridden.queryTitles.isEmpty())
        val labeled = merged("Professional headline: $printed", header)
        assertEquals(printed, labeled.facts["headline"])
        assertTrue(labeled.queryTitles.isEmpty())
        val prior = "Full name: Aya Vale\n\u000c\n"
        val afterReference = merged(prior + "References", prior + header)
        assertFalse("headline" in afterReference.facts)
        assertTrue(afterReference.queryTitles.isEmpty())
    }

    @Test fun nativeFactsOverrideOcrWhileOcrFillsGapsAndSupersededTargetStaysOutOfSearch() {
        val native = """
            Full name: Noura Vale
            City: Riyadh
            Country: Saudi Arabia
            Professional headline: Software Engineer
        """.trimIndent()
        val ocr = """
            Full name: Mara Shade
            Email: mara@example.test
            City: Jeddah
            Target roles: Data Analyst
        """.trimIndent()
        val merged = CVDocumentText(native + "\n" + ocr, false, native, ocr).profile()
        assertEquals("Noura", merged.facts["firstName"])
        assertEquals("Vale", merged.facts["lastName"])
        assertEquals("Riyadh", merged.facts["city"])
        assertEquals("mara@example.test", merged.facts["email"])
        assertEquals("Software Engineer", merged.facts["headline"])
        assertEquals("Data Analyst", merged.facts["targetRoles"])
        assertEquals(listOf("Data Analyst"), merged.queryTitles)

        val unsupportedNative = "Target roles: Clinical Workflow Analyst"
        val supersededOcr = """
            Target roles: Data Analyst
            Work Experience
            Accountant | Fictional Studio | 2021–Present
        """.trimIndent()
        val superseded = CVDocumentText(unsupportedNative + "\n" + supersededOcr, false,
            unsupportedNative, supersededOcr).profile()
        assertEquals("Clinical Workflow Analyst", superseded.facts["targetRoles"])
        assertFalse(superseded.facts.containsKey("headline"))
        assertTrue("The OCR target and its work history were superseded", superseded.queryTitles.isEmpty())
    }

    @Test fun referencePageInEitherSourceCannotSupplyRefereeContactThroughTheOther() {
        val opening = "Full name: Aya Vale\nProfessional headline: Software Engineer"
        val referee = "Email: referee@example.test\nPhone: +44 2079460123\nCity: London\nCountry: United Kingdom"
        for (heading in listOf("References", "## المراجع ##")) {
            for ((native, ocr) in listOf(
                "$opening\n\u000C\n$heading\n$referee" to "$opening\n\u000C\n$referee",
                "$opening\n\u000C\n$referee" to "$opening\n\u000C\n$heading\n$referee",
                "$opening\n$heading\n$referee" to "$opening\n$referee"
            )) {
                val read = CVDocumentText(native + "\n" + ocr, false, native, ocr).profile()
                assertEquals("Aya", read.facts["firstName"])
                assertEquals(listOf("Software Engineer"), read.queryTitles)
                for (field in listOf("email", "phone", "city", "country"))
                    assertFalse("Referee $field escaped the cross-source cutoff: $heading", field in read.facts)
            }
        }
        val native = "$opening\n\u000C\nReferences\n$referee\n\u000C\n$referee"
        val ocr = "$opening\n\u000C\nEmail: aya@example.test\nReferences\n$referee\n\u000C\n$referee"
        val prefix = CVDocumentText(native + "\n" + ocr, false, native, ocr).profile()
        assertEquals("The recognized boundary preserves its own candidate prefix", "aya@example.test", prefix.facts["email"])
        assertFalse("phone" in prefix.facts)
    }
}
