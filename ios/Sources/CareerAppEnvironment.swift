import Foundation
#if os(iOS)
import SwiftUI
#endif

/// Ordinary builds use local storage and the configured HTTPS service.
/// Debug UI acceptance uses a UUID-scoped simulator folder and offline dependencies.
@MainActor
enum CareerAppEnvironment {
    private static var acceptanceRoot: URL? {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-career-ui-acceptance"),
              let raw = ProcessInfo.processInfo.environment["CAREER_UI_TEST_ID"], let id = UUID(uuidString: raw) else { return nil }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CareerFinderUIAcceptance", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
        #else
        return nil
        #endif
    }
    static var isUIAcceptance: Bool { acceptanceRoot != nil }
    #if os(iOS)
    static var isAdMobUIAcceptance: Bool {
        #if DEBUG
        isUIAcceptance && ProcessInfo.processInfo.environment["CAREER_UI_ADMOB_TEST_BANNER"] == "1"
        #else
        false
        #endif
    }
    #endif

    #if os(iOS)
    static let searchAdLedger = SearchAdImpressionLedger(key: SearchAdImpressionLedger.storageKey
        + (acceptanceRoot.map { "." + $0.lastPathComponent } ?? ""))

    /// The isolated offline fixture exercises placement without an ad call,
    /// an external URL, or a tracking identifier. Production inventory comes
    /// from SearchAdMobProvider only after UMP permits requests.
    static func searchAdCandidate() -> SearchAdCandidate? {
        #if DEBUG
        guard isUIAcceptance, ProcessInfo.processInfo.environment["CAREER_UI_SYNTHETIC_SEARCH_AD"] == "1" else { return nil }
        let actions = SyntheticSearchAdActions()
        return SearchAdCandidate(render: { impression in
            AnyView(SyntheticSearchAdCreative(actions: actions, onImpression: impression))
        }, report: {
            actions.sequence.append("reported")
            recordSyntheticSearchAdAction("reported")
        })
        #else
        return nil
        #endif
    }

    #if DEBUG
    fileprivate static func recordSyntheticSearchAdAction(_ action: String) {
        guard let root = acceptanceRoot else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? Data((action + "\n").utf8).write(to: root.appendingPathComponent("search-ad-action.txt"), options: .atomic)
    }
    #endif
    #endif

    #if DEBUG
    static func recordAcceptedExternalURL(_ url: URL) {
        guard let root = acceptanceRoot else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("external-link.txt")
        let existing = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        try? Data((existing + url.absoluteString + "\n").utf8).write(to: file, options: .atomic)
    }
    #endif

    #if DEBUG
    private static var currentSearchFixtures: [URL: AcceptanceCurrentSearchApply] = [:]
    private static func currentSearchFixture(_ root: URL) -> AcceptanceCurrentSearchApply {
        if let existing = currentSearchFixtures[root] { return existing }
        let fixture = AcceptanceCurrentSearchApply(mode: ProcessInfo.processInfo.environment["CAREER_UI_CURRENT_SEARCH_APPLY"] ?? "full")
        currentSearchFixtures[root] = fixture
        return fixture
    }
    enum BrowserLifecycleEvent: String {
        case bindingUpdate = "binding_update"
        case presenterDidAppear = "presenter_did_appear"
        case detachedBrowserObserved = "detached_browser_observed"
        case presentRequested = "present_requested"
        case presentCompleted = "present_completed"
        case delegateDidFinish = "delegate_did_finish"
        case presentationDidDismiss = "presentation_did_dismiss"
        case reportDismissalEntered = "report_dismissal_entered"
        case reportDismissalApplied = "report_dismissal_applied"
        case bindingAssignedFalse = "binding_assigned_false"
        case dismantleEntered = "dismantle_entered"
        case teardownDismissRequested = "teardown_dismiss_requested"
        case teardownDismissCompleted = "teardown_dismiss_completed"
        case dismantleFinished = "dismantle_finished"
        case capacityReached = "capacity_reached"
    }
    enum BrowserLifecycleFlag: String {
        case requestedPresentation, hasTrackedBrowser, hasObservedController, matchesTrackedBrowser
        case dismissalReported, dismantled, hasDismissCallback, presenterInWindow
        case presenterIsBeingPresented, presenterIsBeingDismissed, presentedControllerIsObserved
        case observedHasPresenter, observedIsBeingPresented, observedIsBeingDismissed, observedViewInWindow
        case bindingPresented, capacityReached
    }
    private static var browserLifecycleLoggingStopped = false

    /// The existing UUID-scoped acceptance root is the only destination. The
    /// payload has fixed event/flag names, uptime and booleans; no user text.
    /// Failure or capacity exhaustion must never change a presentation action.
    static func recordBrowserLifecycle(_ event: BrowserLifecycleEvent, flags: [BrowserLifecycleFlag: Bool]) {
        guard !browserLifecycleLoggingStopped, let root = acceptanceRoot else { return }
        let observedAt = ProcessInfo.processInfo.systemUptime
        let maximumBytes: UInt64 = 64 * 1024
        func encoded(_ event: BrowserLifecycleEvent, _ flags: [BrowserLifecycleFlag: Bool], uptime: TimeInterval) throws -> Data {
            let state = Dictionary(uniqueKeysWithValues: flags.map { ($0.key.rawValue, $0.value) })
            var bytes = try JSONSerialization.data(withJSONObject: [
                "event": event.rawValue, "uptime": uptime, "flags": state
            ], options: [.sortedKeys])
            bytes.append(0x0A)
            return bytes
        }
        do {
            let file = root.appendingPathComponent("browser-lifecycle.jsonl")
            let manager = FileManager.default
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            if !manager.fileExists(atPath: file.path) {
                guard manager.createFile(atPath: file.path, contents: Data(), attributes: [.posixPermissions: 0o600]) else {
                    browserLifecycleLoggingStopped = true; return
                }
            }
            let attributes = try manager.attributesOfItem(atPath: file.path)
            guard let kind = attributes[.type] as? FileAttributeType, kind == .typeRegular else {
                browserLifecycleLoggingStopped = true; return
            }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            guard size <= maximumBytes else { browserLifecycleLoggingStopped = true; return }
            let bytes = try encoded(event, flags, uptime: observedAt)
            // Reserve room for a fixed marker so a capped trace is explicit.
            if size + UInt64(bytes.count) > maximumBytes - 512 {
                let marker = try encoded(.capacityReached, [.capacityReached: true], uptime: ProcessInfo.processInfo.systemUptime)
                if size + UInt64(marker.count) <= maximumBytes { try handle.write(contentsOf: marker) }
                browserLifecycleLoggingStopped = true
                return
            }
            try handle.write(contentsOf: bytes)
        } catch {
            browserLifecycleLoggingStopped = true
        }
    }

    enum OpportunityFocusEvent: String {
        case editorAppeared = "editor_appeared"
        case focusBindingChanged = "focus_binding_changed"
        case textEditingBegan = "text_editing_began"
        case textEditingEnded = "text_editing_ended"
        case keyboardWillShow = "keyboard_will_show"
        case keyboardDidShow = "keyboard_did_show"
        case keyboardWillHide = "keyboard_will_hide"
        case keyboardDidHide = "keyboard_did_hide"
        case doneActionEntered = "done_action_entered"
        case editorDisappeared = "editor_disappeared"
        case capacityReached = "capacity_reached"
    }
    enum OpportunityFocusField: String {
        case none, url, title, company, location, unknown
        init(binding: String?) {
            switch binding {
            case nil: self = .none
            case "url": self = .url
            case "title": self = .title
            case "company": self = .company
            case "location": self = .location
            default: self = .unknown
            }
        }
        init(nativeIdentifier: String?) {
            switch nativeIdentifier {
            case "opportunity.url": self = .url
            case "opportunity.title": self = .title
            case "opportunity.company": self = .company
            case "opportunity.location": self = .location
            default: self = .unknown
            }
        }
    }
    enum OpportunityFocusFlag: String {
        case bindingNone, bindingURL, bindingTitle, bindingCompany, bindingLocation, bindingUnknown
        case busy, sceneActive, hasNativeField, nativeIsFirstResponder, nativeHasWindow
        case nativeEnabled, nativeUserInteractionEnabled, nativeIdentifierKnown, capacityReached
    }
    enum ProfileFocusEvent: String {
        case rowAppeared = "profile_city_row_appeared"
        case rowDisappeared = "profile_city_row_disappeared"
        case bindingChanged = "profile_focus_changed"
        case occupiedChanged = "profile_occupied_changed"
        case editingBegan = "profile_editing_began"
        case editingEnded = "profile_editing_ended"
        case keyboardWillShow = "profile_keyboard_will_show"
        case keyboardDidShow = "profile_keyboard_did_show"
        case keyboardWillHide = "profile_keyboard_will_hide"
        case keyboardDidHide = "profile_keyboard_did_hide"
    }
    static let observesProfileFocus = isUIAcceptance && ProcessInfo.processInfo.arguments.contains("-career-observe-profile-city")

    static func recordProfileFocus(_ event: ProfileFocusEvent, binding: String?, occupied: Bool,
                                   sceneActive: Bool, nativeCity: Bool = false,
                                   nativeHasIdentifier: Bool = false, nativeFirstResponder: Bool = false) {
        guard observesProfileFocus else { return }
        let field = binding.map { $0 == "city" ? "city" : "other" } ?? "none"
        appendFocusRecord(event.rawValue, field: field, flags: [
            "occupied": occupied, "sceneActive": sceneActive, "nativeCity": nativeCity,
            "nativeHasIdentifier": nativeHasIdentifier, "nativeFirstResponder": nativeFirstResponder
        ])
    }
    private static var focusLoggingStopped = false

    /// Passive, bounded observations for the existing UUID-scoped offline UI
    /// fixture only. No text/value, notification userInfo or raw identifier is
    /// serialized. Diagnostics failure never changes focus or an editor action.
    static func recordOpportunityFocus(_ event: OpportunityFocusEvent, field: OpportunityFocusField,
                                       flags: [OpportunityFocusFlag: Bool]) {
        appendFocusRecord(event.rawValue, field: field.rawValue,
                          flags: Dictionary(uniqueKeysWithValues: flags.map { ($0.key.rawValue, $0.value) }))
    }

