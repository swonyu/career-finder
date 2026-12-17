package org.example.careerfinder

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CVTextProfileReaderTest {
    // Source: the 20 fictional documents in synthetic-cv-text-fixtures.json on 8ebd0bbb.
    // Query expectations below are Android-specific literal catalog outputs.
    private data class Fixture(val id: String, val input: String, val expected: Map<String, String?>,
        val query: List<String>, val contains: Map<String, String> = emptyMap(),
        val avoidValues: List<String> = emptyList())
    private val fixtures = listOf(
        Fixture("malformed-headline", """
            Full name: Mira Quill
            Email: mira.quill@example.test
            Phone: +966 500000000
            Professional headline: Software Engineer Mira Quill
            City: Riyadh
            Work Experience
            Software Engineer | Fictional Studio | 2021–Present
        """.trimIndent(),
            mapOf("firstName" to "Mira", "lastName" to "Quill", "email" to "mira.quill@example.test", "phone" to "+966 500000000"), listOf("Software Engineer"),
            contains = mapOf("headline" to "Software Engineer Mira Quill")),
        Fixture("one-bad-target", """
            Full name: Mira Quill
            Email: mira.quill@example.test
            Target roles: Software Engineer Mira Quill, Clinical Data Analyst
        """.trimIndent(),
            mapOf("firstName" to "Mira", "lastName" to "Quill", "email" to "mira.quill@example.test"), emptyList(),
            contains = mapOf("targetRoles" to "Software Engineer Mira Quill")),
        Fixture("work-history-fallback", """
            Full name: Mira Quill
            Email: mira.quill@example.test
            Work Experience
            Mira Quill Software Engineer | Fictional Studio | 2023–Present
            Clinical Workflow Analyst | Fictional Studio | 2020–2022
        """.trimIndent(),
            mapOf("firstName" to "Mira", "lastName" to "Quill", "email" to "mira.quill@example.test"), emptyList()),
        Fixture("arabic-marks-tatweel", """
            الاسم الكامل: مَــرْيَم العَامِرِي
            البريد الإلكتروني: maryam@example.test
            المسميات المستهدفة: محللة بيانات مريم العامري، محللة نظم
        """.trimIndent(),
            mapOf("firstName" to "مَــرْيَم", "lastName" to "العَامِرِي", "email" to "maryam@example.test"), listOf("Systems Analyst", "محللة نظم"),
            contains = mapOf("targetRoles" to "محللة بيانات مريم العامري")),
        Fixture("ali-token-boundary", """
            Full name: Ali Example
            Email: ali@example.test
            Target roles: Quality Engineer
        """.trimIndent(),
            mapOf("firstName" to "Ali", "lastName" to "Example", "email" to "ali@example.test"), emptyList(),
            contains = mapOf("targetRoles" to "Quality Engineer")),
        Fixture("specialized-role", """
            Full name: Talia Vale
            Email: talia@example.test
            Target roles: Clinical Data Steward
        """.trimIndent(),
            mapOf("firstName" to "Talia", "lastName" to "Vale", "email" to "talia@example.test"), emptyList(),
            contains = mapOf("targetRoles" to "Clinical Data Steward")),
        Fixture("roleless-broad", """
            Full name: Nora Example
            Email: nora@example.test
            Education
            Diploma in archival practice
        """.trimIndent(),
            mapOf("firstName" to "Nora", "lastName" to "Example", "email" to "nora@example.test"), emptyList()),
        Fixture("single-character-name", """
            Full name: 李
            Email: li@example.test
            Professional headline: Software Engineer 李
            Work Experience
            Software Engineer | Fictional Studio | 2021–Present
        """.trimIndent(),
            mapOf("firstName" to "李", "lastName" to null, "email" to "li@example.test", "headline" to "Software Engineer 李"), listOf("Software Engineer")),
        Fixture("linkedin-handle", """
            Full name: Nora Vale
            Email: nora.vale@example.test
            LinkedIn: https://www.linkedin.com/in/quillorbit
            Professional headline: Software Engineer quillorbit
            Work Experience
            Software Engineer | Fictional Studio | 2021–Present
        """.trimIndent(),
            mapOf("firstName" to "Nora", "lastName" to "Vale", "email" to "nora.vale@example.test", "linkedin" to "https://www.linkedin.com/in/quillorbit", "headline" to "Software Engineer quillorbit"), listOf("Software Engineer")),
        Fixture("email-local-part", """
            Full name: Talia Vale
            Email: rarestarling@example.test
            Professional headline: Software Engineer rarestarling
            Work Experience
            Software Engineer | Fictional Studio | 2021–Present
        """.trimIndent(),
            mapOf("firstName" to "Talia", "lastName" to "Vale", "email" to "rarestarling@example.test", "headline" to "Software Engineer rarestarling"), listOf("Software Engineer")),
        Fixture("reviewed-occupation-collision", """
            Full name: Devon Rust
            Email: engineer@example.test
            LinkedIn: https://www.linkedin.com/in/quillorbit
            Portfolio: github.com/engineer
            Professional headline: Software Engineer
            Target roles: Rust Developer
        """.trimIndent(),
            mapOf("firstName" to "Devon", "lastName" to "Rust", "email" to "engineer@example.test", "linkedin" to "https://www.linkedin.com/in/quillorbit", "website" to "https://github.com/engineer", "headline" to "Software Engineer", "targetRoles" to "Rust Developer"), listOf("Software Engineer")),
        Fixture("prefixed-linkedin-handle", """
            Full name: Nora Vale
            Email: nora.vale@example.test
            LinkedIn: https://www.linkedin.com/in/quillorbit
            Professional headline: quillorbit Software Engineer
            Target roles: quillorbit Software Engineer
            Work Experience
            Clinical Workflow Analyst | Fictional Studio | 2021–Present
        """.trimIndent(),
            mapOf("firstName" to "Nora", "lastName" to "Vale", "email" to "nora.vale@example.test", "linkedin" to "https://www.linkedin.com/in/quillorbit", "headline" to "quillorbit Software Engineer", "targetRoles" to "quillorbit Software Engineer"), emptyList()),
        Fixture("github-account", """
            Full name: Nora Vale
            Email: nora@example.test
            Portfolio: github.com/quietnebula
            Professional headline: Software Engineer quietnebula
            Work Experience
            Clinical Workflow Analyst | Fictional Studio | 2021–Present
        """.trimIndent(),
            mapOf("firstName" to "Nora", "lastName" to "Vale", "email" to "nora@example.test", "website" to "https://github.com/quietnebula", "headline" to "Software Engineer quietnebula"), emptyList()),
        Fixture("compact-han-name", """
            Full name: 李
            Email: li@example.test
            Professional headline: Software Engineer李
            Work Experience
            Clinical Workflow Analyst | Fictional Studio | 2021–Present
        """.trimIndent(),
            mapOf("firstName" to "李", "lastName" to null, "email" to "li@example.test", "headline" to "Software Engineer李"), emptyList()),
        Fixture("markdown-english-reference", """
            # Fictional Candidate
            **Professional headline: Software Engineer**
            **City: Riyadh**
            **Country: Saudi Arabia**

            ## Projects
            Built C# tools with a method named __init__.
            ## References ##
            Full name: Rowan Referee
            Professional headline: Reference Coordinator
            City: London
            Country: United Kingdom
            Email: rowan.referee@example.test
            Phone: +44 20 7946 0123
            Target roles: Reference Coordinator
        """.trimIndent(),
            mapOf("headline" to "Software Engineer", "city" to "Riyadh", "country" to "SA", "email" to null, "targetRoles" to null, "phone" to null), listOf("Software Engineer"),
            avoidValues = listOf("Rowan", "Referee")),
        Fixture("markdown-arabic-reference", """
            # ليان مثال
            **المسمى الوظيفي: مهندسة برمجيات**
            **المدينة: الرياض**
            **الدولة: السعودية**

            ## Projects
            Built C# tools with a method named __init__.
            ## References ##
            Full name: Rowan Referee
            Professional headline: Reference Coordinator
            City: London
            Country: United Kingdom
            Email: rowan.referee@example.test
            Phone: +44 20 7946 0123
            Target roles: Reference Coordinator
        """.trimIndent(),
            mapOf("headline" to "مهندسة برمجيات", "city" to "الرياض", "country" to "SA", "email" to null, "targetRoles" to null, "phone" to null), listOf("Software Engineer", "مهندسة برمجيات"),
            avoidValues = listOf("Rowan", "Referee")),
        Fixture("markdown-mixed-reference", """
            # Fictional Applicant
            **المسمى الوظيفي:** Data Analyst
            __City__: Jeddah
            **الدولة: Saudi Arabia**
            Email: fictional.applicant@example.test

            ## Projects
            Built C# tools with a method named __init__.
            ## References ##
            Full name: Rowan Referee
            Professional headline: Reference Coordinator
            City: London
            Country: United Kingdom
            Email: rowan.referee@example.test
            Phone: +44 20 7946 0123
            Target roles: Reference Coordinator
        """.trimIndent(),
            mapOf("headline" to "Data Analyst", "city" to "Jeddah", "country" to "SA", "email" to "fictional.applicant@example.test", "targetRoles" to null, "phone" to null), listOf("Data Analyst"),
            avoidValues = listOf("Rowan", "Referee")),
        Fixture("later-candidate-contact-before-reference", """
            Full name: Ava Example
            Education
            Fictional Systems Institute
            Contact Information
            Email: ava@example.test
            Phone: +966 501234567
            Location: Riyadh, Saudi Arabia
            LinkedIn: https://www.linkedin.com/in/ava-example
            Portfolio: https://example.com/portfolio/ava
            References
            Bea Reviewer
            Email: bea@example.test
            LinkedIn: https://www.linkedin.com/in/bea-reviewer
            Portfolio: https://example.com/jobs
        """.trimIndent(),
            mapOf("email" to "ava@example.test", "phone" to "+966 501234567", "city" to "Riyadh", "country" to "SA", "linkedin" to "https://www.linkedin.com/in/ava-example", "website" to "https://example.com/portfolio/ava"), emptyList(),
            avoidValues = listOf("bea-reviewer", "bea@example", "/jobs")),
        Fixture("spaced-summary-candidate-vs-manager", """
            Full name: Nora Example
            City: Riyadh
            Country: Saudi Arabia
            Email: nora@example.test
            Summary    Contacted a former manager at manager@example.test.
            Exampleville, US
        """.trimIndent(),
            mapOf("city" to "Riyadh", "country" to "SA", "email" to "nora@example.test"), emptyList()),
        Fixture("compact-english-manual-safe", """
            Muna Lab
            Software Engineer
            Email: testing@example.test | Mobile: 050 123 4567 | Location: Riyadh, Saudi Arabia
        """.trimIndent(),
            mapOf("email" to "testing@example.test", "phone" to "050 123 4567", "city" to "Riyadh", "country" to "SA", "firstName" to "Muna", "lastName" to "Lab", "headline" to "Software Engineer"), listOf("Software Engineer")),
    )

    @Test fun extractedFictionalFixturesAndOutgoingTitles() {
        assertEquals(20, fixtures.size)
        for (f in fixtures) {
            val got = CVTextProfileReader.read(f.input)
            f.expected.forEach { (key, value) -> assertEquals(f.id + " " + key, value, got.facts[key]) }
            f.contains.forEach { (key, part) -> assertTrue(f.id + " " + key, got.facts[key].orEmpty().contains(part)) }
            for (fragment in f.avoidValues) assertFalse(f.id, got.facts.values.any { it.contains(fragment) })
            assertEquals(f.id + " permitted feed titles", f.query, got.queryTitles)
            assertTrue(f.id, got.queryTitles.all { it in CVTextProfileReader.reviewedTitles })
        }
    }

    @Test fun allFourteenKeysRequireExplicitEvidence() {
        val input = """
            Full name: Aya Vale
            Email: aya@example.test | Mobile: 050 123 4567 | Location: Riyadh, Saudi Arabia
            Professional headline: Clinical Data Steward
            Portfolio: https://example.com/aya | LinkedIn: https://www.linkedin.com/in/aya-vale
            Skills: Kotlin, C#, SQL
            Target roles: Clinical Data Steward, Data Analyst
            Target countries: Saudi Arabia, United Arab Emirates
            Career stage: mid-level
            Work preferences: hybrid, remote
        """.trimIndent()
        val result = CVTextProfileReader.read(input)
        assertEquals(mapOf(
            "firstName" to "Aya", "lastName" to "Vale", "email" to "aya@example.test", "phone" to "050 123 4567",
            "city" to "Riyadh", "country" to "SA", "headline" to "Clinical Data Steward", "skills" to "Kotlin, C#, SQL",
            "website" to "https://example.com/aya", "linkedin" to "https://www.linkedin.com/in/aya-vale",
            "targetRoles" to "Clinical Data Steward, Data Analyst", "targetCountries" to "SA, AE",
            "experienceLevel" to "mid", "workModes" to "hybrid, remote"
        ), result.facts)
        assertEquals(listOf("Data Analyst"), result.queryTitles)
    }

    @Test fun employerAndSummaryContactsDoNotBecomeCandidateFacts() {
        for (heading in listOf("Employer contact details", "Work Experience", "Summary    Former manager information", "Company: Fictional Studio")) {
            val input = "Full name: Ava Vale\n$heading\nContact Information\nEmail: hr@example.test\n" +
                "Phone: +966 501234567\nCity: Riyadh\nLinkedIn: https://www.linkedin.com/in/manager"
            assertEquals(heading, mapOf("firstName" to "Ava", "lastName" to "Vale"), CVTextProfileReader.read(input).facts)
        }
        val inline = CVTextProfileReader.read("Full name: Ava Vale\nEmployer: Fictional Studio | Email: hr@example.test\nPhone: +966 500000000")
        assertEquals(setOf("firstName", "lastName"), inline.facts.keys)
        val reference = CVTextProfileReader.read("Full name: Ava Vale\nProfessional references available on request\nContact Information\nEmail: ref@example.test")
        assertEquals(setOf("firstName", "lastName"), reference.facts.keys)
    }

    @Test fun explicitArabicPreferencesAndRolePriority() {
        val result = CVTextProfileReader.read("""
            الاسم الكامل: نور مثال
            المسمى الوظيفي: محاسب
            المسميات المستهدفة: محللة بيانات، مدير مشروع
            الدول المفضلة: السعودية، الإمارات
            مستوى الخبرة: متوسط
            تفضيلات العمل: حضوري، عن بعد
            الخبرات العملية
            مهندسة برمجيات | شركة افتراضية | 2022
        """.trimIndent())
        assertEquals(listOf("Data Analyst", "Project Manager", "محللة بيانات", "مدير مشروع"), result.queryTitles)
        assertEquals("SA, AE", result.facts["targetCountries"])
        assertEquals("mid", result.facts["experienceLevel"])
        assertEquals("on-site, remote", result.facts["workModes"])
    }

    @Test fun unknownsConflictsAndInvalidValuesStayAbsent() {
        for (location in listOf("Location: Riyadh, United Arab Emirates",
                "Location: Riyadh, Saudi Arabia\nCountry: United Arab Emirates",
                "City: Riyadh\nCity: Dubai\nCountry: Saudi Arabia")) {
            val result = CVTextProfileReader.read(location)
            assertFalse(result.facts.containsKey("city")); assertFalse(result.facts.containsKey("country"))
        }
        val noInference = CVTextProfileReader.read("""
            Email: ava@example.test | Mobile: +966 500000000
            Website: http://example.com/private | LinkedIn: https://www.linkedin.com/jobs
            Education
            Master of Software Engineering
            Role: Software Engineer
            Nationality: Saudi
            Consent: Yes
        """.trimIndent())
        assertEquals(setOf("email", "phone"), noInference.facts.keys)
        assertTrue(noInference.queryTitles.isEmpty())
    }

    @Test fun trulyCombinedLabelsAndContaminatedPipesAreDifferentInputs() {
        val ok = CVTextProfileReader.read("Professional headline: Software Engineer | Email: aria@example.test")
        assertEquals(listOf("Software Engineer"), ok.queryTitles)
        val compact = CVTextProfileReader.read("ari@example.test | +966 501234567 | الرياض، السعودية")
        assertEquals(mapOf("email" to "ari@example.test", "phone" to "+966 501234567", "city" to "الرياض", "country" to "SA"), compact.facts)
        val bad = CVTextProfileReader.read("Professional headline: Software Engineer | ariahandle")
        assertTrue(bad.queryTitles.isEmpty())
        val fromWork = CVTextProfileReader.read("Target roles: rarestarling Software Engineer\nHeadline: Software Engineer李\nWork Experience\nAccountant | Fictional Works | 2023")
        assertEquals(listOf("Accountant"), fromWork.queryTitles)
    }

    @Test fun canonicalPreferenceValuesAreIndependentOfInputOrder() {
        val parsed = CVTextProfileReader.read("Work modes: remote, on-site, hybrid\nCareer stage: Any")
        assertEquals("on-site, hybrid, remote", parsed.facts["workModes"])
        assertEquals("any", parsed.facts["experienceLevel"])
        assertTrue(CVTextProfileReader.read("Career stage: 6 years").facts.isEmpty())
    }

    @Test fun reviewedSpellingsAreCaseNormalizedDeduplicatedAndBounded() {
        val result = CVTextProfileReader.read("Target roles: software engineer, Software Engineer, HR Specialist, Cyber Security Analyst, " +
            "System Analyst, Accountant, Project Manager, Pharmacist, Private Candidate")
        assertEquals(listOf("Software Engineer", "Human Resources Specialist", "Cybersecurity Analyst", "Systems Analyst", "Accountant", "Project Manager"), result.queryTitles)
    }

    @Test fun bilingualEquivalentHeadlineAndArabicMarksKeepOneOccupation() {
        val bilingual = CVTextProfileReader.read("Professional headline: Software Engineer\nالمسمى الوظيفي: مهندس برمجيات")
        assertEquals("Software Engineer", bilingual.facts["headline"])
        assertEquals(listOf("Software Engineer"), bilingual.queryTitles)
        val marked = CVTextProfileReader.read("\u200fالمسمى الوظيفي: مُهندس بَرمجيات\u200e")
        assertEquals("مُهندس بَرمجيات", marked.facts["headline"])
        assertEquals(listOf("Software Engineer", "مهندس برمجيات"), marked.queryTitles)
        val different = CVTextProfileReader.read("Professional headline: Accountant\nالمسمى الوظيفي: مهندس برمجيات")
        assertFalse(different.facts.containsKey("headline"))
        assertTrue(different.queryTitles.isEmpty())
    }

    @Test fun verifiedSpecialtyHeadersFillLocalFactsWithoutSendingSpecialtyTerms() {
        val inline = "Jeddah, Saudi Arabia | intake@example.test | +966 501234567"
        val examples = listOf(
            Triple("LINA MASRI", "Museum Collection Operations | Cataloguing & Research", inline),
            Triple("LINA MASRI", "Creative Studio Operations | Contracts & Performance", inline),
            Triple("LINA MASRI", "Creative Studio Operations | Sourcing & Assurance", inline),
            Triple("MIRA QUILL", "AI Application Developer | Python · Swift",
                "Jeddah, Saudi Arabia · On-site, hybrid or remote\nintake@example.test | +966 501234567"),
            Triple("MIRA QUILL", "AI Application Developer | Python · Swift",
                "Jeddah, Saudi Arabia\nintake@example.test | +966 501234567"),
            Triple("ليلى مثال", "مطورة تطبيقات | Python · Swift",
                "Riyadh, Saudi Arabia | intake@example.test | +966 501234567"),
            Triple("MIRA QUILL", "Studio QA | Web, Mobile & API Testing", inline),
            Triple("MIRA QUILL", "Arabic AI Training & Model Evaluation | Transcription · Data", inline),
            Triple("MIRA QUILL", "AI Training & Model Evaluation | Ruby · Lua · C++", inline)
        )
        for ((name, role, contact) in examples) {
            val read = CVTextProfileReader.read("$name\n$role\n$contact")
            val names = name.split(' ', limit = 2)
            assertEquals(role, names.first(), read.facts["firstName"])
            assertEquals(role, names.last(), read.facts["lastName"])
            assertEquals(role, role, read.facts["headline"])
            assertEquals(role, if (contact.startsWith("Riyadh")) "Riyadh" else "Jeddah", read.facts["city"])
            assertEquals(role, "SA", read.facts["country"])
            assertEquals(role, "intake@example.test", read.facts["email"])
            assertEquals(role, "+966 501234567", read.facts["phone"])
            assertTrue("Specialty must remain local: $role", read.queryTitles.isEmpty())
        }
    }

    @Test fun unrelatedOpeningTextDoesNotBecomeCandidateIdentityOrHeadline() {
        val contact = "Jeddah, Saudi Arabia | intake@example.test | +966 501234567"
        for (second in listOf("References | Contact Details", "Open to Work | Find Your Next Opportunity",
            "Project Portfolio | Case Studies", "AI Application Developer | Contact Details",
            "AI Application Developer | Jeddah", "AI Application Developer — Open to Work",
            "Jeddah, Saudi Arabia | intake@example.test | +966 501234567", "Fictional museum collection work.")) {
            val read = CVTextProfileReader.read("LINA MASRI\n$second\n$contact")
            assertNull(second, read.facts["firstName"])
            assertNull(second, read.facts["headline"])
        }
        for (tail in listOf("Jeddah, Saudi Arabia", "Jeddah, Saudi Arabia | intake@example.test",
            "Work Experience\nMuseum Collection Operations | Fictional Studio",
            "Professional Summary\nFictional museum work.", "Education\nBachelor in Museum Studies",
            "Employer contact\nintake@example.test")) {
            val read = CVTextProfileReader.read("LINA MASRI\nMuseum Collection Operations | Cataloguing & Research\n$tail")
            assertNull(tail, read.facts["firstName"])
            assertNull(tail, read.facts["headline"])
        }
    }

    @Test fun openingAvailabilityStaysWithCandidateContactNotPastWorkOrProse() {
        for ((location, modes) in listOf(
            "Jeddah, Saudi Arabia (Saudi National) · On-site, hybrid or remote" to "on-site, hybrid, remote",
            "Jeddah, Saudi Arabia (Saudi National) — Available Full-Time (On-Site, Hybrid, or Remote)" to "on-site, hybrid, remote",
            "Jeddah, Saudi Arabia · Fully remote · Full-time or part-time" to "remote",
            "Jeddah, Saudi Arabia · Remote only" to "remote",
            "Jeddah, Saudi Arabia · 100% remote" to "remote"
        )) {
            val read = CVTextProfileReader.read("Nora Example\n$location\nnora@example.test")
            assertEquals(location, "Jeddah", read.facts["city"])
            assertEquals(location, "SA", read.facts["country"])
            assertEquals(location, modes, read.facts["workModes"])
            assertTrue(read.queryTitles.isEmpty())
        }
        val past = CVTextProfileReader.read("Nora Example\nJeddah, Saudi Arabia\nnora@example.test\n" +
            "Professional Experience\nJeddah, Saudi Arabia · Fully remote\nBuilt fictional training tools in a past role.")
        assertNull(past.facts["workModes"])
        val prose = CVTextProfileReader.read("Nora Example\n" +
            "Jeddah, Saudi Arabia · Worked fully remote on fictional tooling\nnora@example.test")
        assertNull(prose.facts["workModes"])
        val employer = CVTextProfileReader.read("Nora Example\nEmployer contact\n" +
            "Jeddah, Saudi Arabia · Remote only\nintake@example.test")
        assertNull(employer.facts["workModes"])
    }

    @Test fun anchoredEngineeringHeadersKeepFullHeadlineAndSearchOnlyReviewedRoleColumns() {
        val contact = "Jeddah, Saudi Arabia\nintake@example.test | +966 501234567"
        val arabicTitles = listOf("Software Engineer", "مهندسة برمجيات")
        for ((headline, expectedTitles) in listOf(
            "Software Engineer | Python · Kotlin" to listOf("Software Engineer"),
            "Software and AI Engineer" to emptyList(),
            "مهندسة برمجيات | Python · Kotlin" to arabicTitles,
            "مهندسة برمجيات وذكاء اصطناعي" to emptyList(),
            "مُهندسة برمجيات | Python · Kotlin" to arabicTitles,
            "Software Engineer | Python · Quill" to emptyList()
        )) {
            val read = CVTextProfileReader.read("MIRA QUILL\n$headline\n$contact")
            assertEquals(headline, "MIRA", read.facts["firstName"])
            assertEquals(headline, "QUILL", read.facts["lastName"])
            assertEquals(headline, headline, read.facts["headline"])
            assertEquals("Jeddah", read.facts["city"])
            assertEquals("SA", read.facts["country"])
            assertEquals("intake@example.test", read.facts["email"])
            assertEquals("+966 501234567", read.facts["phone"])
            assertEquals(headline, expectedTitles, read.queryTitles)
            val incomplete = CVTextProfileReader.read("MIRA QUILL\n$headline\nJeddah, Saudi Arabia\nintake@example.test")
            assertNull(incomplete.facts["firstName"])
            assertNull(incomplete.facts["headline"])
            assertTrue(incomplete.queryTitles.isEmpty())
        }
        val printed = "Software Engineer | Python · Kotlin"
        val labeled = CVTextProfileReader.read("Full name: Mira Quill\nProfessional headline: $printed\n$contact")
        assertEquals(printed, labeled.facts["headline"])
        assertTrue(labeled.queryTitles.isEmpty())
        val preferred = CVTextProfileReader.read("MIRA QUILL\n$printed\n$contact\nTarget roles: Data Analyst")
        assertEquals(listOf("Data Analyst"), preferred.queryTitles)
        for (headline in listOf("Degree in Software and AI Engineer", "Software Engineer | Contact Details",
            "Employer Software Engineer", "Software Engineer — Open to Work", "تطبيقات", "Operations",
            "غيرمهندسة برمجيات", "مهندسات برمجيات", "1مهندسة برمجيات", "مهندسة_برمجيات",
            "مهندسة‿برمجيات", "engineeré", "éengineer")) {
            val read = CVTextProfileReader.read("MIRA QUILL\n$headline\n$contact")
            assertNull(headline, read.facts["firstName"])
            assertNull(headline, read.facts["headline"])
            assertTrue(read.queryTitles.isEmpty())
        }
    }

    @Test fun slashToolsAndFourOpeningContactLinesKeepOnlyReviewedHeaderTitle() {
        val slash = "Software Engineer | Python / Kotlin"
        val accepted = "Software Engineer | Python · Kotlin"
        val packed = "Riyadh, Saudi Arabia | mira@example.org | +966 500000222"
        val spread = "Riyadh, Saudi Arabia\nmira@example.org\n+966 500000222"
        val fourLines = "City: Riyadh\nCountry: Saudi Arabia\nEmail: mira@example.org\nPhone: +966 500000222"
        for ((case, role, contact) in listOf(
            Triple("slash with packed anchors", slash, packed),
            Triple("late phone with accepted separator", accepted, spread),
            Triple("actual six printed lines", slash, spread),
            Triple("four separate contact lines", accepted, fourLines)
        )) {
            val text = "Mira Quill\n$role\n$contact\nSkills: Python, Kotlin"
            val read = CVTextProfileReader.read(text)
            assertEquals(case, "Mira", read.facts["firstName"])
            assertEquals(case, "Quill", read.facts["lastName"])
            assertEquals(case, role, read.facts["headline"])
            assertEquals(case, "Riyadh", read.facts["city"])
            assertEquals(case, "SA", read.facts["country"])
            assertEquals(case, "mira@example.org", read.facts["email"])
            assertEquals(case, "+966 500000222", read.facts["phone"])
            assertEquals(case, listOf("Software Engineer"), read.queryTitles)
        }
        for (section in listOf("Work Experience", "References")) {
            val text = "Mira Quill\n$slash\nRiyadh, Saudi Arabia\nmira@example.org\n$section\n+966 500000222"
            val read = CVTextProfileReader.read(text)
            assertNull(section, read.facts["headline"])
            assertTrue(section, read.queryTitles.isEmpty())
        }
        val unknownTool = CVTextProfileReader.read("Mira Quill\nSoftware Engineer | Python / Quill\n$packed")
        assertTrue("Unreviewed tool cannot enter the query", unknownTool.queryTitles.isEmpty())
    }

    @Test fun unlabelledCommaContactsKeepPrintedApplicantFacts() {
        val header = "Mira Quill\nSoftware Engineer | Applied AI and Full-Stack Development\n" +
            "Riyadh, Saudi Arabia | Saudi national\n"
        for ((contact, links) in listOf(
            "+966 50 123 4567, mira@example.invalid" to
                "github.com/miraquill, linkedin.com/in/mira-quill-123456/",
            "mira@example.invalid، +966 50 123 4567" to
                "linkedin.com/in/mira-quill-123456/، github.com/miraquill"
        )) {
            val read = CVTextProfileReader.read(header + contact + "\n" + links + "\nSummary\nFictional work.")
            assertEquals("Mira", read.facts["firstName"])
            assertEquals("Quill", read.facts["lastName"])
            assertEquals("Software Engineer | Applied AI and Full-Stack Development", read.facts["headline"])
            assertEquals("Riyadh", read.facts["city"])
            assertEquals("SA", read.facts["country"])
            assertEquals("mira@example.invalid", read.facts["email"])
            assertEquals("+966 50 123 4567", read.facts["phone"])
            assertEquals("https://github.com/miraquill", read.facts["website"])
            assertEquals("https://www.linkedin.com/in/mira-quill-123456", read.facts["linkedin"])
            assertEquals(emptyList<String>(), read.queryTitles)
        }
        val spaced = CVTextProfileReader.read("Mira Quill\nSoftware Engineer | Python · Kotlin\n" +
            "Riyadh, Saudi Arabia\nmira@example.invalid | +966 50 123 4567\n" +
            "https://github.com/miraquill | https://www.linkedin.com/in/mira-quill-123456/")
        assertEquals("mira@example.invalid", spaced.facts["email"])
        assertEquals("+966 50 123 4567", spaced.facts["phone"])
        assertEquals("https://github.com/miraquill", spaced.facts["website"])
        assertEquals("https://www.linkedin.com/in/mira-quill-123456", spaced.facts["linkedin"])
    }

    @Test fun commaContactsRejectConflictsAndThirdPartyValues() {
        val header = "Mira Quill\nSoftware Engineer | Applied AI and Full-Stack Development\n" +
            "Riyadh, Saudi Arabia | Saudi national\n"
        val conflictingPhones = CVTextProfileReader.read(header +
            "+966 50 123 4567, mira@example.invalid\n+966 50 222 3333، mira@example.invalid")
        assertNull(conflictingPhones.facts["phone"])
        val conflictingEmails = CVTextProfileReader.read(header +
            "Email: alpha@example.invalid\nEmail: beta@example.invalid\n" +
            "+966 50 222 3333, alpha@example.invalid")
        assertNull(conflictingEmails.facts["email"])
        assertNull(conflictingEmails.facts["phone"])
        val laterEmailConflict = CVTextProfileReader.read(header +
            "+966 50 222 3333, alpha@example.invalid\nEmail: beta@example.invalid")
        assertNull(laterEmailConflict.facts["email"])
        assertNull(laterEmailConflict.facts["phone"])
        val independentlyPrintedPhone = CVTextProfileReader.read(header +
            "Phone: +966 50 222 3333\nEmail: alpha@example.invalid\nEmail: beta@example.invalid")
        assertEquals("+966 50 222 3333", independentlyPrintedPhone.facts["phone"])
        val conflictingWebsites = CVTextProfileReader.read(header +
            "+966 50 123 4567, mira@example.invalid\n" +
            "github.com/miraquill, linkedin.com/in/mira-quill-123456/\n" +
            "github.com/anotherquill، linkedin.com/in/mira-quill-123456/")
        assertNull(conflictingWebsites.facts["website"])
        val conflictingLinkedIn = CVTextProfileReader.read(header +
            "+966 50 123 4567, mira@example.invalid\n" +
            "linkedin.com/in/mira-quill-123456/, linkedin.com/in/another-quill/")
        assertNull(conflictingLinkedIn.facts["linkedin"])
        for (boundary in listOf("References", "Reference:", "Referee:", "Employer contact", "Employer contact:",
            "Recruiter contact:")) {
            val read = CVTextProfileReader.read(header + "+966 50 123 4567, mira@example.invalid\n" +
                "$boundary\n+966 50 222 3333, ref@example.invalid\n" +
                "github.com/referenceuser, linkedin.com/in/reference-user/")
            assertEquals("mira@example.invalid", read.facts["email"])
            assertEquals("+966 50 123 4567", read.facts["phone"])
            assertNull(read.facts["website"])
            assertNull(read.facts["linkedin"])
        }
        val jobLink = CVTextProfileReader.read(header +
            "+966 50 123 4567, mira@example.invalid\ngithub.com/miraquill, linkedin.com/jobs")
        assertNull(jobLink.facts["website"])
        assertNull(jobLink.facts["linkedin"])
        for (bad in listOf("robot@github.com/miraquill, linkedin.com/in/robot-user/",
            "github.com/user,archive/path")) {
            val read = CVTextProfileReader.read(header + "+966 50 123 4567, mira@example.invalid\n" + bad)
            assertNull(read.facts["website"])
            assertNull(read.facts["linkedin"])
        }
    }

    @Test fun recruiterOccupationAndIndependentPipePhoneKeepTheirOwnEvidence() {
        for (role in listOf("Recruiter", "Recruiter contact specialist")) {
            val occupation = CVTextProfileReader.read("Mira Quill\n$role\n" +
                "Riyadh, Saudi Arabia | mira@example.invalid | +966 50 123 4567")
            assertEquals(role, "Riyadh", occupation.facts["city"])
            assertEquals(role, "mira@example.invalid", occupation.facts["email"])
            assertEquals(role, "+966 50 123 4567", occupation.facts["phone"])
        }
        val inlineRecruiter = CVTextProfileReader.read("Mira Quill\nEmail: mira@example.invalid | " +
            "Recruiter contact: Fictional Agent\n+966 50 222 3333, recruiter@example.invalid")
        assertNull(inlineRecruiter.facts["email"])
        assertNull(inlineRecruiter.facts["phone"])

        val mixed = CVTextProfileReader.read("Mira Quill\n" +
            "Software Engineer | Applied AI and Full-Stack Development\n" +
            "Riyadh, Saudi Arabia | Saudi national\n" +
            "+966 50 123 4567 | mira@example.invalid | " +
            "github.com/miraquill, linkedin.com/in/mira-quill-123456/\n" +
            "Email: another@example.invalid")
        assertNull(mixed.facts["email"])
        assertEquals("+966 50 123 4567", mixed.facts["phone"])
        assertEquals("https://github.com/miraquill", mixed.facts["website"])
        assertEquals("https://www.linkedin.com/in/mira-quill-123456", mixed.facts["linkedin"])
    }
}
