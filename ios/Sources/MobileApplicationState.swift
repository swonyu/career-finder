import Foundation
import CryptoKit

struct ApplicationServerProfile {
    let profile: PhoneApplicationProfile
    let revision: Int
    init(_ value: [String: ApplicationValue]) throws {
        guard let revision = value["revision"]?.integer, revision >= 0,
              ["firstName", "lastName", "email", "phone", "city", "country", "headline", "experienceLevel", "website"]
                .allSatisfy({ value[$0]?.string != nil }),
              ["skills", "targetRoles", "targetCountries", "workModes"].allSatisfy({ key in
                  if case .array(let items)? = value[key] { return items.allSatisfy { $0.string != nil } }; return false
              }), value["resume"] != nil else {
            throw MobileApplicationError(message: "The service returned an incomplete profile. Your phone draft is preserved.")
        }
        if let linkedin = value["linkedin"] {
            guard let text = linkedin.string, text.isEmpty || MobileApplicationPolicy.linkedInProfileURL(text) != nil else {
                throw MobileApplicationError(message: "The service returned an invalid LinkedIn profile link. Your phone draft is preserved.")
            }
        }
        if value["resume"] != .null {
            guard case .object(let resume)? = value["resume"], let name = resume["name"]?.string,
                  !name.isEmpty, name.lowercased().hasSuffix(".pdf"), resume["mime"]?.string == "application/pdf",
                  let size = resume["size"]?.integer, (8...MobileApplicationPolicy.maximumResumeBytes).contains(size),
                  let hash = resume["sha256"]?.string, hash.range(of: "^[a-fA-F0-9]{64}$", options: .regularExpression) != nil else {
                throw MobileApplicationError(message: "The service returned incomplete CV metadata. Your current file choice is preserved.")
            }
        }
        var profile = PhoneApplicationProfile(); profile.updateFromServer(value)
        self.profile = profile; self.revision = revision
    }
}

/// A fresh, authenticated workspace may offer a few provider-asserted contact
/// details. This value is never stored as a phone profile or a CV source.
struct LinkedInProfileSuggestion: Equatable {
    enum Field: String, CaseIterable, Hashable {
        case givenName, familyName, verifiedEmail
        var profileField: CVProfileField {
            switch self {
            case .givenName: return .firstName
            case .familyName: return .lastName
            case .verifiedEmail: return .email
            }
        }
        var label: String {
            switch self {
            case .givenName: return "First or single name"
            case .familyName: return "Last name (optional)"
            case .verifiedEmail: return "Email"
            }
        }
    }
    let givenName: String?
    let familyName: String?
    let verifiedEmail: String?

