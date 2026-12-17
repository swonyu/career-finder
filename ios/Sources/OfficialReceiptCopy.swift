import Foundation

/// Presentation and field names for the service's fixed requirements sentence.
enum OfficialReceiptCopy {
    static let requirementPrefix = "This employer requires: "
    static let requirementSuffix = ". Review those fields before submitting."
    static let requirementTemplate = "This employer requires: {0}. Review those fields before submitting."
    static let fieldLabels = [
        "name": "Name",
        "email": "Email",
        "resume": "CV",
        "phone": "Phone",
        "urls": "Professional links",
        "comments": "Additional information",
        "consentStore": "Employer data-processing consent",
        "consentMarketing": "Future contact permission",
    ]

    static func display(
        _ text: String,
        arabic: Bool,
        translate: (String) -> String,
        format: (String, [String]) -> String,
        fallback: (String) -> String
    ) -> String {
        guard let insertion = requirementInsertion(text, arabic: arabic, translate: translate) else {
            return text.hasPrefix(requirementPrefix) && text.hasSuffix(requirementSuffix) ? text : fallback(text)
        }
        return format(requirementTemplate, [insertion])
    }

    static func requiredProfileFields(_ reason: String?) -> [String] {
        guard let reason, let fields = requirementFields(reason) else { return [] }
        return fields.filter { ["name", "email", "resume", "phone", "urls"].contains($0) }
    }

    static func requiredApplicationChoices(_ reason: String?) -> [String] {
        guard let reason, let fields = requirementFields(reason),
              fields.allSatisfy({ ["comments", "consentStore", "consentMarketing"].contains($0) }) else { return [] }
        return fields
    }

    static func requirementInsertion(_ reason: String, arabic: Bool, translate: (String) -> String) -> String? {
        guard let fields = requirementFields(reason) else { return nil }
        return fields.map { translate(fieldLabels[$0]!) }.joined(separator: arabic ? "، " : ", ")
    }

    private static func requirementFields(_ reason: String) -> [String]? {
        guard reason.hasPrefix(requirementPrefix), reason.hasSuffix(requirementSuffix),
              reason.count > requirementPrefix.count + requirementSuffix.count else { return nil }
        let start = reason.index(reason.startIndex, offsetBy: requirementPrefix.count)
        let end = reason.index(reason.endIndex, offsetBy: -requirementSuffix.count)
        let fields = String(reason[start..<end]).components(separatedBy: ", ")
        guard !fields.isEmpty, fields.allSatisfy({ fieldLabels[$0] != nil }) else { return nil }
        return fields
    }
}
