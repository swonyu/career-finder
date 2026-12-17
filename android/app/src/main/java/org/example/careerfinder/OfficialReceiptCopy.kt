package org.example.careerfinder

/** Display-only wording for the server's fixed requirements sentence.
 * Stored consent values, review state, and employer-authored text stay unchanged. */
internal object OfficialReceiptCopy {
    const val requirementPrefix = "This employer requires: "
    const val requirementSuffix = ". Review those fields before submitting."
    const val requirementTemplate = "This employer requires: {0}. Review those fields before submitting."
    val fieldLabels = mapOf(
        "name" to "Name",
        "email" to "Email",
        "resume" to "CV",
        "phone" to "Phone",
        "urls" to "Professional links",
        "comments" to "Additional information",
        "consentStore" to "Employer data-processing consent",
        "consentMarketing" to "Future contact permission",
    )

    fun display(
        text: String,
        arabic: Boolean,
        translate: (String) -> String,
        format: (String, List<String>) -> String,
        fallback: (String) -> String,
    ): String {
        val insertion = requirementInsertion(text, arabic, translate)
            ?: return if (text.startsWith(requirementPrefix) && text.endsWith(requirementSuffix)) text else fallback(text)
        return format(requirementTemplate, listOf(insertion))
    }

    fun requirementInsertion(reason: String, arabic: Boolean, translate: (String) -> String): String? {
        if (!reason.startsWith(requirementPrefix) || !reason.endsWith(requirementSuffix)) return null
        if (reason.length <= requirementPrefix.length + requirementSuffix.length) return null
        val middle = reason.substring(requirementPrefix.length, reason.length - requirementSuffix.length)
        val fields = middle.split(", ")
        if (fields.isEmpty() || fields.any { it !in fieldLabels }) return null
        return fields.joinToString(if (arabic) "، " else ", ") { translate(fieldLabels.getValue(it)) }
    }
}