    private static func appendFocusRecord(_ event: String, field: String, flags: [String: Bool]) {
        guard !focusLoggingStopped, let root = acceptanceRoot else { return }
        let observedAt = ProcessInfo.processInfo.systemUptime
        guard observedAt.isFinite, observedAt >= 0 else { focusLoggingStopped = true; return }
        let maximumBytes: UInt64 = 64 * 1024
        func encoded(_ event: String, field: String, flags: [String: Bool]) throws -> Data {
            var bytes = try JSONSerialization.data(withJSONObject: [
                "event": event, "field": field, "uptime": observedAt, "flags": flags
            ], options: [.sortedKeys])
            bytes.append(0x0A)
            return bytes
        }
        do {
            let file = root.appendingPathComponent("focus-lifecycle.jsonl")
            let manager = FileManager.default
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            if !manager.fileExists(atPath: file.path) {
                guard manager.createFile(atPath: file.path, contents: Data(), attributes: [.posixPermissions: 0o600]) else {
                    focusLoggingStopped = true; return
                }
            }
            let attributes = try manager.attributesOfItem(atPath: file.path)
            guard let kind = attributes[.type] as? FileAttributeType, kind == .typeRegular else {
                focusLoggingStopped = true; return
            }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            guard size <= maximumBytes else { focusLoggingStopped = true; return }
            let bytes = try encoded(event, field: field, flags: flags)
            if size + UInt64(bytes.count) > maximumBytes - 512 {
                let marker = try encoded("capacity_reached", field: "none", flags: ["capacityReached": true])
                if size + UInt64(marker.count) <= maximumBytes { try handle.write(contentsOf: marker) }
                focusLoggingStopped = true
                return
            }
            try handle.write(contentsOf: bytes)
        } catch {
            focusLoggingStopped = true
        }
    }
    #endif
    static let career = makeCareerStore()
    static let applications = makeApplicationsStore()

    static func makeCareerStore() -> NativeCareerStore {
        NativeCareerStore(storageURL: acceptanceRoot?.appendingPathComponent("planning.json"))
    }

    static func discoveryServiceForIntent() -> any CareerDiscoveryServing {
        #if DEBUG
        if let root = acceptanceRoot {
            if let raw = ProcessInfo.processInfo.environment["CAREER_UI_DISCOVERY_SEQUENCE"],
               let sequence = AcceptanceDiscoveryHistory.Sequence(rawValue: raw) {
                return AcceptanceDiscoveryHistory(root: root, sequence: sequence)
            }
            return AcceptanceDiscovery()
        }
        #endif
        return CareerDiscoveryClient()
    }

    static func makeApplicationsStore() -> NativeApplicationsStore {
        #if DEBUG
        if let root = acceptanceRoot {
            if ProcessInfo.processInfo.environment["CAREER_UI_CURRENT_SEARCH_APPLY"] != nil {
                let fixture = currentSearchFixture(root)
                do { return try fixture.makeApplicationsStore(folder: root.appendingPathComponent("applications", isDirectory: true)) }
                catch { preconditionFailure("The isolated current-search fixture could not be prepared.") }
            }
            if ["two-openings", "same-city", "closed-filter", "organization"].contains(ProcessInfo.processInfo.environment["CAREER_UI_SAVED_COMPARISON"] ?? "") {
                let folder = root.appendingPathComponent("applications", isDirectory: true)
                let service = AcceptanceSavedComparison(root: root)
                do { try service.seedIfAbsent(folder: folder) }
                catch { preconditionFailure("The isolated Saved-comparison fixture could not be prepared.") }
                return NativeApplicationsStore(folder: folder, credentials: AcceptanceCredentials(),
                    clientFactory: { _, _ in service })
            }
            if let history = ProcessInfo.processInfo.environment["CAREER_UI_APPLICATION_HISTORY"],
               ["cv-details", "cv-details-offline"].contains(history) {
                let folder = root.appendingPathComponent("applications", isDirectory: true)
                let service = AcceptanceApplicationHistory(root: root, offline: history == "cv-details-offline")
                do { try service.seedIfAbsent(folder: folder) }
                catch { preconditionFailure("The isolated CV-history fixture could not be prepared.") }
                return NativeApplicationsStore(folder: folder, credentials: AcceptanceCredentials(connected: true),
                    clientFactory: { _, _ in service })
            }
            if let availability = ProcessInfo.processInfo.environment["CAREER_UI_APPLICATION_AVAILABILITY"],
               ["disabled", "unverified", "enabled"].contains(availability) {
                let folder = root.appendingPathComponent("applications", isDirectory: true)
                do {
                    return try makeAvailabilityAcceptanceStore(folder: folder, liveEnabled: availability == "unverified" ? nil : availability == "enabled",
                        includeOrphanRecord: ProcessInfo.processInfo.environment["CAREER_UI_ORPHAN_RECORD"] == "1",
                        includeConnectedBookmark: ProcessInfo.processInfo.environment["CAREER_UI_CONNECTED_BOOKMARK"] == "1",
                        includeLinkedInSuggestion: ProcessInfo.processInfo.environment["CAREER_UI_LINKEDIN_SUGGESTION"] == "1")
                } catch { preconditionFailure("The isolated availability fixture could not be prepared.") }
            }
            if let city = ProcessInfo.processInfo.environment["CAREER_UI_SAVED_SAUDI_CITY"],
               ["Riyadh", "الرياض"].contains(city) {
                let folder = root.appendingPathComponent("applications", isDirectory: true)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let path = folder.appendingPathComponent("phone-draft.json")
                    if !FileManager.default.fileExists(atPath: path.path) {
                        var state = PhoneApplicationState()
                        state.profile.city = city
                        state.profile.country = "SA"
                        if ProcessInfo.processInfo.environment["CAREER_UI_SAVED_CV_SEARCH"] == "1" {
                            state.profile.firstName = "Example"
                            state.profile.email = "example@example.invalid"
                            state.profile.headline = "Software Engineer | Quality Assurance"
                            state.profile.targetRoles = city == "الرياض" ? "مهندس برمجيات" : ""
                            if ProcessInfo.processInfo.environment["CAREER_UI_PROFILE_COMPARISON"] == "1" {
                                state.profile.skills = "Swift, أتمتة الاختبارات، SQL"
                            }
                            try state.profile.selectResume(AcceptanceCVPDF.onePage, filename: "Example CV.pdf")
                            if ProcessInfo.processInfo.environment["CAREER_UI_SAUDI_METADATA_ROWS"] != nil {
                                state.searchCV = PhoneSearchCV(filename: "Example CV.pdf", bytes: AcceptanceCVPDF.onePage,
                                    profile: state.profile, isPartial: false)
                            }
                        }
                        do { try JSONEncoder().encode(state).write(to: path, options: .withoutOverwriting) }
                        catch let error as CocoaError where error.code == .fileWriteFileExists { }
                    }
                } catch { preconditionFailure("The isolated Saudi saved-city fixture could not be prepared.") }
            }
            if ProcessInfo.processInfo.environment["CAREER_UI_CV_LEGACY_REOPEN"] == "1" {
                let path = root.appendingPathComponent("applications/phone-draft.json")
                do {
                    var state = try JSONDecoder().decode(PhoneApplicationState.self, from: Data(contentsOf: path))
                    guard state.profile.resumeData != nil, state.profile.resumeSHA256 != nil else {
                        preconditionFailure("The isolated legacy CV fixture needs an existing local PDF.")
                    }
                    state.profile.cvAutofillMarker = nil
                    try JSONEncoder().encode(state).write(to: path, options: .atomic)
                } catch { preconditionFailure("The isolated legacy CV fixture could not be prepared.") }
            }
            if ProcessInfo.processInfo.environment["CAREER_UI_CV_QUERY_LEGACY_REOPEN"] == "1" {
                let path = root.appendingPathComponent("applications/phone-draft.json")
                do {
                    var value = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! [String: Any]
                    guard var saved = value["searchCV"] as? [String: Any] else {
                        preconditionFailure("The isolated legacy query fixture needs an existing search CV.")
                    }
                    saved.removeValue(forKey: "queryPrivacyRevision")
                    saved["targetRoles"] = "Accountant Ada Example"
                    saved["headline"] = "Accountant Ada Example"
                    value["searchCV"] = saved
                    try JSONSerialization.data(withJSONObject: value).write(to: path, options: .atomic)
                } catch { preconditionFailure("The isolated legacy query fixture could not be prepared.") }
            }
            return NativeApplicationsStore(folder: root.appendingPathComponent("applications", isDirectory: true),
                credentials: AcceptanceCredentials(), clientFactory: { _, _ in
                    throw MobileApplicationError(message: "UI acceptance is offline. No application connection was made.")
                })
        }
        #endif
        return NativeApplicationsStore()
    }
    #if DEBUG
    /// Seed a new isolated fixture once. Relaunch must exercise the saved draft,
    /// including the store's normal fail-closed handling of unreadable files.
    static func makeAvailabilityAcceptanceStore(folder: URL, liveEnabled: Bool?, includeOrphanRecord: Bool = false,
                                                includeConnectedBookmark: Bool = false,
                                                includeLinkedInSuggestion: Bool = false) throws -> NativeApplicationsStore {
        let service = AcceptanceApplicationAvailability(liveEnabled: liveEnabled, includeConnectedBookmark: includeConnectedBookmark,
                                                        includeLinkedInSuggestion: includeLinkedInSuggestion)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("phone-draft.json")
        if !FileManager.default.fileExists(atPath: path.path) {
            var state = PhoneApplicationState()
            state.connect(address: service.origin.absoluteString, workspace: service.workspaceID,
                          account: "offline-acceptance", server: try ApplicationServerProfile(service.profile))
            if includeOrphanRecord {
                let job: [String: ApplicationValue] = ["url": .string("https://jobs.example.com/retained-record"),
                    "title": .string("Record without a bookmark"), "company": .string("Synthetic employer")]
                var record = PhoneOpportunityRecord(scope: PhoneRecordScope(), job: PhoneRecordJob(job))
                record.stage = .applied; record.appliedElsewhere = true; record.note = "My private retained note"
                if ProcessInfo.processInfo.environment["CAREER_UI_DUE_FOLLOWUP"] == "today" {
                    record.followUpOn = PhoneRecordDay.string(Date())
                }
                state.applicationRecords = [record]
            }
            do {
                // Exclusive creation also protects an existing file that appeared
                // after the check. Foundation forbids combining this with .atomic.
                try JSONEncoder().encode(state).write(to: path, options: .withoutOverwriting)
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                // Another initializer owns the existing bytes; the store reads them.
            }
        }
        return NativeApplicationsStore(folder: folder, credentials: AcceptanceCredentials(connected: true),
            clientFactory: { _, _ in service })
    }
    #endif
    static func makeDiscoveryStore() -> CareerDiscoveryStore {
        #if DEBUG
        if let root = acceptanceRoot {
            if ProcessInfo.processInfo.environment["CAREER_UI_CURRENT_SEARCH_APPLY"] != nil {
                return CareerDiscoveryStore(file: root.appendingPathComponent("discovery.json"), service: currentSearchFixture(root))
            }
            if let raw = ProcessInfo.processInfo.environment["CAREER_UI_DISCOVERY_SEQUENCE"],
               let sequence = AcceptanceDiscoveryHistory.Sequence(rawValue: raw) {
                return CareerDiscoveryStore(file: root.appendingPathComponent("discovery.json"),
                    service: AcceptanceDiscoveryHistory(root: root, sequence: sequence))
            }
            return CareerDiscoveryStore(file: root.appendingPathComponent("discovery.json"), service: AcceptanceDiscovery())
        }
        #endif
        return CareerDiscoveryStore()
    }
}

