package org.example.careerfinder

import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant

/** Local provenance only. Never included in the service profile or a portable backup. */
data class CVProfileState(
    val sourceSHA256: String? = null,
    val queryPrivacyRevision: Int = 1,
    val queryTitles: List<String> = emptyList(),
    val hasText: Boolean = false,
    val partial: Boolean = false,
    val filled: Map<String, String> = emptyMap(),
    val manualFields: Set<String> = emptySet()
) {
    internal fun eligible(profile: ProfileDraft) = sourceSHA256 != null &&
        sourceSHA256 == profile.resume?.sha256 && !profile.removeResume &&
        queryPrivacyRevision == 1 && hasText && queryTitles.size <= 6 &&
        queryTitles.distinct() == queryTitles && queryTitles.all { it in CVTextProfileReader.reviewedTitles }

    internal fun reconciled(profile: ProfileDraft): CVProfileState {
        val current = CVProfilePolicy.values(profile)
        val retained = filled.filter { (field, value) -> current[field] == value && field !in manualFields }
        val changed = filled.filter { (field, value) -> current[field] != value }.keys
        return if (profile.resume?.sha256 == sourceSHA256 && !profile.removeResume)
            copy(filled = retained, manualFields = manualFields + changed)
        else copy(sourceSHA256 = null, queryTitles = emptyList(), hasText = false, filled = retained, manualFields = manualFields + changed)
    }

    internal fun edited(before: ProfileDraft, after: ProfileDraft, explicitFields: Set<String> = emptySet()): CVProfileState {
        require(explicitFields.all { it in CVProfilePolicy.fields })
        val previous = CVProfilePolicy.values(before)
        val changed = CVProfilePolicy.values(after).filter { (key, value) -> previous[key] != value }.keys + explicitFields
        return copy(manualFields = manualFields + changed, filled = filled - changed).reconciled(after)
    }

    internal fun applying(parsed: CVTextProfile, document: CVDocumentText, resume: Resume,
        profile: ProfileDraft): Pair<ProfileDraft, CVProfileState> {
        val current = CVProfilePolicy.values(profile)
        // Old files and unknown provenance cannot claim ownership of an entered field.
        val previousOwned = if (queryPrivacyRevision == 1) filled.filter { (key, value) -> current[key] == value }
            else emptyMap()
        val desired = current.toMutableMap()
        val nextOwned = mutableMapOf<String, String>()
        for (field in CVProfilePolicy.fields) {
            if (field in manualFields || current[field] != CVProfilePolicy.empty(field) && field !in previousOwned) continue
            val read = parsed.facts[field] ?: if (field in previousOwned) CVProfilePolicy.empty(field) else continue
            val value = if (field == "workModes") read.parts().sorted().joinToString(", ") else read
            if (CVProfilePolicy.valid(field, value)) {
                desired[field] = value
                if (value != CVProfilePolicy.empty(field)) nextOwned[field] = value
            }
        }
        // The city lookup only rejects a contradiction; it never fills a country.
        val readCountry = parsed.facts["country"] ?: parsed.facts["city"]?.let(CVTextProfileReader::cityCountry)
        if (readCountry != null && desired["country"].orEmpty().isNotBlank() && desired["country"] != readCountry &&
            "city" in nextOwned) {
            desired["city"] = if ("city" in previousOwned) "" else current["city"].orEmpty()
            nextOwned.remove("city")
        }
        val keptCity = desired["city"].orEmpty()
        if ("country" in nextOwned && "city" !in nextOwned && keptCity.isNotBlank() &&
            keptCity != parsed.facts["city"] && CVTextProfileReader.cityCountry(keptCity) != desired["country"]) {
            desired["country"] = if ("country" in previousOwned) "" else current["country"].orEmpty()
            nextOwned.remove("country")
        }
        val merged = CVProfilePolicy.applying(profile, desired).copy(resume = resume, removeResume = false)
        val record = copy(sourceSHA256 = resume.sha256, queryPrivacyRevision = 1,
            queryTitles = parsed.queryTitles.also { titles ->
                require(titles.size <= 6 && titles.distinct() == titles && titles.all { it in CVTextProfileReader.reviewedTitles })
            }, hasText = document.text.any(Char::isLetterOrDigit), partial = document.partial,
            filled = nextOwned)
        return merged to record
    }

    internal fun json() = JSONObject().put("sourceSHA256", sourceSHA256 ?: JSONObject.NULL)
        .put("queryPrivacyRevision", queryPrivacyRevision).put("queryTitles", JSONArray(queryTitles))
        .put("hasText", hasText).put("partial", partial).put("filled", JSONObject(filled))
        .put("manualFields", JSONArray(manualFields.sorted()))

    companion object {
        internal fun decode(value: JSONObject): CVProfileState {
            val keys = setOf("sourceSHA256", "queryPrivacyRevision", "queryTitles", "hasText", "partial", "filled", "manualFields")
            require(value.keys().asSequence().toSet() == keys)
            val sha = value.opt("sourceSHA256")
            require(sha === JSONObject.NULL || sha is String && sha.matches(Regex("[a-f0-9]{64}")))
            val revision = value.opt("queryPrivacyRevision")
            require(revision is Number && revision.toDouble() >= 0 && revision.toDouble() <= Int.MAX_VALUE &&
                revision.toDouble() == revision.toInt().toDouble())
            require(value.opt("hasText") is Boolean && value.opt("partial") is Boolean)
            val titles = value.requiredStrings("queryTitles")
            require(titles.size <= 6 && titles.distinct() == titles &&
                titles.all { it.isNotBlank() && it.length <= 120 && BoundaryPolicy.validUnicode(it) })
            if ((revision as Number).toInt() == 1) require(titles.all { it in CVTextProfileReader.reviewedTitles })
            val manual = value.requiredStrings("manualFields")
            require(manual.distinct() == manual && manual.all { it in CVProfilePolicy.fields })
            require(value.opt("filled") is JSONObject)
            val filled = value.getJSONObject("filled").let { map -> map.keys().asSequence().associateWith { field ->
                val content = map.opt(field)
                require(field in CVProfilePolicy.fields && content is String && CVProfilePolicy.valid(field, content))
                content as String
            } }
            require(filled.keys.none { it in manual })
            return CVProfileState(sha as? String, revision.toInt(), titles, value.getBoolean("hasText"),
                value.getBoolean("partial"), filled, manual.toSet())
        }
    }
}