    init?(_ value: ApplicationValue?) {
        guard case .object(let fields)? = value, fields["source"]?.string == "linkedin" else { return nil }
        func name(_ key: String) -> String? {
            guard let value = fields[key], case .string(let text) = value,
                  !text.isEmpty, text == text.trimmingCharacters(in: .whitespacesAndNewlines),
                  text == text.precomposedStringWithCanonicalMapping, text.utf16.count <= 150,
                  !text.unicodeScalars.contains(where: {
                      $0.value < 0x20 || (0x7f...0x9f).contains($0.value) || $0.properties.generalCategory == .format
                  }) else { return nil }
            return text
        }
        func valid(_ key: String, value: String?) -> Bool {
            fields[key] == .null || value != nil
        }
        let given = name("givenName"), family = name("familyName")
        let email = fields["verifiedEmail"]?.string
        var sample = PhoneApplicationProfile(); sample.email = email ?? ""
        guard valid("givenName", value: given), valid("familyName", value: family),
              valid("verifiedEmail", value: email),
              email == nil || (email == email?.trimmingCharacters(in: .whitespacesAndNewlines)
                               && ApplicationProfileReadiness(profile: sample).emailReady),
              given != nil || family != nil || email != nil else { return nil }
        givenName = given; familyName = family; verifiedEmail = email
    }
    func value(for field: Field) -> String? {
        switch field {
        case .givenName: return givenName
        case .familyName: return familyName
        case .verifiedEmail: return verifiedEmail
        }
    }
    func current(_ field: Field, in draft: PhoneApplicationProfile) -> String {
        switch field {
        case .givenName: return draft.firstName
        case .familyName: return draft.lastName
        case .verifiedEmail: return draft.email
        }
    }
    func defaultFields(in draft: PhoneApplicationProfile) -> Set<Field> {
        Set(Field.allCases.filter { value(for: $0) != nil && current($0, in: draft).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    }
    func applying(_ selected: Set<Field>, to draft: PhoneApplicationProfile, explicitChoice: Bool = true) -> PhoneApplicationProfile {
        var next = draft
        for field in selected {
            guard let value = value(for: field) else { continue }
            let key = field.profileField.rawValue
            if !explicitChoice && !next.cvFieldOwnership.permitsFill(field.profileField) { continue }
            field.profileField.assign(value, to: &next)
            if explicitChoice { next.cvFieldOwnership.fields[key] = .manual }
        }
        return next
    }

    func fillingAfterCV(into draft: PhoneApplicationProfile) -> PhoneApplicationProfile {
        for field in Field.allCases {
            let saved = current(field, in: draft).trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = value(for: field), !saved.isEmpty, saved.caseInsensitiveCompare(value) != .orderedSame { return draft }
        }
        return applying(defaultFields(in: draft), to: draft, explicitChoice: false)
    }
}

struct ApplicationWorkspaceSnapshot {
    let profile: ApplicationServerProfile
    let jobs: [[String: ApplicationValue]]
    let attempts: [[String: ApplicationValue]]
    let recoverablePlans: [[String: ApplicationValue]]
    let activePlanIDs: [String]
    let mode: String
    let liveSubmissionEnabled: Bool?
    let linkedInProfileSupported: Bool?
    let supportsApprovedJobIDs: Bool
    let linkedInProfileSuggestion: LinkedInProfileSuggestion?
    let requiresClientContinuation: Bool
    init(_ value: [String: ApplicationValue], workspaceID: String) throws {
        func invalid() -> MobileApplicationError {
            MobileApplicationError(message: "The service returned an incomplete workspace. Your current draft and application activity are preserved.")
        }
        func objects(_ key: String) throws -> [[String: ApplicationValue]] {
            guard case .array(let values)? = value[key] else { throw invalid() }
            return try values.map { value in
                guard case .object(let object) = value else { throw invalid() }
                return object
            }
        }
        guard value["ok"]?.bool == true, !workspaceID.isEmpty, value["workspaceId"]?.string == workspaceID,
              case .object(let profile)? = value["profile"], case .array(let active)? = value["activePlanIds"],
              active.allSatisfy({ !($0.string?.isEmpty ?? true) }), let mode = value["mode"]?.string, !mode.isEmpty else { throw invalid() }
        var continuation: String?
        var liveEnabled: Bool?
        var linkedInSupported: Bool?
        var scopedApproval = false
        if let capabilities = value["capabilities"] {
            guard case .object(let fields) = capabilities else { throw invalid() }
            if let declared = fields["liveEnabled"] {
                guard case .bool(let enabled) = declared else { throw invalid() }
                liveEnabled = enabled
            }
            if let declared = fields["linkedinProfile"] {
                guard case .bool(let supported) = declared else { throw invalid() }
                linkedInSupported = supported
            }
            if let declared = fields["approvedJobIds"] {
                guard case .bool(let supported) = declared else { throw invalid() }
                scopedApproval = supported
            }
            if let declared = fields["dispatchContinuation"] {
                guard let name = declared.string else { throw invalid() }
                continuation = name
            }
        }
        let jobs = try objects("jobs"), attempts = try objects("attempts"), plans = try objects("recoverablePlans")
        guard jobs.allSatisfy({ !($0["id"]?.string?.isEmpty ?? true) && $0["url"]?.string != nil
                    && $0["title"]?.string != nil && $0["company"]?.string != nil }),
              attempts.allSatisfy({ !($0["id"]?.string?.isEmpty ?? $0["attemptId"]?.string?.isEmpty ?? true) && $0["state"]?.string != nil }),
              plans.allSatisfy({ plan in
                  guard ApplicationReviewSummary(plan) != nil, plan["profileRevision"]?.integer != nil,
                        ApplicationReviewPolicy.date(plan["expiresAt"]?.string) != nil,
                        case .array(let items)? = plan["items"] else { return false }
                  return items.allSatisfy { if case .object(let item) = $0 { return item["jobId"]?.string != nil && item["state"]?.string != nil }; return false }
              }) else { throw invalid() }
        self.profile = try ApplicationServerProfile(profile); self.jobs = jobs; self.attempts = attempts
        supportsApprovedJobIDs = scopedApproval
        recoverablePlans = plans; activePlanIDs = active.compactMap(\.string); self.mode = mode
        liveSubmissionEnabled = liveEnabled
        linkedInProfileSupported = linkedInSupported
        linkedInProfileSuggestion = LinkedInProfileSuggestion(value["profileSuggestion"])
        requiresClientContinuation = continuation == "client"
    }
}

struct PhoneOpportunityDraft: Codable, Equatable {
    var url = ""
    var title = ""
    var company = ""
    var location = ""
    var country = ""
    var hasContent: Bool { [url, title, company, location, country].contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
    static let storageLimitMessage = "Keep the link under 4,096 characters and each opportunity detail under 500 characters."
    var storageError: String? {
        guard url.count <= 4_096, title.count <= 500, company.count <= 500, location.count <= 500, country.count <= 2 else {
            return Self.storageLimitMessage
        }
        return nil
    }
}

enum PhoneApplicationStage: String, Codable, CaseIterable, Identifiable {
    case saved, applied, interview, offer, closed
    var id: String { rawValue }
    var title: String {
        switch self {
        case .saved: return "Saved for later"
        case .applied: return "Applied"
        case .interview: return "Interview"
        case .offer: return "Offer"
        case .closed: return "Closed"
        }
    }
    var marksApplied: Bool { [.applied, .interview, .offer].contains(self) }
}

/// An application date is a civil day, not a timestamp that changes with the display time zone.
enum PhoneRecordDay {
    static func calendar(zone: TimeZone = .current) -> Calendar {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        return calendar
    }
    static func date(_ value: String, zone: TimeZone = .current) -> Date? {
        guard value.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil else { return nil }
        let parts = value.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, parts[0] >= 1, (1...12).contains(parts[1]) else { return nil }
        let leap = parts[0] % 4 == 0 && (parts[0] % 100 != 0 || parts[0] % 400 == 0)
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard (1...days[parts[1] - 1]).contains(parts[2]) else { return nil }
        let calendar = calendar(zone: zone)
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)),
              string(date, zone: zone) == value else { return nil }
        return date
    }
    static func valid(_ value: String) -> Bool { value.isEmpty || date(value, zone: TimeZone(secondsFromGMT: 0)!) != nil }
    static func string(_ date: Date, zone: TimeZone = .current) -> String {
        let parts = calendar(zone: zone).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
    /// Saved row wording for one stored follow-up day. The day itself is not changed.
    static func followUpCaption(_ day: String, today: String) -> String {
        if day < today { return "Overdue follow-up · {0}" }
        if day == today { return "Follow up today · {0}" }
        return "Follow up · {0}"
    }
}

struct PhoneRecordScope: Codable, Hashable {
    var origin = ""
    var workspaceID = ""
    var toolPreferencesKey: String {
        [origin, workspaceID].map { Data($0.utf8).base64EncodedString() }.joined(separator: ":")
    }
    var isLocal: Bool { origin.isEmpty && workspaceID.isEmpty }
    var valid: Bool {
        isLocal || (!workspaceID.isEmpty && workspaceID.utf16.count <= 256
            && !workspaceID.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            && MobileApplicationPolicy.serviceURL(origin)?.absoluteString == origin)
    }
}

/// A parked unfinished opportunity. Scope stops it appearing in another workspace.
struct PhoneRecoveredOpportunity: Codable, Equatable {
    var scope: PhoneRecordScope
    var draft: PhoneOpportunityDraft
    var valid: Bool { scope.valid && draft.hasContent && draft.storageError == nil }
}

/// A local copy of the text and provenance seen together in Search.
struct PhoneSavedPosting: Codable {
    static let key = "_careerSavedPosting"
    private static let maximumExcerptUnits = 4_096

    let excerpt: String
    let sourceName: String
    let checkedAt: String
    let url: String

    init?(excerpt: String, sourceName: String, checkedAt: String, url: String) {
        guard excerpt.utf16.count <= Self.maximumExcerptUnits,
              !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !excerpt.unicodeScalars.contains(where: {
                  $0.properties.generalCategory == .control && ![9, 10, 13].contains($0.value)
              }),
              PhoneSavedJobMetadata.valid(sourceName: sourceName, checkedAt: checkedAt),
              MobileApplicationPolicy.newJobURL(url) != nil else { return nil }
        self.excerpt = excerpt
        self.sourceName = sourceName
        self.checkedAt = checkedAt
        self.url = url
    }

    static func capturing(excerpt: String, sourceName: String, checkedAt: String, url: String) -> Self? {
        let units = excerpt.utf16.prefix(maximumExcerptUnits)
        let complete = units.last.map { (0xD800...0xDBFF).contains($0) } == true ? units.dropLast() : units
        return Self(excerpt: String(decoding: complete, as: UTF16.self), sourceName: sourceName, checkedAt: checkedAt, url: url)
    }

    init?(job: [String: ApplicationValue]) {
        guard case .object(let fields)? = job[Self.key], fields.count == 4,
              let excerpt = fields["excerpt"]?.string, let sourceName = fields["sourceName"]?.string,
              let checkedAt = fields["checkedAt"]?.string, let url = fields["url"]?.string,
              let savedURL = job["url"]?.string,
              MobileApplicationPolicy.jobIdentity(savedURL) == MobileApplicationPolicy.jobIdentity(url) else { return nil }
        self.init(excerpt: excerpt, sourceName: sourceName, checkedAt: checkedAt, url: url)
    }

    var value: ApplicationValue {
        .object(["excerpt": .string(excerpt), "sourceName": .string(sourceName), "checkedAt": .string(checkedAt), "url": .string(url)])
    }
}

/// Optional observed listing facts stay local. Saving or comparing never invents a check time.
enum PhoneSavedJobMetadata {
    static func valid(sourceName: String?, checkedAt: String?) -> Bool {
        if let sourceName, sourceName.utf16.count > 150
            || sourceName.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return false }
        if let checkedAt {
            guard checkedAt.utf16.count <= 64, let date = ApplicationReviewPolicy.date(checkedAt),
                  date.timeIntervalSince1970.isFinite else { return false }
        }
        return true
    }
    static func valid(_ job: [String: ApplicationValue]) -> Bool {
        for key in ["sourceName", "checkedAt"] {
            if let value = job[key], value != .null, value.string == nil { return false }
        }
        return valid(sourceName: job["sourceName"]?.string, checkedAt: job["checkedAt"]?.string)
            && (job[PhoneSavedPosting.key] == nil || PhoneSavedPosting(job: job) != nil)
    }
    /// Public details come from the preferred row; only known facts for this exact posting survive.
    static func preserving(_ preferred: [String: ApplicationValue], from previous: [String: ApplicationValue]) -> [String: ApplicationValue] {
        guard valid(preferred), valid(previous),
              let nextURL = preferred["url"]?.string, let oldURL = previous["url"]?.string,
              MobileApplicationPolicy.jobURL(nextURL) != nil, MobileApplicationPolicy.jobURL(oldURL) != nil,
              MobileApplicationPolicy.savedPresentationIdentity(nextURL) == MobileApplicationPolicy.savedPresentationIdentity(oldURL) else { return preferred }
        var result = preferred
        if result[PhoneSavedPosting.key] == nil, let posting = PhoneSavedPosting(job: previous),
           MobileApplicationPolicy.jobIdentity(nextURL) == MobileApplicationPolicy.jobIdentity(posting.url) {
            result[PhoneSavedPosting.key] = posting.value
        }
        if (result["sourceName"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true),
           let name = previous["sourceName"]?.string { result["sourceName"] = .string(name) }
        if let old = previous["checkedAt"]?.string, let oldDate = ApplicationReviewPolicy.date(old),
           result["checkedAt"]?.string.flatMap(ApplicationReviewPolicy.date).map({ $0 < oldDate }) ?? true {
            result["checkedAt"] = .string(old)
        }
        return result
    }
}

/// The Saved identity is independent of Apply selection and never enters a backup.
struct PhoneSavedComparisonOwner: Hashable {
    let scope: PhoneRecordScope
    let connection: UUID
}
struct PhoneSavedComparisonKey: Hashable {
    let owner: PhoneSavedComparisonOwner
    let recordScope: PhoneRecordScope
    let rowID: String
    let identity: String
    let applicationIdentity: String
}
struct PhoneSavedComparisonItem {
    let key: PhoneSavedComparisonKey
    let job: PhoneRecordJob
    let recordOnly: Bool
    let stage: PhoneApplicationStage?
    let followUpOn: String?
    let conflictingRecords: Bool
}

enum PhoneSavedComparisonFacts {
    /// A bookmark with no private record is not the explicit Saved stage. Several active records stay unresolved.
    static func stage(activeRecords: Int, recorded: PhoneApplicationStage?) -> PhoneApplicationStage? {
        activeRecords == 1 ? recorded : nil
    }
}

struct PhoneRecordJob: Codable, Equatable {
    var url: String
    var title: String
    var company: String
    var location: String
    var country: String
    var sourceName: String?
    var checkedAt: String?
    var historicalProjection: Bool?
    init(_ job: [String: ApplicationValue]) {
        url = job["url"]?.string ?? ""
        title = String((job["title"]?.string ?? "Opportunity").prefix(500))
        company = String((job["company"]?.string ?? "").prefix(500))
        location = String((job["location"]?.string ?? "").prefix(500))
        country = String((job["country"]?.string ?? "").prefix(2))
        sourceName = job["sourceName"]?.string; checkedAt = job["checkedAt"]?.string
        historicalProjection = job["_careerHistoricalText"]?.bool == true ? true : nil
    }
    var identity: String { MobileApplicationPolicy.savedPresentationIdentity(url) }
    var valid: Bool {
        // A stored opportunity may predate the new-entry URL limit. Keep its exact safe URL.
        historicalProjection != true && MobileApplicationPolicy.jobURL(url) != nil
            && [title, company, location].allSatisfy { $0.count <= 500 }
            && country.count <= 2 && PhoneSavedJobMetadata.valid(sourceName: sourceName, checkedAt: checkedAt)
    }
    func applicationJob(id: String) -> [String: ApplicationValue] {
        var value: [String: ApplicationValue] = ["id": .string(id), "url": .string(url), "title": .string(title), "company": .string(company),
            "location": .string(location), "country": .string(country), "recordOnly": .bool(true)]
        if let sourceName { value["sourceName"] = .string(sourceName) }
        if let checkedAt { value["checkedAt"] = .string(checkedAt) }
        return value
    }
}

struct PhoneOpportunityRecord: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var scope: PhoneRecordScope
    var job: PhoneRecordJob
    var stage = PhoneApplicationStage.saved
    var appliedElsewhere = false
    var appliedOn = ""
    var followUpOn = ""
    var note = ""
    var manualResumeName: String?
    var revision = 1
    var archived = false
    var updatedAt = ISO8601DateFormatter().string(from: Date())
    var identity: String { job.identity }
    var activeFollowUp: String? { archived || stage == .closed || followUpOn.isEmpty ? nil : followUpOn }
    var meaningful: Bool {
        stage != .saved || appliedElsewhere || !appliedOn.isEmpty || !followUpOn.isEmpty
            || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(manualResumeName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
    var valid: Bool {
        UUID(uuidString: id) != nil && scope.valid && job.valid && revision > 0 && revision < Int.max
            && PhoneRecordDay.valid(appliedOn) && PhoneRecordDay.valid(followUpOn)
            && note.unicodeScalars.count <= 2_000
            && MobileApplicationPolicy.manualResumeNameIsValid(manualResumeName)
            && !note.unicodeScalars.contains { $0.value < 0x20 && ![0x09, 0x0a, 0x0d].contains($0.value) || $0.value == 0x7f }
            && ApplicationReviewPolicy.date(updatedAt) != nil
            && (!stage.marksApplied || appliedElsewhere)
    }
}

struct PhoneRecordDraft: Codable, Equatable {
    var stage = PhoneApplicationStage.saved
    var appliedOn = ""
    var followUpOn = ""
    var note = ""
    var manualResumeName: String?
    init(_ record: PhoneOpportunityRecord? = nil) {
        if let record {
            stage = record.stage; appliedOn = record.appliedOn; followUpOn = record.followUpOn; note = record.note
            manualResumeName = record.manualResumeName
        }
    }
}

/// A checkpoint is an unfinished edit, never an applied mark or provider receipt.
struct PhoneRecordDraftCheckpoint: Equatable {
    var scope: PhoneRecordScope
    var identity: String
    var job: PhoneRecordJob
    var recordID: String?
    var revision: Int?
    var draft: PhoneRecordDraft
    var valid: Bool {
        scope.valid && job.valid && identity == job.identity && draft.note.unicodeScalars.count <= 2_000
            && MobileApplicationPolicy.manualResumeNameIsValid(draft.manualResumeName)
            && PhoneRecordDay.valid(draft.appliedOn) && PhoneRecordDay.valid(draft.followUpOn)
            && (recordID == nil || UUID(uuidString: recordID!) != nil)
            && (revision == nil || revision! > 0)
    }
}

extension PhoneRecordDraftCheckpoint: Codable {
    private enum CodingKeys: String, CodingKey {
        case scope, identity, job, recordID, revision, draft
    }
    /// An older comparison key can spell the same posting with a different query order or attribution key.
    /// Reading it adopts the current key so the unfinished note stays attached. A different posting stays unchanged.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scope = try c.decode(PhoneRecordScope.self, forKey: .scope)
        var stored = try c.decode(String.self, forKey: .identity)
        job = try c.decode(PhoneRecordJob.self, forKey: .job)
        recordID = try c.decodeIfPresent(String.self, forKey: .recordID)
        revision = try c.decodeIfPresent(Int.self, forKey: .revision)
        draft = try c.decode(PhoneRecordDraft.self, forKey: .draft)
        if stored != job.identity, MobileApplicationPolicy.savedPresentationIdentity(stored) == job.identity { stored = job.identity }
        identity = stored
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(scope, forKey: .scope)
        try c.encode(identity, forKey: .identity)
        try c.encode(job, forKey: .job)
        try c.encodeIfPresent(recordID, forKey: .recordID)
        try c.encodeIfPresent(revision, forKey: .revision)
        try c.encode(draft, forKey: .draft)
    }
}

struct PhoneSubmissionHold: Codable, Equatable {
    var scope: PhoneRecordScope
    var planID: String
    var valid: Bool { scope.valid && !scope.isLocal && !planID.isEmpty && planID.utf16.count <= 256 }
}

/// Unsent edits for one exact review. Approval and profile details are never stored here.
struct PhoneReviewAnswerDraft: Codable, Equatable {
    static let maximumCount = 100
    let scope: PhoneRecordScope
    let credentialAccount: String
    let planID: String
    let digest: String
    let expiresAt: Date
    let answers: [String: [String: ApplicationValue]]

    var valid: Bool {
        guard scope.valid, !scope.isLocal, expiresAt.timeIntervalSinceReferenceDate.isFinite,
              Self.validKey(credentialAccount, limit: 2_048),
              Self.validKey(planID, limit: 256), Self.validKey(digest, limit: 256),
              (1...20).contains(answers.count) else { return false }
        return answers.allSatisfy { jobID, values in
            Self.validKey(jobID, limit: 256) && values.allSatisfy { field, value in
                Self.supports(field, value: value) && (value.string?.utf16.count ?? 0) <= 16_384
            }
        }
    }

    static func supports(_ field: String, value: ApplicationValue) -> Bool {
        switch (field, value) {
        case ("comments", .string), ("consentStore", .bool), ("consentMarketing", .bool): return true
        default: return false
        }
    }

    private static func validKey(_ key: String, limit: Int) -> Bool {
        !key.isEmpty && key.utf16.count <= limit
            && !key.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

/// The selected search file stays in local workspace persistence and out of portable backups.
struct PhoneSearchCV: Codable, Equatable {
    static let currentQueryPrivacyRevision = 7
    let id: UUID
    let filename: String
    let bytes: Data
    private(set) var targetRoles: String
    private(set) var headline: String
    private(set) var excludedSearchRoles: [String]?
    private(set) var city: String
    private(set) var country: String
    private(set) var isPartial: Bool
    private(set) var queryPrivacyRevision: Int?

    private static func exclusions(from profile: PhoneApplicationProfile) -> [String]? {
        let roles = CVSearchRoleExclusions(profile.excludedSearchRoles).titles
        return roles.isEmpty ? nil : roles
    }

    init(filename: String, bytes: Data, profile: PhoneApplicationProfile, isPartial: Bool) {
        id = UUID()
        self.filename = filename
        self.bytes = bytes
        targetRoles = profile.targetRoles
        headline = profile.headline
        excludedSearchRoles = Self.exclusions(from: profile)
        city = profile.city
        country = profile.country
        self.isPartial = isPartial
        queryPrivacyRevision = Self.currentQueryPrivacyRevision
    }

    func replacingSearchProjection(_ profile: PhoneApplicationProfile, isPartial: Bool) -> Self {
        var next = self
        next.targetRoles = profile.targetRoles
        next.headline = profile.headline
        next.excludedSearchRoles = Self.exclusions(from: profile)
        next.city = profile.city
        next.country = profile.country
        next.isPartial = isPartial
        next.queryPrivacyRevision = Self.currentQueryPrivacyRevision
        return next
    }

    var searchProfile: PhoneApplicationProfile {
        var profile = PhoneApplicationProfile()
        profile.targetRoles = targetRoles
        profile.headline = headline
        profile.excludedSearchRoles = excludedSearchRoles ?? []
        profile.city = city
        profile.country = country
        return profile
    }

    var valid: Bool {
        (queryPrivacyRevision.map { $0 > 0 } ?? true)
            && (excludedSearchRoles.map { $0.count <= CVSearchRoleExclusions.limit && CVSearchRoleExclusions($0).titles == $0 } ?? true)
            && !bytes.isEmpty && bytes.count <= MobileApplicationPolicy.maximumSearchCVBytes
            && !filename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && filename.utf16.count <= 255
            && filename != "." && filename != ".."
            && !filename.contains("/") && !filename.contains("\\")
            && !filename.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            && [targetRoles, headline, city, country].allSatisfy {
                $0.utf16.count <= 1_000 && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            }
    }
}

/// Only inactive drafts are archived. Tokens and server approval are never copied here.
struct PhoneWorkspaceDraft: Codable, Equatable {
    var scope: PhoneRecordScope
    var profile: PhoneApplicationProfile
    var profileNeedsSync: Bool
    var profileRevision: Int?
    var latestServerRevision: Int?
    var latestServerProfile: PhoneApplicationProfile?
    var jobs: [[String: ApplicationValue]]
    var opportunityDraft: PhoneOpportunityDraft
    var searchCV: PhoneSearchCV? = nil
    var valid: Bool {
        scope.valid && jobs.count <= 200 && jobs.allSatisfy { job in
            guard let url = job["url"]?.string, MobileApplicationPolicy.jobURL(url) != nil else { return false }
            return ["title", "company", "location"].allSatisfy { (job[$0]?.string?.utf16.count ?? 0) <= 500 }
                && (job["country"]?.string?.count ?? 0) <= 2 && PhoneSavedJobMetadata.valid(job)
        }
            && opportunityDraft.storageError == nil
            && (profile.resumeData?.count ?? 0) <= MobileApplicationPolicy.maximumResumeBytes
            && (searchCV?.valid ?? true)
            && (profileRevision == nil || profileRevision! >= 0)
    }
}

struct PhoneWorkspaceActionContext: Equatable {
    let scope: PhoneRecordScope
    let connection: UUID
    let content: UUID
}

struct PhoneWorkspaceBackup: Codable {
    var schemaVersion = 1
    var exportedAt = ISO8601DateFormatter().string(from: Date())
    var draft: PhoneWorkspaceDraft
    var records: [PhoneOpportunityRecord]
    var recordDrafts: [PhoneRecordDraftCheckpoint]
    var submissionHolds: [PhoneSubmissionHold]
    var discoverySnapshot: Data?
    /// Unfinished opportunities parked beside the current draft. Empty stays off the wire.
    var recoveredOpportunityDrafts: [PhoneOpportunityDraft] = []
    init(draft: PhoneWorkspaceDraft, records: [PhoneOpportunityRecord], recordDrafts: [PhoneRecordDraftCheckpoint],
         submissionHolds: [PhoneSubmissionHold], discoverySnapshot: Data? = nil, recoveredOpportunityDrafts: [PhoneOpportunityDraft] = []) {
        self.draft = draft; self.records = records; self.recordDrafts = recordDrafts
        self.submissionHolds = submissionHolds; self.discoverySnapshot = discoverySnapshot
        self.recoveredOpportunityDrafts = recoveredOpportunityDrafts
    }
    var valid: Bool {
        schemaVersion == 1 && ApplicationReviewPolicy.date(exportedAt) != nil && draft.valid
            && records.count <= 1_000 && records.allSatisfy { $0.valid && $0.scope == draft.scope }
            && Set(records.map(\.id)).count == records.count
            && recordDrafts.count <= 200 && recordDrafts.allSatisfy { $0.valid && $0.scope == draft.scope }
            && submissionHolds.count <= 500 && submissionHolds.allSatisfy { $0.valid && $0.scope == draft.scope }
            && recoveredOpportunityDrafts.count <= 200
            && recoveredOpportunityDrafts.allSatisfy { $0.hasContent && $0.storageError == nil }
            && (discoverySnapshot?.count ?? 0) <= 12 * 1_024 * 1_024
    }
    /// Common iPhone/Android wire format. Platform extensions contain no reusable authentication or approval.
    private struct Source: Codable {
        var scope: String
        var serviceOrigin: String?
        var workspaceId: String?
        var value: PhoneRecordScope? {
            if scope == "unpaired", serviceOrigin == nil, workspaceId == nil { return PhoneRecordScope() }
            guard scope == "workspace", let serviceOrigin, let workspaceId else { return nil }
            let value = PhoneRecordScope(origin: serviceOrigin, workspaceID: workspaceId)
            return value.valid && !value.isLocal ? value : nil
        }
    }
    private struct Resume: Codable {
        var name: String; var mime: String; var size: Int; var sha256: String; var dataBase64: String?
    }
    private struct Profile: Codable {
        var firstName: String; var lastName: String; var email: String; var phone: String; var city: String; var country: String
        var headline: String; var skills: [String]; var targetRoles: [String]; var targetCountries: [String]; var workModes: [String]
        var experienceLevel: String; var website: String; var linkedin: String; var resume: Resume?
        init(_ p: PhoneApplicationProfile) {
            func list(_ text: String) -> [String] { MobileApplicationPolicy.profileListItems(text) }
            firstName = p.firstName; lastName = p.lastName; email = p.email; phone = p.phone; city = p.city; country = p.country
            headline = p.headline; skills = list(p.skills); targetRoles = list(p.targetRoles); targetCountries = list(p.targetCountries)
            workModes = [(p.remote ? "remote" : nil), (p.hybrid ? "hybrid" : nil), (p.onsite ? "on-site" : nil)].compactMap { $0 }
            experienceLevel = p.experienceLevel; website = p.website; linkedin = p.linkedin
            if !p.resumeRemoved, let size = p.resumeSize, let hash = p.resumeSHA256, !p.resumeName.isEmpty {
                resume = Resume(name: p.resumeName, mime: "application/pdf", size: size, sha256: hash, dataBase64: p.resumeData?.base64EncodedString())
            }
        }
        func decoded() throws -> PhoneApplicationProfile {
            let strings = [firstName, lastName, email, phone, city, country, headline, linkedin]
            // Preserve the existing unfinished-draft allowance and longer historical public URLs.
            // The containing backup/file byte limit still applies; no URL is shortened or rewritten.
            let websiteReadable = website.utf16.count <= 10_000 || MobileApplicationPolicy.jobURL(website) != nil
            guard strings.allSatisfy({ $0.utf16.count <= 10_000 }), websiteReadable,
                  skills.count <= 30, targetRoles.count <= 30, targetCountries.count <= 30,
                  (skills + targetRoles + targetCountries).allSatisfy({ $0.utf16.count <= 1_000 }),
                  workModes.count <= 3, Set(workModes).count == workModes.count,
                  workModes.allSatisfy({ ["remote", "hybrid", "on-site"].contains($0) }),
                  ["entry", "mid", "senior", "any"].contains(experienceLevel) else {
                throw MobileApplicationError(message: "The backup profile is outside supported limits. Existing phone data is unchanged.")
            }
            var p = PhoneApplicationProfile()
            p.firstName = firstName; p.lastName = lastName; p.email = email; p.phone = phone; p.city = city; p.country = country
            p.headline = headline; p.skills = skills.joined(separator: ", "); p.targetRoles = targetRoles.joined(separator: ", ")
            p.targetCountries = targetCountries.joined(separator: ", "); p.remote = workModes.contains("remote")
            p.hybrid = workModes.contains("hybrid"); p.onsite = workModes.contains("on-site")
            p.experienceLevel = experienceLevel; p.website = website; p.linkedin = linkedin
            p.protectUnattributedCVPreferences()
            if let resume {
                guard resume.mime == "application/pdf", (8...MobileApplicationPolicy.maximumResumeBytes).contains(resume.size),
                      resume.sha256.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil else {
                    throw MobileApplicationError(message: "The backup contains invalid CV metadata.")
                }
                p.resumeName = resume.name; p.resumeSize = resume.size; p.resumeSHA256 = resume.sha256
                if let encoded = resume.dataBase64 {
                    guard let bytes = Data(base64Encoded: encoded), bytes.base64EncodedString() == encoded else {
                        throw MobileApplicationError(message: "The backup CV encoding is invalid.")
                    }
                    try p.selectResume(bytes, filename: resume.name)
                    guard p.resumeSize == resume.size, p.resumeSHA256 == resume.sha256 else { throw MobileApplicationError(message: "The backup CV does not match its fingerprint.") }
                }
            }
            return p
        }
    }
    private struct Record: Codable {
        var id: String; var job: PhoneRecordJob; var stage: PhoneApplicationStage; var appliedElsewhere: Bool
        var appliedOn: String; var followUpOn: String; var note: String; var revision: Int; var archived: Bool; var updatedAt: String
        var manualResumeName: String?
        init(_ r: PhoneOpportunityRecord) {
            id = r.id; job = r.job; stage = r.stage; appliedElsewhere = r.appliedElsewhere; appliedOn = r.appliedOn
            followUpOn = r.followUpOn; note = r.note; revision = r.revision; archived = r.archived; updatedAt = r.updatedAt
            manualResumeName = r.manualResumeName
        }
        func decoded(scope: PhoneRecordScope) -> PhoneOpportunityRecord {
            var r = PhoneOpportunityRecord(scope: scope, job: job)
            r.id = id; r.stage = stage; r.appliedElsewhere = appliedElsewhere; r.appliedOn = appliedOn; r.followUpOn = followUpOn
            r.note = note; r.revision = revision; r.archived = archived; r.updatedAt = updatedAt
            r.manualResumeName = manualResumeName; return r
        }
    }
    private struct RecordDraft: Codable {
        var job: PhoneRecordJob; var recordID: String?; var revision: Int?; var draft: PhoneRecordDraft
    }
    private struct Job: Codable {
        var url: String; var title: String; var company: String; var location: String; var country: String
        var sourceName: String?; var checkedAt: String?
        init(_ value: [String: ApplicationValue]) {
            url = value["url"]?.string ?? ""; title = value["title"]?.string ?? ""; company = value["company"]?.string ?? ""
            location = value["location"]?.string ?? ""; country = value["country"]?.string ?? ""
            sourceName = value["sourceName"]?.string; checkedAt = value["checkedAt"]?.string
        }
        func decoded(index: Int) -> [String: ApplicationValue] {
            var value: [String: ApplicationValue] = ["id": .string("local-import-\(index)"), "localOnly": .bool(true), "url": .string(url), "title": .string(title),
                "company": .string(company), "location": .string(location), "country": .string(country)]
            if let sourceName { value["sourceName"] = .string(sourceName) }
            if let checkedAt { value["checkedAt"] = .string(checkedAt) }
            return value
        }
    }
    private struct Contents: Codable {
        var profile: Profile
        var jobs: [Job]
        var applicationRecords: [Record]
        var recordDrafts: [RecordDraft]
        var opportunityDraft: PhoneOpportunityDraft
        var continuationHolds: [String]
    }
    private struct IOS: Codable {
        var discoverySnapshotBase64: String?
        /// Private iPhone-only CV text, bound to the selected PDF rather than the shared profile wire shape.
        var cvSections: [CVProfileSection]?
        var cvSectionsSHA256: String?
        var linkedInSections: [CVProfileSection]?
        var savedPostings: [PhoneSavedPosting]?
    }
    private struct AndroidExtension: Codable {
        var recoveredOpportunityDrafts: [PhoneOpportunityDraft] = []
        init(recoveredOpportunityDrafts: [PhoneOpportunityDraft] = []) { self.recoveredOpportunityDrafts = recoveredOpportunityDrafts }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            recoveredOpportunityDrafts = try c.decodeIfPresent([PhoneOpportunityDraft].self, forKey: .recoveredOpportunityDrafts) ?? []
        }
        private enum CodingKeys: String, CodingKey { case recoveredOpportunityDrafts }
    }
    private struct Extensions: Codable {
        var ios: IOS?
        var android: AndroidExtension?
        init(ios: IOS?, android: AndroidExtension?) { self.ios = ios; self.android = android }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            ios = try c.decodeIfPresent(IOS.self, forKey: .ios)
            android = try c.decodeIfPresent(AndroidExtension.self, forKey: .android)
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(ios, forKey: .ios)
            try c.encodeIfPresent(android, forKey: .android)
        }
        private enum CodingKeys: String, CodingKey { case ios, android }
    }
    private struct Envelope: Codable {
        var format: String; var version: Int; var platform: String; var exportedAt: String; var source: Source; var data: Contents; var extensions: Extensions?
    }
    init(from decoder: Decoder) throws {
        let envelope = try Envelope(from: decoder)
        guard envelope.format == "career-finder-phone-workspace", envelope.version == 1,
              ["ios", "android"].contains(envelope.platform), let scope = envelope.source.value else {
            throw MobileApplicationError(message: "This is not a supported Career Finder phone workspace backup. Existing files are unchanged.")
        }
        schemaVersion = envelope.version; exportedAt = envelope.exportedAt
        let contents = envelope.data
        var profile = try contents.profile.decoded()
        if let sections = envelope.extensions?.ios?.cvSections, !sections.isEmpty,
           let bytes = profile.resumeData {
            guard let hash = envelope.extensions?.ios?.cvSectionsSHA256?.lowercased(),
                  ApplicationReadWire.hash(hash), hash == profile.resumeSHA256?.lowercased(),
                  ApplicationReadWire.sha256(bytes) == hash else {
                throw MobileApplicationError(message: "The backup CV sections do not match its PDF. Existing phone data is unchanged.")
            }
            profile.cvSections = sections
        }
        if let sections = envelope.extensions?.ios?.linkedInSections {
            guard sections.count <= 24, sections.allSatisfy({ $0.title.count <= 180 && $0.text.utf16.count <= 16_000 }) else {
                throw MobileApplicationError(message: "The backup contains invalid or unsupported phone data. Nothing was replaced.")
            }
            profile.linkedInSections = sections
        }
        var jobs = contents.jobs.enumerated().map { $0.element.decoded(index: $0.offset) }
        if let postings = envelope.extensions?.ios?.savedPostings {
            let invalidPosting = MobileApplicationError(message: "This backup contains invalid or unsupported phone data. Nothing was replaced.")
            guard postings.count <= jobs.count, postings.count <= 200 else { throw invalidPosting }
            for posting in postings {
                let identity = MobileApplicationPolicy.jobIdentity(posting.url)
                let matching = jobs.indices.filter { MobileApplicationPolicy.jobIdentity(jobs[$0]["url"]?.string ?? "") == identity }
                guard matching.count == 1, let index = matching.first, jobs[index][PhoneSavedPosting.key] == nil else { throw invalidPosting }
                jobs[index][PhoneSavedPosting.key] = posting.value
            }
        }
        draft = PhoneWorkspaceDraft(scope: scope, profile: profile, profileNeedsSync: true,
            profileRevision: nil, latestServerRevision: nil, latestServerProfile: nil,
            jobs: jobs, opportunityDraft: contents.opportunityDraft)
        records = contents.applicationRecords.map { $0.decoded(scope: scope) }
        recordDrafts = contents.recordDrafts.map { PhoneRecordDraftCheckpoint(scope: scope, identity: $0.job.identity, job: $0.job,
            recordID: $0.recordID, revision: $0.revision, draft: $0.draft) }
        submissionHolds = contents.continuationHolds.map { PhoneSubmissionHold(scope: scope, planID: $0) }
        recoveredOpportunityDrafts = envelope.extensions?.android?.recoveredOpportunityDrafts ?? []
        if let encoded = envelope.extensions?.ios?.discoverySnapshotBase64 {
            guard let data = Data(base64Encoded: encoded), data.base64EncodedString() == encoded else {
                throw MobileApplicationError(message: "The saved search in this backup is unreadable.")
            }
            discoverySnapshot = data
        }
        guard valid else { throw MobileApplicationError(message: "This backup contains invalid or unsupported phone data. Nothing was replaced.") }
    }
    func encode(to encoder: Encoder) throws {
        let scope = draft.scope
        let source = Source(scope: scope.isLocal ? "unpaired" : "workspace", serviceOrigin: scope.isLocal ? nil : scope.origin,
            workspaceId: scope.isLocal ? nil : scope.workspaceID)
        let contents = Contents(profile: Profile(draft.profile), jobs: draft.jobs.map(Job.init),
            applicationRecords: records.map(Record.init),
            recordDrafts: recordDrafts.map { RecordDraft(job: $0.job, recordID: $0.recordID, revision: $0.revision, draft: $0.draft) },
            opportunityDraft: draft.opportunityDraft, continuationHolds: submissionHolds.map(\.planID))
        let android = recoveredOpportunityDrafts.isEmpty ? nil : AndroidExtension(recoveredOpportunityDrafts: recoveredOpportunityDrafts)
        let profile = draft.profile
        let hash = profile.resumeSHA256?.lowercased()
        let sectionsMatchPDF = profile.resumeData.map { ApplicationReadWire.sha256($0) == hash } ?? true
        let sections = !profile.resumeRemoved && !profile.cvSections.isEmpty && hash.map(ApplicationReadWire.hash) == true
            && sectionsMatchPDF ? profile.cvSections : nil
        let savedPostings = draft.jobs.compactMap(PhoneSavedPosting.init(job:))
        try Envelope(format: "career-finder-phone-workspace", version: schemaVersion, platform: "ios", exportedAt: exportedAt,
            source: source, data: contents, extensions: Extensions(ios: IOS(discoverySnapshotBase64: discoverySnapshot?.base64EncodedString(),
                cvSections: sections, cvSectionsSHA256: sections == nil ? nil : hash,
                linkedInSections: profile.linkedInSections.isEmpty ? nil : profile.linkedInSections,
                savedPostings: savedPostings.isEmpty ? nil : savedPostings), android: android)).encode(to: encoder)
    }
}

struct PhoneRecordEditContext: Equatable {
    let scope: PhoneRecordScope
    let identity: String
    let job: PhoneRecordJob
    let connection: UUID
    let recordID: String?
    let revision: Int?
}

struct PhoneRecordChoiceContext: Equatable {
    let scope: PhoneRecordScope
    let identity: String
    let connection: UUID
    let versions: [String: Int]
}

struct PhoneRecordAdoptionContext: Equatable {
    let identity: String
    let destination: PhoneRecordScope
    let connection: UUID
    let sourceVersions: [String: Int]
    let destinationVersions: [String: Int]
}

struct PhoneLocalRemovalContext: Identifiable {
    let id: String
    let identity: String
    let connection: UUID
    let title: String
    let company: String
    let keepsRecord: Bool
}

struct ApplicationProfileReadiness {
    let profile: PhoneApplicationProfile
    var nameReady: Bool {
        !profile.firstName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && profile.firstName.utf16.count <= 150
            && !profile.firstName.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f }
    }
    var emailReady: Bool {
        let value = profile.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return profile.email.utf16.count <= 254 && !profile.email.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f }
            && (value.split(separator: "@", omittingEmptySubsequences: false).first?.utf16.count ?? 0) <= 64
            && value.range(of: #"^[^\s@<>]{1,64}@[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?\.[a-z]{2,63}$"#, options: .regularExpression) != nil
    }
    var resumeReady: Bool {
        guard !profile.resumeRemoved else { return false }
        if let data = profile.resumeData { return MobileApplicationPolicy.resumeError(data, filename: profile.resumeName) == nil }
        guard !profile.resumeChanged else { return false }
        return !profile.resumeName.isEmpty && profile.resumeName.lowercased().hasSuffix(".pdf")
            && (profile.resumeSize.map { (8...MobileApplicationPolicy.maximumResumeBytes).contains($0) } ?? false)
            && profile.resumeSHA256?.range(of: #"^[a-fA-F0-9]{64}$"#, options: .regularExpression) != nil
    }
    var ready: Bool { nameReady && emailReady && resumeReady }
    var emailEssentialLabel: String {
        emailReady ? "Email added" : profile.email.isEmpty ? "Email needed" : "Check your email"
    }
    var emailNeedsCorrection: Bool { !profile.email.isEmpty && !emailReady }
    var nextAction: String {
        !nameReady ? "Add your name" : !emailReady ? (profile.email.isEmpty ? "Add your email" : "Check your email")
            : !resumeReady ? "Choose a PDF CV" : "Review your application profile"
    }
    var summary: String { ready ? "Name, email and PDF CV added" : nextAction }
}

/// The draft's base revision is deliberately independent of the latest server revision.
/// Old files without a revision migrate to an unknown base, which requires an explicit conflict choice.
/// A bounded last-known display projection, never a review, approval, queue or
/// credential. Raw service errors, request payloads and undisplayed fields are omitted.
struct PhoneApplicationHistoryEntry: Codable, Equatable {
    let value: [String: ApplicationValue]
    private static let stringLimits: [String: Int] = [
        "id": 200, "attemptId": 200, "state": 40, "provider": 40, "evidenceMode": 8, "mode": 8,
        "title": 500, "company": 500, "applicationId": 500, "resumeName": 180,
        "resumeSHA256": 64, "payloadSHA256": 64, "requirementsRevision": 200,
        "createdAt": 40, "dispatchedAt": 40, "confirmedAt": 40
    ]
    private static let evidenceKeys: Set<String> = ["_careerHistoricalText", "_careerRecoverySHA256", "_careerHistoricalApplicationId", "_careerOriginalLengths", "_careerLegacyResumeName"]
    private static let allowed = Set(stringLimits.keys).union(["profileRevision"]).union(evidenceKeys)
    private static func text(_ value: String, maximum: Int, multiline: Bool = false) -> Bool {
        value.utf16.count <= maximum && !value.unicodeScalars.contains {
            $0.value == 0x7f || ($0.value < 0x20 && !(multiline && [0x09, 0x0a, 0x0d].contains($0.value)))
        }
    }
    static func valid(_ value: [String: ApplicationValue]) -> Bool {
        guard Set(value.keys).isSubset(of: allowed),
              let id = value["id"]?.string, !id.isEmpty,
              let state = value["state"]?.string, !state.isEmpty else { return false }
        if !Set(value.keys).intersection(evidenceKeys).isEmpty {
            guard value["_careerHistoricalText"] == .bool(true), let hash = value["_careerRecoverySHA256"]?.string,
                  ApplicationReadWire.hash(hash) else { return false }
            if let flag = value["_careerHistoricalApplicationId"], flag != .bool(true) { return false }
            if let lengths = value["_careerOriginalLengths"] {
                guard case .object(let fields) = lengths, fields.allSatisfy({ key, length in
                    ["title", "company", "applicationId", "resumeName", "requirementsRevision"].contains(key)
                        && length.integer.map { $0 >= 0 && $0 <= (stringLimits[key] ?? 0) } == true
                        && value[key]?.string != nil
                }) else { return false }
            }
            if let name = value["_careerLegacyResumeName"] {
                guard case .object(let fields) = name, Set(fields.keys) == ["originalUTF16Count", "filenameValid"],
                      fields["originalUTF16Count"]?.integer.map({ (1...180).contains($0) }) == true,
                      fields["filenameValid"] == .bool(true) else { return false }
            }
        }
        for (key, field) in value {
            if evidenceKeys.contains(key) { continue }
            if key == "profileRevision" {
                guard let revision = field.integer, revision >= 0 else { return false }
            } else {
                guard let maximum = stringLimits[key], let string = field.string else { return false }
                let original = value["_careerOriginalLengths"]?.object[key]?.integer
                guard text(string, maximum: original == nil ? maximum : maximum * 6, multiline: key == "title" || key == "company") else { return false }
            }
        }
        if let attemptID = value["attemptId"]?.string, attemptID != id { return false }
        for key in ["mode", "evidenceMode"] {
            if let mode = value[key]?.string, !["test", "live"].contains(mode) { return false }
        }
        if let mode = value["mode"]?.string, let evidence = value["evidenceMode"]?.string, mode != evidence { return false }
        if let name = value["resumeName"]?.string, ApplicationCVDetails(attempt: value).resumeName != name { return false }
        for key in ["resumeSHA256", "payloadSHA256"] {
            if let hash = value[key]?.string, hash.range(of: "^[a-fA-F0-9]{64}$", options: .regularExpression) == nil { return false }
        }
        for key in ["createdAt", "dispatchedAt", "confirmedAt"] {
            if let date = value[key]?.string, ApplicationReviewPolicy.date(date) == nil { return false }
        }
        if let applicationID = value["applicationId"]?.string,
           !MobileApplicationPolicy.validProviderReceiptID(applicationID) { return false }
        return true
    }
    init?(projecting source: [String: ApplicationValue]) {
        var fields: [String: ApplicationValue] = [:]
        let emptyLegacyFields: Set<String> = ["resumeName", "resumeSHA256", "payloadSHA256", "createdAt", "dispatchedAt", "confirmedAt", "applicationId"]
        for key in Self.allowed {
            if let value = source[key], value != .null {
                // Legacy service blanks mean unknown display metadata, never today's CV.
                // The stored-cache decoder remains strict and does not normalize bad bytes.
                if value.string == "", emptyLegacyFields.contains(key) { continue }
                fields[key] = value
            }
        }
        if fields["id"] == nil { fields["id"] = fields["attemptId"] }
        for key in ["title", "company"] where fields[key] == nil {
            if let value = source["job"]?.object[key], value != .null { fields[key] = value }
        }
        guard Self.valid(fields) else { return nil }
        value = fields
    }
    init(from decoder: Decoder) throws {
        let fields = try decoder.singleValueContainer().decode([String: ApplicationValue].self)
        guard Self.valid(fields) else { throw CocoaError(.coderInvalidValue) }
        value = fields
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer(); try container.encode(value)
    }
}

struct PhoneApplicationHistoryCache: Codable, Equatable {
    static let maximumRows = 500 // Same bound as the authenticated hosted workspace.
    static let maximumBytes = 1_024 * 1_024
    let schemaVersion: Int
    let scope: PhoneRecordScope
    let credentialAccount: String
    let savedAt: String
    let entries: [PhoneApplicationHistoryEntry]
    var valid: Bool {
        guard schemaVersion == 1, scope.valid, !scope.isLocal,
              scope.origin.utf16.count <= 2_048, scope.workspaceID.utf16.count <= 200,
              !credentialAccount.isEmpty, credentialAccount.utf16.count <= 512,
              !credentialAccount.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }),
              savedAt.utf16.count <= 40, ApplicationReviewPolicy.date(savedAt) != nil,
              entries.count <= Self.maximumRows, entries.allSatisfy({ PhoneApplicationHistoryEntry.valid($0.value) }),
              Set(entries.compactMap { $0.value["id"]?.string }).count == entries.count,
              let data = try? JSONEncoder().encode(self), data.count <= Self.maximumBytes else { return false }
        return true
    }
    init?(scope: PhoneRecordScope, credentialAccount: String, attempts: [[String: ApplicationValue]], savedAt: String) {
        guard attempts.count <= Self.maximumRows else { return nil }
        let projected = attempts.compactMap(PhoneApplicationHistoryEntry.init(projecting:))
        guard projected.count == attempts.count else { return nil }
        schemaVersion = 1; self.scope = scope; self.credentialAccount = credentialAccount
        self.savedAt = savedAt; entries = projected
        guard valid else { return nil }
    }
    func matches(_ state: PhoneApplicationState) -> Bool {
        state.connectionEnabled && !state.recordScope.isLocal && scope == state.recordScope
            && state.credentialAccount == credentialAccount
    }
    func sameProjection(as other: Self) -> Bool {
        schemaVersion == other.schemaVersion && scope == other.scope
            && credentialAccount == other.credentialAccount && entries == other.entries
    }
}