#if os(iOS) && DEBUG
@MainActor
private final class SyntheticSearchAdActions: ObservableObject {
    @Published var sequence: [String] = []
}

private struct SyntheticSearchAdCreative: View {
    @ObservedObject var actions: SyntheticSearchAdActions
    let onImpression: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Offline test sponsor").font(.subheadline.weight(.semibold))
            Button("Open synthetic ad") {
                actions.sequence.append("opened")
                CareerAppEnvironment.recordSyntheticSearchAdAction("opened")
            }
            .font(.subheadline)
            .buttonStyle(.borderless)
            .accessibilityIdentifier("discovery.ad.open")
            if !actions.sequence.isEmpty {
                Text(actions.sequence.joined(separator: ","))
                    .font(.caption2)
                    .accessibilityIdentifier("discovery.ad.actions")
            }
        }
        .onAppear(perform: onImpression)
    }
}
#endif

#if DEBUG
@MainActor
private final class AcceptanceCredentials: ApplicationTokenStore {
    private let connected: Bool
    init(connected: Bool = false) { self.connected = connected }
    func load(account: String) throws -> String? { connected ? "offline-synthetic-token" : nil }
    func save(_ token: String, account: String) throws { throw MobileApplicationError(message: "UI acceptance does not save credentials.") }
    func remove(account: String) throws {}
}

/// Offline visibility checks only. No request can leave this DEBUG-only fixture.
@MainActor
private final class AcceptanceApplicationAvailability: MobileApplicationServing {
    let origin: URL
    let workspaceID = "offline-availability-workspace"
    var token: String?
    let liveEnabled: Bool?
    let includeConnectedBookmark: Bool
    let includeLinkedInSuggestion: Bool
    init(liveEnabled: Bool?, includeConnectedBookmark: Bool, includeLinkedInSuggestion: Bool) {
        self.liveEnabled = liveEnabled; self.includeConnectedBookmark = includeConnectedBookmark
        self.includeLinkedInSuggestion = includeLinkedInSuggestion
        origin = URL(string: includeLinkedInSuggestion ? MobileApplicationPolicy.hostedServiceOrigin : "https://career-ui.example")!
    }
    var profile: [String: ApplicationValue] {
        var value = PhoneApplicationProfile().payload()
        value["revision"] = .number(0); value["resume"] = .null
        return value
    }
    func request(_ route: String, method: String, body: [String: ApplicationValue]?) async throws -> [String: ApplicationValue] {
        guard route == "workspace", method == "GET", body == nil else {
            throw MobileApplicationError(message: "UI acceptance is offline. No application was sent.")
        }
        let bookmarks: [ApplicationValue] = includeConnectedBookmark ? [.object([
            "id": .string("connected-retained-record"), "url": .string("https://jobs.example.com/retained-record"),
            "title": .string("Connected bookmark for retained record"), "company": .string("Synthetic employer"),
            "location": .string("Riyadh"), "country": .string("SA")])] : []
        var value: [String: ApplicationValue] = ["ok": .bool(true), "workspaceId": .string(workspaceID),
            "profile": .object(profile), "jobs": .array(bookmarks), "attempts": .array([]),
            "recoverablePlans": .array([]), "activePlanIds": .array([]), "mode": .string("local")]
        if let liveEnabled { value["capabilities"] = .object(["liveEnabled": .bool(liveEnabled)]) }
        if includeLinkedInSuggestion {
            value["profileSuggestion"] = .object([
                "source": .string("linkedin"), "givenName": .string("LinkedIn name"),
                "familyName": .string("Example"), "verifiedEmail": .null
            ])
        }
        return value
    }
    func invalidate() {}
}

@MainActor
private final class AcceptanceDiscovery: CareerDiscoveryServing {
    private let cvCoverageMode = ProcessInfo.processInfo.environment["CAREER_UI_CV_COVERAGE"]
    private let cardFixtureSource = DiscoverySource(id: "greenhouse:card-fixture", name: "Fictional Studio",
        provider: "greenhouse", region: "global", board: "card-fixture", boardUrl: "https://job-boards.greenhouse.io/card-fixture")

