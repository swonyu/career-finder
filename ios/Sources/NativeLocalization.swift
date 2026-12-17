import Foundation

/// Translate app-owned labels at every typed level, preserving all string payloads.
func nativeDisplayValue(_ value: ApplicationValue?, appCopy: (String) -> String) -> String {
    guard let value else { return appCopy("Not provided") }
    switch value {
    case .string(let text): return text
    case .bool(let enabled): return appCopy(enabled ? "Yes" : "No")
    case .null: return appCopy("Not provided")
    case .array(let values): return values.map { nativeDisplayValue($0, appCopy: appCopy) }.joined(separator: ", ")
    case .object: return appCopy("Additional details")
    case .number: return value.display
    }
}

/// Comparison-only Saved search. Never use this value as a record key or exported text.
enum NativeSavedSearch {
    static func normalized(_ value: String) -> String {
        let canonical = value.precomposedStringWithCanonicalMapping
        let scalars = canonical.unicodeScalars.filter { scalar in
            scalar.value != 0x0640 && !(0x064B...0x0652).contains(scalar.value) && scalar.value != 0x0670
        }
        return String(String.UnicodeScalarView(scalars)).lowercased(with: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
    }
    static func terms(_ query: String) -> [String] {
        normalized(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }
    static func matches(_ fields: [String], query: String) -> Bool {
        matches(fields, terms: terms(query))
    }
    static func matches(_ fields: [String], terms requested: [String]) -> Bool {
        guard !requested.isEmpty else { return true }
        let searchable = normalized(fields.joined(separator: " "))
        return requested.allSatisfy { searchable.contains($0) }
    }
}

/// Saved list filters. The visible choice stays on screen; this value is not stored with a record.
enum NativeSavedFilter: String, CaseIterable, Identifiable {
    case active = "Active", closed = "Closed"
    case all = "All", applied = "Applied", followUps = "Follow-ups"
    var id: String { rawValue }

    func includes(closed: Bool) -> Bool {
        switch self {
        case .active: return !closed
        case .closed: return closed
        case .all, .applied, .followUps: return true
        }
    }
}

/// Read-only organization of existing Saved rows. Never use these display keys as record identities.
enum NativeSavedSort: String, CaseIterable, Identifiable {
    case title = "Job title", employer = "Employer", trackingStage = "Application stage"
    var id: String { rawValue }
}

struct NativeSavedGroup<Row>: Identifiable {
    let id: String
    /// nil is the ungrouped list; an empty string is an employer that was not recorded.
    let employer: String?
    let rows: [Row]
}

enum NativeSavedOrganization {
    static func groups<Row>(_ rows: [Row], sort: NativeSavedSort, grouped: Bool, locale: Locale,
                            title: (Row) -> String, employer: (Row) -> String,
                            identity: (Row) -> String, stageRank: (Row) -> Int = { _ in 0 }) -> [NativeSavedGroup<Row>] {
        func company(_ row: Row) -> String { employer(row).trimmingCharacters(in: .whitespacesAndNewlines) }
        func compare(_ a: String, _ b: String) -> ComparisonResult {
            if a.isEmpty != b.isEmpty { return a.isEmpty ? .orderedDescending : .orderedAscending }
            return a.compare(b, options: [.caseInsensitive, .numeric, .diacriticInsensitive], locale: locale)
        }
        let sorted = rows.sorted { a, b in
            if sort == .trackingStage {
                let left = stageRank(a), right = stageRank(b)
                if left != right { return left < right }
            }
            let fields = sort == .employer ? [(company(a), company(b)), (title(a), title(b))]
                : [(title(a), title(b)), (company(a), company(b))]
            for (left, right) in fields {
                let order = compare(left, right)
                if order != .orderedSame { return order == .orderedAscending }
            }
            return identity(a) < identity(b)
        }
        guard grouped else {
            return sorted.isEmpty ? [] : [NativeSavedGroup(id: "all", employer: nil, rows: sorted)]
        }
        let buckets = Dictionary(grouping: sorted) { NativeSavedSearch.normalized(company($0)) }
        return buckets.keys.sorted { a, b in
            let order = compare(a, b)
            return order == .orderedSame ? a < b : order == .orderedAscending
        }.map { key in
            let members = buckets[key]!
            return NativeSavedGroup(id: "employer:" + key, employer: company(members[0]), rows: members)
        }
    }
}

/// How an empty Saved list recovers. The decision reads the query and filter only.
enum NativeSavedEmptyRecovery: Equatable {
    case noActiveJobs, noClosedJobs
    /// Follow-ups is selected and this filter has no dated follow-up, even with the query removed.
    case noSavedFollowUps
    /// A search is hiding dated follow-ups. Clearing it leaves Follow-ups selected.
    case noFollowUpsMatch
    /// A search is hiding rows in the current filter. Clearing it leaves that filter selected.
    case noMatchesClearQuery
    /// The current filter has nothing to show once the query is empty, so recovery returns to every saved row.
    case noMatchesShowAll

    var title: String {
        switch self {
        case .noActiveJobs: return "No active saved jobs."
        case .noClosedJobs: return "No closed saved jobs."
        case .noSavedFollowUps: return "No follow-ups to show."
        case .noFollowUpsMatch: return "No follow-ups match."
        case .noMatchesClearQuery, .noMatchesShowAll: return "No saved roles match this view."
        }
    }
    var message: String {
        switch self {
        case .noActiveJobs: return "Open a closed job to change its stage."
        case .noClosedJobs: return "Jobs you mark Closed appear here."
        case .noSavedFollowUps: return "Open an opportunity and add a follow-up date to Your record."
        case .noFollowUpsMatch, .noMatchesClearQuery:
            return "Your opportunities are still here. Try another term or clear the search."
        case .noMatchesShowAll:
            return "Your opportunities are still here. Try another term or show all records."
        }
    }
    var buttonTitle: String {
        switch self {
        case .noFollowUpsMatch, .noMatchesClearQuery: return "Clear search"
        case .noActiveJobs, .noClosedJobs, .noSavedFollowUps, .noMatchesShowAll: return "Show all opportunities"
        }
    }
    /// False when the button clears only the query. That action must not change the selected filter.
    var resetsFilterToAll: Bool {
        switch self {
        case .noFollowUpsMatch, .noMatchesClearQuery: return false
        case .noActiveJobs, .noClosedJobs, .noSavedFollowUps, .noMatchesShowAll: return true
        }
    }

    static func decide(filter: NativeSavedFilter, query: String, currentFilterHasRowsWithoutQuery: Bool) -> NativeSavedEmptyRecovery {
        if !currentFilterHasRowsWithoutQuery {
            switch filter {
            case .active: return .noActiveJobs
            case .closed: return .noClosedJobs
            case .followUps: return .noSavedFollowUps
            case .all, .applied: return .noMatchesShowAll
            }
        }
        if !NativeSavedSearch.terms(query).isEmpty {
            return filter == .followUps ? .noFollowUpsMatch : .noMatchesClearQuery
        }
        return .noMatchesShowAll
    }
}

#if os(iOS)
import SwiftUI

/// A display preference only: accounts, workspace records and wire values are unchanged.
enum NativeLanguage: String, CaseIterable, Identifiable {
    case system, en, ar
    var id: String { rawValue }
    var title: String { switch self { case .system: "Device language"; case .en: "English"; case .ar: "العربية" } }
    var locale: Locale {
        if self != .system { return Locale(identifier: self == .ar ? "ar@numbers=arab" : rawValue) }
        let supported = Locale.preferredLanguages.compactMap { Locale(identifier: $0).language.languageCode?.identifier }
            .first { $0 == "ar" || $0 == "en" } ?? "en"
        return Locale(identifier: supported == "ar" ? "ar@numbers=arab" : supported)
    }
    var direction: LayoutDirection { locale.language.languageCode?.identifier == "ar" ? .rightToLeft : .leftToRight }
    @MainActor static var storageKey: String {
        #if DEBUG
        if CareerAppEnvironment.isUIAcceptance {
            return "career.display.language.acceptance." + (ProcessInfo.processInfo.environment["CAREER_UI_TEST_ID"] ?? "fixture")
        }
        #endif
        return "career.display.language"
    }
}

/// Observe locale changes without recreating stores or discarding a view's drafts.
@propertyWrapper
struct NativeLocalization: DynamicProperty {
    @Environment(\.locale) private var locale
    var wrappedValue: NativeCopy { NativeCopy(locale: locale) }
}

struct NativeCopy {
    let locale: Locale
    private var isArabic: Bool { locale.language.languageCode?.identifier == "ar" }
    private var bundle: Bundle {
        guard let path = Bundle.main.path(forResource: isArabic ? "ar" : "en", ofType: "lproj"),
              let localized = Bundle(path: path) else { return .main }
        return localized
    }
    private struct Template: Decodable {
        let key: String
        let parts: [String]
        let arguments: Int
    }
    private static let templates: [Template] = {
        guard let url = Bundle.main.url(forResource: "NativeCopyTemplates", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([Template].self, from: data) else { return [] }
        return entries.filter { item in
            item.arguments > 0 && item.arguments <= 12 && item.parts.count == item.arguments + 1
                && !item.parts.dropFirst().dropLast().contains("")
                && item.parts.joined().count >= 6
        }
    }()
    private func arguments(in text: String, for template: Template) -> [String]? {
        guard text.hasPrefix(template.parts[0]) else { return nil }
        var cursor = text.index(text.startIndex, offsetBy: template.parts[0].count)
        var values: [String] = []
        for index in 1...template.arguments {
            let delimiter = template.parts[index]
            if delimiter.isEmpty && index == template.arguments {
                values.append(String(text[cursor...])); cursor = text.endIndex
            } else if index == template.arguments {
                guard text.hasSuffix(delimiter) else { return nil }
                let start = text.index(text.endIndex, offsetBy: -delimiter.count)
                guard start >= cursor else { return nil }
                values.append(String(text[cursor..<start])); cursor = text.endIndex
            } else {
                guard let match = text.range(of: delimiter, range: cursor..<text.endIndex) else { return nil }
                values.append(String(text[cursor..<match.lowerBound])); cursor = match.upperBound
            }
        }
        return cursor == text.endIndex ? values : nil
    }
    private func value(_ key: String) -> String? {
        let missing = "__career_copy_missing__"
        let value = bundle.localizedString(forKey: key, value: missing, table: "Localizable")
        return value == missing ? nil : value
    }
    private func interpolate(_ format: String, _ arguments: [String]) -> String {
        // Replace only original resource placeholders; inserted user text is not interpreted again.
        let expression = try! NSRegularExpression(pattern: "\\{([0-9]+)\\}")
        var result = format
        let matches = expression.matches(in: format, range: NSRange(format.startIndex..., in: format))
        for match in matches.reversed() {
            guard let numberRange = Range(match.range(at: 1), in: format), let index = Int(format[numberRange]),
                  arguments.indices.contains(index), let range = Range(match.range, in: result) else { continue }
            let argument = arguments[index]
            result.replaceSubrange(range, with: isArabic ? "\u{2068}" + argument + "\u{2069}" : argument)
        }
        return result
    }
    /// Keep each Latin phrase in one isolate so multiword names retain their word order.
    /// Only internal token punctuation is included; sentence punctuation stays outside.
    /// This applies only to localized app-owned text, before inserting original payloads.
    private func isolateLatinRuns(_ text: String) -> String {
        // Join ordinary/nonbreaking spaces, but never placeholders, tabs or newlines.
        let expression = try! NSRegularExpression(
            pattern: #"[A-Za-z][A-Za-z0-9]*(?:[._+-][A-Za-z0-9]+)*(?:[ \u00A0\u202F]+[A-Za-z0-9]+(?:[._+-][A-Za-z0-9]+)*)*"#)
        let matches = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
        var result = text
        for match in matches.reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            let phrase = String(result[range])
            result.replaceSubrange(range, with: "\u{2068}" + phrase + "\u{2069}")
        }
        return result
    }

    func callAsFunction(_ text: String) -> String {
        guard isArabic else { return text }
        if let direct = value(text) { return isolateLatinRuns(direct) }
        guard text.utf16.count <= 12_000 else { return text }
        for template in Self.templates {
            guard let arguments = arguments(in: text, for: template), let translated = value(template.key) else { continue }
            return interpolate(isolateLatinRuns(translated), arguments)
        }
        return text
    }
    func contextualLabel(_ key: String) -> String {
        isArabic ? self(key) : value(key) ?? key
    }
    /// Typed labels and container captions are app copy; string payload fields stay original.
    func displayValue(_ value: ApplicationValue?) -> String {
        nativeDisplayValue(value, appCopy: { self($0) })
    }
    func format(_ key: String, _ arguments: [String]) -> String {
        let translated = isArabic ? value(key) ?? key : key
        return interpolate(isArabic ? isolateLatinRuns(translated) : translated, arguments)
    }
    /// App errors only. Unknown details are preserved under a general localized prefix.
    func message(_ text: String) -> String {
        let translated = self(text)
        guard isArabic, translated == text,
              !text.unicodeScalars.contains(where: { (0x0600...0x06ff).contains($0.value) }),
              text.range(of: "[A-Za-z]", options: .regularExpression) != nil else { return translated }
        return self("This action could not be completed. Original details:") + "\n\u{2068}" + text + "\u{2069}"
    }
    /// Compose translated captions around original country/city/role preferences.
    func criteriaSummary(_ profile: NativeProfile) -> String {
        let country = profile.effectiveCountry.isEmpty ? self("Any covered country")
            : locale.localizedString(forRegionCode: profile.effectiveCountry) ?? profile.effectiveCountry
        var parts = [country, profile.effectiveCity.isEmpty ? self("Any city in that scope") : profile.effectiveCity]
        if let role = profile.roleKeywords, !role.isEmpty { parts.append(format("Role words: {0}", [role])) }
        if profile.hasPayFloor, let amount = profile.minimumMonthlyAmount {
            let formatter = NumberFormatter(); formatter.locale = locale; formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 0
            parts.append(format("Minimum SAR {0}/month", [formatter.string(from: NSNumber(value: amount)) ?? String(Int(amount))]))
            parts.append(self(profile.hidesUnverifiedSalary ? "Unverified salaries hidden" : "Unverified salaries shown"))
        } else { parts.append(self("No pay floor")) }
        return parts.joined(separator: " · ")
    }
    func civilDate(_ value: String) -> String {
        PhoneRecordDay.date(value).map { date($0) } ?? value
    }
    /// Preserve source civil days and the user's selected display zone, changing only language.
    func sourceDate(_ value: String, profile: NativeProfile, includeTime: Bool = false) -> String {
        guard let parsed = CareerFeed.parsedDate(value) else { return self("Not stated") }
        let dateOnly = value.count == 10
        let selectedZone = TimeZone(identifier: dateOnly ? "Asia/Riyadh" : profile.effectiveTimeZone) ?? .current
        let formatter = DateFormatter(); formatter.locale = locale; formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = selectedZone; formatter.dateStyle = .medium
        formatter.timeStyle = includeTime && !dateOnly ? .short : .none
        guard includeTime && !dateOnly else { return formatter.string(from: parsed) }
        let offset = selectedZone.secondsFromGMT(for: parsed)
        let offsetLabel = String(format: "UTC%@%02d:%02d", offset < 0 ? "−" : "+", abs(offset) / 3600, (abs(offset) % 3600) / 60)
        return formatter.string(from: parsed) + " · " + profile.effectiveTimeZone + " (" + offsetLabel + ")"
    }
    func time(_ date: Date) -> String {
        let formatter = DateFormatter(); formatter.locale = locale
        formatter.calendar = Calendar(identifier: .gregorian); formatter.timeStyle = .short
        return formatter.string(from: date)
    }
    func date(_ date: Date, includeTime: Bool = false) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateStyle = .medium
        formatter.timeStyle = includeTime ? .short : .none
        return formatter.string(from: date)
    }

    func postingAge(_ published: Date, now: Date = Date()) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Riyadh") ?? .gmt
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: published),
                                          to: calendar.startOfDay(for: now)).day ?? -1
        guard (0...30).contains(days) else { return date(published) }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.dateTimeStyle = .named
        return formatter.localizedString(from: DateComponents(day: -days))
    }

    func publishedExperience(_ fact: PublishedPostingExperience) -> String? {
        guard !fact.value.isEmpty, fact.value.count <= 50 else { return nil }
        // Earlier responses carried only the original value.
        guard let quantity = fact.quantity, let unit = fact.unit else { return fact.value }
        guard (0...99).contains(quantity), unit == "month" || unit == "year" else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let formatter = DateComponentsFormatter()
        formatter.calendar = calendar
        formatter.unitsStyle = .full
        formatter.allowedUnits = unit == "year" ? .year : .month
        formatter.zeroFormattingBehavior = .pad
        func duration(_ number: Int) -> String? {
            formatter.string(from: unit == "year" ? DateComponents(year: number) : DateComponents(month: number))
        }
        guard let lower = duration(quantity) else { return nil }
        if let upper = fact.upperQuantity {
            guard (quantity...99).contains(upper), fact.atLeast != true, let upperText = duration(upper) else { return nil }
            if upper == quantity { return lower }
            // Arabic singular and dual may omit the numeral. Retain the whole unit in that case.
            let numbers = IntegerFormatStyle<Int>.number.locale(locale)
            if upperText.contains(upper.formatted(numbers)) {
                return format("{0} to {1}", [quantity.formatted(numbers), upperText])
            }
            return format("{0} – {1}", [lower, upperText])
        }
        return fact.atLeast == true ? format("{0} or more", [lower]) : lower
    }

    func publishedPay(_ pay: PublishedPostingPay?) -> String? {
        guard let pay, pay.currency.count == 3,
              pay.currency.utf8.allSatisfy({ (65...90).contains($0) }) else { return nil }
        let number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...3)).locale(locale)
        let amounts = [pay.min, pay.max].compactMap { $0 }
        guard !amounts.isEmpty, amounts.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        let amount: String
        switch (pay.min, pay.max) {
        case let (lower?, upper?) where lower <= upper:
            amount = lower == upper ? lower.formatted(number) :
                format("{0}–{1}", [lower.formatted(number), upper.formatted(number)])
        case let (lower?, nil): amount = format("From {0}", [lower.formatted(number)])
        case let (nil, upper?): amount = format("Up to {0}", [upper.formatted(number)])
        default: return nil
        }
        switch pay.interval {
        case "hour": return format("{0} {1} per hour", [amount, pay.currency])
        case "month": return format("{0} {1} per month", [amount, pay.currency])
        case "year": return format("{0} {1} per year", [amount, pay.currency])
        default: return nil
        }
    }
}


