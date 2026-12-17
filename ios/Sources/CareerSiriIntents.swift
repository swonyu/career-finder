import AppIntents
import Foundation

struct CareerAutomationResult: Equatable {
    let count: Int
    let message: String
}

enum CareerAutomationFailure: LocalizedError {
    case emptyRole, invalidQuery(String), incompleteSearch(Int), noSavedSearch, chooseWatch, checkInProgress, unreadableWatch, incompleteWatch
    case watchedSearchRateLimited(Date)

    var errorDescription: String? {
        switch self {
        case .emptyRole: return "Enter a job title or skill to search."
        case .invalidQuery(let issue): return issue
        case .incompleteSearch: return "Search incomplete. A complete total is unavailable."
        case .noSavedSearch: return "No watched search is saved for the current workspace."
        case .chooseWatch: return "Open job alerts and choose a search to check."
        case .checkInProgress: return "A watched-search check is already running. Try again when it finishes."
        case .unreadableWatch: return "The saved watched search cannot be read. Its data was preserved."
        case .incompleteWatch: return "The watched search could not be checked completely. Its baseline was not changed."
        case .watchedSearchRateLimited: return DiscoveryFailure.searchBusyMessage
        }
    }

    func localizedMessage(locale: Locale) -> String {
        let copy = NativeCopy(locale: locale)
        if case .incompleteSearch(let count) = self {
            return copy.format("Search incomplete. {0} jobs matched so far, but a complete total is unavailable.", [String(count)])
        }
        if case .watchedSearchRateLimited(let deadline) = self {
            let when = Calendar.current.isDateInToday(deadline) ? copy.time(deadline) : copy.date(deadline, includeTime: true)
            return copy.format("Try again after {0}.", [when])
        }
        return copy(localizedDescription)
    }
}

struct CareerIntentLocalizedFailure: LocalizedError, CustomLocalizedStringResourceConvertible {
    let message: String
    let locale: Locale
    var errorDescription: String? { message }
    var localizedStringResource: LocalizedStringResource {
        LocalizedStringResource(String.LocalizationValue(message), locale: locale)
    }
}

@MainActor
enum CareerAutomationSearch {
    static func run(role: String, city: String?, service: any CareerDiscoveryServing) async throws -> CareerAutomationResult {
        let role = role.trimmingCharacters(in: .whitespacesAndNewlines)
        let city = city?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let query = DiscoveryQuery(keywords: role, location: city)
        guard !role.isEmpty else { throw CareerAutomationFailure.emptyRole }
        if let issue = query.validationError { throw CareerAutomationFailure.invalidQuery(issue) }
        let page = try await service.search(DiscoveryPolicy.serviceQuery(query), cursor: nil)
        try DiscoveryPolicy.validate(page)
        let copy = NativeCopy(locale: locale)
        guard page.status == "complete", !page.limited,
              page.sources.allSatisfy({ ["fresh", "cached"].contains($0.status) && !$0.limited && $0.error == nil }) else {
            throw CareerAutomationFailure.incompleteSearch(page.totalMatches)
        }
        let message = copy.format("Search complete. {0} jobs matched.", [String(page.totalMatches)])
        return CareerAutomationResult(count: page.totalMatches, message: message)
    }

    static var locale: Locale {
        NativeLanguage(rawValue: UserDefaults.standard.string(forKey: NativeLanguage.storageKey) ?? "system")?.locale
            ?? .current
    }
}

// Discovery is extracted at build time. While employer boards are paused, hide all
// three actions and keep their original parameters and rights checks for legacy callers.
struct SearchJobsIntent: AppIntent {
    static let isDiscoverable = false
    static let title: LocalizedStringResource = "Search jobs"
    static let description = IntentDescription("Search public employer postings for a job title and optional city.")
    @Parameter(title: "Job title or skill") var role: String
    @Parameter(title: "City", requestValueDialog: "Which city should I search?") var city: String?
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        if CareerDiscoveryStore.publicEmployerBoardSearchUnavailable { throw CareerAutomationSearch.rightsUnavailable }
        do {
            let result = try await CareerAutomationSearch.run(
                role: role, city: city, service: CareerAppEnvironment.discoveryServiceForIntent())
            return .result(value: result.count, dialog: IntentDialog(stringLiteral: result.message))
        } catch {
            let message = (error as? CareerAutomationFailure)?.localizedMessage(locale: CareerAutomationSearch.locale)
                ?? CareerAutomationSearch.localeCopy(error.localizedDescription)
            throw CareerIntentLocalizedFailure(message: message, locale: CareerAutomationSearch.locale)
        }
    }
}

@available(iOS 27.0, *)
@AppIntent(schema: .system.searchInApp)
struct SearchInCareerFinderIntent: ShowInAppSearchResultsIntent, TargetContentProvidingIntent {
    static let isDiscoverable = false
    static var searchScopes: [StringSearchScope] = [.general]
    var criteria: StringSearchCriteria

    func validatedQuery() throws -> DiscoveryQuery {
        let term = criteria.term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { throw CareerAutomationFailure.emptyRole }
        let query = DiscoveryQuery(keywords: term)
        if let issue = query.validationError { throw CareerAutomationFailure.invalidQuery(issue) }
        return query
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        if CareerDiscoveryStore.publicEmployerBoardSearchUnavailable { throw CareerAutomationSearch.rightsUnavailable }
        do { _ = try validatedQuery() }
        catch {
            let locale = CareerAutomationSearch.locale
            let message = (error as? CareerAutomationFailure)?.localizedMessage(locale: locale) ?? error.localizedDescription
            throw CareerIntentLocalizedFailure(message: message, locale: locale)
        }
        return .result()
    }
}

