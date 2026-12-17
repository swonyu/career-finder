package org.example.careerfinder

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Synthetic hosted JSON only. No account, device, provider, or employer request. */
class LinkedInSuggestionTest {
    private val hosted = ServicePages.DEFAULT_ORIGIN
    private val workspace = "00000000-0000-4000-8000-0000000000aa"
    private val suggestion = LinkedInProfileSuggestion("LinkedIn name", "نور", "verified@example.com")

    private fun offer(given: Any? = "نور", family: Any? = "التجريبي", email: Any? = "a@example.com", source: Any? = "linkedin"): JSONObject {
        val value = JSONObject().put("source", source)
        fun put(key: String, field: Any?) { if (field == JSONObject.NULL) value.put(key, JSONObject.NULL) else value.put(key, field) }
        put("givenName", given); put("familyName", family); put("verifiedEmail", email)
        return value
    }

    private fun workspace(suggestion: JSONObject? = offer(), includeSuggestion: Boolean = true): JSONObject {
        val profile = JSONObject()
            .put("firstName", "Ada").put("lastName", "Lovelace").put("email", "ada@example.com")
            .put("phone", "").put("city", "Riyadh").put("country", "SA").put("headline", "")
            .put("experienceLevel", "any").put("website", "").put("revision", 3).put("resume", JSONObject.NULL)
            .put("skills", org.json.JSONArray()).put("targetRoles", org.json.JSONArray())
            .put("targetCountries", org.json.JSONArray()).put("workModes", org.json.JSONArray())
        val response = JSONObject().put("ok", true).put("workspaceId", workspace).put("profile", profile)
        if (includeSuggestion) response.put("profileSuggestion", suggestion ?: JSONObject.NULL)
        return response
    }

    @Test fun oldWorkspaceWithoutSuggestionStillParsesItsProfile() {
        val response = workspace(includeSuggestion = false)
        assertFalse(response.has("profileSuggestion"))
        assertNull(LinkedInProfileSuggestion.fromWorkspace(response, hosted))
        assertEquals("Ada", ProfileDraft.fromServer(response.getJSONObject("profile")).firstName)
        assertEquals("", ProfileDraft.fromServer(response.getJSONObject("profile")).linkedin)
    }

    @Test fun nullAndMalformedSuggestionsAreDroppedWithoutThrowing() {
        assertNull(LinkedInProfileSuggestion.fromWorkspace(workspace(null), hosted))
        assertNull(LinkedInProfileSuggestion.fromWorkspace(workspace(JSONObject().put("source", "linkedin")), hosted))
        assertNull(LinkedInProfileSuggestion.fromWorkspace(workspace(offer(source = "google")), hosted))
        assertNull(LinkedInProfileSuggestion.fromWorkspace(workspace(offer(given = "  untrimmed")), hosted))
        assertNull(LinkedInProfileSuggestion.fromWorkspace(workspace(offer(given = "Name\u200E")), hosted))
        assertNull(LinkedInProfileSuggestion.fromWorkspace(workspace(offer(given = "e\u0301")), hosted))
        assertNull(LinkedInProfileSuggestion.fromWorkspace(workspace(offer(given = "A".repeat(151))), hosted))
        assertNull(LinkedInProfileSuggestion.fromWorkspace(workspace(offer(email = "not-an-email")), hosted))
        assertNull(LinkedInProfileSuggestion.fromWorkspace(workspace(offer(given = 1)), hosted))
        val missingKey = offer().apply { remove("familyName") }
        assertNull(LinkedInProfileSuggestion.fromWorkspace(workspace(missingKey), hosted))
        val accepted = LinkedInProfileSuggestion.fromWorkspace(workspace(offer(given = "A".repeat(150), family = JSONObject.NULL, email = JSONObject.NULL)), hosted)
        assertEquals("A".repeat(150), accepted?.givenName)
        assertNull(accepted?.familyName)
        assertNull(accepted?.verifiedEmail)
        val accent = LinkedInProfileSuggestion.fromWorkspace(workspace(offer(given = "\u00e9", family = JSONObject.NULL, email = JSONObject.NULL)), hosted)
        assertEquals("\u00e9", accent?.givenName)
    }

