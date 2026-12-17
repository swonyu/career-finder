package org.example.careerfinder

import java.text.Normalizer
import java.util.Locale

internal data class CVTextProfile(val facts: Map<String, String>, val queryTitles: List<String>,
    val openingTitle: String? = null)

/** Reads supported facts locally. Every outgoing string is selected from the reviewed catalog. */
internal object CVTextProfileReader {
    private enum class Section { OPENING, CONTACT, WORK, SKILLS, PREFERENCES, BODY, THIRD_PARTY, SUMMARY }
    private val spaces = Regex("""\s+""")
    private val layoutGap = Regex("""\s{2,}""")
    private val delimiter = Regex("""[,،;؛]""")
    private val separator = Regex("""[:：]""")
    private val namePattern = Regex("""[\p{L}\p{M}]+(?:[ ’'‐-][\p{L}\p{M}]+)*""")
    private val phonePattern = Regex("""\+?[\p{Nd}][\p{Nd} ()–.-]*""")
    private val headerRoleCue = Regex("""(?iu)(?:\b(?:operations?|developers?|qa|training|evaluation)\b|مطور[ة]?|تطبيقات)""")
    private val engineerCue = Regex("""(?iu)(?<![\p{L}\p{M}\p{N}\p{Pc}])(?:engineers?|(?:ال)?مهندس[ة]?)(?![\p{L}\p{M}\p{N}\p{Pc}])""")
    private val headerNoise = Regex("""(?iu)\b(?:open to work|find your next opportunity|case studies|project portfolio|contact details|references?|education|degree|employer|company|manager|supervisor)\b""")
    private val githubAccount = Regex("""(?i)(?:https://)?(?:www\.)?github\.com/[a-z0-9](?:[a-z0-9-]{0,37}[a-z0-9])?/?""")
    private val allOpeningModes = Regex("""(?i)^(?:on-site,\s*hybrid\s+or\s+remote|available full-time\s*\(on-site,\s*hybrid,\s*or\s*remote\))$""")
    private val remoteOpeningMode = Regex("""(?i)^(?:fully remote|remote only|100% remote)(?:\s*·\s*full-time or part-time)?$""")
    private val decorations = listOf("**", "__", "*", "_")
    private val formatting = Regex("\\p{Cf}")
    private fun key(s: String) = SavedSearch.normalized(Normalizer.normalize(s, Normalizer.Form.NFKC).trim())
        .replace(formatting, "").replace(spaces, " ")

    private fun plain(value: String): String {
        var s = value.trim { it.isWhitespace() || Character.getType(it) == Character.FORMAT.toInt() }
        s = s.replace(Regex("""^#{1,6}\s+|\s+#{1,6}$"""), "")
        decorations.forEach { d ->
            if (s.length >= 2 * d.length && s.startsWith(d) && s.endsWith(d)) s = s.removeSurrounding(d).trim()
        }
        return s
    }

    private val fields = buildMap<String, String> {
        fun field(name: String, aliases: String) { aliases.split('|').forEach { put(key(it), name) } }
        field("fullName", "Name|Full name|الاسم|الاسم الكامل")
        field("firstName", "First name|Given name|First or single name|الاسم الأول")
        field("lastName", "Last name|Family name|Surname|اسم العائلة")
        field("email", "Email|E-mail|Email address|البريد|البريد الإلكتروني|البريد الالكتروني")
        field("phone", "Phone|Mobile|Telephone|Tel|Contact number|الجوال|الهاتف|رقم الهاتف|رقم التواصل")
        field("city", "City|المدينة")
        field("country", "Country|Country or region|Country of residence|الدولة|بلد الإقامة")
        field("location", "Location|الموقع|مكان الإقامة")
        field("headline", "Professional headline|Headline|Job title|المسمى المهني|المسمى الوظيفي")
        field("website", "Portfolio|Website|الموقع الإلكتروني|معرض الأعمال")
        field("linkedin", "LinkedIn|LinkedIn profile|لينكدإن|لينكد إن|لينكد ان")
        field("skills", "Skills|Technical skills|Core skills|Technologies|Tools|المهارات|المهارات التقنية|المهارات الفنية|الأدوات")
        field("targetRoles", "Target roles|Target jobs|Desired roles|Desired job titles|Desired position|الوظائف المستهدفة|المسميات المستهدفة|المسمى الوظيفي المستهدف")
        field("targetCountries", "Target countries|Preferred countries|الدول المستهدفة|الدول المفضلة")
        field("experienceLevel", "Career stage|Experience level|Seniority|المستوى المهني|مستوى الخبرة")
        field("workModes", "Work modes|Preferred work modes|Work preferences|Work arrangement|تفضيلات العمل|نمط العمل|أنماط العمل")
    }