/// Reference to immutable, protected evidence. It carries no token, cursor or approval authority.
struct PhoneRecoveryReference: Codable, Equatable {
    let version: Int
    let origin: String
    let accountId: String
    let workspaceId: String
    let kind: String
    let asOf: String
    let sha256: String
    let totalBytes: Int
    let documentFileName: String
    init(origin: String, metadata: ApplicationReadMetadata) {
        version = 1; self.origin = origin; accountId = metadata.accountId; workspaceId = metadata.workspaceId
        kind = metadata.kind; asOf = metadata.asOf; sha256 = metadata.sha256; totalBytes = metadata.totalBytes
        documentFileName = Self.filename(origin: origin, account: metadata.accountId, workspace: metadata.workspaceId, hash: metadata.sha256)
    }
    static func filename(origin: String, account: String, workspace: String, hash: String) -> String {
        "recovery-" + ApplicationReadWire.sha256(Data((origin + "\0" + account + "\0" + workspace).utf8)) + "-" + hash + ".json"
    }
    var valid: Bool {
        version == 1 && MobileApplicationPolicy.serviceURL(origin)?.absoluteString == origin
            && ApplicationReadWire.identifier(accountId) && ApplicationReadWire.workspaceID(workspaceId)
            && ApplicationReadWire.kinds.contains(kind) && ApplicationReadWire.date(asOf) != nil
            && ApplicationReadWire.hash(sha256) && totalBytes > 0 && totalBytes <= 9_007_199_254_740_991
            && documentFileName == Self.filename(origin: origin, account: accountId, workspace: workspaceId, hash: sha256)
    }
    func matches(_ scope: PhoneRecordScope) -> Bool { origin == scope.origin && workspaceId == scope.workspaceID }
    func document(in folder: URL) throws -> ApplicationReadDocument {
        guard valid else { throw ApplicationReadWire.invalid() }
        return try ApplicationReadDocument(file: folder.appendingPathComponent(documentFileName), kind: kind, sha256: sha256, totalBytes: totalBytes)
    }
    var source: [String: ApplicationValue] {
        ["origin": .string(origin), "accountId": .string(accountId), "workspaceId": .string(workspaceId),
         "kind": .string(kind), "asOf": .string(asOf), "sha256": .string(sha256), "totalBytes": .number(Double(totalBytes))]
    }
}

