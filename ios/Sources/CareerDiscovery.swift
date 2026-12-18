import Foundation
import Combine
import CryptoKit

struct DiscoverySource: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let provider: String
    let region: String
    let board: String
    let boardUrl: String
    let employerCountry: String?

    init(id: String, name: String, provider: String, region: String, board: String, boardUrl: String,
         employerCountry: String? = nil) {
        self.id = id
        self.name = name
        self.provider = provider
        self.region = region
        self.board = board
        self.boardUrl = boardUrl
        self.employerCountry = employerCountry
    }
}

struct SaudiEmployerChoice: Equatable {
    let names: [String]
    let sourceIDs: [String]
}

struct DiscoveryLimits: Codable { let maxSources: Int; let pageSize: Int; let maxJobsPerSource: Int }
struct DiscoveryCatalog: Codable {
    let ok: Bool
    let version: Int
    let defaultSources: [String]
    let sources: [DiscoverySource]
    let limits: DiscoveryLimits
    let notice: String
}
struct DiscoveryProviderIssue: Codable, Equatable { let code: String; let message: String }
struct DiscoverySourceStatus: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let provider: String
    let boardUrl: String
    let status: String
    let checkedAt: String?
    let availableCount: Int
    let matchedCount: Int
    let limited: Bool
    let error: DiscoveryProviderIssue?
}
struct DiscoveryJob: Codable, Identifiable, Equatable {
    let id: String
    let sourceId: String
    let sourceName: String
    let provider: String
    let title: String
    let company: String
    let url: String
    let location: String
    let country: String?
    let remote: Bool?
    let summary: String
    let publishedAt: String?
    let updatedAt: String?
    let checkedAt: String
    var stale: Bool
    var autoApplySupported: Bool? = nil
    var publishedPay: PublishedPostingPay? = nil
    var publishedEmploymentType: String? = nil
    var publishedExperience: PublishedPostingExperience? = nil
    var publishedSeniority: String? = nil
}

struct PublishedPostingExperience: Codable, Equatable {
    let kind: String
    let value: String
    let quantity: Int?
    let upperQuantity: Int?
    let unit: String?
    let atLeast: Bool?
}

struct PublishedPostingPay: Codable, Equatable {
    let min: Double?
    let max: Double?
    let currency: String
    let interval: String
}

enum DiscoveryEmployerType: Equatable {
    case startup, government, privateSector

    var labelKey: String {
        switch self {
        case .startup: return "Startup · employer posting"
        case .government: return "Government employer · employer posting"
        case .privateSector: return "Private employer · employer posting"
        }
    }

    var shortLabelKey: String {
        switch self {
        case .startup: return "Startup"
        case .government: return "Government role"
        case .privateSector: return "Private sector"
        }
    }

    var symbolName: String {
        switch self {
        case .startup: return "building.2"
        case .government: return "building.columns"
        case .privateSector: return "building.2"
        }
    }
}
struct DiscoveryPage: Codable {
    let ok: Bool
    let version: Int
    let generatedAt: String
    let status: String
    let jobs: [DiscoveryJob]
    let sources: [DiscoverySourceStatus]
    var nextCursor: String?
    let totalMatches: Int
    let limited: Bool
    let notice: String
}

struct SaudiCVFeedPage: Decodable {
    let ok: Bool
    let version: Int
    let status: String
    let jobs: [DiscoveryJob]
    let limited: Bool
}

struct DiscoveryQuery: Codable, Equatable {
    var sources: [String] = []
    var keywords = ""
    var location = ""
    var remoteOnly = false
    var validationError: String? {
        if sources.count > 4 { return "Choose up to four different employer boards." }
        if sources.contains(where: { DiscoveryPolicy.canonicalBoard($0) == nil }) { return "Use a supported employer board or its public board URL." }
        let identities = sources.compactMap { DiscoveryPolicy.canonicalBoard($0)?.id }
        if Set(identities).count != identities.count { return "Choose each employer board only once." }
        if keywords.count > 120 || location.count > 100 { return "Use up to 120 characters for role words and 100 for location." }
        return nil
    }
    var summary: String {
        [keywords.isEmpty ? "All roles" : keywords, location.isEmpty ? "Any location" : location,
         remoteOnly ? "Remote evidence" : "Any work arrangement"].joined(separator: " · ")
    }

    static func fromCV(_ profile: PhoneApplicationProfile, sources: [String]) -> Self {
        let location = profile.searchCity ?? ""
        let base = Self(sources: sources, location: location.count <= 100 ? location : "")
        return base.fillingFromProfile(profile) ?? base
    }

    func fillingFromProfile(_ profile: PhoneApplicationProfile) -> Self? {
        var draft = self
        if draft.keywords.isEmpty {
            let role = profile.targetRoleShortcuts.first { $0.count <= 120 }
                ?? profile.headline.components(separatedBy: CharacterSet(charactersIn: "|•\n")).first?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let role, !role.isEmpty, role.count <= 120 else { return nil }
            draft.keywords = role
        }
        if draft.location.isEmpty { draft.location = profile.searchCity ?? "" }
        return draft
    }
}
struct DiscoveryFailure: LocalizedError {
    static let searchBusyMessage = "Search is temporarily busy. Wait before trying again."

    let message: String
    var statusCode: Int? = nil
    var retryAfter: Date? = nil
    var errorDescription: String? { message }

    func searchCooldownDeadline(at stamp: Date) -> Date? {
        guard statusCode == 429 else { return nil }
        return retryAfter ?? stamp.addingTimeInterval(60)
    }
}

/// A result set from one completed search. It never includes later alerts or searches.
struct CurrentSearchApplicationSnapshot {
    let query: DiscoveryQuery
    let scope: PhoneRecordScope
    let searchRevision: UUID
    let jobs: [DiscoveryJob]
    let totalMatches: Int
    var supported: [DiscoveryJob] { CurrentSearchApplicationPolicy.supported(jobs) }
    var manual: [DiscoveryJob] { jobs.filter { !CurrentSearchApplicationPolicy.canPrepare($0) } }
}

enum CurrentSearchApplicationPolicy {
    static func canPrepare(_ job: DiscoveryJob) -> Bool {
        job.autoApplySupported == true && !job.stale && MobileApplicationPolicy.jobURL(job.url) != nil
    }
    static func supported(_ jobs: [DiscoveryJob]) -> [DiscoveryJob] {
        jobs.filter(canPrepare)
    }
    static func nextBatch(_ jobs: [DiscoveryJob], excluding identities: Set<String>) -> [DiscoveryJob] {
        var seen = identities
        return jobs.filter { job in
            canPrepare(job) && seen.insert(MobileApplicationPolicy.jobIdentity(job.url)).inserted
        }.prefix(20).map { $0 }
    }
    /// Visible and spoken batch counts follow the reader's number system, including Arabic-Indic digits.
    static func countText(_ value: Int, locale: Locale) -> String {
        value.formatted(.number.locale(locale))
    }
    /// A saved profile or CV change closes the prepared review. Keep that run open so the same batch can be prepared again.
    static func keepsRunAfterReviewDismiss(searchHeld: Bool, profileDiffers: Bool, profileUnsaved: Bool, batchPrepared: Bool, planOpen: Bool, runStopped: Bool) -> Bool {
        searchHeld && (profileDiffers || profileUnsaved) && batchPrepared && !planOpen && !runStopped
    }
    /// The next step is another explicit review. It stays hidden while the draft is unsaved, the search changed, or the user stopped the run.
    static func offersPreparedBatchRereview(searchHeld: Bool, savedProfileDiffers: Bool, batchPrepared: Bool, planOpen: Bool, runStopped: Bool, submissionBlocked: Bool) -> Bool {
        searchHeld && savedProfileDiffers && batchPrepared && !planOpen && !runStopped && !submissionBlocked
    }
    /// Ready and cancelled rows that never left this phone can be reviewed with the replacement CV. Anything dispatched stays closed.
    static func unsentAttemptCanBeReviewedAgain(state: String, dispatchCount: Int, hasDispatchTimestamp: Bool) -> Bool {
        (state == "ready" || state == "cancelled") && dispatchCount == 0 && !hasDispatchTimestamp
    }
    static func unsentBatchCanBeReviewedAgain(planID: String, batchIdentities: Set<String>, readyIdentities: Set<String>,
                                               attempts: [[String: ApplicationValue]], jobs: [[String: ApplicationValue]],
                                               allowNoReadyItems: Bool = false, afterConfirmedStop: Bool = false) -> Bool {
        guard !planID.isEmpty, !batchIdentities.isEmpty,
              allowNoReadyItems || !readyIdentities.isEmpty,
              readyIdentities.isSubset(of: batchIdentities) else { return false }
        var observed = Set<String>()
        for attempt in attempts {
            let linked = ApplicationPostingIdentity.postingIdentities(attempt, jobs: jobs)
            if linked.isDisjoint(with: batchIdentities) { continue }
            let state = attempt["state"]?.string ?? ""
            guard linked.count == 1, let identity = linked.first, let attemptPlanID = attempt["planId"]?.string,
                  !attemptPlanID.isEmpty, let dispatchCount = attempt["dispatchCount"]?.integer,
                  unsentAttemptCanBeReviewedAgain(state: state, dispatchCount: dispatchCount,
                      hasDispatchTimestamp: attempt["dispatchedAt"] != nil && attempt["dispatchedAt"] != .null),
                  !afterConfirmedStop || state == "cancelled" else { return false }
            // An earlier edit can leave another never-dispatched, cancelled attempt for the same job.
            if afterConfirmedStop && attemptPlanID != planID { continue }
            guard readyIdentities.contains(identity), attemptPlanID == planID,
                  observed.insert(identity).inserted else { return false }
        }
        return observed == readyIdentities
    }
}

struct DiscoveryBoardIdentity: Identifiable, Equatable {
    let id: String
    let provider: String
    let region: String
    let board: String
    let boardUrl: String
}

enum DiscoveryPresentation {
    /// Use a verified employer board or the employer’s description of itself.
    static func employerType(_ job: DiscoveryJob) -> DiscoveryEmployerType? {
        if SaudiCVEmployerBoards.isGovernmentPosting(job) { return .government }
        if SaudiCVEmployerBoards.isPrivatePosting(job) { return .privateSector }
        let text = String(job.summary.prefix(1_000))
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            // Foundation's fold leaves Arabic shadda and other vowel marks in place.
            .replacingOccurrences(of: #"[\u0640\u064B-\u065F\u0670]"#, with: "", options: .regularExpression)
        guard !text.isEmpty else { return nil }
        func says(_ patterns: [String], unlessDenied denial: String) -> Bool {
            // A later denial wins over an earlier claim. Quoted client and
            // industry descriptions are not statements about this employer.
            if text.range(of: denial, options: .regularExpression) != nil { return false }
            let attribution = #"\b(?:client|clients|customer|customers|partner|partners|industry|another employer|other employer|recruiter)\b|(?:عميل|العملاء|عملائنا|جهة اخرى)"#
            let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
            for pattern in patterns {
                guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
                for match in regex.matches(in: text, range: fullRange) {
                    guard let range = Range(match.range, in: text) else { continue }
                    let before = text[..<range.lowerBound]
                    let boundary = before.lastIndex(where: { ".!?؟;؛\n".contains($0) })
                    let clauseStart = boundary.map { before.index(after: $0) } ?? before.startIndex
                    let clause = String(before[clauseStart...])
                    if clause.range(of: attribution, options: .regularExpression) == nil
                        && !clause.contains("\"") && !clause.contains("'")
                        && !clause.contains("“") && !clause.contains("‘") { return true }
                }
            }
            return false
        }
        // A sector noun followed by contractor/partner wording describes a
        // relationship to that sector, not the employer's own classification.
        let noNounContinuation = #"(?!['’]s\b|[ \t-]+(?:contractor|subcontractor|partner|incubator|accelerator|service[ -]provider|supplier|vendor)\b)"#
        let startup = says([
            #"\b(?:we are|we['’]re|our (?:company|organization|organisation) is)\s+an?\s+(?:(?:early|seed)[ -]stage\s+|venture[ -]backed\s+)?start[ -]?up\b(?![ -](?:incubator|accelerator|client|partner|ecosystem|program|community|focused))"# + noNounContinuation,
            #"\b(?:employer|company|organization|organisation) type\s*[:：]\s*(?:an?\s+)?start[ -]?up\b[ \t]*(?=[.,;|\n]|$)"#,
            #"(?:نحن\s+شركة\s+ناشئة|نوع\s+(?:الشركة|جهة\s+العمل)\s*[:：]\s*شركة\s+ناشئة)(?:\s|[.,،؛]|$)"#
        ], unlessDenied: #"\bnot\s+an?\s+start[ -]?up\b|\b(?:aren['’]t|isn['’]t)\s+an?\s+start[ -]?up\b|لسنا\s+شركة\s+ناشئة"#)
        let government = says([
            #"\b(?:we are|we['’]re|our (?:agency|department|organization|organisation|employer) is)\s+(?:an?\s+|the\s+)?(?:(?:saudi|federal|state|local)\s+)?government\s+(?:agency|department|entity|body|authority|organization|organisation)\b"# + noNounContinuation,
            #"\b(?:employer|organization|organisation) type\s*[:：]\s*(?:government\s+(?:agency|department|entity|body|authority)|government)\b[ \t]*(?=[.,;|\n]|$)"#,
            #"(?:نحن\s+(?:جهة|هيئة|مؤسسة)\s+حكومية|نوع\s+جهة\s+العمل\s*[:：]\s*(?:جهة|هيئة|مؤسسة)\s+حكومية)(?:\s|[.,،؛]|$)"#
        ], unlessDenied: #"\bnot\s+(?:an?\s+|the\s+)?government\s+(?:agency|department|entity|body|authority|organization|organisation)\b|\b(?:aren['’]t|isn['’]t)\s+(?:an?\s+)?government\s+(?:agency|department|entity|body|authority)\b|لسنا\s+(?:جهة|هيئة|مؤسسة)\s+حكومية"#)
        let privateSector = says([
            #"\b(?:we are|we['’]re|our (?:company|organization|organisation|employer) is)\s+(?:an?\s+)?(?:privately held|private[ -]sector)\s+(?:company|employer|organization|organisation|business)\b"# + noNounContinuation,
            #"\b(?:employer|organization|organisation) type\s*[:：]\s*private(?:[ -]sector)?(?:\s+(?:company|employer|business))?[ \t]*(?=[.,;|\n]|$)"#,
            #"نحن\s+(?:شركة|جهة|مؤسسة)\s+خاصة(?=[ \t]*(?:[.,،؛\n]|$)|[ \t]+(?:تعمل|تقدم|تطور|مقرها|في)\b)"#,
            #"نوع\s+جهة\s+العمل\s*[:：]\s*(?:القطاع\s+الخاص|شركة\s+خاصة)[ \t]*(?=[.,،؛|\n]|$)"#
        ], unlessDenied: #"\bnot\s+(?:an?\s+)?(?:privately held|private[ -]sector)\s+(?:company|employer|organization|organisation|business)\b|لسنا\s+(?:شركة|جهة|مؤسسة)\s+خاصة"#)
        if government { return startup || privateSector ? nil : .government }
        if privateSector { return .privateSector }
        return startup ? .startup : nil
    }

    static func employerDate(_ job: DiscoveryJob, now: Date = Date()) -> (date: Date, published: Bool)? {
        func valid(_ value: String?) -> Date? {
            guard let value, let date = CareerFeed.parsedDate(value),
                  date.timeIntervalSince1970 >= 0, date <= now.addingTimeInterval(60) else { return nil }
            return date
        }
        if let date = valid(job.publishedAt) { return (date, true) }
        if let date = valid(job.updatedAt) { return (date, false) }
        return nil
    }
    static func sourceAvailabilityKey(status: String, restored: Bool) -> String {
        switch status {
        case "fresh": return restored ? "Saved result from an earlier check" : "Fetched for this search"
        case "cached": return restored ? "Saved result from an earlier check" : "Recent cached result"
        case "stale": return "Earlier cached result — recheck employer"
        default: return "Unavailable — this does not mean there are no openings"
        }
    }
    static func emptyTitle(searching: Bool, pageStatus: String?) -> String {
        if searching { return "Checking employer boards…" }
        switch pageStatus {
        case "unavailable": return "Current openings could not be checked."
        case "partial": return "No matches in the results we could check."
        case "complete": return "No matching jobs in these boards."
        case nil: return "Start a job search"
        default: return "No roles match this search."
        }
    }
    static func emptyDetail(pageStatus: String?) -> String {
        switch pageStatus {
        case "unavailable": return "The selected boards did not return results. Retry the same search, or review the source details."
        case "partial": return "This search is incomplete. Review the source details, or retry the same search."
        case "complete": return "Try a broader job title, another location, or a different employer board."
        case nil: return "Use a role or skill, add a location if you want, and choose up to four Greenhouse or Lever employer boards. Tap Search jobs when you are ready."
        default: return "Try fewer keywords, another location or a different employer board. Results cover the selected boards, not every employer or country. Your saved opportunities are unchanged."
        }
    }
    static func offersSubmittedRetry(status: String?) -> Bool { status == "partial" || status == "unavailable" }
    /// The result list warns for every restored row. The posting detail only
    /// receives the job, so a saved row that is not itself stale still needs
    /// the earlier-check warning. A stale posting keeps the stronger wording.
    static func detailFreshnessKey(stale: Bool, restored: Bool, provider: String? = nil) -> String? {
        if stale { return "Earlier result · confirm the posting is still open" }
        if restored { return "Previous result · check employer" }
        if let provider, ["sap", "oracle", "headcount"].contains(provider) {
            return "Application availability unverified"
        }
        return nil
    }
    static func detailExternalLinkKey(job: DiscoveryJob, restored: Bool) -> String {
        guard !restored, !job.stale else { return "Open employer posting" }
        if SaudiCVEmployerBoards.isGovernmentPosting(job) { return "Open official government posting" }
        if !CurrentSearchApplicationPolicy.canPrepare(job) {
            return "Apply on the employer’s website"
        }
        return "Open employer posting"
    }

    static func trainingGuidance(for program: SaudiTrainingProgram) -> (titleKey: String, url: URL)? {
        switch program {
        case .tamheer:
            return ("Official Tamheer rules (HRDF)",
                    URL(string: "https://www.hrdf.org.sa/products-and-services/programs/individuals/training/graduate-development/")!)
        case .coOp:
            return ("HRDF co-op guidance, if applicable",
                    URL(string: "https://www.hrdf.org.sa/products-and-services/programs/individuals/training/cooperative-training/")!)
        case .graduate, .internship:
            return nil
        }
    }
    /// Identifies one incomplete result. The page time is not enough: a later
    /// page can reuse it while the hits or board states change.
    static func coverageOpenToken(status: String?, jobIDs: [String], sourceKeys: [String]) -> String? {
        guard offersSubmittedRetry(status: status), let status else { return nil }
        return status + "\u{0}" + jobIDs.joined(separator: "\u{1}") + "\u{0}" + sourceKeys.joined(separator: "\u{1}")
    }
    /// Direct board links need a stable identity. A shared employer name or token
    /// does not distinguish Greenhouse from Lever, or the EU host from the global host.
    static func directBoardLinkLabel(employer: String?, identity: DiscoveryBoardIdentity, format: (String, [String]) -> String) -> String {
        let name = employer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty, name != identity.id else {
            return format("Open employer board for {0}", [identity.id])
        }
        // Each inserted field needs its own boundary inside the translated label.
        return format("Open employer board for {0}", [name]) + " · " + format("{0}", [identity.id])
    }
    /// An individual chooser row and the posting detail show the canonical board.
    /// A repeated employer name still has to show the public board that will be used.
    static func directoryBoardLine(name: String, boardUrl: String, isolate: Bool = false) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return employerBoardLine(name: trimmed, caption: DiscoveryPolicy.canonicalBoard(boardUrl)?.boardUrl, isolate: isolate)
    }
    /// The multi-select action and a result card use the employer name the
    /// person can scan. A canonical URL stays on the individual chooser row,
    /// the posting detail, and the fallback link.
    static func compactEmployerSummary(names: [String], boardURLs: [String], separator: String, isolate: Bool = false) -> String {
        let captions = ResultBoardCaptions(companies: names, urls: boardURLs)
        let summary = zip(names, boardURLs).map { name, boardURL in
            compactEmployerLine(name: name, boardUrl: boardURL, captions: captions, isolate: isolate)
        }.joined(separator: separator)
        // Nested isolates expose no strong character to a surrounding formatter.
        // Keep the selected employers in Arabic reading order even in that case.
        return isolate && !summary.isEmpty ? "\u{2067}" + summary + "\u{2069}" : summary
    }
    static func compactEmployerName(name: String, boardUrl: String, names: [String], boardURLs: [String], isolate: Bool = false) -> String {
        compactEmployerLine(name: name, boardUrl: boardUrl, captions: ResultBoardCaptions(companies: names, urls: boardURLs), isolate: isolate)
    }
    private static func compactEmployerLine(name: String, boardUrl: String, captions: ResultBoardCaptions, isolate: Bool) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return employerBoardLine(name: trimmed, caption: captions.caption(company: trimmed, url: boardUrl), isolate: isolate)
    }
    /// Presentation only: keep a mixed-script employer separate from its ASCII
    /// board URL/token. A whole-line FSI lets the fields reorder inside it.
    private static func employerBoardLine(name: String, caption: String?, isolate: Bool) -> String {
        guard let caption, !caption.isEmpty else {
            return name.isEmpty ? "" : isolateCaption(name, isolate)
        }
        guard !name.isEmpty else { return isolateCaption(caption, isolate) }
        guard isolate else { return name + " · " + caption }
        return "\u{2067}" + isolateCaption(name, true) + " · \u{2066}" + caption + "\u{2069}\u{2069}"
    }
    /// Captions for one visible result set. Canonical board identity is read
    /// once per row. Each drawn row then uses an index lookup. The four
    /// selected sources are not a substitute: New-only filtering and the
    /// company written on the posting decide which names are actually shared.
    struct ResultBoardCaptions {
        private struct BoardGroup { var ids = Set<String>(); var boards: [DiscoveryBoardIdentity] = [] }
        private var captions: [String?]
        private var resolved: [String: [String: String]]

        init(companies: [String], urls: [String]) {
            let count = min(companies.count, urls.count)
            var captions = [String?](repeating: nil, count: count)
            var groups: [String: BoardGroup] = [:]
            var rows: [(index: Int, key: String, boardID: String)] = []
            rows.reserveCapacity(count)
            for index in 0..<count {
                let key = DiscoveryPresentation.employerMatchKey(companies[index])
                guard !key.isEmpty, let identity = DiscoveryPolicy.canonicalBoard(urls[index]) else { continue }
                var group = groups[key] ?? BoardGroup()
                if group.ids.insert(identity.id).inserted { group.boards.append(identity) }
                groups[key] = group
                rows.append((index, key, identity.id))
            }
            var resolved: [String: [String: String]] = [:]
            for (key, group) in groups where group.boards.count > 1 {
                var boardCaptions: [String: String] = [:]
                for board in group.boards {
                    let caption = DiscoveryPresentation.shortBoardCaption(board, among: group.boards)
                    if !caption.isEmpty { boardCaptions[board.id] = caption }
                }
                if !boardCaptions.isEmpty { resolved[key] = boardCaptions }
            }
            for row in rows { captions[row.index] = resolved[row.key]?[row.boardID] }
            self.captions = captions
            self.resolved = resolved
        }

        /// Lookup for a row in this set. This does not parse the posting URL again.
        func caption(at index: Int, isolate: Bool = false) -> String? {
            guard captions.indices.contains(index), let text = captions[index] else { return nil }
            return DiscoveryPresentation.isolateCaption(text, isolate)
        }

        /// Folded employer name plus canonical board. Used by the short action
        /// and by a posting URL that was not the row used to build the index.
        func caption(company: String, url: String, isolate: Bool = false) -> String? {
            let key = DiscoveryPresentation.employerMatchKey(company)
            guard !key.isEmpty, let identity = DiscoveryPolicy.canonicalBoard(url),
                  let text = resolved[key]?[identity.id] else { return nil }
            return DiscoveryPresentation.isolateCaption(text, isolate)
        }
    }
    /// A compact result already shows the employer. Add a short board name only
    /// when another visible row uses that same name for a different board.
    static func resultBoardDiscriminator(company: String, url: String, companies: [String], urls: [String], isolate: Bool = false) -> String? {
        ResultBoardCaptions(companies: companies, urls: urls).caption(company: company, url: url, isolate: isolate)
    }
    private static let employerLocale = Locale(identifier: "en")
    private static func employerMatchKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: employerLocale)
    }
    private static func isolateCaption(_ text: String, _ isolate: Bool) -> String {
        isolate ? "\u{2068}" + text + "\u{2069}" : text
    }
    /// Greenhouse, Lever, and Lever EU are enough when that label occurs once.
    /// Two boards that share both the employer name and that label use the
    /// public board token, which is still shorter than the canonical URL.
    private static func shortBoardCaption(_ identity: DiscoveryBoardIdentity, among group: [DiscoveryBoardIdentity]) -> String {
        func brand(_ item: DiscoveryBoardIdentity) -> String {
            switch item.provider {
            case "greenhouse": return "Greenhouse"
            case "lever": return item.region == "eu" ? "Lever EU" : "Lever"
            default: return item.board
            }
        }
        let mine = brand(identity)
        let same = group.filter { brand($0) == mine }
        return same.count <= 1 ? mine : identity.board
    }
}