    private val sections = buildMap<String, Section> {
        fun group(section: Section, aliases: String) { aliases.split('|').forEach { put(key(it), section) } }
        group(Section.WORK, "Work experience|Experience|Professional experience|Employment|Employment history|Work history|Career history|الخبرة|الخبرات|الخبرات المهنية|الخبرة العملية|الخبرات العملية|التاريخ الوظيفي")
        group(Section.CONTACT, "Contact Information|Contact details|Personal contact information|Personal information|Personal details|Contact|Contact me|معلومات التواصل|بيانات التواصل|معلومات الاتصال|بيانات الاتصال|المعلومات الشخصية|البيانات الشخصية|التواصل|للتواصل")
        group(Section.SUMMARY, "Profile|Professional profile|Personal profile|About me|Summary|Profile summary|Professional summary|Career summary|Career objective|Objective|Overview|Executive summary|الملف الشخصي|الملخص|الملخص المهني|نبذة شخصية|نبذة مهنية|الهدف المهني")
        group(Section.THIRD_PARTY, "Employer|Employer details|Employer contact|Employer contact information|Company|Company details|Manager|Supervisor|Emergency contact|Manager contact|صاحب العمل|جهة العمل|الشركة|المدير|المشرف|جهة اتصال الطوارئ")
        group(Section.BODY, "Education|Academic background|Qualifications|Academic qualifications|Education and languages|Projects|Research|Publications|Awards|Achievements|Training|Credentials|Certifications|Certificates|Licenses|Languages|Interests|Additional information|Volunteer experience|التعليم|المؤهلات|المؤهلات العلمية|التحصيل العلمي|المشاريع|الأبحاث|المنشورات|الإنجازات|التدريب|الدورات|الشهادات|التراخيص|اللغات|الاهتمامات|التطوع|المعلومات الإضافية")
        group(Section.BODY, "top skills|clinical skills|competencies|expertise|areas of expertise|clinical experience|leadership experience|licences|professional licenses|language skills|volunteering|community service|other information|references|professional references|referees|معلومات إضافية|المراجع|selected independent projects|additional engineering work|selected contributions and prototypes|technical & ai capabilities|technical and ai capabilities")
        group(Section.SKILLS, "Skills|Technical skills|Core skills|Key skills|Core competencies|Technologies|Tools|المهارات|المهارات الأساسية|المهارات الرئيسية|المهارات الفنية|المهارات التقنية|الأدوات")
        group(Section.PREFERENCES, "Job preferences|Career preferences|تفضيلات الوظيفة|التفضيلات المهنية")
    }
    private val referenceStart = Regex("""^(?:(?:(?:professional|employment|personal|academic) )?(?:references?|referees?)|المراجع|المرجع|مراجع)(?:$|[\s:：|].*)""")
    private val thirdPartyStart = Regex("""^(?:(?:employer|former employer|company|manager|supervisor|emergency contact|contact person|صاحب العمل|جهة العمل|الشركة|المدير|المشرف)(?:$|[\s:：|].*)|recruiter contact)$""")
    private val preferences = setOf("targetRoles", "targetCountries", "experienceLevel", "workModes")
    private val countryNames = buildMap {
        for (code in ProfileContract.COUNTRIES) {
            put(key(code), code)
            for (language in listOf(Locale.ENGLISH, Locale("ar"))) put(key(Locale("", code).getDisplayCountry(language)), code)
        }
        for (alias in listOf("KSA", "Saudi Arabia", "Saudi Arabia (KSA)", "السعودية", "المملكة العربية السعودية")) put(key(alias), "SA")
        for (alias in listOf("UAE", "United Arab Emirates", "الإمارات", "الإمارات العربية المتحدة")) put(key(alias), "AE")
        put("uk", "GB"); put("usa", "US")
    }
    // Only used to suppress an explicit contradiction. A city is never a source of country.
    private val cityCountries = mapOf("riyadh" to "SA", "الرياض" to "SA", "jeddah" to "SA", "جدة" to "SA",
        "dammam" to "SA", "الدمام" to "SA", "dubai" to "AE", "دبي" to "AE", "abu dhabi" to "AE", "أبوظبي" to "AE")
    fun cityCountry(city: String): String? = cityCountries[key(city)]
    private fun country(s: String) = countryNames[key(s)]?.takeIf { s.isNotBlank() && ProfileContract.countryError(it) == null }
    private fun validText(s: String, max: Int) = s.takeIf { it.isNotBlank() && ProfileContract.textError(it, "Field", max) == null }
    private fun name(s: String) = validText(s, 150)?.takeIf(namePattern::matches)
    private fun phone(s: String) = validText(s, 150)?.takeIf { phonePattern.matches(it) && it.count(Char::isDigit) in 7..15 }
    private fun email(s: String) = s.takeIf { it.isNotBlank() && ProfileContract.emailError(it) == null }
    private fun locationPair(s: String): Boolean {
        val parts = s.split(',', '،')
        return parts.size == 2 && name(parts[0].trim()) != null && country(parts[1].trim()) != null
    }
    private fun openingLocationAndModes(value: String): Pair<String, String?>? {
        val divider = value.indexOfAny(charArrayOf('·', '—'))
        if (divider < 0) return null
        val location = value.substring(0, divider).trim()
            .replace(Regex("""(?i)\s*\(Saudi National\)$"""), "").trim()
        if (!locationPair(location)) return null
        val availability = value.substring(divider + 1).trim()
        val modes = when {
            allOpeningModes.matches(availability) -> "on-site, hybrid, remote"
            remoteOpeningMode.matches(availability) -> "remote"
            else -> null
        }
        return location to modes
    }
    private fun website(s: String, linkedIn: Boolean): String? {
        val url = when {
            s.startsWith("https://", true) -> s
            Regex("""(?i)(?:www\.)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/[^\s]*)?""").matches(s) -> "https://$s"
            else -> return null
        }
        return try {
            if (linkedIn) BoundaryPolicy.linkedinProfileURL(url)
            else BoundaryPolicy.serviceOpportunityURL(url).takeIf { ProfileContract.websiteError(it) == null }
        } catch (_: IllegalArgumentException) { null }
    }
    private fun personalLink(s: String) = website(s, true) != null ||
        githubAccount.matches(s) && website(s, false) != null