enum PhoneRecoveryStorage {
    private static let exportPrefix = "Career-Finder-Raw-Recovery-"
    static func isTemporaryExport(_ file: URL) -> Bool {
        let name = file.lastPathComponent
        guard file.deletingLastPathComponent().standardizedFileURL == FileManager.default.temporaryDirectory.standardizedFileURL,
              name.hasPrefix(exportPrefix), name.hasSuffix(".json") else { return false }
        let identifier = String(name.dropFirst(exportPrefix.count).dropLast(".json".count))
        return UUID(uuidString: identifier) != nil
    }
    static func removeTemporaryExport(_ file: URL) {
        guard isTemporaryExport(file) else { return }
        try? FileManager.default.removeItem(at: file)
    }
    static func attributes() -> [FileAttributeKey: Any] {
        #if os(iOS)
        return [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication, .posixPermissions: 0o600]
        #else
        return [.posixPermissions: 0o600]
        #endif
    }
    static func write(_ data: Data, to file: URL) throws {
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file, options: .atomic)
        #endif
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let handle = try FileHandle(forWritingTo: file); defer { try? handle.close() }; try handle.synchronize()
    }
    static func verify(_ reference: PhoneRecoveryReference, file: URL) throws {
        guard reference.valid,
              (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue == reference.totalBytes else { throw ApplicationReadWire.invalid() }
        let input = try FileHandle(forReadingFrom: file); defer { try? input.close() }
        var count = 0, hash = SHA256()
        while let chunk = try input.read(upToCount: 64 * 1_024), !chunk.isEmpty {
            guard count <= reference.totalBytes - chunk.count else { throw ApplicationReadWire.invalid() }
            count += chunk.count; hash.update(data: chunk)
        }
        guard count == reference.totalBytes, hash.finalize().map({ String(format: "%02x", $0) }).joined() == reference.sha256 else { throw ApplicationReadWire.invalid() }
    }
    static func catalog(in folder: URL) throws -> [PhoneRecoveryReference] {
        let file = folder.appendingPathComponent("historical-recovery-index.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
        let bytes = try handle.read(upToCount: 4 * 1_024 * 1_024 + 1) ?? Data()
        guard bytes.count <= 4 * 1_024 * 1_024 else { throw ApplicationReadWire.invalid() }
        let values = try JSONDecoder().decode([PhoneRecoveryReference].self, from: bytes)
        guard values.count <= 10_000, values.allSatisfy(\.valid), Set(values.map(\.documentFileName)).count == values.count else { throw ApplicationReadWire.invalid() }
        return values
    }
    static func retain(_ reference: PhoneRecoveryReference, file: URL, in folder: URL) throws {
        try verify(reference, file: file)
        let target = folder.appendingPathComponent(reference.documentFileName)
        var needsCopy = !FileManager.default.fileExists(atPath: target.path)
        if !needsCopy {
            do { try verify(reference, file: target) }
            catch {
                // Preserve the unreadable bytes; a fresh independently verified download may repair the reference.
                let preserved = folder.appendingPathComponent(reference.documentFileName + ".preserved-" + UUID().uuidString)
                try FileManager.default.moveItem(at: target, to: preserved); needsCopy = true
            }
        }
        if needsCopy {
            let temporary = folder.appendingPathComponent("recovery-copy-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temporary) }
            try FileManager.default.copyItem(at: file, to: temporary)
            try FileManager.default.setAttributes(attributes(), ofItemAtPath: temporary.path)
            try verify(reference, file: temporary)
            try FileManager.default.moveItem(at: temporary, to: target)
        }
        var entries = try catalog(in: folder)
        if !entries.contains(where: { $0.documentFileName == reference.documentFileName }) {
            guard entries.count < 10_000 else { throw MobileApplicationError(message: "No more recovery files can be saved on this phone. Your existing recovery files are kept.") }
            entries.append(reference)
            let encoded = try JSONEncoder().encode(entries)
            guard encoded.count <= 4 * 1_024 * 1_024 else { throw MobileApplicationError(message: "No more recovery files can be saved on this phone. Your existing recovery files are kept.") }
            try write(encoded, to: folder.appendingPathComponent("historical-recovery-index.json"))
        }
    }
    /// The complete original wire document is evidence only. Ordinary portable backup import rejects this format.
    static func export(_ reference: PhoneRecoveryReference, in folder: URL) throws -> URL {
        let source = folder.appendingPathComponent(reference.documentFileName)
        try verify(reference, file: source)
        if reference.totalBytes <= ApplicationReadWire.assemblyBytes { _ = try reference.document(in: folder) }
        // A share copy is disposable. The verified original stays in the protected recovery folder.
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(exportPrefix + UUID().uuidString + ".json")
        let temporary = output.appendingPathExtension("partial")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil, attributes: attributes()) else { throw CocoaError(.fileWriteUnknown) }
        let sink = try FileHandle(forWritingTo: temporary); defer { try? sink.close() }
        let input = try FileHandle(forReadingFrom: source); defer { try? input.close() }
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let date = try encoder.encode(ISO8601DateFormatter().string(from: Date()))
        let scope = try encoder.encode(reference.source)
        try sink.write(contentsOf: Data("{\"format\":\"career-finder-raw-recovery\",\"version\":1,\"exportedAt\":".utf8))
        try sink.write(contentsOf: date); try sink.write(contentsOf: Data(",\"source\":".utf8)); try sink.write(contentsOf: scope)
        try sink.write(contentsOf: Data(",\"documentBase64\":\"".utf8))
        var count = 0, hash = SHA256(), pending = Data()
        while let chunk = try input.read(upToCount: 48 * 1_024), !chunk.isEmpty {
            guard count <= reference.totalBytes - chunk.count else { throw ApplicationReadWire.invalid() }
            count += chunk.count; hash.update(data: chunk); pending.append(chunk)
            let usable = pending.count - pending.count % 3
            if usable > 0 {
                try sink.write(contentsOf: Data(pending.prefix(usable).base64EncodedString().utf8)); pending.removeFirst(usable)
            }
        }
        if !pending.isEmpty { try sink.write(contentsOf: Data(pending.base64EncodedString().utf8)) }
        guard count == reference.totalBytes, hash.finalize().map({ String(format: "%02x", $0) }).joined() == reference.sha256 else { throw ApplicationReadWire.invalid() }
        try sink.write(contentsOf: Data("\"}".utf8)); try sink.synchronize(); try sink.close()
        try FileManager.default.moveItem(at: temporary, to: output)
        return output
    }
}

/// Owns one disposable share copy. A never-presented share is removed when its owner goes away.
final class PhoneRecoveryExportLease {
    let file: URL
    init(file: URL) { self.file = file }
    func cleanup() { PhoneRecoveryStorage.removeTemporaryExport(file) }
    deinit { cleanup() }
}

/// Preflight intent is durable before a scoped mutation can leave the phone. It contains no body or credential.
@MainActor final class PhoneOperationJournal {
    struct Contents: Codable {
        var version = 1
        let origin: String
        let workspaceId: String
        var entries: [ApplicationMutationAcknowledgement]
        var intents: [ApplicationMutationIntent]
        init(origin: String, workspaceId: String, entries: [ApplicationMutationAcknowledgement], intents: [ApplicationMutationIntent] = []) {
            self.origin = origin; self.workspaceId = workspaceId; self.entries = entries; self.intents = intents
        }
        enum CodingKeys: String, CodingKey { case version, origin, workspaceId, entries, intents }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decode(Int.self, forKey: .version); origin = try c.decode(String.self, forKey: .origin)
            workspaceId = try c.decode(String.self, forKey: .workspaceId)
            entries = try c.decode([ApplicationMutationAcknowledgement].self, forKey: .entries)
            intents = try c.decodeIfPresent([ApplicationMutationIntent].self, forKey: .intents) ?? []
        }
    }
    // Process-wide so another store instance cannot reconcile an operation which is still in flight here.
    static var inFlightIDs = Set<String>()
    let origin: String
    let workspace: String
    let file: URL
    init(folder: URL, origin: String, workspace: String) {
        self.origin = origin; self.workspace = workspace
        file = folder.appendingPathComponent("pending-operations-" + ApplicationReadWire.sha256(Data((origin + "\0" + workspace).utf8)) + ".json")
    }
    private func contents() throws -> Contents {
        guard FileManager.default.fileExists(atPath: file.path) else { return Contents(origin: origin, workspaceId: workspace, entries: []) }
        let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
        let data = try handle.read(upToCount: 4 * 1_024 * 1_024 + 1) ?? Data()
        guard data.count <= 4 * 1_024 * 1_024 else { throw ApplicationReadWire.invalid() }
        let value = try JSONDecoder().decode(Contents.self, from: data)
        let ids = value.entries.map(\.journalID) + value.intents.map(\.journalID)
        guard value.version == 1, value.origin == origin, value.workspaceId == workspace, ids.count <= 1_000,
              value.entries.allSatisfy({ $0.valid && $0.workspaceId == workspace }),
              value.intents.allSatisfy({ $0.valid && $0.workspaceId == workspace }), Set(ids).count == ids.count else { throw ApplicationReadWire.invalid() }
        return value
    }
    func read() throws -> [ApplicationMutationAcknowledgement] { try contents().entries }
    func pendingIDs() throws -> Set<String> {
        let value = try contents(); return Set(value.entries.map(\.journalID) + value.intents.map(\.journalID))
    }
    func captureReconciliableIDs() throws -> Set<String> { try pendingIDs().subtracting(Self.inFlightIDs) }
    func begin(_ intent: ApplicationMutationIntent) throws {
        guard intent.valid, intent.workspaceId == workspace else { throw ApplicationReadWire.invalid() }
        var value = try contents()
        guard value.entries.count + value.intents.count < 1_000,
              !value.entries.contains(where: { $0.journalID == intent.journalID }),
              !value.intents.contains(where: { $0.journalID == intent.journalID }) else { throw ApplicationReadWire.invalid() }
        value.intents.append(intent)
        try PhoneRecoveryStorage.write(JSONEncoder().encode(value), to: file)
        Self.inFlightIDs.insert(intent.journalID)
    }
    func append(_ receipt: ApplicationMutationAcknowledgement) throws {
        guard receipt.valid, receipt.workspaceId == workspace else { throw ApplicationReadWire.invalid() }
        var value = try contents()
        if let existing = value.entries.first(where: { $0.journalID == receipt.journalID }) {
            guard existing == receipt else { throw ApplicationReadWire.invalid() }; return
        }
        if let intent = value.intents.first(where: { $0.journalID == receipt.journalID }), intent.route != receipt.kind { throw ApplicationReadWire.invalid() }
        value.intents.removeAll { $0.journalID == receipt.journalID }
        guard value.entries.count + value.intents.count < 1_000 else { throw MobileApplicationError(message: "Earlier changes still need checking. Refresh before making another change.") }
        value.entries.append(receipt)
        // Atomic replacement leaves the preflight intent intact if this write fails.
        try PhoneRecoveryStorage.write(JSONEncoder().encode(value), to: file)
    }
    func clearLegacyIntents(capturedIDs: Set<String>) throws {
        let eligible = capturedIDs.subtracting(Self.inFlightIDs)
        var value = try contents(); value.intents.removeAll { eligible.contains($0.journalID) }
        try PhoneRecoveryStorage.write(JSONEncoder().encode(value), to: file)
    }
    func clear(capturedIDs: Set<String>, account: String) throws {
        let eligible = capturedIDs.subtracting(Self.inFlightIDs)
        var value = try contents()
        value.entries.removeAll { eligible.contains($0.journalID) && ApplicationReadWire.exact($0.accountId, account) }
        value.intents.removeAll { eligible.contains($0.journalID) }
        try PhoneRecoveryStorage.write(JSONEncoder().encode(value), to: file)
    }
}