    private var cvCoverage: Bool { ["1", "related-only", "tamheer"].contains(cvCoverageMode ?? "") }
    private var cvUnavailableOnce = true
    private var cvPublicationBoundary: Bool { cvCoverageMode == "publication-boundary" }
    private var cvResultReturn: Bool { ["result-return", "result-return-pending", "result-return-redacted", "result-return-redacted-limited"].contains(cvCoverageMode ?? "") }
    private var cvResultReturnFeedReads = 0
    private let resultDates = ProcessInfo.processInfo.environment["CAREER_UI_DISCOVERY_DATES"] == "1"
    private let riyadhSuggestion = ProcessInfo.processInfo.environment["CAREER_UI_RIYADH_BOARD_SUGGESTION"] == "1"
    private let saudiEmployerChoice = ProcessInfo.processInfo.environment["CAREER_UI_SAUDI_EMPLOYER_CHOICE"] == "1"
    private let retainedStaleRows = ProcessInfo.processInfo.environment["CAREER_UI_DISCOVERY_RETAINED_STALE"] == "1"
    // A separately enabled offline journey fails this matching search once,
    // then returns real matching fixture results on the user's Retry action.
    // The existing permanent-failure fixture and Release service are unchanged.
    private var recoveryFailurePending = ProcessInfo.processInfo.environment["CAREER_UI_DISCOVERY_RETRY_ONCE"] == "1"
    // Structured offline failures exercise the same deadline contract as HTTP
    // Retry-After: 0 and a short future wait; no employer request is made.
    private var rateLimitDelay: TimeInterval? = ["0": 0, "30": 30][ProcessInfo.processInfo.environment["CAREER_UI_DISCOVERY_RATE_LIMIT_ONCE"] ?? ""]
    private let source = DiscoverySource(id: "lever:global:career-fixture", name: "Synthetic employer", provider: "lever",
        region: "global", board: "career-fixture", boardUrl: "https://jobs.lever.co/career-fixture")
    private let tamara = DiscoverySource(id: "greenhouse:tamara", name: "Tamara", provider: "greenhouse",
        region: "global", board: "tamara", boardUrl: "https://job-boards.greenhouse.io/tamara", employerCountry: "SA")
    private let brkz = DiscoverySource(id: "greenhouse:brkz", name: "BRKZ", provider: "greenhouse",
        region: "global", board: "brkz", boardUrl: "https://job-boards.greenhouse.io/brkz", employerCountry: "SA")
    private let soum = DiscoverySource(id: "lever:global:soum", name: "Soum", provider: "lever",
        region: "global", board: "soum", boardUrl: "https://jobs.lever.co/soum", employerCountry: "SA")
    private var saudiBoards: [DiscoverySource] { [tamara, brkz, soum] }
    private let retainedA = DiscoverySource(id: "lever:global:synthetic-a", name: "Shared synthetic name", provider: "lever",
        region: "global", board: "synthetic-a", boardUrl: "https://jobs.lever.co/synthetic-a")
    private let retainedB = DiscoverySource(id: "lever:global:synthetic-b", name: "Shared synthetic name", provider: "lever",
        region: "global", board: "synthetic-b", boardUrl: "https://jobs.lever.co/synthetic-b")
    private var defaultRiyadhSources: [DiscoverySource] {
        [source] + ["synthetic-a", "synthetic-b", "synthetic-c"].map { board in
            DiscoverySource(id: "greenhouse:\(board)", name: "Synthetic employer", provider: "greenhouse",
                region: "global", board: board, boardUrl: "https://job-boards.greenhouse.io/\(board)")
        }
    }
    func saudiCVFeed(titles: [String]) async throws -> SaudiCVFeedPage? {
        if let staged = ProcessInfo.processInfo.environment["CAREER_UI_SAUDI_METADATA_ROWS"] {
            let jobs = try JSONDecoder().decode([DiscoveryJob].self, from: Data(staged.utf8))
            return SaudiCVFeedPage(ok: true, version: 1, status: "complete", jobs: jobs, limited: false)
        }
        if cvResultReturn { return try cvResultReturnFeed(titles: titles) }
        guard cvCoverage, cvCoverageMode != "related-only" else { return nil }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let published = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-86_400))
        let tamheer = cvCoverageMode == "tamheer"
        let postings = tamheer ? [
            ("fixture-accountant-tamheer", "محاسب – تمهير", "Example Employer", "https://example.org/jobs/qa-tamheer"),
            ("fixture-accountant-co-op", "Accountant Co-op", "Example Employer", "https://example.org/jobs/qa-co-op"),
            ("fixture-software-tamheer", "Tamheer Software Engineer", "Example Employer", "https://example.org/jobs/qa-software")
        ] : [
            ("fixture-government", "Software Engineer, Public Services", "Example Public Agency",
             "https://careers.zatca.gov.sa/job/Fictional-role/123/"),
            ("fixture-private", "مُهندِسة البرمجيات", "Example Private Employer",
             "https://efan.fa.em3.oraclecloud.com/hcmUI/CandidateExperience/en/sites/CX_1/job/123")
        ]
        let role = tamheer ? "Accountant Tamheer" : "Software Engineer"
        let matching = titles.contains {
            $0.localizedCaseInsensitiveContains(role) || (tamheer && $0.contains("محاسب") && $0.contains("تمهير"))
        }
        let jobs: [DiscoveryJob] = matching ? postings.compactMap { id, title, company, url in
            let privateJob = id == "fixture-private"
            if privateJob && !titles.contains("مهندس برمجيات") { return nil }
            return DiscoveryJob(id: "headcount:sa:" + id, sourceId: "headcount:sa", sourceName: "Headcount Labs",
                provider: "headcount", title: title, company: company, url: url, location: "Riyadh, Saudi Arabia",
                country: "SA", remote: nil, summary: "",
                publishedAt: published, updatedAt: nil, checkedAt: stamp, stale: false, autoApplySupported: false,
                publishedPay: privateJob ? PublishedPostingPay(min: 12_000, max: 16_000, currency: "SAR", interval: "month") : nil)
        } : []
        return SaudiCVFeedPage(ok: true, version: 1, status: "complete", jobs: jobs, limited: false)
    }
    func catalog() async throws -> DiscoveryCatalog {
        if cvCoverageMode == "card-terms" {
            return DiscoveryCatalog(ok: true, version: 1, defaultSources: [cardFixtureSource.id], sources: [cardFixtureSource],
                limits: DiscoveryLimits(maxSources: 4, pageSize: 50, maxJobsPerSource: 50), notice: "Fictional card facts")
        }
        if cvCoverage {
            return DiscoveryCatalog(ok: true, version: 1, defaultSources: defaultRiyadhSources.map(\.id),
                sources: defaultRiyadhSources + [retainedA],
                limits: DiscoveryLimits(maxSources: 4, pageSize: 50, maxJobsPerSource: 500),
                notice: "Offline synthetic UI acceptance. No employer requests.")
        }
        if retainedStaleRows {
            return DiscoveryCatalog(ok: true, version: 1, defaultSources: [retainedA.id, retainedB.id],
                sources: [retainedA, retainedB], limits: DiscoveryLimits(maxSources: 4, pageSize: 50, maxJobsPerSource: 500),
                notice: "Offline synthetic retained-row fixture. No employer requests.")
        }
        if saudiEmployerChoice {
            let marked = [
                DiscoverySource(id: "greenhouse:synthetic-north", name: "North Studio", provider: "greenhouse",
                    region: "global", board: "synthetic-north", boardUrl: "https://job-boards.greenhouse.io/synthetic-north", employerCountry: "SA"),
                DiscoverySource(id: "lever:eu:synthetic-east", name: "East Studio", provider: "lever",
                    region: "eu", board: "synthetic-east", boardUrl: "https://jobs.eu.lever.co/synthetic-east", employerCountry: "SA"),
                DiscoverySource(id: "greenhouse:synthetic-south", name: "South Studio for Product Engineering and Digital Careers in Riyadh", provider: "greenhouse",
                    region: "global", board: "synthetic-south", boardUrl: "https://job-boards.eu.greenhouse.io/synthetic-south", employerCountry: "SA")
            ]
            return DiscoveryCatalog(ok: true, version: 1, defaultSources: [source.id], sources: [source] + marked,
                limits: DiscoveryLimits(maxSources: 4, pageSize: 50, maxJobsPerSource: 500),
                notice: "Offline synthetic Saudi-choice fixture. No employer requests.")
        }
        if riyadhSuggestion {
            let defaults = defaultRiyadhSources
            return DiscoveryCatalog(ok: true, version: 1, defaultSources: defaults.map(\.id), sources: defaults + saudiBoards,
                limits: DiscoveryLimits(maxSources: 4, pageSize: 50, maxJobsPerSource: 500), notice: "Offline synthetic UI acceptance. No employer requests.")
        }
        return DiscoveryCatalog(ok: true, version: 1, defaultSources: [source.id], sources: [source],
            limits: DiscoveryLimits(maxSources: 4, pageSize: 50, maxJobsPerSource: 500), notice: "Offline synthetic UI acceptance. No employer requests.")
    }
    func search(_ query: DiscoveryQuery, cursor: String?) async throws -> DiscoveryPage {
        if cvCoverageMode == "card-terms" {
            guard query.sources == [cardFixtureSource.id], cursor == nil,
                  let staged = ProcessInfo.processInfo.environment["CAREER_UI_CARD_TERMS_JSON"] else {
                throw DiscoveryFailure(message: "Missing staged job card fixtures")
            }
            let jobs = try JSONDecoder().decode([DiscoveryJob].self, from: Data(staged.utf8))
            let checked = ISO8601DateFormatter().string(from: Date())
            let status = DiscoverySourceStatus(id: cardFixtureSource.id, name: cardFixtureSource.name, provider: cardFixtureSource.provider,
                boardUrl: cardFixtureSource.boardUrl, status: "fresh", checkedAt: checked, availableCount: jobs.count,
                matchedCount: jobs.count, limited: false, error: nil)
            return DiscoveryPage(ok: true, version: 1, generatedAt: checked, status: "complete", jobs: jobs,
                sources: [status], nextCursor: nil, totalMatches: jobs.count, limited: false, notice: "Fictional card facts")
        }
        if cvCoverageMode == "remote-worksites" { return try cvRemoteWorksitesPage(query, cursor: cursor) }
        if cvResultReturn {
            guard query.sources == [source.id], cursor == nil else {
                throw DiscoveryFailure(message: "Unexpected result return fixture criteria")
            }
            if cvCoverageMode == "result-return-pending" {
                // One slow source stays in flight while the user reads a licensed
                // result. Cancellation remains cooperative and network-free.
                try await Task.sleep(nanoseconds: 300_000_000_000)
            }
            let stamp = ISO8601DateFormatter().string(from: Date())
            return DiscoveryPage(ok: true, version: 1, generatedAt: stamp, status: "complete", jobs: [],
                sources: [DiscoverySourceStatus(id: source.id, name: source.name, provider: source.provider,
                    boardUrl: source.boardUrl, status: "fresh", checkedAt: stamp,
                    availableCount: 0, matchedCount: 0, limited: false, error: nil)],
                nextCursor: nil, totalMatches: 0, limited: false, notice: "Fictional offline return fixture.")
        }
        if cvPublicationBoundary { return try cvPublicationBoundaryPage(query, cursor: cursor) }
        if cvCoverage { return try cvCoveragePage(query, cursor: cursor) }
        if retainedStaleRows {
            guard cursor == nil || cursor == "retained-next" else { throw DiscoveryFailure(message: "Unexpected synthetic cursor") }
            let first = cursor == nil
            let checked = first ? "2026-12-02T08:00:00Z" : "2026-12-02T09:00:00Z"
            let aID = retainedA.id + ":20000000-0000-4000-8000-000000000001"
            let bID = retainedB.id + ":20000000-0000-4000-8000-000000000002"
            let bLaterID = retainedB.id + ":20000000-0000-4000-8000-000000000003"
            func job(_ source: DiscoverySource, _ id: String, _ title: String) -> DiscoveryJob {
                DiscoveryJob(id: id, sourceId: source.id, sourceName: source.name, provider: source.provider,
                    title: title, company: source.name, url: source.boardUrl + "/" + String(id.split(separator: ":").last!),
                    location: "Riyadh", country: "SA", remote: false, summary: "Synthetic data only", publishedAt: nil,
                    updatedAt: nil, checkedAt: first ? checked : "2026-12-02T08:00:00Z", stale: false)
            }
            let jobs = first ? [job(retainedA, aID, "Original A title"), job(retainedB, bID, "Original B title")]
                : [DiscoveryJob(id: bLaterID, sourceId: retainedB.id, sourceName: retainedB.name, provider: retainedB.provider,
                    title: "New B result", company: retainedB.name, url: retainedB.boardUrl + "/" + String(bLaterID.split(separator: ":").last!),
                    location: "Riyadh", country: "SA", remote: false, summary: "Synthetic data only", publishedAt: nil,
                    updatedAt: nil, checkedAt: checked, stale: false)]
            let sources = [retainedA, retainedB].map { board in
                DiscoverySourceStatus(id: board.id, name: board.name, provider: board.provider, boardUrl: board.boardUrl,
                    status: !first && board.id == retainedA.id ? "stale" : "fresh", checkedAt: checked,
                    availableCount: board.id == retainedA.id ? 1 : 2, matchedCount: board.id == retainedA.id ? 1 : 2,
                    limited: false, error: nil)
            }
            return DiscoveryPage(ok: true, version: 1, generatedAt: checked, status: first ? "complete" : "partial",
                jobs: jobs, sources: sources, nextCursor: first ? "retained-next" : nil, totalMatches: 3,
                limited: false, notice: "Offline synthetic fixture; no employer requests.")
        }
        if riyadhSuggestion {
            let checked = ISO8601DateFormatter().string(from: Date())
            let onSaudiBoards = query.sources == saudiBoards.map(\.id)
            let selected = onSaudiBoards ? saudiBoards : defaultRiyadhSources
            let jobs = onSaudiBoards && query.keywords != "software" ? [DiscoveryJob(id: "fixture-tamara-riyadh", sourceId: tamara.id,
                sourceName: tamara.name, provider: tamara.provider, title: "Synthetic Riyadh role", company: tamara.name,
                url: tamara.boardUrl + "/jobs/1111111111", location: "Riyadh", country: "SA", remote: true,
                summary: "Offline synthetic role only", publishedAt: nil, updatedAt: nil, checkedAt: checked, stale: false)] : []
            return DiscoveryPage(ok: true, version: 1, generatedAt: checked, status: "complete", jobs: jobs,
                sources: selected.map { board in DiscoverySourceStatus(id: board.id, name: board.name,
                    provider: board.provider, boardUrl: board.boardUrl, status: "fresh", checkedAt: checked,
                    availableCount: 1, matchedCount: board.id == tamara.id ? jobs.count : 0, limited: false, error: nil) },
                nextCursor: nil, totalMatches: jobs.count, limited: false, notice: "Offline synthetic fixture; no employer requests.")
        }
        if query.keywords == "offline error" { throw URLError(.notConnectedToInternet) }
        if let delay = rateLimitDelay, query.keywords == "Interface designer", cursor == nil {
            rateLimitDelay = nil
            throw DiscoveryFailure(message: "Search is temporarily busy. Wait before trying again.",
                retryAfter: Date().addingTimeInterval(delay))
        }
        if recoveryFailurePending && query.keywords == "Interface designer" && cursor == nil {
            recoveryFailurePending = false
            throw URLError(.notConnectedToInternet)
        }
        let checked = ISO8601DateFormatter().string(from: Date())
        let employerLabels = ProcessInfo.processInfo.environment["CAREER_UI_DISCOVERY_EMPLOYER_LABELS"] == "1"
        let postingFacts = ProcessInfo.processInfo.environment["CAREER_UI_DISCOVERY_POSTING_FACTS"]
        let engineerSummary: String
        var designerSummary = employerLabels ? "We are a startup building accessible planning tools. Synthetic offline posting."
            : "Synthetic job for offline UI acceptance. Review an employer's actual requirements before applying."
        if postingFacts == "ar" {
            engineerSummary = """
            خبرة لا تقل عن ٣ سنوات مفضلة وليست إلزامية.
            العمل عن بعد خلال فترة التهيئة فقط.
            يشترط وجود تصريح عمل ساري.
            """
            designerSummary = "تصميم البنية السحابية الهجينة والتنسيق مع فرق تعمل عن بعد."
        } else if postingFacts == "en" {
            engineerSummary = """
            3 years of experience preferred; equivalent experience will be considered.
            This role is remote only during onboarding.
            Applicants must hold valid work authorization in Saudi Arabia.
            """
            designerSummary = "Build hybrid cloud systems and coordinate remote teams."
        } else if ProcessInfo.processInfo.environment["CAREER_UI_PROFILE_COMPARISON"] == "1" {
            engineerSummary = "Build and test iPhone features with Swift.\nيُفضّل وجود خبرة في أتمتة الاختبارات.\nWeekend coverage is required."
        } else if employerLabels {
            engineerSummary = "We are a government agency providing public services. Synthetic offline posting."
        } else {
            engineerSummary = "Synthetic job for offline UI acceptance. No application is sent by this fixture."
        }
        var all = [
            DiscoveryJob(id: "fixture-design", sourceId: source.id, sourceName: source.name, provider: "lever",
                title: "Interface designer", company: "Synthetic employer", url: "https://jobs.lever.co/career-fixture/11111111-1111-4111-8111-111111111111",
                location: "Remote · eligible locations to confirm", country: nil, remote: true,
                summary: designerSummary,
                publishedAt: resultDates ? "2026-11-15T12:00:00.000Z" : nil,
                updatedAt: resultDates ? "2026-11-17T12:00:00.000Z" : nil, checkedAt: checked, stale: false),
            DiscoveryJob(id: "fixture-engineer", sourceId: source.id, sourceName: source.name, provider: "lever",
                title: "Software engineer", company: "Synthetic employer", url: "https://jobs.lever.co/career-fixture/22222222-2222-4222-8222-222222222222",
                location: "Toronto, Canada", country: "CA", remote: nil,
                summary: engineerSummary,
                publishedAt: nil, updatedAt: resultDates ? "2026-11-16T12:00:00.000Z" : nil,
                checkedAt: checked, stale: false)
        ]
        if resultDates {
            all[0].publishedEmploymentType = "Part-time"
            all[0].publishedExperience = PublishedPostingExperience(
                kind: "preferred", value: "3–5 years", quantity: 3, upperQuantity: 5,
                unit: "year", atLeast: nil)
            all += [
                DiscoveryJob(id: "fixture-no-date", sourceId: source.id, sourceName: source.name, provider: "lever",
                    title: "No date role", company: "Synthetic employer", url: "https://jobs.lever.co/career-fixture/33333333-3333-4333-8333-333333333333",
                    location: "Jeddah", country: "SA", remote: nil,
                    summary: employerLabels ? "We serve government clients and startup founders. Synthetic offline posting." : "Synthetic missing date",
                    publishedAt: nil, updatedAt: nil, checkedAt: checked, stale: false),
                DiscoveryJob(id: "fixture-invalid-date", sourceId: source.id, sourceName: source.name, provider: "lever",
                    title: "Invalid date role", company: "Synthetic employer", url: "https://jobs.lever.co/career-fixture/44444444-4444-4444-8444-444444444444",
                    location: "Riyadh", country: "SA", remote: nil, summary: "Synthetic invalid date",
                    publishedAt: "2026-02-31T12:00:00.000Z", updatedAt: "not-a-date", checkedAt: checked, stale: false)
            ]
        }
        if ProcessInfo.processInfo.environment["CAREER_UI_DISCOVERY_SUPPORT_FIXTURE"] == "1" {
            all = all.map { job in var copy = job; copy.autoApplySupported = true; return copy }
        }
        let jobs = all.filter {
            (query.keywords.isEmpty || ($0.title + " " + $0.company).localizedCaseInsensitiveContains(query.keywords))
                && (query.location.isEmpty || $0.location.localizedCaseInsensitiveContains(query.location))
                && (!query.remoteOnly || $0.remote == true)
        }
        return DiscoveryPage(ok: true, version: 1, generatedAt: checked, status: "complete", jobs: jobs,
            sources: [DiscoverySourceStatus(id: source.id, name: source.name, provider: source.provider, boardUrl: source.boardUrl,
                status: "fresh", checkedAt: checked, availableCount: all.count, matchedCount: jobs.count, limited: false, error: nil)],
            nextCursor: nil, totalMatches: jobs.count, limited: false, notice: "Offline synthetic fixture; no employer requests.")
    }

    private func cvRemoteWorksitesPage(_ query: DiscoveryQuery, cursor: String?) throws -> DiscoveryPage {
        guard query.sources == [source.id], query.location.isEmpty, cursor == nil else {
            throw DiscoveryFailure(message: "Unexpected remote worksite fixture criteria")
        }
        let now = Date()
        let formatter = ISO8601DateFormatter()
        let checked = formatter.string(from: now)
        let published = formatter.string(from: now.addingTimeInterval(-86_400))
        func job(_ id: String, _ number: Int, location: String, country: String?, remote: Bool?) -> DiscoveryJob {
            DiscoveryJob(id: "fixture-cv-remote-" + id, sourceId: source.id, sourceName: source.name, provider: source.provider,
                title: "Software Engineer", company: source.name,
                url: source.boardUrl + "/73333333-3333-4333-8333-33333333333\(number)",
                location: location, country: country, remote: remote, summary: "Fictional offline worksite fixture.",
                publishedAt: published, updatedAt: nil, checkedAt: checked, stale: false)
        }
        let jobs = [
            job("saudi", 1, location: "Remote within Saudi Arabia", country: nil, remote: true),
            job("uae-only", 2, location: "Remote (United Arab Emirates only)", country: "SA", remote: true),
            job("unknown", 3, location: "Riyadh, Saudi Arabia", country: "SA", remote: nil)
        ]
        return DiscoveryPage(ok: true, version: 1, generatedAt: checked, status: "complete", jobs: jobs,
            sources: [DiscoverySourceStatus(id: source.id, name: source.name, provider: source.provider, boardUrl: source.boardUrl,
                status: "fresh", checkedAt: checked, availableCount: jobs.count, matchedCount: jobs.count, limited: false, error: nil)],
            nextCursor: nil, totalMatches: jobs.count, limited: false, notice: "Offline synthetic fixture; no employer requests.")
    }

    private func cvResultReturnFeed(titles: [String]) throws -> SaudiCVFeedPage {
        cvResultReturnFeedReads += 1
        let redacted = ["result-return-redacted", "result-return-redacted-limited"].contains(cvCoverageMode ?? "")
        let replacement = cvCoverageMode == "result-return-pending"
            && titles.contains { $0.localizedCaseInsensitiveContains("Accountant") }
        if cvCoverageMode == "result-return-pending", cvResultReturnFeedReads > 1, !replacement {
            throw URLError(.notConnectedToInternet)
        }
        let formatter = ISO8601DateFormatter(), now = Date()
        let checked = formatter.string(from: now)
        let matching = titles.contains { $0.localizedCaseInsensitiveContains("Software Engineer") }
        var jobs: [DiscoveryJob] = matching ? (1...24).map { index in
            let suffix = String(format: "%02d", index)
            return DiscoveryJob(id: "headcount:sa:fixture-return-" + suffix, sourceId: "headcount:sa",
                sourceName: "Headcount Labs", provider: "headcount", title: "Software Engineer",
                company: redacted ? "" : "Fictional Return Employer", url: "https://example.com/career-fixture/return/" + suffix,
                location: "Riyadh, Saudi Arabia", country: "SA", remote: false,
                summary: redacted ? "" : "Fictional posting reference RETURN-" + suffix + ". This is an original offline navigation fixture.",
                publishedAt: formatter.string(from: now.addingTimeInterval(-Double(index) * 3_600)),
                updatedAt: nil, checkedAt: checked, stale: false, autoApplySupported: false)
        } : []
        if replacement {
            jobs = [DiscoveryJob(id: "headcount:sa:fixture-replacement-accountant", sourceId: "headcount:sa",
                sourceName: "Headcount Labs", provider: "headcount", title: "Accountant",
                company: "Fictional Return Employer", url: "https://jobs.example.invalid/return/accountant",
                location: "Riyadh, Saudi Arabia", country: "SA", remote: false,
                summary: "Fictional accountant posting for CV replacement acceptance.",
                publishedAt: formatter.string(from: now.addingTimeInterval(-3_600)),
                updatedAt: nil, checkedAt: checked, stale: false, autoApplySupported: false)]
        }
        return SaudiCVFeedPage(ok: true, version: 1, status: "complete", jobs: jobs,
            limited: cvCoverageMode == "result-return-redacted-limited" && cvResultReturnFeedReads == 1)
    }

    private func cvPublicationBoundaryPage(_ query: DiscoveryQuery, cursor: String?) throws -> DiscoveryPage {
        guard query.sources == [source.id], query.location.isEmpty, cursor == nil else {
            throw DiscoveryFailure(message: "Unexpected publication boundary fixture criteria")
        }
        let now = Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Riyadh")!
        let today = calendar.startOfDay(for: now)
        let firstIncluded = calendar.date(byAdding: .day, value: -29, to: today)!
        let lastExcluded = firstIncluded.addingTimeInterval(-1)
        let formatter = ISO8601DateFormatter()
        let checked = formatter.string(from: now)
        func job(_ id: String, _ number: Int, published: Date?) -> DiscoveryJob {
            DiscoveryJob(id: "fixture-cv-publication-" + id, sourceId: source.id, sourceName: source.name,
                provider: source.provider, title: "Software Engineer", company: source.name,
                url: source.boardUrl + "/53333333-3333-4333-8333-33333333333\(number)",
                location: "Riyadh, Saudi Arabia", country: "SA", remote: false,
                summary: "Offline synthetic publication boundary.",
                publishedAt: published.map(formatter.string(from:)), updatedAt: checked, checkedAt: checked, stale: false)
        }
        let jobs = [
            job("first-included", 1, published: firstIncluded),
            job("last-excluded", 2, published: lastExcluded),
            job("unknown", 3, published: nil)
        ]
        return DiscoveryPage(ok: true, version: 1, generatedAt: checked, status: "complete", jobs: jobs,
            sources: [DiscoverySourceStatus(id: source.id, name: source.name, provider: source.provider,
                boardUrl: source.boardUrl, status: "fresh", checkedAt: checked,
                availableCount: jobs.count, matchedCount: jobs.count, limited: false, error: nil)],
            nextCursor: nil, totalMatches: jobs.count, limited: false, notice: "Offline synthetic fixture; no employer requests.")
    }

    private func cvCoveragePage(_ query: DiscoveryQuery, cursor: String?) throws -> DiscoveryPage {
        let secondBatch = query.sources == [retainedA.id]
        guard (secondBatch || query.sources == defaultRiyadhSources.map(\.id)), query.location.isEmpty,
              cursor == nil || (secondBatch && cursor == "cv-next") else {
            throw DiscoveryFailure(message: "Unexpected CV search criteria")
        }
        let checked = ISO8601DateFormatter().string(from: Date())
        let boards = secondBatch ? [retainedA] : defaultRiyadhSources
        let board = boards[0]
        func job(_ id: String, _ title: String, _ suffix: Int, location: String? = nil,
                 country: String? = "SA", dated: Bool = true, old: Bool = false, stale: Bool = false) -> DiscoveryJob {
            let age = old ? 60 : 1
            let published = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-Double(age) * 86_400))
            return DiscoveryJob(id: id, sourceId: board.id, sourceName: board.name, provider: board.provider,
                title: title, company: board.name, url: board.boardUrl + "/31111111-1111-4111-8111-11111111111\(suffix)",
                location: location ?? (secondBatch ? "Riyadh" : "Jeddah"), country: country, remote: nil,
                summary: "", publishedAt: dated ? published : nil, updatedAt: checked, checkedAt: checked, stale: stale)
        }
        let exact = secondBatch ? job("fixture-engineer-wide", "Software Engineer, Platform", 2)
            : job("fixture-engineer", "Software Engineer", 1, country: nil)
        let broad = query.keywords.isEmpty
        let roleMatches = cvCoverageMode == "1"
            && (broad || exact.title.localizedCaseInsensitiveContains(query.keywords))
        var jobs = roleMatches ? [exact] : []
        if cursor != nil {
            jobs = [job("fixture-cv-paged", "Software Engineer, Product", 3),
                    job("fixture-cv-foreign-page", "Software Engineer, Product", 5, location: "Cairo", country: "EG")]
        } else if broad && !secondBatch {
            jobs.append(job("fixture-cv-other", "Backend Developer", 4))
            jobs.append(job("fixture-cv-unrelated", "Interface Designer", 6))
        } else if !secondBatch && roleMatches {
            jobs.append(job("fixture-cv-foreign", "Software Engineer", 7, location: "Toronto", country: "CA"))
            jobs.append(job("fixture-cv-remote", "Software Engineer", 8, location: "Remote EMEA", country: nil))
            jobs.append(job("fixture-cv-old", "Software Engineer", 9, old: true))
            jobs.append(job("fixture-cv-undated", "Software Engineer", 0, dated: false))
            jobs.append(job("fixture-cv-stale", "Software Engineer", 5, stale: true))
        }
        let unavailable = cvUnavailableOnce && secondBatch && !broad && roleMatches && cursor == nil
        if unavailable { cvUnavailableOnce = false; jobs = [] }
        let next = secondBatch && !broad && roleMatches && cursor == nil && !unavailable ? "cv-next" : nil
        return DiscoveryPage(ok: true, version: 1, generatedAt: checked, status: unavailable ? "unavailable" : "complete", jobs: jobs,
            sources: boards.map { DiscoverySourceStatus(id: $0.id, name: $0.name, provider: $0.provider, boardUrl: $0.boardUrl,
                status: unavailable ? "unavailable" : "fresh", checkedAt: checked, availableCount: $0.id == board.id && !unavailable ? 8 : 0,
                matchedCount: $0.id == board.id ? jobs.count : 0, limited: false, error: nil) },
            nextCursor: next, totalMatches: jobs.count + (next == nil ? 0 : 1), limited: false,
            notice: "Offline synthetic fixture; no employer requests.")
    }
}