    // Same 20 reviewed groups as ios/Sources/MobileApplicationClient.swift.
    private val reviewedGroups = listOf(
        "Software Engineer|مهندس برمجيات|مهندسة برمجيات",
        "Software Developer|مطور برمجيات|مطورة برمجيات",
        "Business Developer|مطور أعمال|مطورة أعمال",
        "Business Development Specialist|أخصائي تطوير أعمال|أخصائية تطوير أعمال",
        "Data Analyst|محلل بيانات|محللة بيانات",
        "Accountant|محاسب|محاسبة",
        "Financial Analyst|محلل مالي|محللة مالية",
        "Cybersecurity Analyst|محلل أمن سيبراني|محللة أمن سيبراني|Cyber Security Analyst",
        "Civil Engineer|مهندس مدني|مهندسة مدنية",
        "Mechanical Engineer|مهندس ميكانيكي|مهندسة ميكانيكية",
        "Electrical Engineer|مهندس كهربائي|مهندسة كهربائية",
        "Registered Nurse|ممرض مسجل|ممرضة مسجلة",
        "Pharmacist|صيدلي|صيدلاني|صيدلانية",
        "Dentist|طبيب أسنان|طبيبة أسنان",
        "Human Resources Specialist|أخصائي موارد بشرية|أخصائية موارد بشرية|HR Specialist",
        "Customer Service Representative|ممثل خدمة عملاء|ممثلة خدمة عملاء",
        "Procurement Specialist|أخصائي مشتريات|أخصائية مشتريات",
        "Project Manager|مدير مشروع|مديرة مشروع|مدير مشاريع|مديرة مشاريع",
        "Receptionist|موظف استقبال|موظفة استقبال",
        "Systems Analyst|محلل نظم|محللة نظم|System Analyst|محلل أنظمة|محللة أنظمة"
    ).map { it.split('|') }
    val reviewedTitles: Set<String> = reviewedGroups.flatten().toSet()
    private val titleByKey = reviewedTitles.associateBy(::key)
    private val canonicalTitle = reviewedGroups.flatMap { group -> group.map { it to group.first() } }.toMap()

    private fun label(line: String): Pair<String, String>? {
        val colon = separator.find(line)?.range?.first ?: return null
        val before = line.substring(0, colon).trim()
        var value = line.substring(colon + 1).trim()
        var label = before
        for (d in decorations) if (label.startsWith(d) && !label.endsWith(d) && value.startsWith(d)) {
            label = label.removePrefix(d)
            value = value.removePrefix(d).trim()
            break
        }
        return fields[key(plain(label))]?.let { it to plain(value) }
    }