    @Test fun pairingPayloadCannotSupplyASuggestion() {
        val pairing = JSONObject()
            .put("ok", true)
            .put("sessionToken", "a".repeat(64))
            .put("workspaceId", workspace)
            .put("expiresAt", "2099-01-01T00:00:00.000Z")
            .put("accountId", "synthetic-owner")
            .put("profileSuggestion", offer())
        assertNull(LinkedInProfileSuggestion.fromWorkspace(pairing, hosted))
        assertNull(LinkedInProfileSuggestion.fromWorkspace(pairing, hosted + "/"))
    }

    @Test fun hostedWorkspaceOfferIsScopedAndACustomServiceCannotImpersonateIt() {
        val parsed = LinkedInProfileSuggestion.fromWorkspace(workspace(), hosted + "/")
        assertEquals(LinkedInProfileSuggestion("نور", "التجريبي", "a@example.com"), parsed)
        assertNull(LinkedInProfileSuggestion.fromWorkspace(workspace(), "https://custom.example"))
        val connection = Connection(hosted, workspace, "b".repeat(64), "2099-01-01T00:00:00.000Z")
        val visible = CareerUiState(connection = connection, linkedInSuggestion = parsed, linkedInSuggestionWorkspaceId = workspace)
        assertEquals(parsed, visible.offeredLinkedInSuggestion())
        assertNull(visible.copy(requiresPairing = true).offeredLinkedInSuggestion())
        assertNull(visible.copy(linkedInSuggestionWorkspaceId = "other-workspace").offeredLinkedInSuggestion())
        assertNull(visible.copy(connection = connection.copy(origin = "https://custom.example")).offeredLinkedInSuggestion())
        assertNull(LinkedInProfileSuggestion.consent(hosted, "other-workspace", workspace, parsed, parsed!!, setOf(LinkedInProfileSuggestion.Field.GivenName)))
        assertNull(LinkedInProfileSuggestion.consent(hosted, workspace, workspace, parsed, parsed.copy(givenName = "Grace"), setOf(LinkedInProfileSuggestion.Field.FamilyName)))
        assertNull(LinkedInProfileSuggestion.consent(hosted, workspace, workspace, parsed, parsed, emptySet()))
    }

    @Test fun selectedFieldsAreCopiedAndThePdfAndOtherDraftDetailsStay() {
        val resume = Resume("My-CV.pdf", 32, "a".repeat(64), "cGRm")
        val draft = ProfileDraft(firstName = "My own name", email = "mine@example.com", city = "Riyadh",
            phone = "050", website = "https://example.com", linkedin = "https://www.linkedin.com/in/mine",
            resume = resume, revision = 4)
        assertEquals(setOf(LinkedInProfileSuggestion.Field.FamilyName), suggestion.defaultFields(draft))
        val accepted = suggestion.applying(suggestion.defaultFields(draft), draft)
        assertEquals("My own name", accepted.firstName)
        assertEquals("نور", accepted.lastName)
        assertEquals("mine@example.com", accepted.email)
        assertEquals("Riyadh", accepted.city)
        assertEquals(draft.phone, accepted.phone)
        assertEquals(draft.website, accepted.website)
        assertEquals(draft.linkedin, accepted.linkedin)
        assertEquals(4, accepted.revision)
        assertSame(resume, accepted.resume)
        val explicit = suggestion.applying(setOf(LinkedInProfileSuggestion.Field.GivenName, LinkedInProfileSuggestion.Field.VerifiedEmail), draft)
        assertEquals("LinkedIn name", explicit.firstName)
        assertEquals("verified@example.com", explicit.email)
        assertEquals("", explicit.lastName)
        assertSame(resume, explicit.resume)
        assertEquals(draft, suggestion.applying(emptySet(), draft))
        assertFalse(explicit.apiJson(includeLinkedIn = true).has("profileSuggestion"))
        assertEquals("verified@example.com", explicit.privateJson().getString("email"))
    }

