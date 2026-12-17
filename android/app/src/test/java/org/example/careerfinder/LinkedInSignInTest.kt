package org.example.careerfinder

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LinkedInSignInTest {
    @Test fun anonymousHostedShapeStaysManualAndBothFlagsOpenTheExactOrigin() {
        val anonymous = """{"ok":true,"account":null,"providers":{"google":{"configured":false,"signInSupported":true,"connected":false},"linkedin":{"configured":false,"signInSupported":true,"connected":false}}}"""
        assertEquals(LinkedInAvailability.Disabled, LinkedInSignIn.parse(anonymous))
        assertEquals(LinkedInAvailability.Available, LinkedInSignIn.parse(status()))
        assertEquals(LinkedInAvailability.Disabled, LinkedInSignIn.parse(status(signInSupported = false)))
        val blankEmail = JSONObject().put("id", "synthetic-owner").put("email", "").put("displayName", "Synthetic Member")
        assertEquals(LinkedInAvailability.Available, LinkedInSignIn.parse(status(account = blankEmail)))
        val missingEmail = JSONObject().put("id", "synthetic-owner").put("displayName", "Synthetic Member")
        assertEquals(LinkedInAvailability.Available, LinkedInSignIn.parse(status(account = missingEmail)))
        assertEquals(LinkedInAvailability.Available, LinkedInSignIn.parse(status(account = JSONObject().put("email", JSONObject.NULL))))
        val url = LinkedInSignIn.signInUrl()
        assertEquals(LinkedInSignIn.authorizedOrigin() + "/auth/linkedin/start?return_to=%2Fphone", url)
        assertTrue(url!!.startsWith("https://"))
        assertFalse(url.contains("email"))
        assertFalse(url.contains("@"))
        assertFalse(url.contains("10.0.2.2"))
        assertNull(LinkedInSignIn.signInUrl("https://custom.example"))
        assertNull(LinkedInSignIn.signInUrl("https://www.linkedin.com"))
    }

    @Test fun malformedOrMissingProviderStatusStaysUnknown() {
        assertEquals(LinkedInAvailability.Unknown, LinkedInSignIn.parse("not-json"))
        assertEquals(LinkedInAvailability.Unknown, LinkedInSignIn.parse("""{"ok":false}"""))
        assertEquals(LinkedInAvailability.Unknown, LinkedInSignIn.parse(status(signInSupported = JSONObject.NULL)))
        assertEquals(LinkedInAvailability.Unknown, LinkedInSignIn.parse(status(configured = "yes")))
    }

    @Test fun availabilityIsNotPartOfTheSavedDraft() {
        val state = CareerUiState(linkedInAvailability = LinkedInAvailability.Available,
            linkedInForegroundRevision = 9, linkedInAutoCheckSuppressed = true,
            profile = ProfileDraft(firstName = "Unsubmitted"))
        val encoded = WorkspaceStorage.encode(state)
        assertFalse(encoded.toString().contains("linkedInAvailability"))
        assertFalse(encoded.toString().contains("linkedInForegroundRevision"))
        assertFalse(encoded.toString().contains("linkedInAutoCheckSuppressed"))
        assertFalse(encoded.toString().contains("profileSuggestion"))
        assertEquals(LinkedInAvailability.Unchecked, WorkspaceStorage.decode(encoded, null).linkedInAvailability)
        assertEquals(0, WorkspaceStorage.decode(encoded, null).linkedInForegroundRevision)
        assertFalse(WorkspaceStorage.decode(encoded, null).linkedInAutoCheckSuppressed)
        assertEquals("Unsubmitted", WorkspaceStorage.decode(encoded, null).profile.firstName)
    }

    private fun status(configured: Any = true, signInSupported: Any = true, account: Any? = null): String {
        val linkedin = JSONObject().put("configured", configured).put("connected", false)
        if (signInSupported != JSONObject.NULL) linkedin.put("signInSupported", signInSupported) else linkedin.put("signInSupported", JSONObject.NULL)
        val body = JSONObject().put("ok", true).put("providers", JSONObject().put("linkedin", linkedin))
        if (account != null) body.put("account", account)
        return body.toString()
    }
}