enum DiscoveryPolicy {
    static let maximumSources = 4
    static let maximumStoredJobs = 2_000
    private static let greenhouseHosts: Set<String> = ["boards.greenhouse.io", "job-boards.greenhouse.io", "job-boards.eu.greenhouse.io"]
    /// RFC 9110: Retry-After is whole seconds or an HTTP-date.
    /// Representable waits are preserved. A valid integer beyond the supported calendar
    /// saturates to its last date; this is a conservative hold, not the full remote wait.
    /// Missing or malformed values retain the client's existing nil-deadline behavior.
    static func retryAfterDeadline(_ header: String?, now: Date = Date()) -> Date? {
        let firstDate = Date(timeIntervalSince1970: -62_135_596_800) // 0001-01-01
        let lastDate = Date(timeIntervalSince1970: 253_402_300_799) // 9999-12-31 23:59:59
        guard let header, now.timeIntervalSince1970.isFinite,
              now >= firstDate, now <= lastDate else { return nil }
        let value = header.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        guard !value.isEmpty else { return nil }
        if value.utf8.allSatisfy({ (48...57).contains($0) }) {
            let significantDigits = value.drop(while: { $0 == "0" })
            guard !significantDigits.isEmpty else { return now }
            guard let seconds = UInt64(significantDigits),
                  Double(seconds) <= lastDate.timeIntervalSince(now) else { return lastDate }
            return now.addingTimeInterval(Double(seconds))
        }
        guard value.utf8.count <= 128 else { return nil }
        let day = "(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)"
        let month = "(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)"
        let clock = "[0-9]{2}:[0-9]{2}:[0-9]{2}"
        let formats = [
            ("^\(day), [0-9]{2} \(month) [0-9]{4} \(clock) GMT\\z", "EEE, dd MMM yyyy HH:mm:ss 'GMT'", false),
            ("^(?:Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday), [0-9]{2}-\(month)-[0-9]{2} \(clock) GMT\\z", "EEEE, dd-MMM-yy HH:mm:ss 'GMT'", true),
            ("^\(day) \(month) (?: [0-9]|[0-9]{2}) \(clock) [0-9]{4}\\z", "EEE MMM d HH:mm:ss yyyy", false)
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.isLenient = false
        var calendar = formatter.calendar!
        calendar.timeZone = formatter.timeZone!
        guard let futureLimit = calendar.date(byAdding: .year, value: 50, to: now) else { return nil }
        // RFC 850's two-digit year uses the latest matching year no more than 50 years ahead.
        let windowStart = calendar.component(.year, from: futureLimit) - 99
        for (pattern, format, shortYear) in formats where value.range(of: pattern, options: .regularExpression) != nil {
            formatter.dateFormat = format
            if shortYear { formatter.twoDigitStartDate = calendar.date(from: DateComponents(year: windowStart)) }
            guard var date = formatter.date(from: value) else { return nil }
            if shortYear, date > futureLimit {
                formatter.twoDigitStartDate = calendar.date(from: DateComponents(year: windowStart - 100))
                guard let previous = formatter.date(from: value) else { return nil }
                date = previous
            }
            guard date.timeIntervalSince1970.isFinite, date >= firstDate, date <= lastDate else { return nil }
            return date
        }
        return nil
    }
    static func supportedBoardURL(_ raw: String) -> URL? {
        guard let url = MobileApplicationPolicy.jobURL(raw),
              let host = url.host?.lowercased(), greenhouseHosts.contains(host) || host == "jobs.lever.co" || host == "jobs.eu.lever.co",
              !url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty else { return nil }
        return url
    }
    /// Same acceptance rules as the committed hosted parseDiscoverySource. A nil result is not a supported board.
    static func canonicalBoard(_ raw: String) -> DiscoveryBoardIdentity? {
        if raw.count > 2048 { return nil }
        if raw.unicodeScalars.contains(where: { scalar in
            scalar.value <= 0x1f || scalar.value == 0x7f || scalar == "\\" || Character(scalar).isWhitespace
        }) { return nil }
        if raw.lowercased().hasPrefix("https://") { return canonicalHTTPSBoard(raw) }
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 2, parts[0] == "greenhouse" { return finishBoard(provider: "greenhouse", region: "global", board: parts[1]) }
        if parts.count == 3, parts[0] == "lever", parts[1] == "global" || parts[1] == "eu" {
            return finishBoard(provider: "lever", region: parts[1], board: parts[2])
        }
        return nil
    }
    static func canonicalSources(_ sources: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in sources {
            let token = canonicalBoard(raw)?.id ?? raw
            if seen.insert(token).inserted { result.append(token) }
        }
        return result
    }
    static func serviceQuery(_ query: DiscoveryQuery) -> DiscoveryQuery {
        var copy = query
        let mapped = query.sources.map { canonicalBoard($0)?.id }
        if mapped.allSatisfy({ $0 != nil }) { copy.sources = mapped.compactMap { $0 } }
        return copy
    }
    private static func canonicalHTTPSBoard(_ raw: String) -> DiscoveryBoardIdentity? {
        let headEnd = raw.firstIndex(where: { $0 == "?" || $0 == "#" }) ?? raw.endIndex
        let head = String(raw[..<headEnd])
        if head.range(of: #"(?:/\.{1,2}(?:/|$)|%)"#, options: .regularExpression) != nil { return nil }
        guard let components = URLComponents(string: raw), components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil, components.port == nil,
              components.fragment?.isEmpty != false,
              !components.percentEncodedPath.contains("%"),
              let host = components.host?.lowercased() else { return nil }
        let path = components.percentEncodedPath
        let pairs = rawQueryPairs(raw)
        guard let pairs else { return nil }
        if greenhouseHosts.contains(host) {
            if path == "/embed/job_board" {
                let tokens = pairs.filter { $0.0 == "for" }
                guard pairs.allSatisfy({ $0.0 == "for" }), tokens.count == 1, let board = tokens.first?.1 else { return nil }
                return finishBoard(provider: "greenhouse", region: "global", board: board)
            }
            let pieces = pathPieces(path)
            let directJob = pieces.count == 3 && pieces[1] == "jobs" && pieces[2].range(of: #"^\d{1,20}$"#, options: .regularExpression) != nil
            guard pieces.count == 1 || directJob else { return nil }
            guard trackingAllowed(pairs) else { return nil }
            return finishBoard(provider: "greenhouse", region: "global", board: pieces[0])
        }
        if host == "jobs.lever.co" || host == "jobs.eu.lever.co" {
            let pieces = pathPieces(path)
            let uuid = #"^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}$"#
            let posting = pieces.count == 2 && pieces[1].range(of: uuid, options: .regularExpression) != nil
            let apply = pieces.count == 3 && pieces[1].range(of: uuid, options: .regularExpression) != nil && pieces[2] == "apply"
            guard pieces.count == 1 || posting || apply else { return nil }
            guard trackingAllowed(pairs) else { return nil }
            return finishBoard(provider: "lever", region: host == "jobs.eu.lever.co" ? "eu" : "global", board: pieces[0])
        }
        return nil
    }
    private static func trackingAllowed(_ pairs: [(String, String)]) -> Bool {
        pairs.allSatisfy { key, _ in
            key.range(of: #"^utm_[a-zA-Z0-9_]+$"#, options: .regularExpression) != nil
                || key == "gh_jid" || key == "lever-source" || key == "lever-origin" || key == "source"
        }
    }
    private static func rawQueryPairs(_ raw: String) -> [(String, String)]? {
        guard let queryStart = raw.firstIndex(of: "?") else { return [] }
        var query = String(raw[raw.index(after: queryStart)...])
        if let hash = query.firstIndex(of: "#") { query = String(query[..<hash]) }
        if query.isEmpty { return [] }
        var pairs: [(String, String)] = []
        for part in query.split(separator: "&", omittingEmptySubsequences: false) {
            let piece = String(part)
            let key: String
            let value: String
            if let separator = piece.firstIndex(of: "=") {
                key = String(piece[..<separator])
                value = String(piece[piece.index(after: separator)...])
            } else {
                key = piece
                value = ""
            }
            if key.contains("%") { return nil }
            guard let decoded = value.removingPercentEncoding else { return nil }
            pairs.append((key, decoded))
        }
        return pairs
    }
    private static func pathPieces(_ path: String) -> [String] {
        var trimmed = path
        if trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
        var parts = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.first == "" { parts.removeFirst() }
        return parts
    }
    private static func finishBoard(provider: String, region: String, board: String) -> DiscoveryBoardIdentity? {
        guard board.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,79}$"#, options: .regularExpression) != nil else { return nil }
        let token = board.lowercased()
        let id = provider == "greenhouse" ? "greenhouse:\(token)" : "lever:\(region):\(token)"
        let host = provider == "greenhouse" ? "job-boards.greenhouse.io" : (region == "eu" ? "jobs.eu.lever.co" : "jobs.lever.co")
        return DiscoveryBoardIdentity(id: id, provider: provider, region: region, board: token, boardUrl: "https://\(host)/\(token)")
    }
    static func request(route: String, query: DiscoveryQuery? = nil, cursor: String? = nil) throws -> URLRequest {
        guard ["sources", "search"].contains(route) else { throw DiscoveryFailure(message: "This search action is unavailable.") }
        var parts = URLComponents(string: MobileApplicationPolicy.hostedServiceOrigin + "/api/discovery/" + route)!
        if let query {
            if let issue = query.validationError { throw DiscoveryFailure(message: issue) }
            let outgoing = serviceQuery(query)
            parts.queryItems = outgoing.sources.map { URLQueryItem(name: "source", value: $0) }
                + [URLQueryItem(name: "q", value: outgoing.keywords), URLQueryItem(name: "location", value: outgoing.location),
                   URLQueryItem(name: "remote", value: outgoing.remoteOnly ? "remote" : "any")]
            if let cursor { parts.queryItems?.append(URLQueryItem(name: "cursor", value: cursor)) }
        }
        guard let url = parts.url else { throw DiscoveryFailure(message: "Check the search fields and try again.") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.httpMethod = "GET"; request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }
    static func validate(_ catalog: DiscoveryCatalog) throws {
        let ids = catalog.sources.map(\.id)
        guard catalog.ok, catalog.version == 1, catalog.sources.count <= 100, Set(ids).count == ids.count,
              (1...4).contains(catalog.limits.maxSources), (1...50).contains(catalog.limits.pageSize),
              (1...500).contains(catalog.limits.maxJobsPerSource), catalog.defaultSources.count <= 4,
              Set(catalog.defaultSources).isSubset(of: Set(ids)),
              catalog.sources.allSatisfy({ !$0.id.isEmpty && !$0.name.isEmpty && ["lever", "greenhouse"].contains($0.provider)
                  && supportedBoardURL($0.boardUrl) != nil }) else {
            throw DiscoveryFailure(message: "The employer directory was incomplete. Your saved boards are unchanged.")
        }
    }
    static func validate(_ page: DiscoveryPage) throws {
        let sourceIDs = Set(page.sources.map(\.id))
        guard page.ok, page.version == 1, ["complete", "partial", "unavailable"].contains(page.status),
              ApplicationReviewPolicy.date(page.generatedAt) != nil, page.jobs.count <= 50,
              page.sources.count <= 4, sourceIDs.count == page.sources.count,
              Set(page.jobs.map(\.id)).count == page.jobs.count, page.totalMatches >= page.jobs.count,
              (page.nextCursor?.count ?? 0) <= 8_192,
              page.sources.allSatisfy({ !$0.id.isEmpty && !$0.name.isEmpty && ["lever", "greenhouse"].contains($0.provider)
                  && ["fresh", "cached", "stale", "unavailable"].contains($0.status)
                  && supportedBoardURL($0.boardUrl) != nil && $0.availableCount >= 0 && $0.matchedCount >= 0 }),
              page.jobs.allSatisfy({ !$0.id.isEmpty && !$0.title.isEmpty && !$0.company.isEmpty && sourceIDs.contains($0.sourceId)
                  && ["lever", "greenhouse"].contains($0.provider) && supportedBoardURL($0.url) != nil
                  && ($0.country == nil || $0.country!.range(of: "^[A-Z]{2}$", options: .regularExpression) != nil)
                  && ApplicationReviewPolicy.date($0.checkedAt) != nil }) else {
            throw DiscoveryFailure(message: "The search response was incomplete. Previous results are still available.")
        }
    }
}

@MainActor
protocol CareerDiscoveryServing: AnyObject {
    func catalog() async throws -> DiscoveryCatalog
    func search(_ query: DiscoveryQuery, cursor: String?) async throws -> DiscoveryPage
    func saudiCVFeed(titles: [String]) async throws -> SaudiCVFeedPage?
}

extension CareerDiscoveryServing {
    func saudiCVFeed(titles: [String]) async throws -> SaudiCVFeedPage? { nil }
}

extension SaudiJobLocation {
    private static let countryTerms = "saudi arabia|kingdom of saudi arabia|ksa|sau|السعودية|المملكة العربية السعودية"
    private static let exclusion = #"(?<![\p{L}\p{N}])(?:outside(?: of)?|except|excluding|"#
        + #"not(?: (?:available|allowed|supported|eligible))?(?: (?:in|within|from|for))?|unavailable(?: (?:in|within|from|for))?|"#
        + #"خارج|باستثناء|عدا|غير (?:متاح(?:ة)?|مسموح(?:ة)?)(?: (?:في|من))?|لا (?:يشمل|تشمل))\s+(?:the\s+)?"#
    private static let exclusionSuffix = #"\s+(?:(?:is )?(?:excluded|not (?:available|allowed|supported|eligible))|"#
        + #"غير (?:متاح(?:ة|ت[اي]ن|ين|ات)?|مشمول(?:ة|ت[اي]ن|ين|ات)?)|مستثنا(?:ة)?)(?![\p{L}\p{N}])"#
    private static let cityTerms = bounded(cityAliases.joined(separator: "|"))
    private static let worksitePattern = bounded(countryTerms) + "|" + cityTerms
    private static let countryExclusionNames = countryTerms
        + #"|المملكة(?! (?:المتحدة|الاردنية|المغربية|البحرينية)(?![\p{L}\p{N}]))"#
    private static let countryExclusionTerms = bounded(countryExclusionNames)
    private static let excludedCountryPattern = exclusion + countryExclusionTerms + "|" + countryExclusionTerms + exclusionSuffix
    private static let excludedCityPattern = exclusion + #"(?:(?:city of|مدينة)\s+)?"# + cityTerms + "|" + cityTerms + exclusionSuffix
    private static let remoteCountryCode = #"^(?:remote(?:(?: only)? (?:in|within|from))?|عن بعد(?: (?:في|من|داخل))?):? [a-z]{2}$"#
    private static let ambiguousRemoteCodes: Set<String> = ["ai", "hr", "it", "me", "pr", "qa"]
    private static let eligibilitySuffix = #"\s+(?:(?:residents?\s+)?only|(?:للمقيمين\s+)?فقط)$"#

    // Board metadata can say SA while a complete address field names another country.
    // Compare complete fields so names inside a street or employer are not country evidence.
    private static let foreignAddressFields: Set<String> = {
        let locales = [Locale(identifier: "en"), Locale(identifier: "ar")]
        var fields = Set(["uae", "u.a.e", "الامارات", "uk", "usa", "dubai", "دبي", "abu dhabi", "ابو ظبي",
                          "doha", "الدوحة", "manama", "المنامة", "muscat", "مسقط"])
        for region in Locale.Region.isoRegions where region.identifier != "SA" && region.identifier.count == 2 {
            for locale in locales {
                if let name = locale.localizedString(forRegionCode: region.identifier) {
                    let field = normalized(name)
                    fields.insert(field)
                    if field.contains(" & ") { fields.insert(field.replacingOccurrences(of: " & ", with: " and ")) }
                }
            }
        }
        return fields
    }()
    private static let longestForeignField = foreignAddressFields.map { $0.split(separator: " ").count }.max() ?? 1
    private static let foreignRegionCodes = Set(Locale.Region.isoRegions.map { $0.identifier.lowercased() }).subtracting(["sa"])
    private static let addressDelimiters = CharacterSet(charactersIn: ",،()[]–—")
    private static let addressPadding = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!"))

    private static let coordinatedPlaceSeparator = #"(?:[،,]?\s+(?:and|or|nor|او)\s+|[،,]?\s+و\s*)"#
    private static let coordinatedExclusions: NSRegularExpression? = {
        // Only positively identified place names can extend the exclusion. An
        // independent clause such as "or available in Jeddah" stays separate.
        let foreignPlaces = foreignAddressFields.union(["us", "ae", "gb"])
            .sorted { ($0.count, $0) > ($1.count, $1) }
            .map(NSRegularExpression.escapedPattern(for:))
        let city = #"(?:(?:the )?(?:city of|مدينة)\s+)?"# + "(?:" + cityAliases.joined(separator: "|") + ")"
        let place = "(?:" + countryExclusionNames + "|" + city + "|" + foreignPlaces.joined(separator: "|")
            + #")(?![\p{L}\p{N}])"#
        // The Arabic conjunction can attach directly to the next place.
        let places = #"(?<![\p{L}\p{N}])"# + place + "(?:" + coordinatedPlaceSeparator + place + ")+"
        return compileCareerPattern(exclusion + places + "|" + places + exclusionSuffix)
    }()

    private static func preserveExclusionScope(_ location: String) -> String? {
        guard location.range(of: coordinatedPlaceSeparator, options: .regularExpression) != nil else { return location }
        guard let coordinatedExclusions else { return nil }
        let scoped = NSMutableString(string: location)
        let matches = coordinatedExclusions.matches(in: location, range: NSRange(location.startIndex..<location.endIndex, in: location))
        for match in matches.reversed() {
            let excluded = scoped.substring(with: match.range)
            // Keep an explicit country veto through splitting, while excluded
            // cities never become preferred-city evidence.
            let connectedCountry = coordinatedPlaceSeparator + "(?:" + countryExclusionNames + #")(?![\p{L}\p{N}])"#
            let countryExcluded = excluded.range(of: countryExclusionTerms, options: .regularExpression) != nil
                || excluded.range(of: connectedCountry, options: .regularExpression) != nil
            scoped.replaceCharacters(in: match.range, with: countryExcluded ? "outside saudi arabia" : "")
        }
        return scoped as String
    }

    private static func namesForeignWorksite(_ part: String) -> Bool {
        let fields = part.replacingOccurrences(of: " - ", with: ",").components(separatedBy: addressDelimiters)
        for (index, field) in fields.enumerated() {
            // Restriction suffixes can qualify an address without making it neutral.
            let address = field.trimmingCharacters(in: addressPadding)
            let place = address.replacingOccurrences(of: eligibilitySuffix, with: "", options: .regularExpression)
                .trimmingCharacters(in: addressPadding)
            let words = place.split(separator: " ")
            if let code = words.last.map(String.init), foreignRegionCodes.contains(code) {
                if index > 0 && words.count == 1 { return true }
                // Keep department labels such as "Remote in IT" from overriding Saudi metadata.
                if !ambiguousRemoteCodes.contains(code) {
                    let restrictedCode = words.count == 1 && place != address
                    if restrictedCode || place.range(of: remoteCountryCode, options: .regularExpression) != nil { return true }
                }
            }
            // Accept the country or city at the end of an address field, with or without
            // a comma. A named exclusion does not supply a positive foreign worksite.
            for first in words.indices.suffix(longestForeignField)
            where foreignAddressFields.contains(words[first...].joined(separator: " ")) {
                let prefix = words[..<first].joined(separator: " ") + " "
                if prefix.range(of: exclusion + "$", options: .regularExpression) == nil { return true }
            }
        }
        return false
    }

    static func containsSaudiWorksite(_ location: String, country: String?) -> Bool {
        !saudiWorksites(location, country: country).isEmpty
    }

    static func saudiWorksites(_ location: String, country: String?) -> [String] {
        let country = country?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !country.isEmpty && !isSaudiCountry(country) { return [] }
        // A comma is part of an address, while an explicit alternative can independently qualify.
        guard let scoped = preserveExclusionScope(normalized(location)) else { return [] }
        let alternatives = scoped.replacingOccurrences(of: #"\s+(?:or|او)\s+|[;/|؛]"#,
            with: "\n", options: .regularExpression).components(separatedBy: "\n")
        // Contradictory positive alternatives cannot establish eligibility after
        // the posting explicitly rules out Saudi Arabia as a country.
        guard !alternatives.contains(where: { $0.range(of: excludedCountryPattern, options: .regularExpression) != nil }) else {
            return []
        }
        var eligible: [String] = []
        var statedSaudi: [String] = []
        for part in alternatives {
            guard !namesForeignWorksite(part) else { continue }
            let positive = part.replacingOccurrences(of: excludedCityPattern, with: "", options: .regularExpression)
            eligible.append(positive)
            if positive.range(of: worksitePattern, options: .regularExpression) != nil { statedSaudi.append(positive) }
        }
        if eligible.count == alternatives.count && !country.isEmpty { return eligible }
        return statedSaudi
    }

    static func isSaudiCountry(_ country: String) -> Bool {
        ["sa", "sau", "ksa", "saudi arabia", "kingdom of saudi arabia", "السعودية", "المملكة العربية السعودية"]
            .contains(country.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func preferredCityMatcher(for city: String?) -> NSRegularExpression? {
        let city = normalized(city ?? "")
        guard !city.isEmpty else { return nil }
        let aliases = cityAliases.filter { city.range(of: bounded($0), options: .regularExpression) != nil }
        let terms = aliases.isEmpty ? NSRegularExpression.escapedPattern(for: city) : aliases.joined(separator: "|")
        let prefix = #"(?<!منطقة )(?<!محافظة )(?<!اقليم )(?<!خارج )(?<!باستثناء )(?<!except )(?<!excluding )(?<!outside )(?<!outside of )"#
        let suffix = #"(?! (?:region|province|governorate)(?![\p{L}\p{N}]))"#
        return try? NSRegularExpression(pattern: prefix + bounded(terms) + suffix)
    }

    static func matchesCity(_ worksites: [String], using matcher: NSRegularExpression) -> Bool {
        worksites.contains { text in
            matcher.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)) != nil
        }
    }

    private static func bounded(_ terms: String) -> String {
        #"(?<![\p{L}\p{N}])(?:"# + terms + #")(?![\p{L}\p{N}])"#
    }

    fileprivate static func normalized(_ value: String) -> String {
        let folded = value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let scalars = folded.unicodeScalars.compactMap { scalar -> Unicode.Scalar? in
            switch scalar.value {
            case 0x0622, 0x0623, 0x0625, 0x0671: return "ا"
            case 0x0640, 0x064B...0x065F, 0x0670: return nil
            default: return scalar
            }
        }
        return String(String.UnicodeScalarView(scalars)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

enum SaudiCVEmployerBoards {
    struct Snapshot {
        var jobs: [DiscoveryJob] = []
        var incomplete = false
        // True only when no board in this snapshot could supply a usable response.
        var unavailable = false
        var paginationIncomplete = false

        mutating func merge(_ snapshot: Snapshot) {
            jobs.append(contentsOf: snapshot.jobs)
            let hasOtherGap = (incomplete && !paginationIncomplete) || (snapshot.incomplete && !snapshot.paginationIncomplete)
            paginationIncomplete = (paginationIncomplete || snapshot.paginationIncomplete) && !hasOtherGap
            incomplete = incomplete || snapshot.incomplete
            unavailable = unavailable && snapshot.unavailable
        }
    }

    private static let workableBoards = [
        (account: "lucidya", employer: "Lucidya"), (account: "foodics", employer: "Foodics"),
        (account: "mozn-ai", employer: "Mozn"), (account: "qiddiya-investment-company-1", employer: "Qiddiya"),
        (account: "moyasar-financial-company-1", employer: "Moyasar"),
        (account: "tawantech", employer: "TAWANTECH"), (account: "innovationteam", employer: "InnovationTeam"),
        (account: "alborg-diagnostics", employer: "AlBorg Diagnostics"), (account: "salla", employer: "Salla"),
        (account: "eramtalent-1", employer: "Eram Talent"), (account: "jasarapmc", employer: "JASARA PMC"),
        (account: "abis", employer: "ABIS"), (account: "al-jomaih-energy-and-water", employer: "Al Jomaih Energy and Water"),
        (account: "tajhr", employer: "Taj HR"), (account: "masterworksco", employer: "Master Works")
    ]
    private static let smartBoards = [
        ("DeliveryHero", "Delivery Hero"), ("Devoteam", "Devoteam"), ("TurnerTownsend", "Turner & Townsend")
    ]
    private static let sapBoards = [
        (id: "jhah", origin: "https://careers.jhah.com", employer: "Johns Hopkins Aramco Healthcare", keyword: "",
         dateFormat: "MMM d, yyyy"),
        (id: "al-futtaim", origin: "https://www.afuturewithus.com", employer: "Al-Futtaim", keyword: "Saudi Arabia",
         dateFormat: "d MMM yyyy"),
        (id: "sama", origin: "https://careers.sama.gov.sa", employer: "Saudi Central Bank", keyword: "",
         dateFormat: "d MMM yyyy")
    ]
    private static let sapTileBoards = [
        (id: "zatca", origin: "https://careers.zatca.gov.sa", employer: "Zakat, Tax and Customs Authority"),
        (id: "saudia", origin: "https://careers.saudia.com", employer: "Saudia")
    ]
    private static let governmentBoards = ["sap:zatca": "careers.zatca.gov.sa", "sap:sama": "careers.sama.gov.sa"]

    static func isGovernmentPosting(_ job: DiscoveryJob) -> Bool {
        guard let url = URLComponents(string: job.url), url.scheme == "https", let host = url.host,
              governmentBoards[job.sourceId] == host ||
              (job.sourceId == "headcount:sa" && governmentBoards.values.contains(host)) else { return false }
        // Require the same posting path accepted by the official SAP readers.
        return url.port == nil && url.user == nil && url.password == nil && sapPostingID(url.percentEncodedPath) != nil
    }

    /// Recognize private employers from their verified job boards.
    static func isPrivatePosting(_ job: DiscoveryJob) -> Bool {
        guard let url = URLComponents(string: job.url), url.scheme == "https",
              url.port == nil, url.user == nil, url.password == nil else { return false }
        if DiscoveryPolicy.canonicalBoard(job.url)?.id == "greenhouse:tamara" {
            return url.path.range(of: #"(?i)^/tamara/jobs/[0-9]+/?$"#, options: .regularExpression) != nil
        }
        if url.host == "efan.fa.em3.oraclecloud.com", ["oracle:nahdi", "headcount:sa"].contains(job.sourceId) {
            return url.percentEncodedPath.range(of: #"^/hcmUI/CandidateExperience/en/sites/CX_(?:1|7001)/job/[0-9]{1,20}/?$"#,
                                                  options: .regularExpression) != nil
        }
        // Al-Futtaim identifies itself as privately held; its direct SAP rows have no summary.
        if url.host == "www.afuturewithus.com", ["sap:al-futtaim", "headcount:sa"].contains(job.sourceId) {
            return sapPostingID(url.percentEncodedPath) != nil
        }
        return url.host == "apply.workable.com" &&
            url.percentEncodedPath.range(of: #"^/foodics/j/[A-Za-z0-9]{1,64}/?$"#, options: .regularExpression) != nil
    }
    // Saudia's public SAP tile board exposes five jobs per page. Keep a finite
    // twelve-page window so boards larger than the old four-page scan are covered
    // without allowing a server-reported total to create unbounded requests.
    static let sapTilePageSize = 5
    static let sapTileMaximumPages = 12
    static func sapTilePageOffsets() -> [Int] {
        stride(from: 0, to: sapTilePageSize * sapTileMaximumPages, by: sapTilePageSize).map { $0 }
    }

    enum OraclePageProgress: Equatable {
        case next(Int)
        case complete
        case incomplete
    }

    /// Oracle can return fewer rows than the requested page size while its nested
    /// TotalJobsCount still advertises more matches. Advance by rows actually
    /// returned, not by the requested limit, and keep the request count bounded.
    static func oraclePageProgress(offset: Int, returnedCount: Int, total: Int, limit: Int,
                                   hasRemainingPageBudget: Bool) -> OraclePageProgress {
        guard offset >= 0, returnedCount >= 0, total >= 0, limit > 0, returnedCount <= limit else {
            return .incomplete
        }
        let nextOffset = offset + returnedCount
        if nextOffset >= total { return .complete }
        guard returnedCount > 0, nextOffset > offset, hasRemainingPageBudget else { return .incomplete }
        return .next(nextOffset)
    }

    private static let oracleBoards = [
        (id: "tamer", origin: "https://eenp.fa.em3.oraclecloud.com", site: "CX_1", employer: "Tamer Group"),
        (id: "aramco-digital", origin: "https://fa-exrn-saasfaprod1.fa.ocs.oraclecloud.com", site: "CX_5001", employer: "Aramco Digital"),
        (id: "nahdi", origin: "https://efan.fa.em3.oraclecloud.com", site: "CX_1", employer: "Nahdi Medical Company")
    ]
    static let healthcareSources: Set<String> = ["sap:jhah", "workable:alborg-diagnostics", "oracle:nahdi"]

    // These fixed public board requests do not include a CV, role, account or device location.
    static func load() async -> Snapshot {
        guard MobileApplicationPolicy.hasHostedService else { return Snapshot(incomplete: true, unavailable: true) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration, delegate: DiscoveryNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let now = Date()
        return await withTaskGroup(of: Snapshot.self, returning: Snapshot.self) { group in
            for (account, employer) in workableBoards {
                group.addTask { await workable(account: account, employer: employer, session: session, now: now) }
            }
            for (board, employer) in smartBoards {
                group.addTask { await smartRecruiters(board: board, employer: employer, session: session, now: now) }
            }
            for board in sapBoards {
                group.addTask {
                    await sap(id: board.id, origin: board.origin, employer: board.employer,
                              keyword: board.keyword, dateFormat: board.dateFormat, session: session, now: now)
                }
            }
            for board in sapTileBoards {
                group.addTask {
                    await sapTiles(id: board.id, origin: board.origin, employer: board.employer, session: session, now: now)
                }
            }
            for board in oracleBoards {
                group.addTask {
                    await oracle(boardID: board.id, origin: board.origin, site: board.site,
                                 employer: board.employer, session: session, now: now)
                }
            }
            var combined = Snapshot(unavailable: true)
            for await snapshot in group {
                combined.merge(snapshot)
            }
            combined.jobs.sort { ($0.publishedAt ?? "", $0.id) > ($1.publishedAt ?? "", $1.id) }
            return combined
        }
    }

    private static func smartRecruiters(board: String, employer: String, session: URLSession, now: Date) async -> Snapshot {
        let url = URL(string: "https://api.smartrecruiters.com/v1/companies/\(board)/postings?country=sa&limit=100&offset=0")!
        do {
            let response = try await CareerFeed.json(publicRequest(url), session: session)
            guard let rows = response["content"] as? [[String: Any]], rows.count <= 100,
                  let total = response["totalFound"] as? Int, total >= rows.count else { return Snapshot(incomplete: true) }
            let jobs = rows.compactMap { row -> DiscoveryJob? in
                guard let company = row["company"] as? [String: Any], company["identifier"] as? String == board,
                      row["visibility"] as? String == "PUBLIC",
                      let id = row["id"] as? String, id.range(of: #"^[0-9]{1,20}\z"#, options: .regularExpression) != nil,
                      let location = row["location"] as? [String: Any], let country = location["country"] as? String,
                      SaudiJobLocation.isSaudiCountry(country) else { return nil }
                let city = (location["city"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard var job = posting(id: id, source: "smartrecruiters:\(board.lowercased())", employer: employer,
                                        provider: "smartrecruiters", title: row["name"],
                                        location: city.isEmpty ? "Saudi Arabia" : city + ", Saudi Arabia",
                                        published: row["releasedDate"], url: "https://jobs.smartrecruiters.com/\(board)/\(id)", now: now) else { return nil }
                let terms = smartRecruitersCardTerms(row)
                job.publishedEmploymentType = terms.employment
                job.publishedSeniority = terms.seniority
                return job
            }
            let limited = total > rows.count
            return Snapshot(jobs: jobs, incomplete: limited, paginationIncomplete: limited)
        } catch { return Snapshot(incomplete: true, unavailable: true) }
    }

    static func smartRecruitersCardTerms(_ row: [String: Any]) -> (employment: String?, seniority: String?) {
        let employment = cardEmployment((row["typeOfEmployment"] as? [String: Any])?["label"] as? String)
        let level = (row["experienceLevel"] as? [String: Any])?["id"] as? String
        let seniority: String?
        switch level {
        case "entry_level": seniority = "Entry level"
        case "associate": seniority = "Associate level"
        case "mid_senior_level": seniority = "Mid to senior"
        case "director": seniority = "Director level"
        case "executive": seniority = "Executive level"
        case "internship": seniority = "Internship"
        default: seniority = nil
        }
        return (employment, seniority)
    }

    static func workableCardTerms(_ row: [String: Any]) -> (employment: String?, seniority: String?) {
        let employment = cardEmployment(row["employment_type"] as? String)
        let seniority: String?
        switch row["experience"] as? String {
        case "Entry level": seniority = "Entry level"
        case "Associate": seniority = "Associate level"
        case "Mid-Senior level": seniority = "Mid to senior"
        case "Director": seniority = "Director level"
        case "Executive": seniority = "Executive level"
        case "Internship": seniority = "Internship"
        default: seniority = nil
        }
        return (employment, seniority)
    }

    private static func cardEmployment(_ label: String?) -> String? {
        switch label {
        case "Full-time", "Part-time", "Contract", "Temporary", "Seasonal", "Internship", "Permanent": return label
        default: return nil
        }
    }

    private static func sap(id: String, origin: String, employer: String, keyword: String, dateFormat: String,
                            session: URLSession, now: Date) async -> Snapshot {
        guard let rowPattern = compileCareerPattern(#"(?is)<tr\b[^>]*>.*?</tr>"#) else {
            return Snapshot(incomplete: true, unavailable: true)
        }
        let titlePattern = #"(?is)<a\b(?=[^>]*\bclass="[^"]*\bjobTitle-link\b[^"]*")(?=[^>]*\bhref="(/job/[^"]+)")[^>]*>\s*([^<]+?)\s*</a>"#
        let locationPattern = #"(?is)<span\b[^>]*\bclass="jobLocation"[^>]*>\s*([^<]+?)\s*</span>"#
        let datePattern = #"(?is)<span\b[^>]*\bclass="jobDate"[^>]*>\s*([^<]+?)\s*</span>"#
        let locale = Locale(identifier: "en_US_POSIX")
        let dateParser = DateFormatter()
        dateParser.locale = locale
        dateParser.timeZone = TimeZone(identifier: "Asia/Riyadh")
        dateParser.dateFormat = dateFormat
        var snapshot = Snapshot()
        let pageSize = 25
        // ponytail: scan up to three public pages per board and report any remaining coverage.
        for offset in stride(from: 0, to: 75, by: pageSize) {
            var url = URLComponents(string: origin + "/search/")!
            url.queryItems = [
                URLQueryItem(name: "q", value: keyword), URLQueryItem(name: "startrow", value: String(offset)),
                URLQueryItem(name: "sortColumn", value: "referencedate"), URLQueryItem(name: "sortDirection", value: "desc")
            ]
            do {
                let data = try await CareerFeed.responseData(publicRequest(url.url!, accept: "text/html"),
                                                             session: session, limit: 1_000_000)
                guard let html = String(data: data, encoding: .utf8) else { break }
                let contents = html as NSString
                let rows = rowPattern.matches(in: html, range: NSRange(location: 0, length: contents.length))
                    .map { contents.substring(with: $0.range) }.filter { $0.contains("jobTitle-link") }
                if rows.isEmpty, html.contains("id=\"noresults\"") { return snapshot }
                if rows.isEmpty, !html.localizedCaseInsensitiveContains("searchResultsShell") { break }
                for row in rows {
                    guard let anchor = captures(titlePattern, in: row),
                          let locationText = captures(locationPattern, in: row)?.first else {
                        snapshot.incomplete = true
                        continue
                    }
                    let path = decodeHTML(anchor[0])
                    guard let postingID = sapPostingID(path) else {
                        snapshot.incomplete = true
                        continue
                    }
                    let label = decodeHTML(locationText)
                    let last = label.components(separatedBy: ",").last?.trimmingCharacters(in: .whitespaces) ?? ""
                    let country = last.range(of: #"^[A-Z]{2}\z"#, options: .regularExpression) != nil ? last : nil
                    guard SaudiJobLocation.containsSaudiWorksite(label, country: country) else { continue }
                    let location = country == "SA" ? label.replacingOccurrences(of: #"\bSA\z"#, with: "Saudi Arabia", options: .regularExpression) : label
                    let date = captures(datePattern, in: row)?.first.flatMap(dateParser.date(from:))
                    if let result = posting(id: postingID, source: "sap:\(id)", employer: employer, provider: "sap",
                                            title: decodeHTML(anchor[1]), location: location, published: date.map(CareerFeed.saudiDay),
                                            url: origin + path, now: now) {
                        snapshot.jobs.append(result)
                    }
                }
                if rows.count < pageSize { return snapshot }
            } catch {
                snapshot.unavailable = offset == 0
                break
            }
        }
        snapshot.incomplete = true
        return snapshot
    }

    private static func sapPostingID(_ path: String) -> String? {
        let pattern = #"^/job/[A-Za-z0-9_~.()%&+,@'!-]{1,210}/([0-9]{1,20})/?\z"#
        guard let id = captures(pattern, in: path)?.first, !path.lowercased().contains("%2f"),
              let decoded = path.removingPercentEncoding,
              decoded.split(separator: "/").count == 3, !decoded.contains("\\"),
              !decoded.contains("?"), !decoded.contains("#"), !decoded.contains("%"),
              !decoded.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              !decoded.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return id
    }

    // The newer public SAP results list omits dates. Read each official
    // posting's structured metadata instead of treating the crawl time as its date.
    private static func sapTiles(id: String, origin: String, employer: String,
                                 session: URLSession, now: Date) async -> Snapshot {
        let titlePattern = #"(?is)<a\b(?=[^>]*\bclass="[^"]*\bjobTitle-link\b[^"]*")(?=[^>]*\bhref="(/job/[^"]+)")[^>]*>\s*([^<]+?)\s*</a>"#
        guard let anchors = compileCareerPattern(titlePattern) else {
            return Snapshot(incomplete: true, unavailable: true)
        }
        var paths: [String: (path: String, title: String)] = [:]
        var complete = false
        var unavailable = false
        // Scan a finite newest-first window; remaining postings stay explicitly partial.
        for offset in sapTilePageOffsets() {
            let url = URL(string: origin + "/search/?q=&startrow=\(offset)&sortColumn=referencedate&sortDirection=desc&locale=en_GB")!
            guard let data = try? await CareerFeed.responseData(publicRequest(url, accept: "text/html"), session: session, limit: 1_000_000) else {
                unavailable = offset == 0
                break
            }
            guard let html = String(data: data, encoding: .utf8) else { break }
            if html.contains("id=\"noresults\"") && paths.isEmpty {
                complete = true
                break
            }
            let contents = html as NSString
            let totalPattern = #"id="tile-search-results-label">\s*Showing\s+[0-9]+\s+to\s+[0-9]+\s+of\s+([0-9]+)\s+Jobs?"#
            guard let count = captures(totalPattern, in: html)?.first.flatMap(Int.init) else { break }
            let previousCount = paths.count
            for match in anchors.matches(in: html, range: NSRange(location: 0, length: contents.length)) {
                let path = decodeHTML(contents.substring(with: match.range(at: 1)))
                guard let postingID = sapPostingID(path) else { continue }
                paths[postingID] = (path, decodeHTML(contents.substring(with: match.range(at: 2))))
            }
            if paths.count == count {
                complete = true
                break
            }
            if paths.count == previousCount { break }
        }
        return await withTaskGroup(of: Snapshot.self, returning: Snapshot.self) { group in
            for (postingID, fields) in paths {
                group.addTask {
                    await sapTile(postingID: postingID, url: origin + fields.path, title: fields.title,
                                  source: id, employer: employer, session: session, now: now)
                }
            }
            var snapshot = Snapshot(incomplete: !complete, unavailable: unavailable)
            for await result in group {
                snapshot.jobs += result.jobs
                snapshot.incomplete = snapshot.incomplete || result.incomplete
            }
            return snapshot
        }
    }

    private static func sapTile(postingID: String, url: String, title: String, source: String, employer: String,
                                session: URLSession, now: Date) async -> Snapshot {
        let request = publicRequest(URL(string: url + "?locale=en_GB")!, accept: "text/html")
        guard let data = try? await CareerFeed.responseData(request, session: session, limit: 1_000_000),
              let html = String(data: data, encoding: .utf8) else { return Snapshot(incomplete: true) }
        return sapTileResult(html: html, postingID: postingID, url: url, title: title, source: source, employer: employer, now: now)
    }

    static func sapTileResult(html: String, postingID: String, url: String, title: String, source: String,
                              employer: String, now: Date) -> Snapshot {
        func property(_ name: String) -> String? {
            captures(#"(?i)<meta\s+itemprop=""# + name + #""\s+content="([^"]+)""#, in: html)?.first.map(decodeHTML)
        }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT: 0)
        parser.dateFormat = "EEE MMM dd HH:mm:ss 'UTC' yyyy"
        guard let location = property("streetAddress"), let posted = property("datePosted").flatMap(parser.date(from:)) else {
            return Snapshot(incomplete: true)
        }
        let country = location.components(separatedBy: ",").last?.trimmingCharacters(in: .whitespaces) ?? ""
        guard SaudiJobLocation.isSaudiCountry(country) else { return Snapshot() }
        if let deadline = property("validThrough") {
            guard let end = parser.date(from: deadline) else { return Snapshot(incomplete: true) }
            guard end >= now else { return Snapshot() }
        }
        let label = country == "SA" ? location.replacingOccurrences(of: #"\bSA\z"#, with: "Saudi Arabia", options: .regularExpression) : location
        let job = posting(id: postingID, source: "sap:" + source, employer: employer, provider: "sap",
                          title: title, location: label, published: ISO8601DateFormatter().string(from: posted), url: url, now: now)
        return Snapshot(jobs: job.map { [$0] } ?? [])
    }

    private static func captures(_ pattern: String, in value: String) -> [String]? {
        let text = value as NSString
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: value, range: NSRange(location: 0, length: text.length)) else { return nil }
        return (1..<match.numberOfRanges).map { text.substring(with: match.range(at: $0)) }
    }

    private static func decodeHTML(_ value: String) -> String {
        let named = [("&nbsp;", " "), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")].reduce(value) {
            $0.replacingOccurrences(of: $1.0, with: $1.1)
        }
        let numericHTML = #/&#(x[0-9a-fA-F]{1,6}|[0-9]{1,7});/#.matchingSemantics(.unicodeScalar)
        let decoded = named.replacing(numericHTML) { match -> String in
            let entity = match.1
            let hex = entity.hasPrefix("x")
            let digits = hex ? entity.dropFirst() : entity
            guard let code = UInt32(digits, radix: hex ? 16 : 10), let scalar = UnicodeScalar(code) else {
                return String(match.0)
            }
            let unsafe = code == 160 || CharacterSet.controlCharacters.contains(scalar)
                || (0x202A...0x202E).contains(code) || (0x2066...0x2069).contains(code)
            return unsafe ? " " : String(scalar)
        }
        return decoded.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func workable(account: String, employer: String, session: URLSession, now: Date) async -> Snapshot {
        let url = URL(string: "https://apply.workable.com/api/v1/widget/accounts/\(account)")!
        do {
            let response = try await CareerFeed.json(publicRequest(url), session: session)
            guard let rows = response["jobs"] as? [[String: Any]] else { return Snapshot(incomplete: true) }
            // Workable sends large boards alphabetically, so inspect the full bounded list before matching.
            let maximumRows = 2_000
            let jobs = rows.prefix(maximumRows).compactMap { row -> DiscoveryJob? in
                guard let code = row["shortcode"] as? String,
                      code.range(of: #"^[A-Za-z0-9]{1,64}\z"#, options: .regularExpression) != nil else { return nil }
                let locations = row["locations"] as? [[String: Any]] ?? []
                let sites = locations.isEmpty ? [row] : locations
                let cityNames = sites.compactMap { site -> String? in
                    guard site["hidden"] as? Bool != true,
                          let country = (site["countryCode"] ?? site["country"]) as? String,
                          SaudiJobLocation.isSaudiCountry(country) else { return nil }
                    return (site["city"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                }
                guard !cityNames.isEmpty else { return nil }
                let location = Array(Set(cityNames.filter { !$0.isEmpty })).sorted() + ["Saudi Arabia"]
                guard var job = posting(id: code, source: "workable:\(account)", employer: employer, provider: "workable",
                                        title: row["title"], location: location.joined(separator: ", "),
                                        published: row["published_on"], url: "https://apply.workable.com/\(account)/j/\(code)/", now: now) else { return nil }
                let terms = workableCardTerms(row)
                job.publishedEmploymentType = terms.employment
                job.publishedSeniority = terms.seniority
                return job
            }
            return Snapshot(jobs: jobs, incomplete: rows.count > maximumRows)
        } catch { return Snapshot(incomplete: true, unavailable: true) }
    }

    // Internal so an offline URLSession fixture can exercise the production downloader.
    static func oracle(boardID: String, origin: String, site: String, employer: String,
                               session: URLSession, now: Date) async -> Snapshot {
        var snapshot = Snapshot()
        let limit = 100
        let maximumPages = 3
        var offset = 0
        var observedIDs = Set<String>()
        for pageIndex in 0..<maximumPages {
            var url = URLComponents(string: origin + "/hcmRestApi/resources/latest/recruitingCEJobRequisitions")!
            url.queryItems = [
                URLQueryItem(name: "onlyData", value: "true"),
                URLQueryItem(name: "expand", value: "requisitionList"),
                URLQueryItem(name: "finder", value: "findReqs;siteNumber=\(site),limit=\(limit),offset=\(offset),sortBy=POSTING_DATES_DESC")
            ]
            do {
                let response = try await CareerFeed.json(publicRequest(url.url!), session: session)
                guard let list = (response["items"] as? [[String: Any]])?.first,
                      let total = list["TotalJobsCount"] as? Int, total >= 0,
                      let rows = list["requisitionList"] as? [[String: Any]], rows.count <= limit else {
                    snapshot.incomplete = true
                    snapshot.paginationIncomplete = pageIndex > 0
                    break
                }
                let previousIDCount = observedIDs.count
                var repeatedID = false
                snapshot.jobs += rows.compactMap { row in
                    guard let id = row["Id"] as? String,
                          id.range(of: #"^[0-9]{1,20}\z"#, options: .regularExpression) != nil else { return nil }
                    // Source progress includes rows rejected by the Saudi/date filters.
                    if !observedIDs.insert(id).inserted { repeatedID = true }
                    let location = row["PrimaryLocation"] as? String ?? ""
                    let closing = row["PostingEndDate"] as? String ?? ""
                    guard SaudiJobLocation.containsSaudiWorksite(location, country: row["PrimaryLocationCountry"] as? String),
                          CareerFeed.dateIsEligible(closing, now: now, closing: true) else { return nil }
                    // Keep changed row versions for final CV date/relevance filtering and identity deduplication.
                    return posting(id: id, source: "oracle:" + boardID, employer: employer, provider: "oracle",
                                   title: row["Title"], location: location.isEmpty ? "Saudi Arabia" : location,
                                   published: row["PostedDate"], url: origin + "/hcmUI/CandidateExperience/en/sites/\(site)/job/\(id)", now: now)
                }
                // Overlapping pages do not prove complete coverage, even when raw offsets reach the total.
                snapshot.incomplete = snapshot.incomplete || repeatedID
                snapshot.paginationIncomplete = snapshot.paginationIncomplete || repeatedID
                if !rows.isEmpty && observedIDs.count == previousIDCount {
                    snapshot.incomplete = true
                    snapshot.paginationIncomplete = true
                    return snapshot
                }
                switch oraclePageProgress(offset: offset, returnedCount: rows.count, total: total, limit: limit,
                                          hasRemainingPageBudget: pageIndex + 1 < maximumPages) {
                case .complete:
                    return snapshot
                case .next(let nextOffset):
                    offset = nextOffset
                case .incomplete:
                    snapshot.incomplete = true
                    snapshot.paginationIncomplete = true
                    return snapshot
                }
            } catch {
                snapshot.incomplete = true
                snapshot.unavailable = pageIndex == 0
                snapshot.paginationIncomplete = pageIndex > 0
                return snapshot
            }
        }
        snapshot.incomplete = true
        return snapshot
    }

    private static func publicRequest(_ url: URL, accept: String = "application/json") -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        return request
    }

    private static func posting(id: String, source: String, employer: String, provider: String, title: Any?,
                                location: String, published: Any?, url: String, now: Date) -> DiscoveryJob? {
        guard let title = (title as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
              title.count <= 250, location.count <= 500 else { return nil }
        let posted = published as? String ?? ""
        guard CareerFeed.dateIsEligible(posted, now: now, closing: false) else { return nil }
        let formatter = ISO8601DateFormatter()
        return DiscoveryJob(id: source + ":" + id, sourceId: source, sourceName: employer, provider: provider,
                            title: title, company: employer, url: url, location: location, country: "SA", remote: nil,
                            summary: "", publishedAt: CareerFeed.parsedDate(posted).map(formatter.string(from:)),
                            updatedAt: nil, checkedAt: formatter.string(from: now), stale: false)
    }
}

@MainActor
final class CVJobSearch: ObservableObject {
    enum MatchBasis: Equatable {
        case title(String), equivalentTitle(String), healthcareOperations, healthcareSupply, relatedRole, saudiOpening

        var labelKey: String {
            switch self {
            case .title, .equivalentTitle, .healthcareOperations, .healthcareSupply:
                return "Jobs matching your CV"
            case .relatedRole: return "Related jobs in Saudi Arabia"
            case .saudiOpening: return "Open jobs in Saudi Arabia"
            }
        }

        var shortLabelKey: String {
            switch self {
            case .title, .equivalentTitle, .healthcareOperations, .healthcareSupply: return "Match"
            case .relatedRole: return "Related"
            case .saudiOpening: return "Open role"
            }
        }

        var direct: Bool {
            switch self {
            case .title, .equivalentTitle, .healthcareOperations, .healthcareSupply: return true
            case .relatedRole, .saudiOpening: return false
            }
        }
    }

    struct Result: Identifiable {
        let id: String
        let job: DiscoveryJob
        let basis: MatchBasis
        let inCVCity: Bool
        let employerType: DiscoveryEmployerType?
        let program: SaudiTrainingProgram?
        let publishedAt: Date
    }

    private struct Request: Equatable {
        let query: DiscoveryQuery
        var cursor: String? = nil
    }
    private struct QueryCoverage {
        let query: DiscoveryQuery
        let totalMatches: Int
        var rawIDs: Set<String>
    }
    private struct PostingSource: Hashable {
        let id: String
        let provider: String
    }
    private struct SourcePostingKey: Hashable {
        let source: PostingSource
        let value: String

        init(_ job: DiscoveryJob, value: String) {
            source = PostingSource(id: job.sourceId, provider: job.provider)
            self.value = value
        }
    }
    private enum RoleFamily { case software, supply, healthcare }
    private enum ManagementFunction: Hashable { case manager, director, generalManager }

    // The first two entries are the reviewed English and Arabic search phrases.
    // Unlisted or specialized roles retain literal matching.
    private static let occupationalTitles = CVSearchOccupations.labels.map { group in group.map { (label: $0, words: aliasWords(words($0))) } }

    private static let titleQualifiers: Set<String> = [
        "assistant", "manager", "director", "head", "supervisor", "trainee", "apprentice",
        "مساعد", "مساعدة", "مدير", "مديرة", "رئيس", "رئيسة", "مشرف", "مشرفة"
    ]
    private static let recruiterTitles: Set<String> = ["recruiter", "recruiters"]
    private static let recruiterPhrases = [
        "recruitment manager", "recruitment specialist", "recruitment officer", "recruitment coordinator",
        "recruitment consultant", "recruitment director", "recruiting manager", "recruiting specialist",
        "hiring manager", "hiring specialist", "hiring coordinator", "talent acquisition",
        "مسؤول توظيف", "مسؤولة توظيف", "أخصائي توظيف", "أخصائية توظيف",
        "مدير توظيف", "مديرة توظيف", "منسق توظيف", "منسقة توظيف",
        "مستشار توظيف", "مستشارة توظيف", "استقطاب المواهب", "استقطاب الكفاءات",
        "استقطاب المرشحين", "استقطاب الموظفين"
    ].map { aliasWords(words($0)) }

    private static func isRecruitmentContext(_ title: [String]) -> Bool {
        let tokens = aliasWords(title)
        return !recruiterTitles.isDisjoint(with: Set(tokens))
            || recruiterPhrases.contains { phraseRange($0, in: tokens) != nil }
    }

    // A leading occupation can make a later Arabic alias its subject or department:
    // "مدرس محاسبة" is a teacher, while "محاسبة في مدرسة" is an accountant.
    private static let arabicContextHeads = [
        "مدرس", "مدرسة", "مدرب", "مدربة", "سكرتير", "سكرتيرة", "منسق", "منسقة",
        "مسؤول توظيف", "مسؤولة توظيف", "أخصائي توظيف", "أخصائية توظيف"
    ].map { aliasWords(words($0)) }

    @MainActor
    private struct RoleTarget {
        let label: String
        let occupation: [String]
        let program: SaudiTrainingProgram?
        let aliases: [(label: String, words: [String])]

        init(_ label: String) {
            self.label = label
            let split = CVJobSearch.trainingTitle(CVJobSearch.words(label))
            occupation = split.occupation
            program = split.program
            let key = CVJobSearch.aliasWords(occupation)
            aliases = CVJobSearch.occupationalTitles.first { group in group.contains { $0.words == key } } ?? []
        }

        var feedTerms: [String] {
            if let program { return Array(program.titles.prefix(2)) }
            guard aliases.count >= 2 else { return [] }
            let arabic = label.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) }
            return [aliases[arabic ? 0 : 1].label]
        }

        func hasConflictingContext(_ title: [String], rawTitle: String) -> Bool {
            // In “Accountant Recruiter”, accountant is the recruiting specialty.
            if CVJobSearch.isRecruitmentContext(title)
                != CVJobSearch.isRecruitmentContext(occupation) { return true }
            if !Set(occupation).isDisjoint(with: CVJobSearch.supplyWords),
               let opening = rawTitle.firstIndex(of: "("),
               let closing = rawTitle[opening...].firstIndex(of: ")") {
                // ponytail: Add other separators only when a real feed title needs the same boundary.
                let primary = Set(CVJobSearch.words(String(rawTitle[..<opening])))
                let inside = Set(CVJobSearch.words(String(rawTitle[rawTitle.index(after: opening)..<closing])))
                // ponytail: Extend the conflicting occupations only after a real title proves one.
                if primary.isDisjoint(with: CVJobSearch.supplyWords)
                    && !inside.isDisjoint(with: CVJobSearch.supplyWords)
                    && primary.contains("construction") { return true }
            }
            let tokens = CVJobSearch.aliasWords(title)
            for head in CVJobSearch.arabicContextHeads where tokens.starts(with: head) {
                let subject = Array(tokens.dropFirst(head.count))
                return aliases.contains {
                    guard !$0.words.starts(with: head) else { return false }
                    // Keep employer/role boundaries that words() intentionally discards.
                    // A later delimiter must not excuse "مدرسة محاسبة – دوام كامل".
                    if head == ["مدرسة"] {
                        let raw = SaudiJobLocation.normalized(rawTitle)
                        guard let start = raw.range(of: #"(?<![\p{L}\p{N}])(?:ال)?مدرسة(?![\p{L}\p{N}])"#,
                                                    options: .regularExpression) else { return subject.starts(with: $0.words) }
                        // Program separators before the head do not separate the school from its subject.
                        let contextTitle = String(raw[start.lowerBound...])
                        let boundary = contextTitle.range(of: #"[–—|]|\s+-\s+"#, options: .regularExpression)
                        let field = boundary.map { String(contextTitle[..<$0.lowerBound]) } ?? contextTitle
                        let context = CVJobSearch.aliasWords(
                            CVJobSearch.trainingTitle(CVJobSearch.words(field)).occupation)
                        return context.starts(with: head) && context.dropFirst(head.count).starts(with: $0.words)
                    }
                    return CVJobSearch.contains($0.words, in: subject)
                }
            }
            return false
        }

        func match(_ title: [String], rawTitle: String) -> MatchBasis? {
            if CVJobSearch.isSoftwareEducationField(occupation)
                || hasConflictingContext(title, rawTitle: rawTitle) { return nil }
            if occupation.isEmpty { return program == nil ? nil : .title(label) }
            let tokens = CVJobSearch.aliasWords(title)
            let qualifiers = CVJobSearch.titleQualifiers.intersection(tokens)
            let exact = CVJobSearch.aliasWords(occupation)
            // Unlisted occupations use a complete phrase, like listed aliases.
            // Prefix overlap would treat “nursery” as “nurse” or “accounting” as “account”.
            if CVJobSearch.phraseRange(exact, in: tokens) != nil, qualifiers.isSubset(of: exact) {
                return .title(label)
            }
            return aliases.contains {
                CVJobSearch.phraseRange($0.words, in: tokens) != nil && qualifiers.isSubset(of: $0.words)
            } ? .equivalentTitle(label) : nil
        }
    }

    private static let programPhrases = SaudiTrainingProgram.allCases.map { program in
        (program: program, phrases: program.titles.map { aliasWords(words($0)) }.sorted { $0.count > $1.count })
    }

    private static let healthcareWords: Set<String> = [
        "healthcare", "hospital", "hospitals", "medical", "clinic", "clinics", "clinical",
        "مستشفى", "المستشفى", "مستشفيات", "الصحة", "صحي", "الصحي", "صحية", "الصحية", "طبي", "طبية"
    ]
    private static let operationWords: Set<String> = [
        "operation", "operations", "administration", "تشغيل", "التشغيل", "عمليات", "العمليات", "ادارة"
    ]
    private static let supplyWords: Set<String> = [
        "supply", "procurement", "logistics", "purchasing", "warehouse", "inventory",
        "امداد", "الامداد", "توريد", "مشتريات", "المشتريات", "لوجستيات", "مخزون", "مستودعات"
    ]
    private static let trainingWords: Set<String> = ["trainee", "apprentice", "intern", "internship", "graduate", "تدريب", "متدرب", "متدربة"]
    private static let nonSoftwareDevelopment = [
        "business developer", "business development", "property developer", "real estate developer", "sales developer",
        "content developer", "curriculum developer",
        "مطور أعمال", "مطورة أعمال", "تطوير أعمال", "مطور عقاري", "مطورة عقارية",
        "مطور محتوى", "مطورة محتوى", "مطور مناهج", "مطورة مناهج"
    ].map { aliasWords(words($0)) }
    private static let softwareEducationFields: Set<String> = [
        "computer science", "computer sciences", "علوم حاسب", "علوم الكمبيوتر"
    ]
    private static func isSoftwareEducationField(_ occupation: [String]) -> Bool {
        softwareEducationFields.contains(aliasWords(occupation).joined(separator: " "))
    }
    private static let nonOperationalWords: Set<String> = [
        "sales", "marketing", "loyalty", "retail", "brand", "product", "ecommerce",
        "مبيعات", "المبيعات", "تسويق", "التسويق", "تجزئة", "التجزئة"
    ]

    private enum CoverageGap { case unavailable, stale, pagination, licensedFeedLimited, unclassified }

    @Published private(set) var isLoading = false
    @Published private(set) var retryAfter: Date?
    @Published private var coverageGaps: Set<CoverageGap> = []
    @Published private(set) var paginationRevision = 0
    @Published private(set) var results: [Result] = []
    let cvCity: String?
    private let preferredCity: NSRegularExpression?
    private let targets: [RoleTarget]
    private let exclusions: CVSearchRoleExclusions
    private let targetLimitReached: Bool
    private let specialtyTerms: [String]
    private let healthcareOperationsTarget: Bool
    private let healthcareSupplyTarget: Bool
    private let service: any CareerDiscoveryServing
    private let includeSaudiBoards: Bool
    private let directBoards: @MainActor () async -> SaudiCVEmployerBoards.Snapshot
    private(set) var lastFinishedAt: Date?
    private var started = false
    private var seen = Set<SourcePostingKey>()
    private var completedPages: [Request] = []
    private var coverage: [QueryCoverage] = []
    private var nextPages: [Request] = []
    private var checkedCurrentSource = false
    private static let maximumLicensedSearchTitles = CVApprovedSearchTerm.requestLimit
    static let postingWindowDays = 30

    init(profile: PhoneApplicationProfile, service: any CareerDiscoveryServing, includeSaudiBoards: Bool = false,
         directBoards: @escaping @MainActor () async -> SaudiCVEmployerBoards.Snapshot = { await SaudiCVEmployerBoards.load() }) {
        let primary = DiscoveryQuery.fromCV(profile, sources: []).keywords
        let excluded = CVSearchRoleExclusions(profile.excludedSearchRoles)
        exclusions = excluded
        specialtyTerms = profile.targetRoleShortcuts.isEmpty
            ? CVSearchSpecialties.feedTerms(projectedHeadline: profile.headline, primary: primary).filter { !excluded.contains($0) } : []
        var seen = Set<[String]>()
        let distinctTargets = ([primary] + profile.targetRoleShortcuts).filter { title in
            let words = Self.aliasWords(Self.words(title))
            return title.utf16.count <= 120 && !words.isEmpty && !excluded.contains(title) && seen.insert(words).inserted
        }
        targetLimitReached = distinctTargets.count > Self.maximumLicensedSearchTitles
        targets = distinctTargets.prefix(Self.maximumLicensedSearchTitles).map { RoleTarget($0) }
        let healthcareTracks = targets.map { Set($0.occupation) }.filter(Self.hasHealthcareContext)
        healthcareOperationsTarget = healthcareTracks.contains {
            !$0.isDisjoint(with: Self.operationWords) && $0.isDisjoint(with: Self.supplyWords)
        }
        healthcareSupplyTarget = healthcareTracks.contains { !$0.isDisjoint(with: Self.supplyWords) }
        let cityMatcher = SaudiJobLocation.preferredCityMatcher(for: profile.searchCity)
        preferredCity = cityMatcher
        cvCity = cityMatcher == nil ? nil : profile.searchCity
        self.service = service
        self.includeSaudiBoards = includeSaudiBoards
        self.directBoards = directBoards
    }

    var previewResults: [Result] {
        var seen = Set<String>()
        var preview: [Result] = []
        for direct in [true, false] {
            for result in results where result.basis.direct == direct {
                let title = result.job.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                guard seen.insert(title).inserted else { continue }
                preview.append(result)
                if preview.count == 3 { return preview }
            }
        }
        return preview
    }

    func refreshWhenDue(after interval: TimeInterval) async {
        guard let lastFinishedAt else { return }
        let deadline = max(lastFinishedAt.addingTimeInterval(interval), retryAfter ?? .distantPast)
        while deadline.timeIntervalSinceNow > 0 {
            // A Retry-After header can exceed a single representable sleep.
            let delay = min(3600, max(0, deadline.timeIntervalSinceNow))
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
        guard !Task.isCancelled, self.lastFinishedAt == lastFinishedAt, !isLoading else { return }
        await retry()
    }

    var matchingJobs: [DiscoveryJob] { results.filter(\.basis.direct).map(\.job) }
    var otherJobs: [DiscoveryJob] { results.filter { !$0.basis.direct }.map(\.job) }
    var canLoadMore: Bool { !nextPages.isEmpty }
    var hasCVRole: Bool { !targets.isEmpty }
    // Navigation exposes the search before its start task runs.
    // An interrupted attempt has coverage gaps and must keep its recovery state.
    var isAwaitingInitialSearch: Bool { !started && !incomplete }
    var emptyMessage: String {
        hasCVRole ? "No matching Saudi jobs from the past 30 days in the sources we checked."
            : "No Saudi jobs from the past 30 days were found in the sources checked."
    }
    var incomplete: Bool { !coverageGaps.isEmpty }
    var coverageWarning: String? {
        guard incomplete else { return nil }
        if !checkedCurrentSource, results.allSatisfy(\.job.stale) {
            if !results.isEmpty, coverageGaps.isSubset(of: [.unavailable, .stale]) {
                return "Only earlier listings are available. Current openings could not be checked."
            }
            if coverageGaps == [.unavailable] {
                return "No job source could be checked."
            }
        }
        if coverageGaps == [.pagination] {
            return "Some result pages could not be fully checked."
        }
        if coverageGaps == [.licensedFeedLimited] {
            if started, !isLoading, !canLoadMore, checkedCurrentSource, hasCVRole, results.isEmpty {
                return "This search was limited. No matches to show."
            }
            return "Results cover only part of the Saudi job feed. There may be more openings."
        }
        return "Some job sources could not be fully checked."
    }
    func start() async {
        guard !Task.isCancelled, !started, !isLoading, (retryAfter ?? .distantPast) <= Date() else { return }
        started = true
        isLoading = true
        retryAfter = nil
        // Earlier non-Headcount rows have no public display clearance.
        results.removeAll()
        seen = []
        completedPages = []
        coverage = []
        defer {
            if Task.isCancelled {
                started = false
                coverageGaps.insert(.unclassified)
                results.removeAll { $0.job.provider == "headcount" }
            } else {
                lastFinishedAt = Date()
            }
            isLoading = false
            paginationRevision += 1
        }
        nextPages = []
        coverageGaps = []
        checkedCurrentSource = false
        await loadLicensedFeed()
    }

    private static func earlierResult(_ result: Result) -> Result {
        var job = result.job
        job.stale = true
        return Result(id: result.id, job: job, basis: result.basis, inCVCity: result.inCVCity,
                      employerType: result.employerType, program: result.program, publishedAt: result.publishedAt)
    }

    private func retireUnobservedRowsIfComplete() {
        guard !Task.isCancelled, !incomplete, nextPages.isEmpty else { return }
        results.removeAll { $0.job.stale }
    }

    private func recordCoverage(_ page: DiscoveryPage, query: DiscoveryQuery, cursor: String?) {
        let requested = Set(query.sources)
        if !requested.isEmpty, requested != Set(page.sources.map(\.id)) { coverageGaps.insert(.unclassified) }
        let rawIDs = Set(page.jobs.map(\.id))
        if cursor == nil {
            coverage.removeAll { $0.query == query }
            coverage.append(QueryCoverage(query: query, totalMatches: page.totalMatches, rawIDs: rawIDs))
        } else if let index = coverage.firstIndex(where: { $0.query == query }) {
            if coverage[index].totalMatches != page.totalMatches { coverageGaps.insert(.pagination) }
            coverage[index].rawIDs.formUnion(rawIDs)
        } else {
            coverageGaps.insert(.pagination)
            return
        }
        if page.nextCursor == nil, let current = coverage.first(where: { $0.query == query }),
           current.rawIDs.count != current.totalMatches { coverageGaps.insert(.pagination) }
    }

    private func loadDirectBoards() async {
        guard includeSaudiBoards else { return }
        let local = await directBoards()
        guard !Task.isCancelled else { return }
        if local.unavailable { coverageGaps.insert(.unavailable) }
        else if local.paginationIncomplete { coverageGaps.insert(.pagination) }
        else if local.incomplete { coverageGaps.insert(.unclassified) }
        checkedCurrentSource = checkedCurrentSource || (!local.incomplete && !local.unavailable)
            || local.jobs.contains { !$0.stale }
        appendSaudiJobs(local.jobs)
    }

    private func loadLicensedFeed() async {
        do {
            // Retain original wording for local matching. Only fixed terms can leave the phone.
            let request = CVApprovedSearchTerm.project(licensedSearchTitles, excluding: exclusions)
            guard let page = try await service.saudiCVFeed(titles: request.titles) else {
                if !Task.isCancelled { coverageGaps.insert(.unavailable) }
                return
            }
            guard !Task.isCancelled else { return }
            if page.status != "complete" { coverageGaps.insert(.unclassified) }
            else if page.limited || request.limited || targetLimitReached {
                coverageGaps.insert(.licensedFeedLimited)
            }
            checkedCurrentSource = true
            let cleared = page.jobs.filter { $0.sourceId == "headcount:sa" && $0.provider == "headcount" && !$0.stale }
            if cleared.count != page.jobs.count { coverageGaps.insert(.unclassified) }
            appendSaudiJobs(cleared)
        } catch {
            guard !Task.isCancelled else { return }
            retryAfter = (error as? DiscoveryFailure)?.searchCooldownDeadline(at: Date())
            coverageGaps.insert(.unavailable)
        }
    }

    private func loadHostedBoards() async {
        let catalog = try? await service.catalog()
        guard !Task.isCancelled else { return }
        if catalog == nil { coverageGaps.insert(.unavailable) }
        let ids = catalog?.sources.map(\.id) ?? []
        let size = max(1, min(DiscoveryPolicy.maximumSources, catalog?.limits.maxSources ?? DiscoveryPolicy.maximumSources))
        func requests(_ sources: [String], keywords: String) -> [Request] {
            let groups = sources.isEmpty ? [[]] : stride(from: 0, to: sources.count, by: size)
                .map { Array(sources[$0..<min($0 + size, sources.count)]) }
            return groups.map { Request(query: DiscoveryQuery(sources: $0, keywords: keywords)) }
        }
        if let primary = targets.first {
            guard await fetch(requests(ids, keywords: primary.label)) else { return }
        }
        let saudiIDs = catalog?.sources.filter { $0.employerCountry == "SA" }.map(\.id) ?? []
        let fallbackIDs = saudiIDs.isEmpty ? ids : saudiIDs
        if let alternative = targets.dropFirst().first, results.lazy.filter({ $0.basis.direct && !$0.job.stale }).count < 20 {
            guard await fetch(requests(fallbackIDs, keywords: alternative.label)) else { return }
        }
        if results.lazy.filter({ $0.basis.direct && !$0.job.stale }).count < 20 {
            _ = await fetch(requests(fallbackIDs, keywords: ""))
        }
    }

    func loadMore() async {
        guard !isLoading, canLoadMore else { return }
        isLoading = true
        defer { isLoading = false; paginationRevision += 1 }
        await fetchNextPages()
        retireUnobservedRowsIfComplete()
    }

    private func fetchNextPages() async {
        let requests = nextPages
        nextPages = []
        _ = await fetch(requests)
    }

    func retry() async {
        guard !Task.isCancelled, !isLoading, (retryAfter ?? .distantPast) <= Date() else { return }
        started = false
        await start()
    }

    private func recordSourceEvidence(_ page: DiscoveryPage) {
        let stale = page.sources.contains { $0.status == "stale" } || page.jobs.contains(where: \.stale)
        let unavailable = page.status == "unavailable" || page.sources.contains { $0.status == "unavailable" }
        let limited = page.limited || page.sources.contains(where: \.limited)
        let currentSources = page.sources.filter { ["fresh", "cached"].contains($0.status) && $0.error == nil }
        if stale { coverageGaps.insert(.stale) }
        if unavailable { coverageGaps.insert(.unavailable) }
        if limited { coverageGaps.insert(.pagination) }
        if page.sources.contains(where: { $0.error != nil && ["fresh", "cached"].contains($0.status) })
            || (page.status == "partial" && !stale && !unavailable && !limited) {
            coverageGaps.insert(.unclassified)
        }
        if page.status != "unavailable", currentSources.contains(where: { source in
            let observations = page.jobs.filter { $0.sourceId == source.id && $0.provider == source.provider }
            return observations.isEmpty || observations.contains { !$0.stale }
        }) {
            checkedCurrentSource = true
        }
    }

    private func fetch(_ requests: [Request]) async -> Bool {
        for (index, request) in requests.enumerated() {
            defer {
                if Task.isCancelled, request.cursor != nil {
                    nextPages.insert(contentsOf: requests[index...], at: 0)
                }
            }
            guard !Task.isCancelled else { return false }
            do {
                let query = DiscoveryPolicy.serviceQuery(request.query)
                var page = try await service.search(query, cursor: request.cursor)
                try DiscoveryPolicy.validate(page)
                guard !Task.isCancelled else { return false }
                // Publish the useful first page while a partial source is retried.
                appendHostedPage(page)
                if request.cursor == nil, page.status != "complete", !page.limited, !Task.isCancelled,
                   let recovered = try? await service.search(query, cursor: nil),
                   (try? DiscoveryPolicy.validate(recovered)) != nil,
                   recovered.status == "complete" || recovered.jobs.count > page.jobs.count {
                    guard !Task.isCancelled else { return false }
                    let previewKeys = Set(page.jobs.filter { !$0.stale }.map(Self.sourceJobKey))
                    results = results.map { previewKeys.contains(Self.sourceJobKey($0.job)) ? Self.earlierResult($0) : $0 }
                    page = recovered
                    appendHostedPage(page)
                    if page.nextCursor == nil, results.contains(where: {
                        $0.job.stale && previewKeys.contains(Self.sourceJobKey($0.job))
                    }) { coverageGaps.insert(.stale) }
                }
                guard !Task.isCancelled else { return false }
                recordSourceEvidence(page)
                recordCoverage(page, query: query, cursor: request.cursor)
                completedPages.append(Request(query: query, cursor: request.cursor))
                if let cursor = page.nextCursor {
                    let next = Request(query: query, cursor: cursor)
                    if completedPages.contains(next) {
                        coverageGaps.insert(.pagination)
                    } else if !nextPages.contains(next) {
                        nextPages.append(next)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return false }
                coverageGaps.insert(request.cursor == nil ? .unavailable : .pagination)
                if (error as? DiscoveryFailure)?.statusCode == 429 { return false }
            }
        }
        return true
    }

    private static func sourceJobKey(_ job: DiscoveryJob) -> SourcePostingKey { SourcePostingKey(job, value: job.id) }

    private func appendHostedPage(_ page: DiscoveryPage) {
        let weakened = Set(page.sources.filter { ["stale", "unavailable"].contains($0.status) }
            .map { PostingSource(id: $0.id, provider: $0.provider) })
        let repeatedStale = Set(page.jobs.filter(\.stale).map(Self.sourceJobKey))
        if !weakened.isEmpty || !repeatedStale.isEmpty {
            results = results.map { result in
                weakened.contains(PostingSource(id: result.job.sourceId, provider: result.job.provider))
                    || repeatedStale.contains(Self.sourceJobKey(result.job))
                    ? Self.earlierResult(result) : result
            }
        }
        appendSaudiJobs(page.jobs.filter { !weakened.contains(PostingSource(id: $0.sourceId, provider: $0.provider)) })
    }

    private func appendSaudiJobs(_ jobs: [DiscoveryJob]) {
        let now = Date()
        let healthcareTarget = healthcareOperationsTarget || healthcareSupplyTarget
        let targetTerms = Set(targets.flatMap(\.occupation))
        let seeksGenericTraining = !targetTerms.isDisjoint(with: Self.trainingWords)
        var rows: [String: Result] = [:]
        var rowForURL: [SourcePostingKey: String] = [:], rowForJob: [String: String] = [:]
        for result in results {
            rows[result.id] = result
            rowForURL[SourcePostingKey(result.job, value: MobileApplicationPolicy.jobIdentity(result.job.url))] = result.id
            rowForJob[result.job.id] = result.id
        }
        var changed = false
        for job in jobs {
            guard !exclusions.contains(job.title) else { continue }
            let worksites = SaudiJobLocation.saudiWorksites(job.location, country: job.country)
            guard !worksites.isEmpty,
                  let date = Self.recentPublicationDate(job, now: now) else { continue }
            let title = Self.words(job.title)
            let terms = Set(title)
            let healthcare = healthcareTarget && isHealthcareJob(job, title: terms)
            let posting = Self.trainingTitle(title)
            let requiresCommercialMatch = (healthcare || healthcareSupplyTarget)
                && !terms.isDisjoint(with: Self.nonOperationalWords)
            let eligible = targets.filter { $0.program == posting.program }
            let fallbackTargets = eligible.filter {
                !$0.hasConflictingContext(posting.occupation, rawTitle: job.title)
            }
            if posting.program == nil && !seeksGenericTraining && !terms.isDisjoint(with: Self.trainingWords) { continue }
            let directTargets = requiresCommercialMatch
                ? eligible.filter { !Self.nonOperationalWords.isDisjoint(with: $0.occupation) }
                : eligible
            let basis: MatchBasis
            if let match = directTargets.lazy.compactMap({ $0.match(posting.occupation, rawTitle: job.title) }).first {
                basis = match
            } else if requiresCommercialMatch {
                continue
            } else if healthcare, let function = healthcareFunction(terms, targets: fallbackTargets) {
                basis = function
            } else if !hasCVRole {
                basis = .saudiOpening
            } else if posting.program != nil {
                guard !healthcareTarget, targets.contains(where: {
                    $0.program == nil && $0.match(posting.occupation, rawTitle: job.title) != nil
                }) else { continue }
                basis = .relatedRole
            } else if relatedRole(title, sourceID: job.sourceId, healthcareEmployer: healthcare,
                                  family: roleFamily(for: fallbackTargets),
                                  specialtyTargetEligible: !fallbackTargets.isEmpty) {
                basis = .relatedRole
            } else {
                continue
            }
            let identity = MobileApplicationPolicy.jobIdentity(job.url)
            guard !identity.isEmpty else { continue }
            // A shared destination does not make separate providers' evidence interchangeable.
            let sourceURL = SourcePostingKey(job, value: identity)
            let matchingID = rowForJob[job.id]
            let matchingURL = rowForURL[sourceURL]
            if let matchingID, let previous = rows[matchingID]?.job {
                let previousURL = SourcePostingKey(previous, value: MobileApplicationPolicy.jobIdentity(previous.url))
                // A repeated row id cannot denote a second current URL or board.
                // Preserve the first evidence instead of creating duplicate SwiftUI ids.
                if previous.sourceId != job.sourceId || previous.provider != job.provider
                    || (previousURL != sourceURL && seen.contains(previousURL)) {
                    coverageGaps.insert(.unclassified)
                    continue
                }
                if let matchingURL, matchingURL != matchingID, let other = rows[matchingURL],
                   !previous.stale || !other.job.stale || seen.contains(sourceURL) {
                    coverageGaps.insert(.unclassified)
                    continue
                }
            }
            let matchedRow = matchingID ?? matchingURL
            if seen.contains(sourceURL), let matchedRow, rows[matchedRow]?.job.stale == false { continue }
            var rowID = matchedRow ?? job.id
            if matchedRow == nil, rows[rowID] != nil { rowID = UUID().uuidString }
            for key in Set([matchingID, matchingURL].compactMap { $0 }) {
                if let old = rows.removeValue(forKey: key) {
                    rowForURL.removeValue(forKey: SourcePostingKey(old.job, value: MobileApplicationPolicy.jobIdentity(old.job.url)))
                    rowForJob.removeValue(forKey: old.job.id)
                }
            }
            rows[rowID] = Result(id: rowID, job: job, basis: basis,
                                 inCVCity: preferredCity.map { SaudiJobLocation.matchesCity(worksites, using: $0) } ?? false,
                                 employerType: DiscoveryPresentation.employerType(job),
                                 program: posting.program, publishedAt: date)
            rowForURL[sourceURL] = rowID
            rowForJob[job.id] = rowID
            seen.insert(sourceURL)
            changed = true
        }
        if changed {
            var ranked = rows.values.sorted { first, second in
                if first.inCVCity != second.inCVCity { return first.inCVCity }
                if first.publishedAt != second.publishedAt { return first.publishedAt > second.publishedAt }
                return first.id < second.id
            }
            let requestedFunctions = Set(targets.flatMap { Self.managementFunctions(in: $0.label) })
            if !requestedFunctions.isEmpty {
                for inCVCity in [true, false] {
                    let indices = ranked.indices.filter { index in
                        guard ranked[index].inCVCity == inCVCity else { return false }
                        if case .relatedRole = ranked[index].basis { return true }
                        return false
                    }
                    guard indices.count > 1 else { continue }
                    var generalManagers: [Result] = [], matching: [Result] = [], remaining: [Result] = []
                    for index in indices {
                        let row = ranked[index]
                        let functions = Self.managementFunctions(in: row.job.title)
                        if requestedFunctions.contains(.generalManager) && functions.contains(.generalManager) {
                            generalManagers.append(row)
                        } else if !requestedFunctions.isDisjoint(with: functions) {
                            matching.append(row)
                        } else {
                            remaining.append(row)
                        }
                    }
                    for (index, row) in zip(indices, generalManagers + matching + remaining) { ranked[index] = row }
                }
            }
            results = ranked
        }
    }

    private static func managementFunctions(in title: String) -> Set<ManagementFunction> {
        let tokens = aliasWords(words(title))
        var functions = Set<ManagementFunction>()
        for index in tokens.indices {
            switch tokens[index] {
            case "manager", "managers":
                if index > 0 && tokens[index - 1] == "general" {
                    functions.formUnion([.generalManager, .director])
                } else {
                    functions.insert(.manager)
                }
            case "director", "directors": functions.insert(.director)
            case "مدير", "مديرة":
                if index + 1 < tokens.count,
                   ["عام", "عامة"].contains(tokens[index + 1]) {
                    functions.formUnion([.generalManager, .director])
                } else if index + 1 < tokens.count,
                          ["تنفيذي", "تنفيذية"].contains(tokens[index + 1]) {
                    functions.insert(.director)
                } else {
                    functions.insert(.manager)
                }
            default: break
            }
        }
        return functions
    }

    private static func hasHealthcareContext(_ terms: Set<String>) -> Bool {
        !terms.isDisjoint(with: healthcareWords) || (terms.contains("health") && terms.contains("care"))
    }

    private func isHealthcareJob(_ job: DiscoveryJob, title: Set<String>) -> Bool {
        if SaudiCVEmployerBoards.healthcareSources.contains(job.sourceId) { return true }
        return Self.hasHealthcareContext(title) || Self.hasHealthcareContext(Set(Self.words(job.company)))
    }

    private func healthcareFunction(_ title: Set<String>, targets: [RoleTarget]) -> MatchBasis? {
        let tracks = targets.map { Set($0.occupation) }.filter(Self.hasHealthcareContext)
        if tracks.contains(where: { !$0.isDisjoint(with: Self.supplyWords) }),
           !title.isDisjoint(with: Self.supplyWords) { return .healthcareSupply }
        if tracks.contains(where: { !$0.isDisjoint(with: Self.operationWords) && $0.isDisjoint(with: Self.supplyWords) }),
           !title.isDisjoint(with: Self.operationWords) && Self.hasHealthcareContext(title) {
            return .healthcareOperations
        }
        return nil
    }

    private var roleFamily: RoleFamily? { roleFamily(for: targets) }

    private func roleFamily(for targets: [RoleTarget]) -> RoleFamily? {
        let intent = Set(targets.flatMap(\.occupation))
        if targets.contains(where: { Self.isSoftwareEducationField($0.occupation) }) {
            return .software
        }
        if targets.contains(where: {
            !Set($0.occupation).isDisjoint(with: ["software", "developer", "programmer", "برمجيات", "مطور", "مطورة", "مبرمج", "مبرمجة"])
                && !Self.isNonSoftwareDevelopment($0.occupation)
        }) { return .software }
        if !intent.isDisjoint(with: Self.supplyWords) { return .supply }
        if !intent.isDisjoint(with: Self.healthcareWords) || intent.contains("health") { return .healthcare }
        return nil
    }

    private var licensedSearchTitles: [String] {
        let related: [String]
        switch roleFamily {
        case .software: related = ["software developer", "backend engineer", "full stack developer", "مهندس برمجيات"]
        case .supply:
            related = healthcareSupplyTarget ? ["supply chain", "healthcare procurement", "مشتريات طبية", "hospital supply chain", "medical inventory"]
                : ["supply chain", "procurement", "logistics", "سلاسل الإمداد"]
        case .healthcare:
            // An exact feed phrase like "Healthcare Operations Leadership" can
            // miss "Director of Healthcare Operations". Keep short equivalents
            // ahead of broader patient roles, within the same six-title request.
            let functional = healthcareOperationsTarget ? ["healthcare operations", "العمليات الصحية"] : []
            related = functional + ["hospital operations", "patient journey", "patient experience", "إدارة صحية"]
        case nil: related = []
        }
        var seen = Set<String>()
        // Project before enforcing the request limit so a discarded label never displaces a valid alias.
        return (targets.map(\.label) + targets.flatMap(\.feedTerms) + specialtyTerms + related).filter {
            !$0.isEmpty && $0.utf16.count <= 120 && seen.insert(Self.words($0).joined(separator: " ")).inserted
        }
    }

    private func relatedRole(_ title: [String], sourceID: String, healthcareEmployer: Bool,
                             family: RoleFamily?, specialtyTargetEligible: Bool) -> Bool {
        func matchesAny(_ phrases: [String]) -> Bool {
            phrases.contains { Self.contains(Self.words($0), in: title) }
        }
        // These finite headline specialties can widen recall, never the direct-match label.
        if specialtyTargetEligible, !Self.isRecruitmentContext(title), specialtyTerms.contains(where: {
            Self.phraseRange(Self.aliasWords(Self.words($0)), in: Self.aliasWords(title)) != nil
        }) { return true }
        switch family {
        case .software:
            guard !Self.isNonSoftwareDevelopment(title) else { return false }
            if !Set(title).isDisjoint(with: ["developer", "programmer", "مطور", "مطورة", "مبرمج", "مبرمجة"]) { return true }
            return matchesAny(["software engineer", "software developer", "frontend engineer", "frontend developer", "front end",
                               "backend engineer", "backend developer", "back end", "full stack", "fullstack",
                               "mobile engineer", "android engineer", "ios developer", "application developer",
                               "ai engineer", "ai expert", "machine learning engineer", "data engineer", "platform engineer",
                               "devops engineer", "site reliability engineer", "test automation", "qa engineer",
                               "quality assurance engineer", "مبرمج", "مطور تطبيقات", "مهندس برمجيات"])
        case .supply:
            return (SaudiCVEmployerBoards.healthcareSources.contains(sourceID) && matchesAny(["contracting", "warehouse", "inventory"]))
                || matchesAny(["supply chain", "supply planner", "procurement", "logistics", "medical warehouse",
                               "medical inventory", "سلاسل الامداد", "توريد", "مشتريات", "لوجستيات"])
        case .healthcare:
            // Healthcare context needs whole words. A hospitality role can also
            // appear on a hospital's board without being a clinical operations job.
            let terms = Set(Self.aliasWords(title))
            guard terms.isDisjoint(with: ["hospitality", "ضيافة"]),
                  terms.isDisjoint(with: Self.nonOperationalWords) else { return false }
            let patient = !terms.isDisjoint(with: ["patient", "patients", "مريض", "مرضى"])
            if patient && !terms.isDisjoint(with: [
                "experience", "journey", "services", "safety", "تجربة", "رحلة", "خدمات", "سلامة"
            ]) { return true }
            guard patient || healthcareEmployer || SaudiCVEmployerBoards.healthcareSources.contains(sourceID)
                    || Self.hasHealthcareContext(terms) else { return false }
            return matchesAny(["operations", "operation center", "operational excellence", "administration",
                               "support services", "healthcare services", "healthcare planning", "care coordination",
                               "business improvement", "business analytics", "process improvement", "service delivery",
                               "contracting", "تشغيل", "عمليات", "خدمات مساندة", "ادارة صحية"])
        case nil:
            return false
        }
    }

    private static func words(_ text: String) -> [String] {
        // Do not collapse distinct programming roles into the same "c" target.
        var normalized = SaudiJobLocation.normalized(text)
        if normalized.contains("+") || normalized.contains("#") {
            normalized = normalized
                .replacingOccurrences(of: #"(?<![\p{L}\p{N}])c\+\+"#, with: "cplusplus", options: .regularExpression)
                .replacingOccurrences(of: #"(?<![\p{L}\p{N}])c[#]"#, with: "csharp", options: .regularExpression)
        }
        return normalized
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { !["and", "the", "for", "of", "in", "و", "في"].contains($0) }
    }

    private static func isNonSoftwareDevelopment(_ words: [String]) -> Bool {
        let title = aliasWords(words)
        return nonSoftwareDevelopment.contains { phraseRange($0, in: title) != nil }
    }

    private static func aliasWords(_ words: [String]) -> [String] {
        words.map { $0.hasPrefix("ال") && $0.count > 4 ? String($0.dropFirst(2)) : $0 }
    }

    private static func phraseRange(_ phrase: [String], in title: [String]) -> Range<Int>? {
        for start in title.indices where start + phrase.count <= title.count {
            let range = start..<(start + phrase.count)
            if title[range].elementsEqual(phrase) { return range }
        }
        return nil
    }

    private static func trainingTitle(_ title: [String]) -> (program: SaudiTrainingProgram?, occupation: [String]) {
        let tokens = aliasWords(title)
        for (program, phrases) in programPhrases {
            for phrase in phrases {
                guard let range = phraseRange(phrase, in: tokens) else { continue }
                var occupation = title
                occupation.removeSubrange(range)
                return (program, occupation)
            }
        }
        return (nil, title)
    }

    static func trainingProgram(for job: DiscoveryJob) -> SaudiTrainingProgram? {
        guard SaudiJobLocation.containsSaudiWorksite(job.location, country: job.country) else { return nil }
        return trainingTitle(words(job.title)).program
    }

    private static func contains(_ phrase: [String], in title: [String]) -> Bool {
        !phrase.isEmpty && phrase.allSatisfy { term in
            title.contains { $0 == term || (term.count >= 4 && $0.hasPrefix(term)) }
        }
    }

    static func recentlyPosted(_ job: DiscoveryJob, now: Date) -> Bool {
        recentPublicationDate(job, now: now) != nil
    }

    private static func recentPublicationDate(_ job: DiscoveryJob, now: Date) -> Date? {
        guard !job.stale else { return nil }
        return publicationDateWithinWindow(job, now: now)
    }

    static func saudiDayStart(relativeTo now: Date, offset: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Riyadh")!
        let start = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: offset, to: start) ?? start
    }

    private static func publicationDateWithinWindow(_ job: DiscoveryJob, now: Date) -> Date? {
        guard let published = job.publishedAt.flatMap(CareerFeed.parsedDate), published <= now,
              published >= saudiDayStart(relativeTo: now, offset: 1 - postingWindowDays) else { return nil }
        return published
    }
}

private final class DiscoveryNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
@MainActor
final class CareerDiscoveryClient: CareerDiscoveryServing {
    private enum Endpoint: String {
        case search, saudiCV
        var cooldownKey: String { "career.discovery.\(rawValue).retryAfter" }
    }

    private let session: URLSession
    private let cooldownDefaults: UserDefaults?
    private var retryAfter: [Endpoint: Date] = [:]
    convenience init() { self.init(protocolClasses: nil, cooldownDefaults: .standard) }

    init(protocolClasses: [AnyClass]?, cooldownDefaults: UserDefaults? = nil) {
        self.cooldownDefaults = cooldownDefaults
        let config = URLSessionConfiguration.ephemeral
        if let protocolClasses { config.protocolClasses = protocolClasses }
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false; config.urlCredentialStorage = nil
        config.urlCache = nil; config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 25; config.timeoutIntervalForResource = 35
        session = URLSession(configuration: config, delegate: DiscoveryNoRedirect(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    private func fetch<T: Decodable>(_ request: URLRequest, as type: T.Type) async throws -> T {
        guard !MobileApplicationPolicy.isPlaceholder(request.url) else { throw URLError(.notConnectedToInternet) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw DiscoveryFailure(message: "The discovery service returned an unreadable response. Try again later.")
        }
        guard (200...299).contains(http.statusCode) else {
            let retry = DiscoveryPolicy.retryAfterDeadline(http.value(forHTTPHeaderField: "Retry-After"))
            let message = http.statusCode == 429 ? DiscoveryFailure.searchBusyMessage
                : http.statusCode == 400 ? "Check your board URLs and search fields. Only supported public employer boards can be searched."
                : "The discovery service is unavailable. Your saved opportunities are still on this phone."
            throw DiscoveryFailure(message: message, statusCode: http.statusCode, retryAfter: retry)
        }
        guard data.count <= 4 * 1_024 * 1_024 else {
            throw DiscoveryFailure(message: "The discovery service returned an unreadable response. Try again later.")
        }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw DiscoveryFailure(message: "The discovery response could not be read. Previous results are preserved.") }
    }
    func catalog() async throws -> DiscoveryCatalog {
        let result = try await fetch(DiscoveryPolicy.request(route: "sources"), as: DiscoveryCatalog.self)
        try DiscoveryPolicy.validate(result); return result
    }
    func saudiCVFeed(titles: [String]) async throws -> SaudiCVFeedPage? {
        try requireReady(.saudiCV)
        let outgoing = CVApprovedSearchTerm.project(titles)
        var parts = URLComponents(string: MobileApplicationPolicy.hostedServiceOrigin + "/api/discovery/saudi-cv")!
        if !outgoing.titles.isEmpty {
            parts.queryItems = outgoing.titles.map { URLQueryItem(name: "title", value: $0) }
            // URLSearchParams decodes a literal plus as a space, including both signs in C++.
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = parts.url else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("2", forHTTPHeaderField: "X-Career-Saudi-CV-Pages")
        do {
            let page = try await fetch(request, as: SaudiCVFeedPage.self)
            guard page.ok, page.version == 1, ["unconfigured", "complete"].contains(page.status),
                  page.jobs.count <= 120, Set(page.jobs.map(\.id)).count == page.jobs.count,
                  page.jobs.allSatisfy({
                      $0.sourceId == "headcount:sa" && $0.sourceName == "Headcount Labs" &&
                      $0.provider == "headcount" && $0.country == "SA" &&
                      $0.id.hasPrefix("headcount:sa:") && !$0.title.isEmpty &&
                      $0.company.isEmpty && $0.summary.isEmpty &&
                      $0.autoApplySupported == false && MobileApplicationPolicy.jobURL($0.url) != nil
                  }) else {
                throw DiscoveryFailure(message: "The Saudi listings response could not be read.")
            }
            guard page.status != "unconfigured" else { return nil }
            if outgoing.limited && !page.limited {
                return SaudiCVFeedPage(ok: page.ok, version: page.version, status: page.status,
                                       jobs: page.jobs, limited: true)
            }
            return page
        } catch let failure as DiscoveryFailure {
            if failure.statusCode == 404 { return nil }
            throw recordingCooldown(failure, for: .saudiCV)
        }
    }

    func search(_ query: DiscoveryQuery, cursor: String?) async throws -> DiscoveryPage {
        try requireReady(.search)
        do {
            let result = try await fetch(DiscoveryPolicy.request(route: "search", query: query, cursor: cursor), as: DiscoveryPage.self)
            try DiscoveryPolicy.validate(result)
            return result
        } catch let failure as DiscoveryFailure {
            throw recordingCooldown(failure, for: .search)
        }
    }

    private func requireReady(_ endpoint: Endpoint) throws {
        if let deadline = activeCooldown(for: endpoint, at: Date()) {
            throw DiscoveryFailure(message: DiscoveryFailure.searchBusyMessage, statusCode: 429, retryAfter: deadline)
        }
    }

    private func recordingCooldown(_ failure: DiscoveryFailure, for endpoint: Endpoint) -> DiscoveryFailure {
        let stamp = Date()
        guard let retry = failure.searchCooldownDeadline(at: stamp) else { return failure }
        let deadline = max(retry, activeCooldown(for: endpoint, at: stamp) ?? .distantPast)
        if deadline > stamp {
            retryAfter[endpoint] = deadline
            cooldownDefaults?.set(deadline, forKey: endpoint.cooldownKey)
        }
        return DiscoveryFailure(message: failure.message, statusCode: failure.statusCode, retryAfter: deadline)
    }

    private func activeCooldown(for endpoint: Endpoint, at stamp: Date) -> Date? {
        // The two endpoints have separate budgets. Keep the longest deadline
        // for each when overlapping results arrive out of order.
        let saved = cooldownDefaults?.object(forKey: endpoint.cooldownKey) as? Date
        let deadline = max(retryAfter[endpoint] ?? .distantPast, saved ?? .distantPast)
        return deadline > stamp ? deadline : nil
    }
}

struct DiscoverySearchHistory: Codable, Equatable {
    struct Board: Codable, Equatable {
        var sourceId: String
        var seenIds: [String]
        var ready: Bool
    }
    struct Search: Codable, Equatable {
        var key: String
        var lastUsedAt: Int64
        var boards: [Board]
    }
    var version = 1
    var searches: [Search] = []
}

struct DiscoveryNewResult: Codable, Equatable {
    var key: String
    var newIds: [String]
    var comparedSourceIds: [String]
    var baselinedSourceIds: [String]
    var pendingSourceIds: [String]
    var coverageLimited: Bool
    var baselineReset: Bool
}

/// Local first-observation evidence, never an employer posting date or closure claim.
enum DiscoveryHistoryPolicy {
    static let maximumQueries = 8, maximumBoardIDs = 1_000, maximumTotalIDs = 4_000
    static let maximumTime: Int64 = 9_007_199_254_740_991
    private static func sorted(_ values: [String]) -> [String] { Array(Set(values)).sorted() }
    private static func validID(_ value: String) -> Bool {
        !value.isEmpty && value.utf16.count <= 250 && !value.unicodeScalars.contains { $0.value <= 0x1f || $0.value == 0x7f }
    }
    private static func belongs(_ id: String, to source: String) -> Bool {
        id.hasPrefix(source + ":") && id.utf16.count > source.utf16.count + 1
    }
    private static func canonicalIDs(_ values: [String]) -> [String]? {
        guard !values.isEmpty, values.count <= DiscoveryPolicy.maximumSources else { return nil }
        let identities = values.compactMap { DiscoveryPolicy.canonicalBoard($0)?.id }
        return identities.count == values.count ? sorted(identities) : nil
    }
    static func sourceIDs(for query: DiscoveryQuery, defaults: [String]) -> [String]? {
        canonicalIDs(query.sources.isEmpty ? defaults : query.sources)
    }
    private static func fold(_ value: String) -> String {
        // Match JavaScript trim + NFKD + removal of all Unicode Mark categories.
        let normalized = value.trimmingCharacters(in: MobileApplicationPolicy.serviceWhitespace).decomposedStringWithCompatibilityMapping
        return String(String.UnicodeScalarView(normalized.unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark: return false
            default: return true
            }
        })).lowercased()
    }
    static func key(for query: DiscoveryQuery, sourceIDs: [String]) -> String? {
        guard query.validationError == nil,
              !(query.keywords + query.location).unicodeScalars.contains(where: { $0.value <= 0x1f || $0.value == 0x7f }),
              let sources = self.sourceIDs(for: query, defaults: sourceIDs),
              let bytes = try? JSONSerialization.data(withJSONObject: [1, fold(query.keywords), fold(query.location), query.remoteOnly, sources], options: [.withoutEscapingSlashes]),
              let value = String(data: bytes, encoding: .utf8), value.utf16.count <= 8_192 else { return nil }
        return value
    }
    static func valid(_ history: DiscoverySearchHistory) -> Bool {
        guard history.version == 1, history.searches.count <= maximumQueries,
              Set(history.searches.map(\.key)).count == history.searches.count else { return false }
        var total = 0
        for search in history.searches {
            guard !search.key.isEmpty, search.key.utf16.count <= 8_192,
                  (0...maximumTime).contains(search.lastUsedAt), search.boards.count <= DiscoveryPolicy.maximumSources,
                  Set(search.boards.map(\.sourceId)).count == search.boards.count else { return false }
            for board in search.boards {
                guard DiscoveryPolicy.canonicalBoard(board.sourceId)?.id == board.sourceId,
                      board.seenIds.count <= maximumBoardIDs, Set(board.seenIds).count == board.seenIds.count,
                      board.seenIds.allSatisfy({ validID($0) && belongs($0, to: board.sourceId) }) else { return false }
                total += board.seenIds.count
                if total > maximumTotalIDs { return false }
            }
        }
        return true
    }
    static func valid(_ result: DiscoveryNewResult, query: DiscoveryQuery, sources: [String], jobs: [DiscoveryJob], history: DiscoverySearchHistory) -> Bool {
        guard valid(history), let canonical = canonicalIDs(sources), canonical == sources,
              result.key == key(for: query, sourceIDs: sources),
              let search = history.searches.first(where: { $0.key == result.key }),
              search.boards.allSatisfy({ sources.contains($0.sourceId) }),
              result.newIds.count <= DiscoveryPolicy.maximumStoredJobs, Set(result.newIds).count == result.newIds.count,
              Set(result.newIds).isSubset(of: Set(jobs.map(\.id))) else { return false }
        if !query.sources.isEmpty, sourceIDs(for: query, defaults: []) != sources { return false }
        for values in [result.comparedSourceIds, result.baselinedSourceIds, result.pendingSourceIds] {
            if values.count > DiscoveryPolicy.maximumSources || Set(values).count != values.count || !Set(values).isSubset(of: Set(sources)) { return false }
        }
        if !result.baselineReset {
            let readySources = Set(search.boards.filter(\.ready).map(\.sourceId))
            guard Set(result.comparedSourceIds).isSubset(of: readySources) else { return false }
        }
        return result.newIds.allSatisfy { id in
            guard validID(id), let job = jobs.first(where: { $0.id == id }),
                  sources.contains(job.sourceId), belongs(id, to: job.sourceId) else { return false }
            // A visible badge needs a retained, ready baseline for the board
            // actually compared. Legacy reset markers are suppressed on restore.
            return result.baselineReset || (result.comparedSourceIds.contains(job.sourceId)
                && search.boards.contains { $0.sourceId == job.sourceId && $0.ready && $0.seenIds.contains(id) })
        }
    }
    // Older snapshots may contain comparison metadata suppressed by a baseline reset.
    // Normalize only the displayed result, after validating the original saved bytes.
    static func restoredResult(_ result: DiscoveryNewResult?) -> DiscoveryNewResult? {
        guard var value = result, value.baselineReset else { return result }
        value.newIds = []; value.comparedSourceIds = []; value.coverageLimited = true
        return value
    }
    static func evaluate(history input: DiscoverySearchHistory, query: DiscoveryQuery, page: DiscoveryPage, jobs: [DiscoveryJob], now: Int64,
                         previous: DiscoveryNewResult? = nil) -> (history: DiscoverySearchHistory, result: DiscoveryNewResult?, sources: [String]) {
        var history = valid(input) ? input : DiscoverySearchHistory()
        guard (0...maximumTime).contains(now), let sources = sourceIDs(for: query, defaults: page.sources.map(\.id)),
              let key = key(for: query, sourceIDs: sources) else { return (history, nil, []) }
        let prior = previous?.key == key ? previous : nil
        var reset = !valid(input) || prior?.baselineReset == true
        var limited = page.limited || reset
        var observed = Dictionary(uniqueKeysWithValues: sources.map { ($0, Set<String>()) })
        var current = Set<String>(), uncertain = Set<String>()
        for job in jobs {
            guard validID(job.id), sources.contains(job.sourceId), belongs(job.id, to: job.sourceId) else { limited = true; continue }
            current.insert(job.id)
            if job.stale { uncertain.insert(job.sourceId) } else { observed[job.sourceId]!.insert(job.id) }
        }
        guard jobs.count <= DiscoveryPolicy.maximumStoredJobs else {
            return (history, DiscoveryNewResult(key: key, newIds: [], comparedSourceIds: [], baselinedSourceIds: [], pendingSourceIds: sources, coverageLimited: true, baselineReset: reset), sources)
        }
        var search = history.searches.first(where: { $0.key == key }) ?? .init(key: key, lastUsedAt: now, boards: [])
        if search.boards.contains(where: { !sources.contains($0.sourceId) }) {
            // Opaque imported keys do not authorize adding unrelated boards.
            search = .init(key: key, lastUsedAt: now, boards: []); reset = true
        }
        var compared = Set((prior?.comparedSourceIds ?? []).filter(sources.contains))
        var baselined = Set((prior?.baselinedSourceIds ?? []).filter(sources.contains))
        var newIDs = Set((prior?.newIds ?? []).filter(current.contains))
        for sourceID in sources {
            var board = search.boards.first(where: { $0.sourceId == sourceID }) ?? .init(sourceId: sourceID, seenIds: [], ready: false)
            let statuses = page.sources.filter { $0.id == sourceID }
            if statuses.count == 1, let status = statuses.first, ["fresh", "cached"].contains(status.status), status.error == nil {
                let ids = observed[sourceID]!
                let complete = !status.limited && !uncertain.contains(sourceID) && (0...500).contains(status.matchedCount) && ids.count == status.matchedCount
                if !complete { limited = true }
                var seen = Set(board.seenIds)
                if board.ready && !baselined.contains(sourceID) && !reset {
                    compared.insert(sourceID); newIDs.formUnion(ids.subtracting(seen))
                }
                seen.formUnion(ids)
                if seen.count > maximumBoardIDs {
                    board.seenIds = ids.count <= maximumBoardIDs ? ids.sorted() : []
                    board.ready = complete && ids.count <= maximumBoardIDs; reset = true
                    if complete { baselined.insert(sourceID) }
                } else {
                    board.seenIds = seen.sorted()
                    if !board.ready && complete { board.ready = true; baselined.insert(sourceID) }
                }
            } else { limited = true }
            search.boards.removeAll { $0.sourceId == sourceID }; search.boards.append(board)
        }
        search.lastUsedAt = now
        history.searches.removeAll { $0.key == key }; history.searches.append(search)
        while history.searches.count > maximumQueries || history.searches.reduce(0, { $0 + $1.boards.reduce(0, { $0 + $1.seenIds.count }) }) > maximumTotalIDs {
            guard let oldest = history.searches.filter({ $0.key != key }).min(by: { $0.lastUsedAt == $1.lastUsedAt ? $0.key < $1.key : $0.lastUsedAt < $1.lastUsedAt }) else {
                // Four bounded board baselines alone always fit the total limit.
                return (DiscoverySearchHistory(), nil, [])
            }
            history.searches.removeAll { $0.key == oldest.key }; reset = true
        }
        if reset { newIDs.removeAll(); compared.removeAll(); limited = true }
        history.searches.sort { $0.lastUsedAt == $1.lastUsedAt ? $0.key < $1.key : $0.lastUsedAt > $1.lastUsedAt }
        return (history, DiscoveryNewResult(key: key, newIds: newIDs.sorted(), comparedSourceIds: compared.sorted(), baselinedSourceIds: baselined.sorted(),
            pendingSourceIds: sources.filter { id in !search.boards.contains(where: { $0.sourceId == id && $0.ready }) }, coverageLimited: limited, baselineReset: reset), sources)
    }
}

private struct DiscoverySavedState: Codable {
    var schemaVersion = 1
    var query = DiscoveryQuery()
    var lastQuery: DiscoveryQuery?
    var page: DiscoveryPage?
    var jobs: [DiscoveryJob] = []
    var searchHistory: DiscoverySearchHistory?
    var newResult: DiscoveryNewResult?
    var lastSearchSourceIds: [String]?
    init(query: DiscoveryQuery = DiscoveryQuery(), lastQuery: DiscoveryQuery? = nil, page: DiscoveryPage? = nil, jobs: [DiscoveryJob] = [],
         searchHistory: DiscoverySearchHistory? = nil, newResult: DiscoveryNewResult? = nil, lastSearchSourceIds: [String]? = nil) {
        self.query = query; self.lastQuery = lastQuery; self.page = page; self.jobs = jobs
        self.searchHistory = searchHistory; self.newResult = newResult; self.lastSearchSourceIds = lastSearchSourceIds
    }
    private enum CodingKeys: String, CodingKey { case schemaVersion, query, lastQuery, page, jobs, searchHistory, newResult, lastSearchSourceIds }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        query = try c.decode(DiscoveryQuery.self, forKey: .query)
        lastQuery = try c.decodeIfPresent(DiscoveryQuery.self, forKey: .lastQuery)
        page = try c.decodeIfPresent(DiscoveryPage.self, forKey: .page)
        jobs = try c.decode([DiscoveryJob].self, forKey: .jobs)
        searchHistory = try c.decodeIfPresent(DiscoverySearchHistory.self, forKey: .searchHistory)
        newResult = try c.decodeIfPresent(DiscoveryNewResult.self, forKey: .newResult)
        lastSearchSourceIds = try c.decodeIfPresent([String].self, forKey: .lastSearchSourceIds)
    }
    func validateHistory() throws {
        if let searchHistory, !DiscoveryHistoryPolicy.valid(searchHistory) { throw CocoaError(.coderInvalidValue) }
        if let lastSearchSourceIds {
            guard !lastSearchSourceIds.isEmpty, lastSearchSourceIds.count <= DiscoveryPolicy.maximumSources,
                  lastSearchSourceIds == Array(Set(lastSearchSourceIds)).sorted(),
                  lastSearchSourceIds.allSatisfy({ DiscoveryPolicy.canonicalBoard($0)?.id == $0 }) else { throw CocoaError(.coderInvalidValue) }
        }
        if let newResult {
            guard let searchHistory, let lastQuery, let lastSearchSourceIds,
                  DiscoveryHistoryPolicy.valid(newResult, query: lastQuery, sources: lastSearchSourceIds, jobs: jobs, history: searchHistory) else {
                throw CocoaError(.coderInvalidValue)
            }
        }
    }
}

@MainActor
final class CareerDiscoveryStore: ObservableObject {
    nonisolated static let publicEmployerBoardSearchUnavailable = true
    @Published var query = DiscoveryQuery() { didSet { if !restoring { persist() } } }
    /// Stays stable across pages. The revision still changes for each request.
    @Published private(set) var searchSessionID = UUID()
    @Published private(set) var searchRevision = UUID()
    /// A fresh submitted Search owns one ad opportunity. Paging, tab changes,
    /// and retrying an incomplete submission retain this in-memory identity.
    @Published private(set) var searchAdSessionID = UUID()
    private var impressedSearchAdSessionID: UUID?
    var currentSearchAdWasImpressed: Bool { impressedSearchAdSessionID == searchAdSessionID }
    func markSearchAdImpressed(for session: UUID) {
        if session == searchAdSessionID { impressedSearchAdSessionID = session }
    }
    @Published private(set) var catalog: DiscoveryCatalog?
    @Published private(set) var jobs: [DiscoveryJob] = []
    @Published private(set) var page: DiscoveryPage?
    @Published private(set) var lastQuery: DiscoveryQuery?
    @Published private(set) var isSearching = false
    @Published private(set) var loadingCatalog = false
    @Published private(set) var restoredResults = false
    @Published private(set) var error: String?
    @Published private(set) var catalogError: String?
    @Published private(set) var storageNotice: String?
    var hasHiddenLegacySearch: Bool { hiddenLegacySearch != nil }
    var savedSearchRestoreBlocked: Bool { !storageReadable }
    @Published private(set) var retryAfter: Date?
    @Published private(set) var needsNewSearch = false
    @Published private(set) var searchNewResult: DiscoveryNewResult?
    @Published var showNewOnly = false
    private(set) var searchHistory = DiscoverySearchHistory()
    // Failed coverage can replace page while earlier successful jobs remain.
    // Their comparison identity must not be derived from that failed envelope.
    private var lastSearchSourceIds: [String]?
    private let service: any CareerDiscoveryServing
    private let baseFile: URL
    private var file: URL
    private var scope = PhoneRecordScope()
    private var restoring = false
    private var storageReadable = true
    private var requestTask: Task<DiscoveryPage, Error>?
    private var requestID: UUID?
    /// In-memory only. A relaunch retries the last saved search through lastQuery.
    private var submittedQuery: DiscoveryQuery?
    @Published private var submittedSearchFailed = false
    private var hiddenLegacySearch: Data?
    init(file: URL? = nil, service: (any CareerDiscoveryServing)? = nil) {
        self.service = service ?? CareerDiscoveryClient()
        self.file = file ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CareerFinder/discovery-v1.json")
        self.baseFile = self.file
        restore()
        #if os(iOS)
        #if DEBUG
        let acceptanceRoot: URL? = CareerAppEnvironment.isUIAcceptance ? baseFile.deletingLastPathComponent() : nil
        #else
        let acceptanceRoot: URL? = nil
        #endif
        CareerSearchAlerts.shared.configure(file: baseFile.deletingLastPathComponent().appendingPathComponent("search-watch-v1.json"),
            service: self.service, acceptanceRoot: acceptanceRoot)
        #endif
    }
    /// The legacy unscoped file remains the unpaired search; connecting never adopts it implicitly.
    func attach(to target: PhoneRecordScope) {
        #if os(iOS)
        CareerSearchAlerts.shared.attach(to: target)
        #endif
        guard target.valid, target != scope else { return }
        persist(); requestID = nil; requestTask?.cancel(); requestTask = nil; isSearching = false; submittedQuery = nil
        scope = target
        let key = SHA256.hash(data: Data((target.origin + "\u{0}" + target.workspaceID).utf8)).map { String(format: "%02x", $0) }.joined()
        file = target.isLocal ? baseFile : baseFile.deletingLastPathComponent().appendingPathComponent("discovery-" + key + ".json")
        restoring = true; query = DiscoveryQuery(); lastQuery = nil; page = nil; jobs = []; restoredResults = false
        hiddenLegacySearch = nil
        searchHistory = DiscoverySearchHistory(); searchNewResult = nil; lastSearchSourceIds = nil; showNewOnly = false
        needsNewSearch = false; retryAfter = nil; error = nil; storageNotice = nil; storageReadable = true; submittedQuery = nil; submittedSearchFailed = false; restoring = false
        restore()
    }
    func saveDraft() { persist() }
    nonisolated static func validateBackup(_ bytes: Data) throws {
        guard bytes.count <= 12 * 1_024 * 1_024 else { throw CocoaError(.coderInvalidValue) }
        let saved = try JSONDecoder().decode(DiscoverySavedState.self, from: bytes)
        guard saved.schemaVersion == 1, saved.query.validationError == nil, saved.lastQuery?.validationError == nil,
              saved.jobs.count <= DiscoveryPolicy.maximumStoredJobs,
              saved.jobs.allSatisfy({ MobileApplicationPolicy.jobURL($0.url) != nil }),
              Set(saved.jobs.map(\.id)).count == saved.jobs.count else { throw CocoaError(.coderInvalidValue) }
        if let page = saved.page { try DiscoveryPolicy.validate(page) }
        try saved.validateHistory()
    }
    func exportSnapshot() throws -> Data {
        guard storageReadable else { throw DiscoveryFailure(message: "The saved search is unreadable and has been preserved. Clear it deliberately or recover its original file before exporting a new workspace backup.") }
        if let hiddenLegacySearch { return hiddenLegacySearch }
        let bytes = try JSONEncoder().encode(DiscoverySavedState(query: query, lastQuery: lastQuery, page: page, jobs: jobs,
            searchHistory: searchHistory, newResult: searchNewResult, lastSearchSourceIds: lastSearchSourceIds))
        try Self.validateBackup(bytes); return bytes
    }
    func importSnapshot(_ bytes: Data) throws {
        try Self.validateBackup(bytes)
        guard storageReadable else { throw DiscoveryFailure(message: "The earlier search file is unreadable and was preserved. It was not replaced by the backup.") }
        try write(bytes); requestID = nil; requestTask?.cancel(); requestTask = nil; isSearching = false; submittedQuery = nil; submittedSearchFailed = false
        restore(); needsNewSearch = true; retryAfter = nil
        #if os(iOS)
        CareerSearchAlerts.shared.clearForSearchReset()
        #endif
    }
    func clearCurrentScope() throws {
        let bytes = try JSONEncoder().encode(DiscoverySavedState())
        try write(bytes); requestID = nil; requestTask?.cancel(); requestTask = nil; isSearching = false; submittedQuery = nil; submittedSearchFailed = false
        storageReadable = true; storageNotice = nil; error = nil; needsNewSearch = false; retryAfter = nil
        restore()
        #if os(iOS)
        CareerSearchAlerts.shared.clearForSearchReset()
        #endif
    }
    private func repaired(_ original: DiscoveryQuery) -> DiscoveryQuery {
        var copy = original
        copy.sources = DiscoveryPolicy.canonicalSources(original.sources)
        return copy
    }
    private func restore() {
        searchSessionID = UUID()
        searchRevision = UUID()
        searchAdSessionID = UUID()
        impressedSearchAdSessionID = nil
        hiddenLegacySearch = nil
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        restoring = true
        var persistRepair = false
        defer { restoring = false; if persistRepair { persist() } }
        do {
            let data = try Data(contentsOf: file)
            guard data.count <= 12 * 1_024 * 1_024 else { throw CocoaError(.coderInvalidValue) }
            let saved = try JSONDecoder().decode(DiscoverySavedState.self, from: data)
            guard saved.schemaVersion == 1, saved.jobs.count <= DiscoveryPolicy.maximumStoredJobs,
                  saved.jobs.allSatisfy({ MobileApplicationPolicy.jobURL($0.url) != nil }),
                  Set(saved.jobs.map(\.id)).count == saved.jobs.count else { throw CocoaError(.coderReadCorrupt) }
            if let page = saved.page { try DiscoveryPolicy.validate(page) }
            try saved.validateHistory()
            // A failed same-scope read must keep the live submitted search and its retry state.
            submittedQuery = nil; submittedSearchFailed = false
            storageReadable = true; storageNotice = nil
            let repairedQuery = repaired(saved.query)
            let repairedLast = saved.lastQuery.map(repaired)
            var visibleQuery = repairedQuery
            visibleQuery.sources = []
            query = visibleQuery; showNewOnly = false
            let legacySearch = saved.page != nil || !saved.jobs.isEmpty || saved.lastQuery != nil ||
                !(saved.searchHistory?.searches.isEmpty ?? true) || saved.newResult != nil ||
                saved.lastSearchSourceIds != nil || !saved.query.sources.isEmpty
            if legacySearch {
                hiddenLegacySearch = data
                lastQuery = nil; page = nil; jobs = []; restoredResults = false
                searchHistory = DiscoverySearchHistory(); searchNewResult = nil; lastSearchSourceIds = nil
                storageNotice = "Previous employer-board search data is hidden while source display rights are reviewed. A workspace backup retains the original saved search. Search fields are read-only; clearing this phone workspace removes that saved search."
            } else {
                lastQuery = repairedLast; page = saved.page; jobs = saved.jobs
                searchHistory = saved.searchHistory ?? DiscoverySearchHistory(); searchNewResult = DiscoveryHistoryPolicy.restoredResult(saved.newResult)
                lastSearchSourceIds = saved.lastSearchSourceIds
                restoredResults = false
            }
            if !legacySearch {
                if repairedQuery.validationError != nil || repairedLast?.validationError != nil {
                    storageNotice = "These search fields exceed the supported limits. Earlier saved search data is kept."
                } else if visibleQuery != saved.query || repairedLast?.sources != saved.lastQuery?.sources {
                    persistRepair = true
                }
            }
        } catch {
            storageReadable = false; storageNotice = "The previous search file could not be read. It is preserved; new searches will stay in memory."
        }
    }
    /// Try the failed read or save again. An unreadable file is left in place until it can be read.
    func retrySavedSearch() {
        if !storageReadable {
            restore()
            if !storageReadable && !FileManager.default.fileExists(atPath: file.path) {
                storageReadable = true; storageNotice = nil
            }
        }
        guard storageReadable else { return }
        persist()
    }
    var canLoadMore: Bool { page?.nextCursor != nil && lastQuery == query && !isSearching && !restoredResults && !needsNewSearch }
    var criteriaChanged: Bool { lastQuery != nil && lastQuery != query }
    var currentSearchQuery: DiscoveryQuery? {
        guard !isSearching, !restoredResults, !needsNewSearch, !submittedSearchFailed, error == nil,
              let page, page.status != "unavailable", let lastQuery, lastQuery == query else { return nil }
        return lastQuery
    }
    private var hasCompleteCurrentZero: Bool {
        guard lastQuery == query, !isSearching, !restoredResults, !needsNewSearch,
              !submittedSearchFailed, storageReadable, error == nil,
              let page, page.status == "complete", !page.sources.isEmpty,
              !page.limited, page.totalMatches == 0,
              page.jobs.isEmpty, jobs.isEmpty, page.nextCursor == nil,
              page.sources.allSatisfy({ ["fresh", "cached"].contains($0.status) && !$0.limited && $0.error == nil })
        else { return false }
        return true
    }
    var suggestedSaudiEmployerChoice: SaudiEmployerChoice? {
        let city = query.location.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard city == "riyadh" || city == "الرياض",
              query.sources.isEmpty, hasCompleteCurrentZero,
              let page,
              let catalog, !catalog.defaultSources.isEmpty,
              page.sources.map(\.id) == catalog.defaultSources,
              let choice = saudiEmployerChoice(), choice.sourceIDs != catalog.defaultSources else { return nil }
        return choice
    }
    func searchSuggestedSaudiEmployers() async {
        guard let choice = suggestedSaudiEmployerChoice else { return }
        query.sources = choice.sourceIDs
        await search()
    }
    var canBroadenWithoutRoleWords: Bool {
        hasCompleteCurrentZero && (!query.sources.isEmpty || catalog != nil)
            && suggestedSaudiEmployerChoice == nil
            && !query.keywords.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    func searchWithoutRoleWords() async {
        guard canBroadenWithoutRoleWords else { return }
        query.keywords = ""
        await search()
    }
    private var completeCurrentSearchPage: DiscoveryPage? {
        guard currentSearchQuery != nil, storageReadable,
              let page, page.status == "complete", !page.limited,
              page.sources.allSatisfy({ ["fresh", "cached"].contains($0.status) && !$0.limited && $0.error == nil }) else {
            return nil
        }
        return page
    }
    func reviewMatchCount(at revision: UUID?) -> Int? {
        guard let revision, revision == searchRevision else { return nil }
        return completeCurrentSearchPage?.totalMatches
    }
    /// Follow the exact cursor chain that belongs to the visible, complete search.
    /// The server rejects a changed search snapshot with 409. Nothing is submitted here.
    func currentSearchApplicationSnapshot() async throws -> CurrentSearchApplicationSnapshot {
        guard let captured = currentSearchQuery, let first = completeCurrentSearchPage else {
            throw DiscoveryFailure(message: "Run a complete current search before reviewing all results.")
        }
        let capturedScope = scope
        let capturedRevision = searchRevision
        let capturedJobs = jobs
        let capturedPageCursor = first.nextCursor
        let capturedTotal = first.totalMatches
        var collected = capturedJobs
        var identifiers = Set(collected.map(\.id))
        var cursors = Set<String>()
        var cursor = capturedPageCursor
        var rateLimitWaits = 0
        func stillCurrent() -> Bool {
            scope == capturedScope && searchRevision == capturedRevision && currentSearchQuery == captured
                && page?.nextCursor == capturedPageCursor && jobs == capturedJobs
        }
        guard stillCurrent(), identifiers.count == collected.count, collected.count <= capturedTotal else {
            throw DiscoveryFailure(message: "These search results changed. Search again before reviewing applications.")
        }
        while let next = cursor {
            try Task.checkCancellation()
            guard stillCurrent(), !cursors.contains(next), cursors.count < 40 else {
                throw DiscoveryFailure(message: "These search results changed. Search again before reviewing applications.")
            }
            let result: DiscoveryPage
            do {
                result = try await service.search(DiscoveryPolicy.serviceQuery(captured), cursor: next)
            } catch let failure as DiscoveryFailure where failure.statusCode == 429 && rateLimitWaits < 3 {
                guard let deadline = failure.retryAfter else { throw failure }
                let seconds = deadline.timeIntervalSinceNow
                guard seconds >= -1, seconds <= 61 else { throw failure }
                rateLimitWaits += 1
                try await Task.sleep(nanoseconds: UInt64((max(0, seconds) + 0.25) * 1_000_000_000))
                continue // Retry this same cursor; never skip a page or re-run the query.
            }
            try Task.checkCancellation()
            guard stillCurrent() else {
                throw DiscoveryFailure(message: "These search results changed. Search again before reviewing applications.")
            }
            try DiscoveryPolicy.validate(result)
            guard result.status == "complete", !result.limited, result.totalMatches == capturedTotal,
                  !result.jobs.isEmpty,
                  result.sources.allSatisfy({ ["fresh", "cached"].contains($0.status) && !$0.limited && $0.error == nil }),
                  result.jobs.allSatisfy({ identifiers.insert($0.id).inserted }),
                  collected.count + result.jobs.count <= DiscoveryPolicy.maximumStoredJobs else {
                throw DiscoveryFailure(message: "The full current result set could not be verified. Search again before reviewing applications.")
            }
            cursors.insert(next)
            collected.append(contentsOf: result.jobs)
            cursor = result.nextCursor
        }
        guard stillCurrent(), collected.count == capturedTotal else {
            throw DiscoveryFailure(message: "The full current result set could not be verified. Search again before reviewing applications.")
        }
        return CurrentSearchApplicationSnapshot(query: captured, scope: capturedScope,
            searchRevision: capturedRevision, jobs: collected, totalMatches: capturedTotal)
    }
    #if os(iOS)
    var currentScope: PhoneRecordScope { scope }
    var lastSearchSources: [String]? { lastSearchSourceIds }
    var watchableQuery: DiscoveryQuery? {
        guard completeCurrentSearchPage != nil, let sources = lastSearchSourceIds, !sources.isEmpty else { return nil }
        return currentSearchQuery
    }
    func canOpenSearchAlerts(at revision: UUID?) -> Bool {
        revision == searchRevision && watchableQuery != nil
    }
    #endif
    var newJobIDs: Set<String> { searchNewResult?.baselineReset == true ? [] : Set(searchNewResult?.newIds ?? []) }
    var newJobCount: Int { let ids = newJobIDs; return jobs.filter { ids.contains($0.id) }.count }
    var visibleJobs: [DiscoveryJob] { let ids = newJobIDs; return showNewOnly && hasSearchComparison ? jobs.filter { ids.contains($0.id) } : jobs }
    var hasSearchComparison: Bool { searchNewResult?.baselineReset != true && !(searchNewResult?.comparedSourceIds.isEmpty ?? true) }
    var showsCompactZeroNewComparison: Bool {
        guard let page, let searchNewResult else { return false }
        return hasSearchComparison && page.status == "complete" && !page.limited && page.nextCursor == nil
            && !searchNewResult.coverageLimited && searchNewResult.pendingSourceIds.isEmpty
            && searchNewResult.baselinedSourceIds.isEmpty
            && Set(searchNewResult.comparedSourceIds) == Set(lastSearchSourceIds ?? [])
            && newJobCount == 0 && !showNewOnly && !restoredResults && !criteriaChanged
    }
    func loadCatalog() async {
        guard catalog == nil, !loadingCatalog else { return }
        loadingCatalog = true; catalogError = nil; defer { loadingCatalog = false }
        do {
            let result = try await service.catalog(); try DiscoveryPolicy.validate(result); catalog = result
        } catch {
            catalogError = "Employer boards could not be loaded. You can retry or search the recommended boards."
        }
    }
    func cvJobSearch(for profile: PhoneApplicationProfile, includeSaudiBoards: Bool = false) -> CVJobSearch {
        CVJobSearch(profile: profile, service: service, includeSaudiBoards: includeSaudiBoards)
    }
    func boardSelected(_ raw: String) -> Bool {
        if let id = DiscoveryPolicy.canonicalBoard(raw)?.id {
            return query.sources.contains { DiscoveryPolicy.canonicalBoard($0)?.id == id }
        }
        return query.sources.contains(raw)
    }
    func boardDisplay(_ raw: String) -> String { DiscoveryPolicy.canonicalBoard(raw)?.boardUrl ?? raw }
    func canonicalBoardURL(_ raw: String) -> URL? {
        guard let identity = DiscoveryPolicy.canonicalBoard(raw) else { return nil }
        return URL(string: identity.boardUrl)
    }
    var recoveryBoardFallbacks: [DiscoveryBoardIdentity] {
        guard page == nil, error != nil, let sources = submittedQuery?.sources else { return [] }
        var seen = Set<String>()
        return sources.compactMap { raw in
            guard let identity = DiscoveryPolicy.canonicalBoard(raw), seen.insert(identity.id).inserted else { return nil }
            return identity
        }
    }
    func recoveryBoardEmployerName(_ identity: DiscoveryBoardIdentity) -> String? {
        catalog?.sources.first { source in
            source.id == identity.id && DiscoveryPolicy.canonicalBoard(source.boardUrl)?.id == identity.id
        }?.name
    }
    var canRetrySubmittedSearch: Bool {
        guard !isSearching, (submittedQuery ?? lastQuery) != nil else { return false }
        if submittedSearchFailed { return true }
        if let status = page?.status { return DiscoveryPresentation.offersSubmittedRetry(status: status) }
        return error != nil
    }
    func addBoard(_ input: String) -> Bool {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let identity = DiscoveryPolicy.canonicalBoard(value) else {
            error = "Paste a public Greenhouse or Lever employer board URL."; return false
        }
        if boardSelected(identity.id) { return true }
        guard query.sources.count < 4 else { error = "Choose up to four employer boards per search."; return false }
        query.sources.append(identity.id); persist(); return true
    }
    func toggleSource(_ id: String) {
        if boardSelected(id) {
            if let canonical = DiscoveryPolicy.canonicalBoard(id)?.id {
                query.sources.removeAll { DiscoveryPolicy.canonicalBoard($0)?.id == canonical }
            } else { query.sources.removeAll { $0 == id } }
        } else if query.sources.count < 4 {
            query.sources.append(DiscoveryPolicy.canonicalBoard(id)?.id ?? id)
        } else { error = "Choose up to four employer boards per search."; return }
        persist()
    }
    func useDefaultSources() { query.sources = []; persist() }
    /// Select only entries marked SA by the loaded directory whose public board URL has the same identity.
    func saudiEmployerChoice() -> SaudiEmployerChoice? {
        guard let catalog else { return nil }
        let marked = catalog.sources.filter { source in
            guard source.employerCountry == "SA", let identity = DiscoveryPolicy.canonicalBoard(source.boardUrl) else { return false }
            return identity.id == source.id && identity.provider == source.provider
                && identity.region == source.region && identity.board == source.board
        }
        guard !marked.isEmpty, marked.count <= catalog.limits.maxSources else { return nil }
        return SaudiEmployerChoice(names: marked.map(\.name), sourceIDs: marked.map(\.id))
    }
    /// A saved Saudi city can start one public board search only from an untouched Search draft.
    /// A complete default zero is also eligible; failures keep their existing retry route.
    func savedSaudiCitySearchChoice(city: String, country: String) -> SaudiEmployerChoice? {
        let savedCity = city.trimmingCharacters(in: .whitespacesAndNewlines)
        guard country == "SA", !savedCity.isEmpty, savedCity.count <= 100,
              query == DiscoveryQuery(), jobs.isEmpty,
              (page == nil && lastQuery == nil || hasCompleteCurrentZero),
              !isSearching, !restoredResults, !needsNewSearch, !savedSearchRestoreBlocked,
              error == nil, retryAfter == nil else { return nil }
        return saudiEmployerChoice()
    }
    func searchSavedSaudiCity(city: String, country: String) async {
        guard let choice = savedSaudiCitySearchChoice(city: city, country: country) else { return }
        query = DiscoveryQuery(sources: choice.sourceIDs, keywords: "",
            location: city.trimmingCharacters(in: .whitespacesAndNewlines), remoteOnly: false)
        await search()
    }
    /// An empty stored choice represents suggestions; custom choices keep their order and aliases.
    @discardableResult
    func selectSaudiEmployers() -> Bool {
        guard let choice = saudiEmployerChoice(), let limit = catalog?.limits.maxSources else { return false }
        let current = query.sources
        let next = current.isEmpty ? choice.sourceIDs : current + choice.sourceIDs.filter { !boardSelected($0) }
        guard next.count <= limit else {
            error = "Choose up to four employer boards per search."
            return false
        }
        guard next != current else { return true }
        query.sources = next
        error = nil
        persist()
        return true
    }
    func cancelSearch() {
        searchSessionID = UUID()
        searchRevision = UUID()
        requestID = nil; requestTask?.cancel(); requestTask = nil; isSearching = false; submittedSearchFailed = false
        error = "Search stopped. Previous results and saved opportunities are kept."
    }
    func retrySubmittedSearch() async {
        guard canRetrySubmittedSearch, let captured = submittedQuery ?? lastQuery else { return }
        if let retryAfter, retryAfter > Date() { return }
        await execute(captured: captured, more: false, ignoreDraftEdits: true)
    }
    func search(more: Bool = false) async {
        guard !Task.isCancelled else { return }
        // Preserve the provider error; the view presents a separate localized deadline.
        if let retryAfter, retryAfter > Date() { return }
        if more {
            guard !isSearching, canLoadMore else { return }
            await execute(captured: query, more: true, ignoreDraftEdits: false)
            return
        }
        if let issue = query.validationError { error = issue; return }
        if isSearching {
            requestID = nil; requestTask?.cancel(); requestTask = nil; isSearching = false
        }
        await execute(captured: query, more: false, ignoreDraftEdits: false)
    }
    private struct PostingIdentity: Hashable {
        let id: String
        let sourceID: String
        let provider: String
        let destination: String

        init(_ job: DiscoveryJob) {
            id = job.id
            sourceID = job.sourceId
            provider = job.provider
            destination = MobileApplicationPolicy.jobIdentity(job.url)
        }
    }

    /// A partial refresh cannot retire an earlier match from a failed source.
    /// Keep only that source's unverified rows from the same submitted search.
    private func retainedJobs(captured: DiscoveryQuery, page: DiscoveryPage) -> [DiscoveryJob] {
        guard lastQuery == captured, page.status == "partial" else { return [] }
        let current = Set(page.jobs.filter { !$0.stale }.map(PostingIdentity.init))
        return jobs.compactMap { job in
            guard let source = page.sources.first(where: { $0.id == job.sourceId && $0.provider == job.provider }),
                  ["stale", "unavailable"].contains(source.status) || source.error != nil || source.limited else { return nil }
            if ["fresh", "cached"].contains(source.status), current.contains(PostingIdentity(job)) { return nil }
            var retained = job
            retained.stale = true
            return retained
        }
    }
    /// A later page can weaken a board that supplied a first-page row. Keep
    /// the row's original evidence until a current observation replaces it.
    private func mergedJobs(existing: [DiscoveryJob], page: DiscoveryPage) -> [DiscoveryJob] {
        let weakenedSources = page.sources.filter { ["stale", "unavailable"].contains($0.status) }
        func weakened(_ job: DiscoveryJob) -> Bool {
            weakenedSources.contains { $0.id == job.sourceId && $0.provider == job.provider }
        }
        let repeatedStale = Set(page.jobs.filter(\.stale).map(PostingIdentity.init))
        var ids = Set<String>()
        var merged = existing.filter { ids.insert($0.id).inserted }.map { job in
            guard !job.stale, weakened(job) || repeatedStale.contains(PostingIdentity(job)) else { return job }
            var retained = job
            retained.stale = true
            return retained
        }
        var indices = Dictionary(uniqueKeysWithValues: merged.enumerated().map { ($0.element.id, $0.offset) })
        for job in page.jobs {
            var added = job
            if weakened(job) { added.stale = true }
            if let index = indices[job.id] {
                if merged[index].stale, !added.stale, PostingIdentity(merged[index]) == PostingIdentity(added) {
                    merged[index] = added
                }
            } else {
                indices[job.id] = merged.count
                merged.append(added)
            }
        }
        return merged
    }
    private func execute(captured: DiscoveryQuery, more: Bool, ignoreDraftEdits: Bool) async {
        guard !Task.isCancelled else { return }
        if let retryAfter, retryAfter > Date() { return }
        if let issue = captured.validationError { error = issue; return }
        if !more { searchSessionID = UUID() }
        if !more && !ignoreDraftEdits {
            searchAdSessionID = UUID()
            impressedSearchAdSessionID = nil
        }
        searchRevision = UUID()
        let cursor = more ? page?.nextCursor : nil, ticket = UUID()
        requestID = ticket; isSearching = true; error = nil; retryAfter = nil; submittedSearchFailed = false
        if !more { submittedQuery = captured }
        let outgoing = DiscoveryPolicy.serviceQuery(captured)
        let task = Task { try await service.search(outgoing, cursor: cursor) }
        requestTask = task
        do {
            let result = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard requestID == ticket else { return }
            try Task.checkCancellation()
            try DiscoveryPolicy.validate(result)
            if result.status == "partial", !Set(outgoing.sources).isSubset(of: Set(result.sources.map(\.id))) {
                throw DiscoveryFailure(message: "The search response was incomplete. Previous results are still available.")
            }
            if !ignoreDraftEdits && query != captured {
                isSearching = false; requestID = nil; requestTask = nil
                error = "Your search changed. Search again to use the current fields; previous results are kept."; return
            }
            if result.status == "unavailable" && result.jobs.isEmpty && !jobs.isEmpty {
                restoredResults = true; needsNewSearch = true
                submittedQuery = captured; submittedSearchFailed = true
                isSearching = false; requestID = nil; requestTask = nil
                error = "The selected boards could not be checked. Previous results are kept; start a new search when the service is available."
                return
            }
            let retained = more ? jobs : retainedJobs(captured: captured, page: result)
            var merged = mergedJobs(existing: retained, page: result)
            let returned = Set(result.jobs.map(PostingIdentity.init))
            let accepted = Dictionary(uniqueKeysWithValues: merged.map { (PostingIdentity($0), $0) })
            if !more, !retained.isEmpty {
                merged = result.jobs.compactMap { accepted[PostingIdentity($0)] }
                    + merged.filter { !returned.contains(PostingIdentity($0)) }
            }
            guard merged.count <= DiscoveryPolicy.maximumStoredJobs else { throw DiscoveryFailure(message: "This search reached its result limit. Narrow the role or location and search again.") }
            // A successful later page does not verify rows retained from an earlier outage.
            // Keep retry and complete-search guards aligned with the visible evidence.
            let retainedIdentities = Set(retained.map(PostingIdentity.init))
            let keepsEarlierRows = merged.contains { $0.stale && retainedIdentities.contains(PostingIdentity($0)) }
            // The public/UI job ID stays unique. An incompatible observation with
            // that same ID must not appear in the cached page or verify the older row.
            let admitted = result.jobs.filter { accepted[PostingIdentity($0)] != nil }
            let droppedObservation = admitted.count != result.jobs.count
            let displayedPage = droppedObservation || (result.status == "complete" && keepsEarlierRows)
                ? DiscoveryPage(ok: result.ok, version: result.version, generatedAt: result.generatedAt,
                    status: result.status == "complete" ? "partial" : result.status,
                    jobs: admitted, sources: result.sources, nextCursor: result.nextCursor,
                    totalMatches: result.totalMatches, limited: result.limited || droppedObservation, notice: result.notice)
                : result
            let previousHistory = searchHistory
            let familiarity = DiscoveryHistoryPolicy.evaluate(history: searchHistory, query: captured, page: displayedPage, jobs: merged,
                now: Int64(Date().timeIntervalSince1970 * 1_000), previous: more ? searchNewResult : nil)
            jobs = merged; page = displayedPage; lastQuery = captured; restoredResults = false; needsNewSearch = false
            if !more { showNewOnly = false }
            if let result = familiarity.result {
                searchHistory = familiarity.history; searchNewResult = result; lastSearchSourceIds = familiarity.sources
            } else { searchNewResult = nil; lastSearchSourceIds = nil }
            if !hasSearchComparison { showNewOnly = false }
            isSearching = false; requestID = nil; requestTask = nil
            if !persist() {
                // A failed local save cannot publish a result as saved history.
                searchHistory = previousHistory; searchNewResult = nil; lastSearchSourceIds = nil; showNewOnly = false
            }
        } catch {
            guard requestID == ticket else { return }
            submittedSearchFailed = !more
            isSearching = false; requestID = nil; requestTask = nil
            if let failure = error as? DiscoveryFailure {
                self.error = failure.message; retryAfter = failure.retryAfter
                if more && cursor != nil && failure.statusCode == 409 {
                    self.error = "These results changed while you were browsing. Start a new search; the previous results are still here."
                    page?.nextCursor = nil
                    restoredResults = page != nil; needsNewSearch = true
                    submittedQuery = captured; submittedSearchFailed = true
                    persist()
                }
            }
            else if error is CancellationError || (error as? URLError)?.code == .cancelled {
                self.error = "Search stopped. Previous results are kept."
            } else { self.error = "Search could not finish. Check your connection and try again; previous results are kept." }
        }
    }
    @discardableResult private func persist() -> Bool {
        guard storageReadable, !restoring else { return false }
        if hiddenLegacySearch != nil { return false }
        guard query.validationError == nil else {
            storageNotice = "These search fields exceed the supported limits. Earlier saved search data is kept."; return false
        }
        do {
            let saved = DiscoverySavedState(query: query, lastQuery: lastQuery, page: page, jobs: jobs,
                searchHistory: searchHistory, newResult: searchNewResult, lastSearchSourceIds: lastSearchSourceIds)
            let data = try JSONEncoder().encode(saved)
            try Self.validateBackup(data); try write(data)
            storageNotice = nil; return true
        } catch { storageNotice = "These search results are available now, but could not be saved on this phone."; return false }
    }
    private func write(_ bytes: Data) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try bytes.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try bytes.write(to: file, options: .atomic)
        #endif
    }
}