/// Localized export captions are constructed before the editable preview. Imported
/// values and any edits made in that preview are never passed through a translator.
extension NativeCopy {
    private func profileNote(_ profile: NativeProfile) -> String {
        format("SELF-ENTERED PROFILE — verify before using\nRelevant years: {0}\nDegree and certifications: {1}\nTools and responsibilities: {2}\nAchievements: {3}", [profile.years.isEmpty ? self("Not provided") : profile.years, profile.degree, profile.skills, profile.achievements])
    }
    /// The catalog fit phrase only. Research and employer wording stays as stored.
    private func spokenNoteFit(_ fit: String) -> String {
        fit == "Needs review" ? self(fit) : fit
    }

    /// Built-in preparation phrases only. Research and employer wording stays as stored.
    private func spokenNotePhrase(_ text: String) -> String {
        switch text {
        case "Read the official description", "Tailor your evidence", "Apply personally", "Keep the confirmation", "Review this step",
             "Check that the position is open and compare all mandatory requirements.",
             "Use two actual achievements relevant to the responsibilities.",
             "Open the employer application, review your answers and attachments, then submit when ready.",
             "Save the acknowledgement and update your application status.":
            return self(text)
        default:
            return text
        }
    }

    @MainActor func note(for job: CareerJob, in store: NativeCareerStore, includeProfile: Bool = false) -> String {
        guard isArabic else { return store.note(for: job, includeProfile: includeProfile) }
        let researchDate = job.researchCheckedAt ?? (store.isCurrentResearch(job) ? store.research.checkedAt : nil)
        let archived = job.kind == "archived" || (!store.isCurrentResearch(job) && job.rank != nil)
        let salary = researchDate.map { format("Salary was not disclosed in the research checked {0}.", [sourceDate($0, profile: store.workspace.profile)]) }
            ?? self(archived ? "Original research check date is unavailable. Recheck salary." : "Salary was not checked for this live lead.")
        let history = archived ? self("\nArchived saved research; this role is not in the current shortlist.\n") : ""
        let checked = store.employerObservation(job).lastCheckedAt.map { sourceDate($0, profile: store.workspace.profile) } ?? self("Not recorded")
        let deadline = job.closes.flatMap { $0.isEmpty ? nil : sourceDate($0, profile: store.workspace.profile) } ?? self("Not published")
        let header = format("APPLICATION PREPARATION — {0}\n{1} · {2}\n{3}{4}\n\nEmployer checked: {5}\nListed deadline: {6}\nDate-only deadlines use Riyadh calendar days. Past checks and listed deadlines do not establish current availability; recheck with the employer.\n\nFit: {7}\n{8}\n\nConfirm first:\n", [job.title, job.company, job.location, job.applicationURL?.absoluteString ?? job.url, history, checked, deadline, spokenNoteFit(job.fit), job.summary])
        let requirements = job.requirements.map { "• " + $0 }.joined(separator: "\n")
        let steps = job.applicationSteps.enumerated().map { item in
            String(item.offset + 1) + ". " + spokenNotePhrase(item.element.first ?? "") + ": " + (item.element.count > 1 ? spokenNotePhrase(item.element[1]) : "")
        }.joined(separator: "\n\n")
        return header + requirements + self("\n\nSteps:\n") + steps + (includeProfile ? "\n\n" + profileNote(store.workspace.profile) : "")
            + format("\n\nStatus: {0}\n", [self(store.status(for: job))]) + salary + self(" Review and submit personally on the employer website.")
    }
    @MainActor private func recordNote(_ id: String, in store: NativeCareerStore) -> String {
        let record = store.applicationRecords[id], draft = store.recordDrafts[id]
        let applied = record.map { $0.appliedAt.isEmpty ? self("Not recorded") : civilDate($0.appliedAt) } ?? self("Not recorded")
        var result = format("\nApplication date (self-entered): {0}\nReceipt / record note (self-entered): {1}", [applied, record?.receiptNote ?? self("Not recorded")])
        if let record {
            let edited = ApplicationReviewPolicy.date(record.updatedAt).map { date($0, includeTime: true) } ?? record.updatedAt
            result += format("\nRecord last edited (not application time): {0}", [edited])
        }
        if let error = store.recordErrors[id] { result += format("\nRecord notice: {0}", [message(error)]) }
        if let draft, draft.dirty {
            result += format("\nUNSAVED application record draft\nApplication date: {0}\nReceipt / record note: {1}", [draft.appliedAt.isEmpty ? self("Not recorded") : civilDate(draft.appliedAt), draft.receiptNote])
        }
        return result
    }
    @MainActor private func nextActionNote(_ id:String,in store:NativeCareerStore)->String {
        var result=""
        if let record=store.nextActions[id],record.meaningful {
            result += format("\nNext action (self-entered local plan): {0}\nDue date (Riyadh): {1}\nCompleted: {2}\nNext action last edited: {3}",[record.actionNote,record.dueOn.isEmpty ? self("Not set") : civilDate(record.dueOn),self(record.completed ? "Yes" : "No"),ApplicationReviewPolicy.date(record.updatedAt).map{date($0,includeTime:true)} ?? record.updatedAt])
        }
        if let error=store.nextActionErrors[id] {result += format("\nNext-action notice: {0}",[message(error)])}
        if let draft=store.nextActionDrafts[id],draft.dirty {
            result += format("\nUNSAVED next-action draft\nNext action: {0}\nDue date (Riyadh): {1}\nCompleted: {2}",[draft.actionNote,draft.dueOn.isEmpty ? self("Not set") : civilDate(draft.dueOn),self(draft.completed ? "Yes" : "No")])
        }
        return result
    }
    @MainActor func exportNotes(from store: NativeCareerStore) -> String {
        guard isArabic else { return store.exportText() }
        let jobs = store.exportJobs
        let labels = ["profile": "Professional record", "evidence": "Achievement stories", "cv": "Prepare your CV materials", "priority": "Review selected role requirements", "deadline": "Check selected deadlines", "review": "Applications reviewed"]
        let checklist = labels.keys.sorted().map { (store.workspace.completed.contains($0) ? "[x] " : "[ ] ") + self(labels[$0] ?? $0) }.joined(separator: "\n")
        return format("CAREER FINDER — APPLICATION NOTES\nLegacy research reference date (retained records only): {0}\n\n", [sourceDate(store.research.checkedAt, profile: store.workspace.profile)])
            + profileNote(store.workspace.profile) + self("\n\nPREPARATION CHECKLIST\n") + checklist
            + self("\n\nChecked items record your preparation on this device. Recheck the requirements, dates and materials for each application.\n\nSAVED AND TRACKED APPLICATIONS\n\n")
            + jobs.map { note(for: $0, in: store) + recordNote($0.id, in: store) + nextActionNote($0.id,in:store) }.joined(separator: "\n\n——————————\n\n")
    }
}
#endif