internal object CVProfilePolicy {
    val fields = setOf("firstName", "lastName", "email", "phone", "city", "country", "headline", "skills",
        "website", "linkedin", "targetRoles", "targetCountries", "experienceLevel", "workModes")
    fun empty(field: String) = if (field == "experienceLevel") "any" else ""
    fun values(p: ProfileDraft): Map<String, String> = mapOf("firstName" to p.firstName, "lastName" to p.lastName,
        "email" to p.email, "phone" to p.phone, "city" to p.city, "country" to p.country, "headline" to p.headline,
        "skills" to p.skills, "website" to p.website, "linkedin" to p.linkedin, "targetRoles" to p.targetRoles,
        "targetCountries" to p.targetCountries, "experienceLevel" to p.experienceLevel,
        "workModes" to p.workModes.sorted().joinToString(", "))
    fun applying(p: ProfileDraft, values: Map<String, String>) = p.copy(
        firstName = values["firstName"] ?: p.firstName, lastName = values["lastName"] ?: p.lastName,
        email = values["email"] ?: p.email, phone = values["phone"] ?: p.phone, city = values["city"] ?: p.city,
        country = values["country"] ?: p.country, headline = values["headline"] ?: p.headline,
        skills = values["skills"] ?: p.skills, website = values["website"] ?: p.website,
        linkedin = values["linkedin"] ?: p.linkedin, targetRoles = values["targetRoles"] ?: p.targetRoles,
        targetCountries = values["targetCountries"] ?: p.targetCountries,
        experienceLevel = values["experienceLevel"] ?: p.experienceLevel,
        workModes = values["workModes"]?.parts()?.toSet() ?: p.workModes)
    fun valid(field: String, value: String) = field in fields && BoundaryPolicy.validUnicode(value) &&
        value.length <= 3_100 && ProfileValidation.errors(applying(ProfileDraft(), mapOf(field to value)))[field] == null
}

data class CVFeedPage(val jobs: List<DiscoveredJob>, val limited: Boolean)
data class CVSearchState(val sourceSHA256: String? = null, val loading: Boolean = false,
    val attempted: Boolean = false, val jobs: List<DiscoveredJob> = emptyList(), val limited: Boolean = false,
    val error: String? = null, val available: Boolean = true, val retryAtMillis: Long = 0)

internal fun Opportunity.isPrivateCVListing() = localOnly && sourceName == "Headcount Labs" && company.isBlank()

internal fun CVDocumentText.profile(): CVTextProfile {
    if (nativeText.isEmpty() && ocrText.isEmpty()) return CVTextProfileReader.read(text)
    val streams = listOf(nativeText.split('\u000C'), ocrText.split('\u000C'))
    val referencePage = streams.mapNotNull { pages ->
        pages.indexOfFirst { page -> page.lineSequence().any(CVTextProfileReader::referenceHeading) }.takeIf { it >= 0 }
    }.minOrNull()
    fun read(pages: List<String>): CVTextProfile {
        if (referencePage == null) return CVTextProfileReader.read(pages.joinToString("\n\u000C\n"))
        val retained = pages.take(referencePage).toMutableList()
        pages.getOrNull(referencePage)?.lines()?.let { lines ->
            val heading = lines.indexOfFirst(CVTextProfileReader::referenceHeading)
            // A stream missing the known reference heading cannot vouch for that boundary page.
            if (heading >= 0) retained += lines.take(heading).joinToString("\n")
        }
        return CVTextProfileReader.read(retained.joinToString("\n\u000C\n"))
    }
    val native = read(streams[0])
    val scanned = read(streams[1])
    val facts = scanned.facts + native.facts
    // Choose evidence from the same source that supplied the final printed headline.
    val openingTitle = if ("headline" in native.facts) native.openingTitle else scanned.openingTitle
    fun history(read: CVTextProfile) = if (CVTextProfileReader.queryTitles(read.facts, emptyList(), read.openingTitle).isEmpty())
        read.queryTitles else emptyList()
    return CVTextProfile(facts, CVTextProfileReader.queryTitles(facts, history(native) + history(scanned), openingTitle),
        openingTitle)
}

internal fun recentCVPosting(publishedAt: String?, checkedAt: String, now: Instant = Instant.now()): Boolean =
    runCatching {
        val published = Instant.parse(publishedAt)
        val checked = Instant.parse(checkedAt)
        !published.isAfter(now) && !published.isBefore(now.minusSeconds(30L * 86_400)) &&
            !checked.isBefore(published) && !checked.isAfter(now.plusSeconds(300))
    }.getOrDefault(false)
