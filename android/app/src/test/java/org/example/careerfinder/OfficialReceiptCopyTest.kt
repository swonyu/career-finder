package org.example.careerfinder

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OfficialReceiptCopyTest {
    @Test fun everySupportedServerFieldHasOneHumanLabel() {
        assertEquals(
            setOf("name", "email", "resume", "phone", "urls", "comments", "consentStore", "consentMarketing"),
            OfficialReceiptCopy.fieldLabels.keys,
        )
    }

    private val english = mapOf(
        "Name" to "Name",
        "Professional links" to "Professional links",
        "Employer data-processing consent" to "Employer data-processing consent",
        "Future contact permission" to "Future contact permission",
        OfficialReceiptCopy.requirementTemplate to "This employer requires: {0}. Review those fields before submitting.",
    )
    private val arabic = mapOf(
        "Name" to "الاسم",
        "Professional links" to "الروابط المهنية",
        "Employer data-processing consent" to "الموافقة على معالجة جهة العمل للبيانات",
        "Future contact permission" to "الإذن بالتواصل مستقبلًا",
        OfficialReceiptCopy.requirementTemplate to "تطلب جهة العمل: {0}. راجع هذه الحقول قبل الإرسال.",
    )
    private val question = "Will this role require visa sponsorship?"

    private fun translate(catalog: Map<String, String>): (String) -> String = { catalog[it] ?: it }
    private fun format(catalog: Map<String, String>): (String, List<String>) -> String = { key, args ->
        args.foldIndexed(catalog[key] ?: key) { index, text, value -> text.replace("{$index}", value) }
    }

    @Test fun englishMapsOnlyServerFieldIds() {
        val reason = "This employer requires: name, urls, consentStore, consentMarketing. Review those fields before submitting."
        val shown = OfficialReceiptCopy.display(reason, false, translate(english), format(english)) { it }
        assertEquals(
            "This employer requires: Name, Professional links, Employer data-processing consent, Future contact permission. Review those fields before submitting.",
            shown,
        )
        assertFalse(shown.contains("consentStore"))
        assertFalse(shown.contains("consentMarketing"))
        assertFalse(shown.contains("\u2068"))
    }

    @Test fun arabicUsesApprovedLabelsOnlyForServerFieldIds() {
        val reason = "This employer requires: name, urls, consentMarketing. Review those fields before submitting."
        val shown = OfficialReceiptCopy.display(reason, true, translate(arabic), format(arabic)) { it }
        assertEquals("تطلب جهة العمل: الاسم، الروابط المهنية، الإذن بالتواصل مستقبلًا. راجع هذه الحقول قبل الإرسال.", shown)
    }

    @Test fun arbitraryEmployerTextAndStoredValuesPassThroughUnchanged() {
        val mimicked = "This employer requires: $question. Review those fields before submitting."
        val translateAnyTemplate: (String) -> String = { "translated unknown: $it" }
        assertNull(OfficialReceiptCopy.requirementInsertion(mimicked, true, translate(arabic)))
        assertEquals(mimicked, OfficialReceiptCopy.display(mimicked, true, translate(arabic), format(arabic), translateAnyTemplate))
        val lease = "The dispatch lease expired without a durable provider result. No automatic resend occurred."
        assertNull(OfficialReceiptCopy.requirementInsertion(lease, false, translate(english)))
        assertEquals(lease, OfficialReceiptCopy.display(lease, true, translate(arabic), format(arabic)) { it })
        assertEquals(question, OfficialReceiptCopy.display(question, true, translate(arabic), format(arabic)) { it })
        assertEquals("false", OfficialReceiptCopy.display("false", true, translate(arabic), format(arabic)) { it })
    }
}