    private fun heading(line: String): String {
        val prefix = line.substringBefore(':').substringBefore('：').substringBefore('|').trim()
        val full = key(plain(prefix))
        return if (full in sections || referenceStart.matches(full) || thirdPartyStart.matches(full)) full else key(plain(prefix.split(layoutGap, limit = 2).first()))
    }

    fun referenceHeading(line: String) = line.split('|').any { referenceStart.matches(heading(plain(it))) }

    // Same printed tool names as the iPhone header reader. Tools never become query terms.
    private val headerTools = setOf("python", "swift", "swiftui", "sql", "typescript", "javascript", "kotlin", "java",
        "rust", "go", "git", "aws", "figma", "xcode", "c++", "c#", ".net", "react", "node.js", "docker",
        "kubernetes", "ruby", "lua")

    private fun openingTitleWithTools(headline: String): String? {
        val columns = headline.split('|')
        if (columns.size != 2) return null
        val tools = columns[1].split('·', '•', ',', '،', '/', '&')
        if (tools.any { it.trim().lowercase(Locale.ROOT) !in headerTools }) return null
        return titleByKey[key(columns[0])]
    }

    private fun openingSpecialty(parts: List<String>): Boolean = parts.size in 1..2 && parts.all(String::isNotBlank) &&
        (engineerCue.containsMatchIn(key(parts.first())) || parts.size == 2 && headerRoleCue.containsMatchIn(parts.first())) &&
        (parts.size == 1 || key(parts.first()) in titleByKey || parts.last().any { it in "&·,+/" } ||
            parts.last().matches(Regex("""[\p{L}+#.]{2,30}"""))) &&
        parts.none { item ->
            val label = heading(item)
            headerNoise.containsMatchIn(key(item)) || label in sections || label in fields ||
                key(item) in cityCountries || locationPair(item) || email(item) != null || phone(item) != null ||
                referenceStart.matches(label) || thirdPartyStart.matches(label)
        }