struct PhoneApplicationState: Codable, Equatable {
    var profile = PhoneApplicationProfile()
    var searchCV: PhoneSearchCV?
    var profileNeedsSync = false
    var jobs: [[String: ApplicationValue]] = []
    var opportunityDraft = PhoneOpportunityDraft()
    var serviceAddress = ""
    var workspaceID = ""
    var profileRevision: Int?
    var latestServerRevision: Int?
    var latestServerProfile: PhoneApplicationProfile?
    var connectionEnabled = false
    var credentialAccount: String?
    var applicationRecordSchema = 1
    var applicationRecords: [PhoneOpportunityRecord] = []
    var workspaceDraftSchema = 1
    var workspaceDrafts: [PhoneWorkspaceDraft] = []
    var recordDrafts: [PhoneRecordDraftCheckpoint] = []
    /// Distinct unfinished edits for a job already holding a current draft. Never an applied mark.
    var recordDraftAlternatives: [PhoneRecordDraftCheckpoint] = []
    /// Unfinished opportunities that differ from the current draft. Filtered by workspace scope.
    var recoveredOpportunityDrafts: [PhoneRecoveredOpportunity] = []
    var submissionHolds: [PhoneSubmissionHold] = []
    var reviewAnswerDrafts: [PhoneReviewAnswerDraft] = []
    /// Display-only history is excluded from portable backups and workspace draft transfer.
    var savedApplicationHistory: PhoneApplicationHistoryCache?
    /// Scoped references remain with parked drafts; the original protected documents never enter portable v1 backups.
    var historicalRecovery: [PhoneRecoveryReference] = []
    var historicalWorkspaceProjectionSHA256: String?