    @Test fun aChangedSelectedDraftFieldRequiresAnotherReview() {
        val reviewed = ProfileDraft(firstName = "", lastName = "", email = "original@example.com", city = "Riyadh")
        val selected = setOf(LinkedInProfileSuggestion.Field.GivenName)
        assertTrue(suggestion.selectedFieldsUnchanged(selected, reviewed, reviewed.copy(city = "Jeddah")))
        assertFalse(suggestion.selectedFieldsUnchanged(selected, reviewed, reviewed.copy(firstName = "Own name")))
        assertTrue(suggestion.selectedFieldsUnchanged(emptySet(), reviewed, reviewed.copy(firstName = "Own name")))
    }

    @Test fun identicalOffersInDifferentAccountsCannotReuseTheFirstReview() {
        val accountA = Connection(hosted, workspace, "a".repeat(64), "2099-01-01T00:00:00.000Z")
        val accountB = Connection(hosted, "00000000-0000-4000-8000-0000000000bb", "b".repeat(64), "2099-01-01T00:00:00.000Z")
        val sameDraft = ProfileDraft(firstName = "", lastName = "", email = "")
        val stateA = CareerUiState(connection = accountA, profile = sameDraft,
            linkedInSuggestion = suggestion, linkedInSuggestionWorkspaceId = accountA.workspaceId)
        val stateB = CareerUiState(connection = accountB, profile = sameDraft,
            linkedInSuggestion = suggestion, linkedInSuggestionWorkspaceId = accountB.workspaceId)
        val selected = setOf(LinkedInProfileSuggestion.Field.GivenName)
        assertEquals(suggestion, stateA.reviewedLinkedInSuggestion(stateA.privateScope, suggestion, selected))
        assertEquals(suggestion, stateB.offeredLinkedInSuggestion())
        assertEquals(sameDraft, stateB.profile)
        assertNull(stateB.reviewedLinkedInSuggestion(stateA.privateScope, suggestion, selected))
        assertEquals(suggestion, stateB.reviewedLinkedInSuggestion(stateB.privateScope, suggestion, selected))
    }

    @Test fun filledDraftsAreNotPreselectedAndTheOfferIsAbsentFromLocalStorage() {
        val filled = ProfileDraft(firstName = "Ada", lastName = "Lovelace", email = "ada@example.com")
        assertTrue(suggestion.defaultFields(filled).isEmpty())
        val state = CareerUiState(profile = filled, linkedInSuggestion = suggestion, linkedInSuggestionWorkspaceId = workspace)
        val encoded = WorkspaceStorage.encode(state)
        val text = encoded.toString()
        assertFalse(text.contains("profileSuggestion"))
        assertFalse(text.contains("LinkedIn name"))
        assertFalse(text.contains("verified@example.com"))
        assertFalse(text.contains("linkedInSuggestion"))
        val restored = WorkspaceStorage.decode(encoded, null)
        assertNull(restored.linkedInSuggestion)
        assertNull(restored.linkedInSuggestionWorkspaceId)
        assertEquals("Ada", restored.profile.firstName)
    }

    @Test fun freshSignInIgnoresPairingAndALaterWorkspaceReadCanOfferOptionalEmail() {
        val pairing = JSONObject()
            .put("ok", true)
            .put("sessionToken", "c".repeat(64))
            .put("workspaceId", workspace)
            .put("expiresAt", "2099-01-01T00:00:00.000Z")
            .put("accountId", "synthetic-owner-fresh")
        assertNull(LinkedInProfileSuggestion.fromWorkspace(pairing, hosted))
        val emailFree = LinkedInProfileSuggestion.fromWorkspace(
            workspace(offer(given = "Synthetic", family = "Member", email = JSONObject.NULL)), hosted)
        assertEquals(LinkedInProfileSuggestion("Synthetic", "Member", null), emailFree)
        val draft = ProfileDraft(firstName = "", lastName = "", email = "kept@example.com")
        assertEquals(setOf(LinkedInProfileSuggestion.Field.GivenName, LinkedInProfileSuggestion.Field.FamilyName), emailFree!!.defaultFields(draft))
        assertNull(LinkedInProfileSuggestion.consent(hosted, workspace, workspace, emailFree, emailFree, setOf(LinkedInProfileSuggestion.Field.VerifiedEmail)))
        val imported = emailFree.applying(setOf(LinkedInProfileSuggestion.Field.GivenName), draft)
        assertEquals("Synthetic", imported.firstName)
        assertEquals("", imported.lastName)
        assertEquals("kept@example.com", imported.email)
    }

