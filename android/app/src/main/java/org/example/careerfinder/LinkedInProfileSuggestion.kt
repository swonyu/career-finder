package org.example.careerfinder

import org.json.JSONObject
import java.text.Normalizer

/**
 * A hosted workspace may offer the signed-in member's LinkedIn name and verified email.
 * The offer is not a profile, a CV, or a pairing result. Copying it requires an explicit field selection.
 */
data class LinkedInProfileSuggestion(
    val givenName: String?,
    val familyName: String?,
    val verifiedEmail: String?,
) {
    enum class Field(val wire: String, val label: String) {
        GivenName("givenName", "First or single name"),
        FamilyName("familyName", "Last name (optional)"),
        VerifiedEmail("verifiedEmail", "Email"),
    }

    fun value(field: Field): String? = when (field) {
        Field.GivenName -> givenName
        Field.FamilyName -> familyName
        Field.VerifiedEmail -> verifiedEmail
    }

    fun current(field: Field, draft: ProfileDraft): String = when (field) {
        Field.GivenName -> draft.firstName
        Field.FamilyName -> draft.lastName
        Field.VerifiedEmail -> draft.email
    }

    /** Blank draft fields are the only ones selected before the person chooses otherwise. */
    fun defaultFields(draft: ProfileDraft): Set<Field> =
        Field.entries.filterTo(mutableSetOf()) { value(it) != null && current(it, draft).trim().isEmpty() }

    fun selectedFieldsUnchanged(selected: Set<Field>, reviewedDraft: ProfileDraft, currentDraft: ProfileDraft): Boolean =
        selected.all { current(it, reviewedDraft) == current(it, currentDraft) }

    fun applying(selected: Set<Field>, draft: ProfileDraft): ProfileDraft {
        var next = draft
        if (Field.GivenName in selected && givenName != null) next = next.copy(firstName = givenName)
        if (Field.FamilyName in selected && familyName != null) next = next.copy(lastName = familyName)
        if (Field.VerifiedEmail in selected && verifiedEmail != null) next = next.copy(email = verifiedEmail)
        return next
    }

    companion object {
        val fields: List<Field> = Field.entries

        fun fromWorkspace(response: JSONObject, origin: String): LinkedInProfileSuggestion? = try {
            // A pairing response identifies a session. It never carries suggestion authority.
            if (response.has("sessionToken") || !hosted(origin)) null
            else if (!response.has("profileSuggestion") || response.isNull("profileSuggestion")) null
            else parse(response.optJSONObject("profileSuggestion"))
        } catch (_: Exception) { null }

        const val PAIRED_NOTICE = "Phone paired. Review your saved phone draft in Profile to copy it deliberately."
        const val RETAINED_DRAFT_NOTICE = "Your previous profile and PDF remain in their separate phone workspace. To copy them into this account, close this editor and review Settings, Phone data and recovery."

        /** A dirty draft from another phone workspace stays in its own file. */
        fun pairingNotice(previous: CareerUiState, nextScope: String): String =
            if (previous.profileDirty && previous.privateScope != nextScope) RETAINED_DRAFT_NOTICE
            else PAIRED_NOTICE

        fun offered(origin: String?, workspaceId: String?, boundWorkspaceId: String?, suggestion: LinkedInProfileSuggestion?): LinkedInProfileSuggestion? {
            if (suggestion == null || origin == null || workspaceId.isNullOrEmpty() || workspaceId != boundWorkspaceId || !hosted(origin)) return null
            return suggestion
        }

        /** The same captured offer, workspace and hosted origin are required at the moment of copying. */
        fun consent(
            origin: String?,
            workspaceId: String?,
            boundWorkspaceId: String?,
            current: LinkedInProfileSuggestion?,
            reviewed: LinkedInProfileSuggestion,
            selected: Set<Field>,
        ): LinkedInProfileSuggestion? {
            if (selected.isEmpty() || current != reviewed || offered(origin, workspaceId, boundWorkspaceId, current) == null) return null
            if (selected.any { reviewed.value(it) == null }) return null
            return reviewed
        }

        private fun hosted(origin: String): Boolean {
            val canonical = runCatching { BoundaryPolicy.serviceOrigin(origin) }.getOrNull() ?: return false
            val hostedOrigin = runCatching { BoundaryPolicy.serviceOrigin(ServicePages.DEFAULT_ORIGIN) }.getOrNull() ?: return false
            return canonical == hostedOrigin
        }

        private class Present(val value: String?)

        private fun parse(value: JSONObject?): LinkedInProfileSuggestion? {
            if (value == null || value.opt("source") != "linkedin") return null
            val given = optionalName(value, "givenName") ?: return null
            val family = optionalName(value, "familyName") ?: return null
            val email = optionalEmail(value, "verifiedEmail") ?: return null
            if (given.value == null && family.value == null && email.value == null) return null
            return LinkedInProfileSuggestion(given.value, family.value, email.value)
        }

        /** A missing return rejects the offer. Present(null) is an explicit JSON null. */
        private fun optionalName(value: JSONObject, key: String): Present? {
            val text = optionalText(value, key) ?: return null
            if (text.value != null && !acceptableName(text.value)) return null
            return text
        }

        private fun optionalEmail(value: JSONObject, key: String): Present? {
            val text = optionalText(value, key) ?: return null
            if (text.value == null) return text
            val email = text.value
            if (email.isEmpty() || email != email.trim() || !BoundaryPolicy.validUnicode(email) || ProfileContract.emailError(email) != null) return null
            if (email.codePoints().anyMatch { Character.getType(it) == Character.FORMAT.toInt() }) return null
            return text
        }

        private fun optionalText(value: JSONObject, key: String): Present? {
            if (!value.has(key)) return null
            if (value.isNull(key)) return Present(null)
            val text = value.opt(key)
            if (text !is String) return null
            return Present(text)
        }

        private fun acceptableName(text: String): Boolean {
            if (text.isEmpty() || text != text.trim() || text.length > 150 || text != Normalizer.normalize(text, Normalizer.Form.NFC)) return false
            if (!BoundaryPolicy.validUnicode(text) || ProfileContract.textError(text, "Name", 150) != null) return false
            return !text.codePoints().anyMatch { code ->
                code < 0x20 || code in 0x7f..0x9f || Character.getType(code) == Character.FORMAT.toInt()
            }
        }
    }
}

fun CareerUiState.offeredLinkedInSuggestion(): LinkedInProfileSuggestion? = if (requiresPairing) null else LinkedInProfileSuggestion.offered(
    connection?.origin, connection?.workspaceId, linkedInSuggestionWorkspaceId, linkedInSuggestion)

/** The review may outlive its screen. Equal offers in two accounts do not share consent. */
fun CareerUiState.reviewedLinkedInSuggestion(expectedScope: String, reviewed: LinkedInProfileSuggestion,
    selected: Set<LinkedInProfileSuggestion.Field>): LinkedInProfileSuggestion? =
    if (privateScope != expectedScope || requiresPairing) null else LinkedInProfileSuggestion.consent(
        connection?.origin, connection?.workspaceId, linkedInSuggestionWorkspaceId, linkedInSuggestion, reviewed, selected)