    init() {}
    private enum CodingKeys: String, CodingKey {
        case profile, searchCV, profileNeedsSync, jobs, opportunityDraft, serviceAddress, workspaceID, profileRevision
        case latestServerRevision, latestServerProfile, connectionEnabled, credentialAccount
        case applicationRecordSchema, applicationRecords
        case workspaceDraftSchema, workspaceDrafts, recordDrafts, recordDraftAlternatives, recoveredOpportunityDrafts, submissionHolds
        case reviewAnswerDrafts
        case savedApplicationHistory, historicalRecovery, historicalWorkspaceProjectionSHA256
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profile = try c.decode(PhoneApplicationProfile.self, forKey: .profile)
        searchCV = try c.decodeIfPresent(PhoneSearchCV.self, forKey: .searchCV)
        profileNeedsSync = try c.decodeIfPresent(Bool.self, forKey: .profileNeedsSync) ?? false
        jobs = try c.decodeIfPresent([[String: ApplicationValue]].self, forKey: .jobs) ?? []
        opportunityDraft = try c.decodeIfPresent(PhoneOpportunityDraft.self, forKey: .opportunityDraft) ?? PhoneOpportunityDraft()
        serviceAddress = try c.decodeIfPresent(String.self, forKey: .serviceAddress) ?? ""
        workspaceID = try c.decodeIfPresent(String.self, forKey: .workspaceID) ?? ""
        profileRevision = try c.decodeIfPresent(Int.self, forKey: .profileRevision)
        latestServerRevision = try c.decodeIfPresent(Int.self, forKey: .latestServerRevision)
        latestServerProfile = try c.decodeIfPresent(PhoneApplicationProfile.self, forKey: .latestServerProfile)
        connectionEnabled = try c.decodeIfPresent(Bool.self, forKey: .connectionEnabled) ?? !serviceAddress.isEmpty
        credentialAccount = try c.decodeIfPresent(String.self, forKey: .credentialAccount)
        workspaceDraftSchema = try c.decodeIfPresent(Int.self, forKey: .workspaceDraftSchema) ?? 1
        workspaceDrafts = try c.decodeIfPresent([PhoneWorkspaceDraft].self, forKey: .workspaceDrafts) ?? []
        recordDrafts = try c.decodeIfPresent([PhoneRecordDraftCheckpoint].self, forKey: .recordDrafts) ?? []
        recordDraftAlternatives = try c.decodeIfPresent([PhoneRecordDraftCheckpoint].self, forKey: .recordDraftAlternatives) ?? []
        recoveredOpportunityDrafts = try c.decodeIfPresent([PhoneRecoveredOpportunity].self, forKey: .recoveredOpportunityDrafts) ?? []
        submissionHolds = try c.decodeIfPresent([PhoneSubmissionHold].self, forKey: .submissionHolds) ?? []
        reviewAnswerDrafts = try c.decodeIfPresent([PhoneReviewAnswerDraft].self, forKey: .reviewAnswerDrafts) ?? []
        historicalWorkspaceProjectionSHA256 = try c.decodeIfPresent(String.self, forKey: .historicalWorkspaceProjectionSHA256)
        guard historicalWorkspaceProjectionSHA256.map(ApplicationReadWire.hash) ?? true else { throw ApplicationReadWire.invalid() }
        historicalRecovery = try c.decodeIfPresent([PhoneRecoveryReference].self, forKey: .historicalRecovery) ?? []
        guard historicalRecovery.count <= 10_000, historicalRecovery.allSatisfy(\.valid),
              Set(historicalRecovery.map(\.documentFileName)).count == historicalRecovery.count else { throw ApplicationReadWire.invalid() }
        // A damaged or mismatched derived cache must not block a valid private draft.
        if let cache = try? c.decode(PhoneApplicationHistoryCache.self, forKey: .savedApplicationHistory),
           cache.valid, cache.matches(self) { savedApplicationHistory = cache }
        guard searchCV?.valid ?? true, jobs.allSatisfy(PhoneSavedJobMetadata.valid),
              workspaceDraftSchema == 1, workspaceDrafts.count <= 32, workspaceDrafts.allSatisfy(\.valid),
              recordDrafts.count + recordDraftAlternatives.count <= 200,
              recordDrafts.allSatisfy(\.valid), recordDraftAlternatives.allSatisfy(\.valid),
              recoveredOpportunityDrafts.count <= 200, recoveredOpportunityDrafts.allSatisfy(\.valid),
              submissionHolds.count <= 500, submissionHolds.allSatisfy(\.valid),
              reviewAnswerDrafts.count <= PhoneReviewAnswerDraft.maximumCount,
              reviewAnswerDrafts.allSatisfy(\.valid) else {
            throw MobileApplicationError(message: "These workspace drafts need a compatible app version. The original phone data has been preserved.")
        }
        for (index, draft) in workspaceDrafts.enumerated() {
            guard draft.scope != recordScope, !workspaceDrafts.prefix(index).contains(where: { $0.scope == draft.scope }) else {
                throw MobileApplicationError(message: "Conflicting workspace drafts were preserved without choosing or replacing either version.")
            }
        }
        if c.contains(.applicationRecordSchema) || c.contains(.applicationRecords) {
            applicationRecordSchema = try c.decode(Int.self, forKey: .applicationRecordSchema)
            applicationRecords = try c.decode([PhoneOpportunityRecord].self, forKey: .applicationRecords)
            guard applicationRecordSchema == 1, applicationRecords.count <= 1_000,
                  applicationRecords.allSatisfy(\.valid), Set(applicationRecords.map(\.id)).count == applicationRecords.count else {
                throw MobileApplicationError(message: "These saved application records need a compatible app version. The original phone data has been preserved.")
            }
        }
    }
    var tokenAccount: String { credentialAccount ?? serviceAddress }
    var recordScope: PhoneRecordScope {
        workspaceID.isEmpty ? PhoneRecordScope() : PhoneRecordScope(origin: MobileApplicationPolicy.serviceURL(serviceAddress)?.absoluteString ?? serviceAddress, workspaceID: workspaceID)
    }
    var hasProfileConflict: Bool {
        profileNeedsSync && latestServerRevision != nil && profileRevision != latestServerRevision
    }
    var activeDraft: PhoneWorkspaceDraft {
        PhoneWorkspaceDraft(scope: recordScope, profile: profile, profileNeedsSync: profileNeedsSync,
            profileRevision: profileRevision, latestServerRevision: latestServerRevision,
            latestServerProfile: latestServerProfile, jobs: jobs, opportunityDraft: opportunityDraft, searchCV: searchCV)
    }
    mutating func loadDraft(_ draft: PhoneWorkspaceDraft) {
        savedApplicationHistory = nil; historicalWorkspaceProjectionSHA256 = nil
        profile = draft.profile; profileNeedsSync = draft.profileNeedsSync; profileRevision = draft.profileRevision
        searchCV = draft.searchCV
        latestServerRevision = draft.latestServerRevision; latestServerProfile = draft.latestServerProfile
        jobs = draft.jobs; opportunityDraft = draft.opportunityDraft
    }
    func holdsSubmission(_ id: String) -> Bool {
        submissionHolds.contains { $0.scope == recordScope && $0.planID == id }
    }
    mutating func holdSubmissions(_ ids: [String]) {
        for id in ids where !holdsSubmission(id) { submissionHolds.append(PhoneSubmissionHold(scope: recordScope, planID: id)) }
    }
    mutating func retainDraft(_ draft: PhoneApplicationProfile, basedOn revision: Int?) {
        var next = draft
        next.reconcileCVFieldOwnership()
        if !next.hasUserFacingChanges(comparedTo: profile), next.cvFieldOwnership != profile.cvFieldOwnership,
           revision == profileRevision {
            profile = next
            return
        }
        profile = next; profileRevision = revision; profileNeedsSync = true
    }
    mutating func receive(_ server: ApplicationServerProfile) {
        if let latestServerRevision, server.revision < latestServerRevision { return }
        latestServerRevision = server.revision; latestServerProfile = server.profile
        if !profileNeedsSync { acknowledge(server) }
    }
    mutating func acknowledge(_ server: ApplicationServerProfile) {
        if let latestServerRevision, server.revision < latestServerRevision { return }
        profile = server.profile; profileRevision = server.revision; profileNeedsSync = false
        latestServerRevision = server.revision; latestServerProfile = server.profile
    }
    mutating func connect(address: String, workspace: String, account: String, server: ApplicationServerProfile) {
        let same = workspaceID == workspace && MobileApplicationPolicy.serviceURL(serviceAddress)?.absoluteString == address
        if !same || credentialAccount != account || !connectionEnabled { savedApplicationHistory = nil; historicalWorkspaceProjectionSHA256 = nil }
        if !same {
            let previous = activeDraft, target = PhoneRecordScope(origin: address, workspaceID: workspace)
            let restored = workspaceDrafts.first { $0.scope == target }
            workspaceDrafts.removeAll { $0.scope == previous.scope || $0.scope == target }
            workspaceDrafts.append(previous)
            if let restored { loadDraft(restored) }
            else {
                profile = PhoneApplicationProfile(); searchCV = nil; profileNeedsSync = false; profileRevision = nil
                latestServerRevision = nil; latestServerProfile = nil; jobs = []; opportunityDraft = PhoneOpportunityDraft()
            }
        }
        serviceAddress = address; workspaceID = workspace; credentialAccount = account; connectionEnabled = true
        receive(server)
    }
    mutating func useLatestProfile() -> Bool {
        guard let latestServerProfile, let latestServerRevision else { return false }
        profile = latestServerProfile; profileRevision = latestServerRevision; profileNeedsSync = false
        return true
    }
    mutating func keepDraft(afterReviewing revision: Int) -> Bool {
        guard profileNeedsSync, latestServerRevision == revision, let latestServerProfile else { return false }
        if !profile.resumeChanged && !profile.resumeRemoved { profile.adoptResumeMetadata(from: latestServerProfile) }
        profileRevision = revision
        return true
    }
}