    @Test fun cancellingTheSelectionLeavesTheUnsubmittedDraftUntouched() {
        val draft = ProfileDraft(firstName = "Own", lastName = "", email = "")
        assertNull(LinkedInProfileSuggestion.consent(hosted, workspace, workspace, suggestion, suggestion, emptySet()))
        assertEquals(draft, suggestion.applying(emptySet(), draft))
        val cancelled = suggestion.applying(emptySet(), draft)
        assertEquals("Own", cancelled.firstName)
        assertFalse(cancelled.privateJson().toString().contains("verified@example.com"))
    }

    @Test fun switchingAccountsKeepsTheUnsubmittedDraftOutOfTheOtherWorkspaceOffer() {
        val accountA = Connection(hosted, workspace, "a".repeat(64), "2099-01-01T00:00:00.000Z")
        val accountB = Connection(hosted, "00000000-0000-4000-8000-0000000000bb", "d".repeat(64), "2099-01-01T00:00:00.000Z")
        val keyA = BoundaryPolicy.workspaceKey(accountA.origin, accountA.workspaceId)
        val keyB = BoundaryPolicy.workspaceKey(accountB.origin, accountB.workspaceId)
        assertNotEquals(keyA, keyB)
        val unsubmitted = ProfileDraft(firstName = "Unsubmitted", lastName = "Draft", email = "draft@example.com")
        val stateA = CareerUiState(connection = accountA, profile = unsubmitted, profileDirty = true,
            linkedInSuggestion = suggestion, linkedInSuggestionWorkspaceId = accountA.workspaceId)
        val encodedA = WorkspaceStorage.encode(stateA)
        assertTrue(encodedA.getBoolean("profileDirty"))
        assertEquals("Unsubmitted", encodedA.getJSONObject("profile").getString("firstName"))
        assertFalse(encodedA.toString().contains("verified@example.com"))
        val restoredForA = WorkspaceStorage.decode(encodedA, accountA)
        assertTrue(restoredForA.profileDirty)
        assertEquals(unsubmitted.firstName, restoredForA.profile.firstName)
        assertNull(restoredForA.offeredLinkedInSuggestion())
        val offerB = LinkedInProfileSuggestion("Other", "Person", "other@example.com")
        assertNull(LinkedInProfileSuggestion.consent(accountB.origin, accountB.workspaceId, accountA.workspaceId, suggestion, suggestion,
            setOf(LinkedInProfileSuggestion.Field.GivenName)))
        val stateB = CareerUiState(connection = accountB, profile = ProfileDraft(firstName = "B"), linkedInSuggestion = offerB,
            linkedInSuggestionWorkspaceId = accountB.workspaceId)
        assertEquals(offerB, stateB.offeredLinkedInSuggestion())
        assertEquals("B", WorkspaceStorage.decode(WorkspaceStorage.encode(stateB), accountB).profile.firstName)
        assertEquals("Unsubmitted", WorkspaceStorage.decode(encodedA, accountA).profile.firstName)
        assertEquals(LinkedInProfileSuggestion.RETAINED_DRAFT_NOTICE, LinkedInProfileSuggestion.pairingNotice(stateA, stateB.privateScope))
        assertEquals(LinkedInProfileSuggestion.PAIRED_NOTICE, LinkedInProfileSuggestion.pairingNotice(stateA.copy(profileDirty = false), stateB.privateScope))
        assertEquals(LinkedInProfileSuggestion.RETAINED_DRAFT_NOTICE, LinkedInProfileSuggestion.pairingNotice(stateA.copy(connection = null), stateB.privateScope))
        assertEquals(LinkedInProfileSuggestion.PAIRED_NOTICE, LinkedInProfileSuggestion.pairingNotice(stateA, stateA.privateScope))
    }