    fun read(text: String): CVTextProfile {
        val values = mutableMapOf<String, MutableSet<String>>()
        val pairedPhones = mutableSetOf<String>()
        val independentPhones = mutableSetOf<String>()
        fun add(field: String, value: String?) {
            if (!value.isNullOrBlank()) values.getOrPut(field) { linkedSetOf() }.add(value)
        }
        val listValues = mutableMapOf<String, MutableList<String>>()
        fun addList(field: String, value: String) {
            val items = value.split(delimiter).map { plain(it) }.filter(String::isNotBlank)
            val validated = when (field) {
                "targetCountries" -> items.mapNotNull(::country)
                "workModes" -> items.mapNotNull { mode ->
                    when (key(mode)) {
                        "remote", "عن بعد", "عن بُعد" -> "remote"
                        "hybrid", "هجين", "مختلط" -> "hybrid"
                        "on-site", "onsite", "on site", "حضوري" -> "on-site"
                        else -> null
                    }
                }
                else -> items.mapNotNull { validText(it, 100) }
            }
            listValues.getOrPut(field) { mutableListOf() }.addAll(validated)
        }
        var conflictingLocation = false
        fun observe(field: String, v: String) {
            when (field) {
                "fullName" -> name(v)?.split(" ", limit = 2)?.let { parts ->
                    add("firstName", parts.first()); add("lastName", parts.getOrNull(1))
                }
                "firstName", "lastName" -> add(field, name(v))
                "email" -> add(field, email(v))
                "phone" -> add(field, phone(v))
                "website", "linkedin" -> add(field, website(v, field == "linkedin"))
                "city" -> add(field, name(v))
                "country" -> add(field, country(v))
                "location" -> {
                    val parts = v.split(',', '،').map(String::trim)
                    if (parts.size == 2) {
                        val city = name(parts[0])
                        val code = country(parts[1])
                        if (city != null && code != null) { add("city", city); add("country", code) }
                        else if (city != null) conflictingLocation = true
                    } else if (parts.size == 1) {
                        val code = country(v)
                        if (code != null) add("country", code)
                        else if (key(v) in cityCountries) add("city", name(v))
                    }
                }
                "headline" -> add(field, validText(v, 500))
                "experienceLevel" -> add(field, when (key(v)) {
                    "any", "any level", "أي مستوى", "أي" -> "any"
                    "entry", "entry level", "entry-level", "junior", "مبتدئ", "مبتدئة" -> "entry"
                    "mid", "mid level", "mid-level", "متوسط", "متوسطة" -> "mid"
                    "senior", "أقدم", "خبير", "خبيرة" -> "senior"
                    else -> null
                })
                "skills", "targetRoles", "targetCountries", "workModes" -> addList(field, v)
            }
        }

        var section = Section.OPENING
        var pendingList: String? = null
        var openingLines = 0
        var headerName: String? = null
        var headerRole: String? = null
        val headerContact = mutableSetOf<String>()
        val history = mutableListOf<String>()
        for (raw in text.lineSequence()) {
            val line = plain(raw)
            if (line.isBlank()) continue
            val parts = line.split('|').map { plain(it) }
            if (referenceHeading(line)) break
            // Employer headings can occur after a candidate field on the same line.
            val firstHeading = heading(parts.first())
            if (parts.any { thirdPartyStart.matches(heading(it)) } && (section != Section.WORK || thirdPartyStart.matches(firstHeading))) {
                section = Section.THIRD_PARTY
                pendingList = null
                continue
            }
            val laterSummary = parts.drop(1).any { sections[heading(it)] == Section.SUMMARY }
            if (laterSummary) {
                section = Section.SUMMARY
                pendingList = null
                continue
            }
            val pair = label(line)
            val h = heading(line)
            val nextSection = sections[h]
            val headingField = fields[h]
            val contact = section == Section.OPENING || section == Section.CONTACT
            if (nextSection != null && (pair == null || pair.second.isEmpty())) {
                pendingList = null
                // An employer's nested "Contact Information" is not a candidate contact block.
                section = if (nextSection == Section.CONTACT && section in setOf(Section.WORK, Section.THIRD_PARTY, Section.SUMMARY))
                    Section.THIRD_PARTY else nextSection
                continue
            }
            if (section == Section.OPENING && ++openingLines > 12) section = Section.BODY
            if (section == Section.THIRD_PARTY || section == Section.SUMMARY) continue
            if (section == Section.OPENING && openingLines == 2 && headerName != null)
                headerRole = line.takeIf { validText(it, 500) != null && (key(it) in titleByKey || openingSpecialty(parts)) }
            if (headingField in preferences && (pair == null || pair.second.isEmpty()) && line.indexOf('|') < 0 &&
                (section != Section.WORK || raw.trimStart().startsWith("#"))) {
                section = Section.PREFERENCES
                pendingList = headingField
                continue
            }
            if (pair?.first == "skills" && section in setOf(Section.WORK, Section.BODY)) section = Section.SKILLS
            if (section == Section.WORK) {
                if (parts.size >= 2 && parts[1].isNotBlank()) titleByKey[key(parts.first())]?.let(history::add)
                continue
            }
            val pairedPhoneCells = mutableSetOf<String>()
            val contactParts = if (contact) parts.flatMap { part ->
                val cells = part.split(',', '،').map(::plain)
                if (cells.size > 1 && cells.all { email(it) != null || phone(it) != null || personalLink(it) }) {
                    if (cells.any { email(it) != null }) pairedPhoneCells.addAll(cells.mapNotNull(::phone))
                    cells
                }
                else listOf(part)
            } else parts
            val contactValues = if (section == Section.OPENING && contactParts.size == 2 &&
                locationPair(contactParts[0]) && key(contactParts[1]) == "saudi national") contactParts.take(1)
                else contactParts
            val labels = parts.map(::label)
            if (labels.all { it != null } || pair != null) {
                // Never split a headline at an unlabelled pipe and feed only the clean prefix.
                val labelled = if (labels.all { it != null }) labels.filterNotNull() else listOfNotNull(pair)
                pendingList = null
                for ((field, v) in labelled) {
                    if (contact || field == "skills" || field in preferences && section in setOf(Section.PREFERENCES, Section.BODY, Section.SKILLS)) {
                        observe(field, v)
                        if (contact && field == "phone") phone(v)?.let(independentPhones::add)
                    }
                }
                if (section == Section.OPENING && openingLines in 3..6 && headerRole != null)
                    headerContact.addAll(values.keys.intersect(setOf("email", "phone", "city", "country")))
                continue
            }
            if (pendingList != null && section == Section.PREFERENCES) {
                val value = line.removePrefix("- ").removePrefix("• ").trim()
                observe(pendingList, value)
                if (value == line) pendingList = null
            } else if (section == Section.SKILLS) {
                val item = line.removePrefix("- ").removePrefix("• ").trim()
                if (line != item || delimiter.containsMatchIn(item) || Regex("""[\p{L}\p{M}\p{N}+#./-]+(?: [\p{L}\p{M}\p{N}+#./-]+){0,2}""").matches(item)) addList("skills", item)
            } else if (contact && (contactValues.size == 1 || contactValues.all {
                email(it) != null || phone(it) != null || it.startsWith("https://") || locationPair(it) || personalLink(it)
            })) {
                val originalPhones = parts.mapNotNull(::phone).toSet()
                val conflictingEmails = (values["email"].orEmpty() + contactValues.mapNotNull(::email)).size > 1
                for (item in contactValues) {
                    val openingLocation = if (section == Section.OPENING) openingLocationAndModes(item) else null
                    when {
                        email(item) != null -> observe("email", item)
                        phone(item) != null -> phone(item)?.let { found ->
                            val paired = found in pairedPhoneCells && found !in originalPhones
                            if (!paired || !conflictingEmails) {
                                observe("phone", item)
                                if (paired) pairedPhones.add(found) else independentPhones.add(found)
                            }
                        }
                        locationPair(item) -> observe("location", item)
                        openingLocation != null -> {
                            observe("location", openingLocation.first)
                            openingLocation.second?.let { addList("workModes", it) }
                        }
                        item.startsWith("https://") || personalLink(item) -> {
                            if (website(item, true) != null) observe("linkedin", item) else observe("website", item)
                        }
                    }
                }
                if (section == Section.OPENING && openingLines == 1 && name(line) != null && line.contains(' ')) headerName = line
                if (section == Section.OPENING && openingLines in 3..6 && headerRole != null)
                    headerContact.addAll(values.keys.intersect(setOf("email", "phone", "city", "country")))
            }
        }
        if ((values["email"]?.size ?: 0) > 1) values["phone"]?.removeAll(pairedPhones - independentPhones)
        val reviewedHeader = headerRole != null && key(headerRole) in titleByKey
        val anchoredSpecialty = headerRole != null && !reviewedHeader &&
            setOf("email", "phone", "city", "country").all { it in headerContact && values[it]?.size == 1 }
        if (headerName != null && headerRole != null && (reviewedHeader && ("email" in values || "phone" in values) || anchoredSpecialty)) {
            if ("firstName" !in values && "lastName" !in values) observe("fullName", headerName)
            if ("headline" !in values) observe("headline", headerRole)
        }
        val facts = values.mapNotNull { (field, candidates) ->
            val equivalent = candidates.map { titleByKey[key(it)]?.let(canonicalTitle::get) }.toSet()
            val value = candidates.singleOrNull() ?: candidates.firstOrNull()?.takeIf {
                field == "headline" && equivalent.size == 1 && null !in equivalent
            }
            value?.let { field to it }
        }.toMap().toMutableMap()
        val cityCode = facts["city"]?.let { cityCountries[key(it)] }
        if (conflictingLocation || listOf("city","country").any { (values[it]?.size ?: 0) > 1 } ||
            cityCode != null && facts["country"] != null && cityCode != facts["country"]) {
            facts.remove("city"); facts.remove("country")
        }
        for ((field, list) in listValues) {
            val ordered = if (field == "workModes") listOf("on-site", "hybrid", "remote").filter { it in list } else list.distinctBy(::key)
            val joined = ordered.joinToString(", ")
            if (joined.isNotEmpty() && ProfileContract.listError(joined, field, field == "targetCountries") == null) facts[field] = joined
        }
        val openingTitle = headerRole?.takeIf {
            anchoredSpecialty && headerName != null && facts["headline"] == it && facts.keys.containsAll(headerContact)
        }?.let(::openingTitleWithTools)
        return CVTextProfile(facts, queryTitles(facts, history, openingTitle), openingTitle)
    }

    fun queryTitles(facts: Map<String, String>, fallback: List<String>, openingTitle: String? = null): List<String> {
        fun allowed(raw: List<String>): List<String> {
            val matched = raw.mapNotNull { titleByKey[key(it)] }.distinct()
            // The Saudi feed also publishes English titles. Keep distinct occupations before spelling variants.
            return (matched.mapNotNull(canonicalTitle::get) + matched).distinct().take(6)
        }
        return allowed(ProfileContract.listItems(facts["targetRoles"].orEmpty()))
            .ifEmpty { allowed(listOfNotNull(openingTitle ?: facts["headline"])) }
            .ifEmpty { allowed(fallback) }
    }
}