/// Display labels for app-owned career-stage and work-mode values. Unknown text stays raw.
enum PhoneProfileDisplay {
    static func experienceLabel(for stored: String) -> String? {
        switch stored {
        case "any", "Any / not specified": return "Any / not specified"
        case "entry", "Entry level": return "Entry level"
        case "mid", "Mid level": return "Mid level"
        case "senior", "Senior": return "Senior"
        default: return nil
        }
    }
    static func workPreferenceLabels(remote: Bool, hybrid: Bool, onsite: Bool) -> [String] {
        var labels: [String] = []
        if remote { labels.append("Remote") }
        if hybrid { labels.append("Hybrid") }
        if onsite { labels.append("On site") }
        return labels
    }
}

struct ApplicationProfileEditContext: Equatable {
    let serviceAddress: String
    let workspaceID: String
    let revision: Int?
    var connection: UUID? = nil
    func matches(_ state: PhoneApplicationState) -> Bool {
        workspaceID == state.workspaceID && MobileApplicationPolicy.serviceURL(serviceAddress)?.absoluteString
            == MobileApplicationPolicy.serviceURL(state.serviceAddress)?.absoluteString
    }
}

struct ApplicationJobMerge {
    let jobs: [[String: ApplicationValue]]
    let selected: Set<String>
    let answers: [String: [String: ApplicationValue]]
    init(remote: [[String: ApplicationValue]], local: [[String: ApplicationValue]],
         selected: Set<String>, answers: [String: [String: ApplicationValue]]) {
        var byIdentity: [String: String] = [:]
        for job in remote {
            if let id = job["id"]?.string, let url = job["url"]?.string { byIdentity[MobileApplicationPolicy.jobIdentity(url)] = id }
        }
        var ids = selected; var mappedAnswers = answers
        for job in local {
            guard let old = job["id"]?.string, let url = job["url"]?.string,
                  let replacement = byIdentity[MobileApplicationPolicy.jobIdentity(url)], old != replacement else { continue }
            if ids.remove(old) != nil { ids.insert(replacement) }
            if mappedAnswers[replacement] == nil, let value = mappedAnswers[old] { mappedAnswers[replacement] = value }
        }
        let enriched = remote.map { serverJob in
            var job = serverJob
            job.removeValue(forKey: PhoneSavedPosting.key)
            let matches = local.filter { MobileApplicationPolicy.jobIdentity($0["url"]?.string ?? "") == MobileApplicationPolicy.jobIdentity(job["url"]?.string ?? "") }
            return matches.count == 1 ? PhoneSavedJobMetadata.preserving(job, from: matches[0]) : job
        }
        jobs = enriched + local.filter { byIdentity[MobileApplicationPolicy.jobIdentity($0["url"]?.string ?? "")] == nil }
        ids.formIntersection(Set(jobs.compactMap { $0["id"]?.string }))
        self.selected = ids; self.answers = mappedAnswers
    }
}