struct CheckWatchedSearchIntent: AppIntent {
    static let isDiscoverable = false
    static let title: LocalizedStringResource = "Check watched search now"
    static let description = IntentDescription("Check the saved watched search now and report newly found jobs.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        if CareerDiscoveryStore.publicEmployerBoardSearchUnavailable { throw CareerAutomationSearch.rightsUnavailable }
        switch await CareerSearchAlerts.shared.checkNow() {
        case .noSavedSearch:
            throw CareerIntentLocalizedFailure(message: CareerAutomationFailure.noSavedSearch.localizedMessage(locale: CareerAutomationSearch.locale),
                                                locale: CareerAutomationSearch.locale)
        case .chooseWatch:
            throw CareerIntentLocalizedFailure(message: CareerAutomationFailure.chooseWatch.localizedMessage(locale: CareerAutomationSearch.locale),
                                                locale: CareerAutomationSearch.locale)
        case .busy:
            throw CareerIntentLocalizedFailure(message: CareerAutomationFailure.checkInProgress.localizedMessage(locale: CareerAutomationSearch.locale),
                                                locale: CareerAutomationSearch.locale)
        case .unreadable:
            throw CareerIntentLocalizedFailure(message: CareerAutomationFailure.unreadableWatch.localizedMessage(locale: CareerAutomationSearch.locale),
                                                locale: CareerAutomationSearch.locale)
        case .incomplete:
            throw CareerIntentLocalizedFailure(message: CareerAutomationFailure.incompleteWatch.localizedMessage(locale: CareerAutomationSearch.locale),
                                                locale: CareerAutomationSearch.locale)
        case .rateLimited(let deadline):
            let locale = CareerAutomationSearch.locale
            throw CareerIntentLocalizedFailure(message: CareerAutomationFailure.watchedSearchRateLimited(deadline).localizedMessage(locale: locale),
                                                locale: locale)
        case .complete(let count, let titles, let earlierPendingCount):
            let copy = NativeCopy(locale: CareerAutomationSearch.locale)
            let message: String
            if earlierPendingCount > 0 {
                message = copy.format("{0} new jobs found. {1} earlier jobs are still awaiting their scheduled notification.",
                                      [String(count), String(earlierPendingCount)])
            } else if count == 0 {
                message = copy("No new matches in the latest complete check.")
            } else {
                let names = titles.prefix(3).joined(separator: ", ")
                message = copy.format("{0} new jobs found: {1}", [String(count), names])
            }
            return .result(value: count, dialog: IntentDialog(stringLiteral: message))
        }
    }
}

struct AnalyzeJobPostingIntent: AppIntent {
    static let title: LocalizedStringResource = "Analyze job posting"
    static let description = IntentDescription("Use on-device AI when available to select useful verbatim excerpts from pasted job-posting text.")
    @Parameter(title: "Job posting text") var postingText: String
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let copy = NativeCopy(locale: CareerAutomationSearch.locale)
        let analysis = await JobPostingAnalysis.analyze(
            .init(title: "", employer: "", description: postingText), locale: CareerAutomationSearch.locale)
        guard !analysis.excerpts.isEmpty else {
            let locale = CareerAutomationSearch.locale
            throw CareerIntentLocalizedFailure(message: NativeCopy(locale: locale)("Paste some job-posting text to analyze."), locale: locale)
        }
        let output = analysis.excerpts.joined(separator: "\n")
        let message = copy.format(analysis.usedModel ? "On-device AI selected these posting excerpts: {0}"
            : "Useful posting excerpts: {0}", [output])
        return .result(value: output, dialog: IntentDialog(stringLiteral: message))
    }
}

extension CareerAutomationSearch {
    static func localeCopy(_ text: String) -> String { NativeCopy(locale: locale)(text) }
    static var rightsUnavailable: CareerIntentLocalizedFailure {
        let locale = Self.locale
        return CareerIntentLocalizedFailure(message: NativeCopy(locale: locale)(
            "In-app employer-board search is unavailable while source display rights are reviewed."), locale: locale)
    }
}

struct CareerFinderShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AnalyzeJobPostingIntent(),
            phrases: [
                "Analyze a job posting with \(.applicationName)",
                "حلل إعلان وظيفة باستخدام \(.applicationName)"
            ],
            shortTitle: "Analyze posting",
            systemImageName: "text.magnifyingglass"
        )
        AppShortcut(
            intent: CountDueFollowUpsIntent(),
            phrases: [
                "Count due follow-ups with \(.applicationName)",
                "احسب المتابعات المستحقة باستخدام \(.applicationName)"
            ],
            shortTitle: "Due follow-ups",
            systemImageName: "calendar.badge.clock"
        )
        AppShortcut(
            intent: EnableFollowUpRemindersIntent(),
            phrases: [
                "Turn on follow-up reminders with \(.applicationName)",
                "فعّل تذكيرات متابعة الوظائف باستخدام \(.applicationName)"
            ],
            shortTitle: "Follow-up reminders",
            systemImageName: "bell.badge"
        )
        AppShortcut(
            intent: ReviewSelectedApplicationsIntent(),
            phrases: [
                "Prepare my selected applications with \(.applicationName)",
                "جهّز طلبات الوظائف المحددة باستخدام \(.applicationName)"
            ],
            shortTitle: "Review applications",
            systemImageName: "checklist"
        )
    }
}