/// An isolated two-page search and test-mode application service. The fixture
/// never opens a URL or sends to an employer; every mutation stays in memory.
enum AcceptanceCVPDF {
    static let onePage: Data = {
        var bytes = Data("%PDF-1.4\n".utf8), offsets = [0]
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << >> /Contents 4 0 R >>",
            "<< /Length 0 >>\nstream\n\nendstream"
        ]
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count)
            bytes.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 5\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }()
}

@MainActor
private final class AcceptanceCurrentSearchApply: CareerDiscoveryServing, MobileApplicationServing {
    let origin = URL(string: "https://career-ui.example")!
    let workspaceID = "00000000-0000-4000-8000-000000000701"
    var token: String?
    var mutationIntentObserver: ((ApplicationMutationIntent) throws -> Void)?
    var mutationFinishedObserver: ((String) -> Void)?
    private let mode: String
    private var firstPageRequests = 0
    private var savedJobs: [[String: ApplicationValue]] = []
    private var attempts: [[String: ApplicationValue]] = []
    private var plans: [[String: ApplicationValue]] = []
    private var planCount = 0
    private var interruptedReviewUpdate = false
    private var refreshesAfterApproval = 0
    private var profileRevision = 0
    private var cvName = "CV-A.pdf"
    private var savedCVProfile: [String: ApplicationValue]?
    private var wrongWorkspace = false
    private let source = DiscoverySource(id: "lever:global:career-fixture", name: "Synthetic employer", provider: "lever",
        region: "global", board: "career-fixture", boardUrl: "https://jobs.lever.co/career-fixture")
    private var profilePDFResultReturn: Bool {
        mode == "cv-file-verification" &&
            ProcessInfo.processInfo.environment["CAREER_UI_CV_COVERAGE"] == "result-return-redacted"
    }