struct ApplicationReviewSummary: Identifiable {
    let value: [String: ApplicationValue]
    let id: String
    init?(_ value: [String: ApplicationValue]) {
        guard let id = value["id"]?.string, !id.isEmpty, value["digest"]?.string != nil,
              ApplicationReviewPolicy.validLinkedInDetails(value) else { return nil }
        self.value = value; self.id = id
    }
    var items: [[String: ApplicationValue]] { value["items"]?.array.map(\.object) ?? [] }
    var title: String { items.first?["job"]?.object["title"]?.string ?? "Application review" }
}

enum ApplicationReviewPolicy {
    static func validLinkedInDetails(_ plan: [String: ApplicationValue]) -> Bool {
        guard case .array(let items)? = plan["items"] else { return false }
        return items.allSatisfy { item in
            guard case .object(let fields) = item else { return false }
            guard let summary = fields["payloadSummary"] else { return true }
            guard case .object(let details) = summary else { return false }
            guard let linkedin = details["linkedin"] else { return true }
            guard let text = linkedin.string else { return false }
            return text.isEmpty || MobileApplicationPolicy.linkedInProfileURL(text) != nil
        }
    }
    static func includesLinkedIn(_ plan: [String: ApplicationValue]) -> Bool {
        plan["items"]?.array.contains { !($0.object["payloadSummary"]?.object["linkedin"]?.string ?? "").isEmpty } == true
    }
    static func linkedInMatchesProfile(_ plan: [String: ApplicationValue], link: String) -> Bool {
        guard validLinkedInDetails(plan) else { return false }
        return plan["items"]?.array.allSatisfy { value in
            let item = value.object
            guard ["ready", "rate_limited"].contains(item["state"]?.string ?? "") else { return true }
            return (item["payloadSummary"]?.object["linkedin"]?.string ?? "") == link
        } == true
    }
    static func date(_ value: String?) -> Date? { MobileApplicationPolicy.date(value) }
    static func eligible(_ item: [String: ApplicationValue], at now: Date = Date()) -> Bool {
        if item["state"]?.string == "ready" { return true }
        return item["state"]?.string == "rate_limited" && (date(item["retryAt"]?.string).map { $0 <= now } ?? false)
    }
    struct Approval: Equatable {
        let planID: String
        let digest: String
        let jobIDs: Set<String>
        let generation: Int?
    }

    static func approval(for plan: [String: ApplicationValue], revision: Int?, at now: Date = Date(), requireGeneration: Bool = false) -> Approval? {
        guard current(plan, revision: revision, at: now),
              let id = plan["id"]?.string, !id.isEmpty,
              let digest = plan["digest"]?.string, !digest.isEmpty else { return nil }
        let generation = plan["approvalGeneration"]?.integer
        if requireGeneration || plan["approvalGeneration"] != nil {
            guard let generation, (0...9_007_199_254_740_991).contains(generation) else { return nil }
        }
        let eligibleItems = plan["items"]?.array.map(\.object).filter { eligible($0, at: now) } ?? []
        let jobIDs = Set(eligibleItems.compactMap { $0["jobId"]?.string }.filter { !$0.isEmpty })
        guard !jobIDs.isEmpty, jobIDs.count == eligibleItems.count else { return nil }
        return Approval(planID: id, digest: digest, jobIDs: jobIDs, generation: generation)
    }

    static func retryDates(_ items: [[String: ApplicationValue]]) -> [Date] {
        items.compactMap { $0["state"]?.string == "rate_limited" ? date($0["retryAt"]?.string) : nil }
    }
    /// Nothing can be sent yet, and at least one cooldown time is still in the future.
    static func waitsForRetry(_ items: [[String: ApplicationValue]], at now: Date = Date()) -> Bool {
        guard !items.isEmpty, items.allSatisfy({ !eligible($0, at: now) }) else { return false }
        return items.contains { item in
            item["state"]?.string == "rate_limited" && date(item["retryAt"]?.string) != nil
        }
    }
    static func current(_ plan: [String: ApplicationValue], revision: Int?, at now: Date = Date()) -> Bool {
        !plan["stopped", default: .bool(false)].bool && revision != nil && plan["profileRevision"]?.integer == revision
            && (date(plan["expiresAt"]?.string).map { $0 > now } ?? false)
    }
}

/// One posting identity for current-search prepare, review submission, receipts, and prior attempts.
enum ApplicationPostingIdentity {
    static func savedJobURL(jobID: String?, jobs: [[String: ApplicationValue]]) -> String? {
        guard let jobID, !jobID.isEmpty else { return nil }
        let url = jobs.first { $0["id"]?.string == jobID }?["url"]?.string
        guard let url, !url.isEmpty else { return nil }
        return url
    }

    /// A prepared row that names a saved job must still match that job.
    static func agreedIdentity(_ row: [String: ApplicationValue], jobs: [[String: ApplicationValue]]) -> String? {
        if let jobID = nonempty(row["jobId"]?.string), savedJobURL(jobID: jobID, jobs: jobs) == nil { return nil }
        let identities = postingIdentities(row, jobs: jobs)
        return identities.count == 1 ? identities.first : nil
    }

    /// Every distinct public posting named by the service row or its saved job.
    static func postingIdentities(_ row: [String: ApplicationValue], jobs: [[String: ApplicationValue]]) -> Set<String> {
        let links = [row["url"]?.string, row["job"]?.object["url"]?.string,
                     savedJobURL(jobID: row["jobId"]?.string, jobs: jobs)]
        return Set(links.compactMap(nonempty).map(MobileApplicationPolicy.jobIdentity).filter { !$0.isEmpty })
    }

    /// The unapproved review opens only when every item is a distinct posting in this batch.
    static func matchesPreparedBatch(_ items: [[String: ApplicationValue]], batchIdentities: Set<String>, jobs: [[String: ApplicationValue]]) -> Bool {
        guard items.count == batchIdentities.count, !batchIdentities.isEmpty else { return false }
        var matched = Set<String>()
        for item in items {
            guard let identity = agreedIdentity(item, jobs: jobs),
                  batchIdentities.contains(identity),
                  matched.insert(identity).inserted else { return false }
        }
        return matched == batchIdentities
    }

    struct ReviewSplit {
        var ready: Set<String>
        var blocked: [String: String]
        /// Eligible rows whose link and saved job do not name one posting. The review must not send them.
        var unidentifiedEligible: Int
    }

    /// The review submit button reports this split. Eligible jobs are the accepted set. The rest keep their employer reason.
    static func reviewSplit(_ items: [[String: ApplicationValue]], jobs: [[String: ApplicationValue]], at now: Date = Date()) -> ReviewSplit {
        var ready = Set<String>()
        var blocked: [String: String] = [:]
        var unidentifiedEligible = 0
        for item in items {
            guard let identity = agreedIdentity(item, jobs: jobs) else {
                if ApplicationReviewPolicy.eligible(item, at: now) { unidentifiedEligible += 1 }
                continue
            }
            if ApplicationReviewPolicy.eligible(item, at: now) {
                ready.insert(identity)
            } else if blocked[identity] == nil {
                blocked[identity] = item["reason"]?.string ?? "Complete this application on the employer's website."
            }
        }
        return ReviewSplit(ready: ready, blocked: blocked, unidentifiedEligible: unidentifiedEligible)
    }

    /// Only a receipt tied to the posting and plan approved in this run belongs in its activity view.
    static func approvedReceiptIdentity(_ receipt: [String: ApplicationValue], jobs: [[String: ApplicationValue]],
                                        submittedBatches: [String: Set<String>]) -> String? {
        guard let planID = nonempty(receipt["planId"]?.string), let approved = submittedBatches[planID] else { return nil }
        let linked = postingIdentities(receipt, jobs: jobs)
        guard linked.count == 1, let identity = linked.first, approved.contains(identity) else { return nil }
        return identity
    }

    /// A later batch opens only when every accepted posting has a settled receipt from one of these submitted plans
    /// and none of those plans still has an open receipt for it. Settlement uses `receiptIsSettled`: verified confirmation,
    /// rejection, or cancellation. Another plan, an extra row, a missing link, or links that disagree do not settle a posting.
    static func everyAcceptedPostingSettled(accepted: Set<String>, receipts: [[String: ApplicationValue]], jobs: [[String: ApplicationValue]], planIDs: Set<String>) -> Bool {
        guard !accepted.isEmpty, !planIDs.isEmpty else { return false }
        var settled = Set<String>()
        var open = Set<String>()
        for row in receipts {
            guard let planID = nonempty(row["planId"]?.string), planIDs.contains(planID) else { continue }
            let identities = postingIdentities(row, jobs: jobs)
            if MobileApplicationPolicy.receiptIsSettled(row) {
                if identities.count == 1, let identity = identities.first, accepted.contains(identity) {
                    settled.insert(identity)
                }
            } else {
                open.formUnion(accepted.intersection(identities))
            }
        }
        return open.isEmpty && settled == accepted
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