    @Test fun aDisconnectedPhoneCannotApplyALeftoverSuggestion() {
        val leftover = CareerUiState(connection = null, profile = ProfileDraft(firstName = "Offline", email = "offline@example.com"),
            profileDirty = true, linkedInSuggestion = suggestion, linkedInSuggestionWorkspaceId = workspace)
        assertNull(leftover.offeredLinkedInSuggestion())
        assertNull(LinkedInProfileSuggestion.consent(null, workspace, workspace, suggestion, suggestion, setOf(LinkedInProfileSuggestion.Field.GivenName)))
        val encoded = WorkspaceStorage.encode(leftover)
        assertEquals("Offline", encoded.getJSONObject("profile").getString("firstName"))
        assertEquals("offline@example.com", encoded.getJSONObject("profile").getString("email"))
        assertTrue(encoded.getBoolean("profileDirty"))
        assertFalse(encoded.toString().contains("verified@example.com"))
        assertFalse(encoded.toString().contains("profileSuggestion"))
    }

    @Test fun englishAndArabicCatalogsCarryTheReviewedImportCopy() {
        val english = androidStrings("values/career_copy.xml")
        val arabic = androidStrings("values-ar/career_copy.xml")
        val keys = listOf(
            "Fill from LinkedIn",
            "LinkedIn can suggest your name and verified email after you connect its Career Finder workspace. Review the details before adding them to your draft.",
            "Review LinkedIn suggestions",
            "First or single name",
            "Last name (optional)",
            "Email",
            "LinkedIn suggests: {0}",
            "Current draft: {0}",
            "Not provided",
            "Only selected fields change in this phone draft. Your PDF and other details stay as they are; tap Save after reviewing.",
            "Use selected details in my draft",
            "The connected workspace changed. Refresh its LinkedIn details before using them.",
            "Your profile draft changed. Review the LinkedIn fields again.",
            LinkedInProfileSuggestion.PAIRED_NOTICE,
            LinkedInProfileSuggestion.RETAINED_DRAFT_NOTICE,
            "Phone disconnected. Your separate offline draft is available.",
            "Disconnect this phone?",
            "You will need a new code to reconnect. Your saved records stay available, and applications already sent to employers are unchanged.",
            "Connection removed from this phone. The remote session and any approved work were not revoked or stopped. Your saved workspace draft is preserved."
        )
        keys.forEach { key ->
            assertTrue(key, english.containsKey(key))
            val translated = arabic.getValue(english.getValue(key))
            assertTrue(translated.isNotBlank())
            assertNotEquals(key, translated)
            if (key.contains("{0}")) assertTrue(translated.contains("{0}"))
        }
        val appleEnglish = appleStrings("en")
        val appleArabic = appleStrings("ar")
        listOf(
            "Phone disconnected. Your separate offline draft is available.",
            "Disconnecting keeps your phone draft and does not delete service data. Manage account opens the separate deletion option. Employer copies are governed by that employer.",
            "Connection removed from this phone. The remote session and any approved work were not revoked or stopped. Your saved workspace draft is preserved.",
            "Fill from LinkedIn",
            "Use selected details in my draft"
        ).forEach { key ->
            assertEquals(key, appleEnglish.getValue(key))
            assertNotEquals(key, appleArabic.getValue(key))
        }
    }

    private fun androidStrings(catalog: String): Map<String, String> {
        val file = File("src/main/res/$catalog").takeIf { it.isFile } ?: File("app/src/main/res/$catalog")
        val values = linkedMapOf<String, String>()
        val pattern = Regex("""<string name="([^"]+)"[^>]*>"(.*?)"</string>""")
        pattern.findAll(file.readText()).forEach { values[it.groupValues[1]] = it.groupValues[2] }
        val english = if (catalog.startsWith("values/")) values.entries.associate { (id, text) -> text to id } else values
        return english
    }

    private fun appleStrings(language: String): Map<String, String> {
        val file = listOf(
            File("../ios/Sources/$language.lproj/Localizable.strings"),
            File("../../ios/Sources/$language.lproj/Localizable.strings")
        ).first { it.isFile }
        val pattern = Regex(""""((?:\\.|[^"\\])*)"\s*=\s*"((?:\\.|[^"\\])*)";""")
        return pattern.findAll(file.readText()).associate { it.groupValues[1] to it.groupValues[2] }
    }
}