    init(mode: String) {
        self.mode = mode
        if mode == "prefilled-review" || testsReopeningRequiredReview {
            // Open the actual Apply review without depending on Search consent
            // geometry. This uses only a UUID-scoped offline test workspace.
            let job: [String: ApplicationValue] = [
                "id": .string("synthetic-job-1"), "title": .string("Synthetic role 01"),
                "company": .string("Synthetic employer"),
                "url": .string("https://jobs.lever.co/career-fixture/00000001-0000-4000-8000-000000000000")
            ]
            var item: [String: ApplicationValue] = [
                "jobId": .string("synthetic-job-1"), "state": .string("ready"), "job": .object(job),
                "payloadSummary": .object(["name": .string("Synthetic candidate"),
                    "comments": .string("Shown message"), "consentStore": .bool(true), "consentMarketing": .bool(false)])
            ]
            if testsReopeningRequiredReview {
                item["state"] = .string("blocked")
                item["reason"] = .string("This employer requires: consentMarketing. Review those fields before submitting.")
                item["payloadSummary"] = .object(["name": .string("Synthetic candidate"), "consentStore": .bool(true)])
            } else {
                attempts = [["id": .string("synthetic-attempt-1-0"), "state": .string("ready"),
                    "url": job["url"] ?? .null, "planId": .string("synthetic-plan-1")]]
            }
            savedJobs = [job]
            plans = [["id": .string("synthetic-plan-1"), "digest": .string("synthetic-digest-1"),
                "profileRevision": .number(0),
                "expiresAt": .string(ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))),
                "items": .array([.object(item)])]]
            planCount = 1
        }
    }
    private var includesReviewCV: Bool {
        ["cv-rereview", "cv-refresh-before-preparation", "cv-file-verification", "required-profile"].contains(mode)
    }
    private var testsBlockedReviews: Bool {
        testsReopeningRequiredReview || testsReviewUpdate || ["required-choices", "required-profile", "batch-required-answers"].contains(mode)
    }
    private var testsReopeningRequiredReview: Bool { mode == "reopen-required-review" }
    private var testsReviewUpdate: Bool {
        testsStopUpdate || mode == "review-update-retry" || mode == "review-update-committed"
    }
    private var testsStopUpdate: Bool { mode == "review-stop-unconfirmed" || mode == "review-stop-reply-lost" }
    private var profile: [String: ApplicationValue] {
        if let savedCVProfile { return savedCVProfile }
        let hasSavedCV = mode != "cv-file-verification"
        var draft = PhoneApplicationProfile()
        if hasSavedCV {
            draft.firstName = "Synthetic"
            draft.lastName = "Candidate"
            draft.email = "candidate@example.test"
        }
        var value = draft.payload()
        value["revision"] = .number(Double(profileRevision))
        if hasSavedCV {
            var fixture = AcceptanceCVPDF.onePage
            if mode == "cv-refresh-before-preparation", profileRevision > 0 {
                fixture.append(Data("% Synthetic replacement CV\n".utf8))
            }
            value["resume"] = .object(["name": .string(cvName), "mime": .string("application/pdf"),
                "size": .number(Double(fixture.count)),
                "sha256": .string(ApplicationReadWire.sha256(fixture))])
        } else { value["resume"] = .null }
        return value
    }
    func makeApplicationsStore(folder: URL) throws -> NativeApplicationsStore {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("phone-draft.json")
        if !FileManager.default.fileExists(atPath: path.path) {
            var state = PhoneApplicationState()
            state.connect(address: origin.absoluteString, workspace: workspaceID, account: "offline-current-search",
                          server: try ApplicationServerProfile(profile))
            if mode == "phone-capacity" {
                state.jobs = (1...199).map { index in
                    ["id": .string("local-\(index)"), "url": .string("https://example.org/jobs/\(index)"),
                     "title": .string("Saved role"), "company": .string("Fixture"), "localOnly": .bool(true)]
                }
            }
            try JSONEncoder().encode(state).write(to: path, options: .withoutOverwriting)
        }
        return NativeApplicationsStore(folder: folder, credentials: AcceptanceCredentials(connected: true),
            clientFactory: { _, _ in self })
    }
    func catalog() async throws -> DiscoveryCatalog {
        DiscoveryCatalog(ok: true, version: 1, defaultSources: [source.id], sources: [source],
            limits: DiscoveryLimits(maxSources: 4, pageSize: 20, maxJobsPerSource: 50),
            notice: "Offline synthetic UI acceptance. No employer requests.")
    }
    func saudiCVFeed(titles: [String]) async throws -> SaudiCVFeedPage? {
        guard profilePDFResultReturn else { return nil }
        return try await AcceptanceDiscovery().saudiCVFeed(titles: titles)
    }
    func search(_ query: DiscoveryQuery, cursor: String?) async throws -> DiscoveryPage {
        if cursor == nil {
            firstPageRequests += 1
            if mode == "failed-refresh", firstPageRequests == 2 { throw URLError(.notConnectedToInternet) }
            if mode == "chat-interrupted", firstPageRequests == 1 {
                try await Task.sleep(nanoseconds: 45_000_000_000)
            }
        }
        let checked = ISO8601DateFormatter().string(from: Date())
        let resultCount = switch mode {
        case "required-choices": 3
        case "cooldown-review", "failed-refresh", "review-update-retry", "review-update-committed",
             "review-stop-unconfirmed", "review-stop-reply-lost": 2
        case "prefilled-choices", "cv-rereview", "cv-refresh-before-preparation", "cv-file-verification", "required-profile": 1
        default: 25
        }
        let location = query.location == "الرياض" ? "Riyadh" : query.location
        let all = (1...resultCount).map { number in
            DiscoveryJob(id: "fixture-bulk-\(number)", sourceId: source.id, sourceName: source.name, provider: "lever",
                title: String(format: "Synthetic role %02d", number), company: "Synthetic employer",
                url: String(format: "https://jobs.lever.co/career-fixture/%08d-0000-4000-8000-000000000000", number),
                location: "Riyadh", country: "SA", remote: false,
                summary: "Offline test posting. No real application is sent.", publishedAt: nil, updatedAt: nil,
                checkedAt: checked, stale: false, autoApplySupported: mode != "required-choices" || number != 3)
        }.filter { (query.keywords.isEmpty || $0.title.localizedCaseInsensitiveContains(query.keywords))
            && (location.isEmpty || $0.location.localizedCaseInsensitiveContains(location))
            && (!query.remoteOnly || $0.remote == true) }
        guard cursor == nil || cursor == "page-2" else { throw DiscoveryFailure(message: "Invalid synthetic cursor.") }
        let page = cursor == nil ? Array(all.prefix(20)) : Array(all.dropFirst(20))
        return DiscoveryPage(ok: true, version: 1, generatedAt: checked, status: "complete", jobs: page,
            sources: [DiscoverySourceStatus(id: source.id, name: source.name, provider: source.provider,
                boardUrl: source.boardUrl, status: "fresh", checkedAt: checked, availableCount: all.count,
                matchedCount: all.count, limited: false, error: nil)],
            nextCursor: cursor == nil && all.count > 20 ? "page-2" : nil,
            totalMatches: all.count, limited: false, notice: "Offline synthetic fixture; no employer requests.")
    }
    func request(_ route: String, method: String, body: [String: ApplicationValue]?) async throws -> [String: ApplicationValue] {
        switch (route, method) {
        case ("workspace", "GET"):
            if mode == "cv-refresh-before-preparation", firstPageRequests > 0, profileRevision == 0 {
                profileRevision = 1
                cvName = "CV-B.pdf"
            }
            if mode == "batch-eligibility-refresh", planCount == 1, plans.isEmpty,
               attempts.contains(where: { $0["state"]?.string == "confirmed" }) {
                refreshesAfterApproval += 1
                // The first read completes the earlier submission. The next read
                // discovers that another client already applied to the 21st job.
                if refreshesAfterApproval == 2 {
                    let url = ApplicationValue.string("https://jobs.lever.co/career-fixture/00000021-0000-4000-8000-000000000000")
                    savedJobs.append(["id": .string("synthetic-job-21"), "url": url,
                        "title": .string("Synthetic role 21"), "company": .string("Synthetic employer")])
                    attempts.append(["id": .string("synthetic-external-attempt"), "jobId": .string("synthetic-job-21"),
                        "url": url, "state": .string("confirmed"), "provider": .string("lever"),
                        "evidenceMode": .string("test"), "mode": .string("test"),
                        "applicationId": .string("synthetic-external-receipt")])
                }
            }
            var result: [String: ApplicationValue] = [
                "ok": .bool(true), "workspaceId": .string(wrongWorkspace ? "wrong-workspace" : workspaceID),
                "profile": .object(profile), "jobs": .array(savedJobs.map(ApplicationValue.object)),
                "attempts": .array(attempts.map(ApplicationValue.object)),
                "recoverablePlans": .array(plans.filter { plan in
                    if testsBlockedReviews && !testsReopeningRequiredReview {
                        return plan["profileRevision"]?.integer == profileRevision &&
                            plan["items"]?.array.contains { $0.object["state"]?.string == "ready" } == true
                    }
                    return mode != "cv-rereview" || plan["profileRevision"]?.integer == profileRevision
                }.map(ApplicationValue.object)),
                "activePlanIds": .array([]), "mode": .string("test"),
                "capabilities": .object(["liveEnabled": .bool(false)])
            ]
            if profilePDFResultReturn {
                result["capabilities"] = .object(["liveEnabled": .bool(false), "linkedinProfile": .bool(true)])
            }
            if mode == "cooldown-review" {
                result["capabilities"] = .object(["liveEnabled": .bool(false), "approvedJobIds": .bool(true)])
            }
            if mode != "missing" {
                result["workspaceUsage"] = .object([
                    "jobs": .number(Double(mode == "insufficient" ? 199 : savedJobs.count)),
                    "plans": .number(Double(planCount)), "attempts": .number(Double(attempts.count)),
                    "remainingServiceAttempts": .number(Double(500 - attempts.count))
                ])
            }
            return result
        case ("jobs", "POST"):
            guard let body, let url = body["url"]?.string, savedJobs.count < 200,
                  !savedJobs.contains(where: { $0["url"]?.string == url }) else { throw MobileApplicationError(message: "Synthetic duplicate or job limit.") }
            var row = body; row["id"] = .string("synthetic-job-\(savedJobs.count + 1)")
            savedJobs.append(row)
            if savedJobs.count == 1 {
                if mode == "stale-profile" { profileRevision += 1 }
                if mode == "stale-workspace" { wrongWorkspace = true }
            }
            return ["ok": .bool(true), "job": .object(row)]
        case ("profile", "PUT") where mode == "cv-file-verification":
            guard body?["expectedRevision"]?.integer == profileRevision,
                  var fields = body?["profile"]?.object, let resume = fields["resume"]?.object,
                  let filename = resume["name"]?.string, let encoded = resume["dataBase64"]?.string,
                  let bytes = Data(base64Encoded: encoded), MobileApplicationPolicy.resumeError(bytes, filename: filename) == nil,
                  !profilePDFResultReturn || (filename == "CV-Reader-Realistic.pdf" &&
                      fields["linkedin"]?.string == "https://www.linkedin.com/in/ada-noor-example") else {
                throw MobileApplicationError(message: "Synthetic verification requires a valid PDF and the current profile revision.")
            }
            profileRevision += 1
            fields["revision"] = .number(Double(profileRevision))
            fields["resume"] = .object(["name": .string(filename), "mime": .string("application/pdf"),
                "size": .number(Double(bytes.count)), "sha256": .string(ApplicationReadWire.sha256(bytes))])
            savedCVProfile = fields
            return ["ok": .bool(true), "profile": .object(fields)]
        case ("profile", "PUT") where mode == "required-profile":
            guard body?["expectedRevision"]?.integer == profileRevision,
                  var fields = body?["profile"]?.object, fields["phone"]?.string == "2025550123",
                  fields["resume"] == nil else {
                throw MobileApplicationError(message: "The test requires the provided phone number and preservation of the original CV.")
            }
            fields["resume"] = profile["resume"]
            profileRevision += 1
            fields["revision"] = .number(Double(profileRevision))
            savedCVProfile = fields
            return ["ok": .bool(true), "profile": .object(fields)]
        case ("profile", "PUT") where mode == "cv-rereview":
            guard body?["expectedRevision"]?.integer == profileRevision,
                  let resume = body?["profile"]?.object["resume"]?.object,
                  resume["name"]?.string == "CV-B.pdf",
                  let encoded = resume["dataBase64"]?.string,
                  Data(base64Encoded: encoded) == AcceptanceCVPDF.onePage else {
                throw MobileApplicationError(message: "Synthetic CV replacement requires CV-B and the original workspace revision.")
            }
            profileRevision += 1; cvName = "CV-B.pdf"
            return ["ok": .bool(true), "profile": .object(profile)]
        case ("prepare", "POST"):
            if mode == "cv-file-verification", savedCVProfile == nil {
                throw MobileApplicationError(message: "The synthetic review requires a saved PDF.")
            }
            guard let ids = body?["jobIds"]?.array.compactMap(\.string), !ids.isEmpty, ids.count <= 20,
                  Set(ids).count == ids.count, ids.allSatisfy({ id in savedJobs.contains { $0["id"]?.string == id } }) else {
                throw MobileApplicationError(message: "Synthetic preparation needs distinct saved jobs.")
            }
            if mode == "required-profile", planCount > 0 {
                guard ids == ["synthetic-job-1"], savedJobs.count == 1, plans.isEmpty,
                      profileRevision == 1, (body?["answers"]?.object.values.allSatisfy { $0.object.isEmpty } ?? true) else {
                    throw MobileApplicationError(message: "The same job needs a new review after the old review was stopped.")
                }
            }
            if mode == "cv-rereview" && planCount > 0 {
                let answer = body?["answers"]?.object["synthetic-job-1"]?.object
                guard ids == ["synthetic-job-1"], savedJobs.count == 1,
                      answer?["comments"]?.string == "New CV-B answer",
                      answer?["consentStore"]?.bool == true,
                      answer?["consentMarketing"]?.bool == false else {
                    throw MobileApplicationError(message: "Synthetic CV-B review requires the same saved job and freshly entered answers.")
                }
            }
            if mode == "batch-required-answers" {
                let expected = Set((1...20).map { "synthetic-job-\($0)" })
                guard Set(ids) == expected, savedJobs.count == 20, plans.isEmpty else {
                    throw MobileApplicationError(message: "The same 20 jobs need a fresh unapproved review.")
                }
            }
            if testsReviewUpdate, planCount == 1 {
                let answer = body?["answers"]?.object["synthetic-job-1"]?.object
                guard Set(ids) == ["synthetic-job-1", "synthetic-job-2"], savedJobs.count == 2, plans.isEmpty,
                      attempts.count == 1, attempts[0]["state"]?.string == "cancelled",
                      answer?["consentMarketing"]?.bool == false else {
                    throw MobileApplicationError(message: "Retry requires the same stopped batch and its explicit No answer.")
                }
                if mode == "review-update-retry", !interruptedReviewUpdate {
                    interruptedReviewUpdate = true
                    throw URLError(.networkConnectionLost)
                }
            }
            planCount += 1
            let id = "synthetic-plan-\(planCount)"
            var items: [[String: ApplicationValue]] = ids.compactMap { jobID in
                guard let job = savedJobs.first(where: { $0["id"]?.string == jobID }) else { return nil }
                var summary: [String: ApplicationValue] = ["name": .string("Synthetic candidate")]
                if ["prefilled-choices", "prefilled-review", "cv-rereview"].contains(mode) && jobID == "synthetic-job-1" {
                    let shown: [String: ApplicationValue] = planCount == 1
                        ? ["comments": .string(mode == "cv-rereview" ? "Old CV-A answer" : "Shown message"),
                           "consentStore": .bool(true), "consentMarketing": .bool(mode == "cv-rereview")]
                        : body?["answers"]?.object[jobID]?.object ?? [:]
                    summary.merge(shown) { _, updated in updated }
                }
                var item: [String: ApplicationValue] = ["jobId": .string(jobID), "state": .string("ready"),
                    "job": .object(job), "payloadSummary": .object(summary)]
                if mode == "required-choices" {
                    if jobID == "synthetic-job-1" {
                        let answer = body?["answers"]?.object[jobID]?.object ?? [:]
                        item["payloadSummary"] = .object(summary.merging(answer) { _, value in value })
                        item["privacyPolicyUrl"] = .string("https://example.org/privacy")
                        if answer["consentStore"]?.bool != true || answer["consentMarketing"]?.bool == nil {
                            item["state"] = .string("blocked")
                            item["reason"] = .string("This employer requires: consentStore, consentMarketing. Review those fields before submitting.")
                        }
                    } else {
                        item["state"] = .string("blocked")
                        item["reason"] = .string("This employer has not connected an authorized application integration.")
                    }
                }
                if testsReopeningRequiredReview || (mode == "batch-required-answers" && ["synthetic-job-18", "synthetic-job-20"].contains(jobID))
                    || (testsReviewUpdate && jobID == "synthetic-job-1") {
                    let answer = body?["answers"]?.object[jobID]?.object ?? [:]
                    item["payloadSummary"] = .object(summary.merging(answer) { _, value in value })
                    if answer["consentMarketing"]?.bool == nil {
                        item["state"] = .string("blocked")
                        item["reason"] = .string("This employer requires: consentMarketing. Review those fields before submitting.")
                    }
                }
                if mode == "required-profile" {
                    if let phone = profile["phone"]?.string, !phone.isEmpty {
                        summary["phone"] = .string(phone)
                        item["payloadSummary"] = .object(summary)
                    } else {
                        item["state"] = .string("blocked")
                        item["reason"] = .string("This employer requires: phone. Review those fields before submitting.")
                    }
                }
                if includesReviewCV { item["resume"] = profile["resume"] }
                return item
            }
            if mode == "cooldown-review", items.count == 2 {
                items[1]["state"] = .string("rate_limited")
                items[1]["retryAt"] = .string(ISO8601DateFormatter().string(from: Date().addingTimeInterval(60)))
            }
            var plan: [String: ApplicationValue] = ["id": .string(id), "digest": .string("synthetic-digest-\(planCount)"),
                "profileRevision": .number(Double(profileRevision)),
                "expiresAt": .string(ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))),
                "items": .array(items.map(ApplicationValue.object))]
            if mode == "cooldown-review" { plan["approvalGeneration"] = .number(0) }
            plans.append(plan)
            attempts += items.enumerated().compactMap { index, item in
                if testsBlockedReviews, item["state"]?.string == "blocked" { return nil }
                var attempt: [String: ApplicationValue] = ["id": .string("synthetic-attempt-\(planCount)-\(index)"),
                    "state": .string("ready"), "url": item["job"]?.object["url"] ?? .null,
                    "planId": .string(id)]
                if mode == "cv-rereview" || testsReviewUpdate {
                    attempt["jobId"] = item["jobId"]
                    attempt["dispatchCount"] = .number(0)
                    attempt["dispatchedAt"] = .null
                    attempt["resumeName"] = .string(cvName)
                    attempt["profileRevision"] = .number(Double(profileRevision))
                }
                return attempt
            }
            if mode == "review-update-committed", planCount == 2 {
                throw URLError(.networkConnectionLost)
            }
            return ["ok": .bool(true), "plan": .object(plan)]
        case ("submit", "POST"):
            guard !testsBlockedReviews else {
                throw MobileApplicationError(message: "The blocked-review fixtures never submit applications.")
            }
            guard body?["approved"]?.bool == true,
                  let id = body?["planId"]?.string, let digest = body?["digest"]?.string,
                  let plan = plans.first(where: { $0["id"]?.string == id && $0["digest"]?.string == digest }) else {
                throw MobileApplicationError(message: "Synthetic approval requires the exact reviewed digest.")
            }
            attempts = attempts.map { row in
                guard row["planId"]?.string == id else { return row }
                var accepted = row
                accepted["state"] = .string("confirmed")
                // The next batch waits for verified test evidence, the same distinction a custom service must meet.
                accepted["provider"] = .string("lever")
                accepted["evidenceMode"] = .string("test")
                accepted["mode"] = .string("test")
                if let attemptID = accepted["id"]?.string {
                    accepted["applicationId"] = .string("synthetic-receipt-\(attemptID)")
                }
                return accepted
            }
            plans.removeAll { $0["id"]?.string == id }
            return ["ok": .bool(true), "plan": .object(plan),
                    "attempts": .array(attempts.map(ApplicationValue.object)), "activePlanIds": .array([])]
        case ("stop", "POST"):
            guard let id = body?["planId"]?.string, let plan = plans.first(where: { $0["id"]?.string == id }) else {
                throw MobileApplicationError(message: "Synthetic review already stopped.")
            }
            let lostStopReply = testsStopUpdate && !interruptedReviewUpdate
            let journalID = lostStopReply ? UUID().uuidString : nil
            if let journalID {
                try mutationIntentObserver?(ApplicationMutationIntent(journalID: journalID, route: route, workspaceId: workspaceID))
                interruptedReviewUpdate = true
            }
            defer { if let journalID { mutationFinishedObserver?(journalID) } }
            if lostStopReply && mode == "review-stop-unconfirmed" { throw URLError(.networkConnectionLost) }
            if mode == "cv-rereview" || testsBlockedReviews {
                guard body?["onlyIfUnapproved"]?.bool == true, plan["approvedAt"]?.string == nil else {
                    throw MobileApplicationError(message: "The acceptance fixture requires guarded stop before approval.")
                }
                attempts = attempts.map { row in
                    guard row["planId"]?.string == id else { return row }
                    var cancelled = row; cancelled["state"] = .string("cancelled")
                    return cancelled
                }
            }
            plans.removeAll { $0["id"]?.string == id }
            if lostStopReply { throw URLError(.networkConnectionLost) }
            return ["ok": .bool(true), "plan": .object(plan),
                    "attempts": .array(attempts.map(ApplicationValue.object)), "activePlanIds": .array([])]
        default:
            throw MobileApplicationError(message: "Synthetic current-search fixture cannot use this route.")
        }
    }
    func invalidate() {}
}
#endif
