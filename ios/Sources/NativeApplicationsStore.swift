#if canImport(Combine)
import Foundation
import Combine
import Security

@MainActor
protocol ApplicationTokenStore {
    func load(account: String) throws -> String?
    func save(_ token: String, account: String) throws
    func remove(account: String) throws
}

@MainActor
private final class ApplicationKeychain: ApplicationTokenStore {
    private let service = "CareerFinder.VerifiedApplications"
    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    func load(account: String) throws -> String? {
        var query = query(account)
        query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw MobileApplicationError(message: "Unlock this phone to restore its secure application connection.")
        }
        return String(data: data, encoding: .utf8)
    }
    func save(_ token: String, account: String) throws {
        let query = query(account)
        let update: [String: Any] = [kSecValueData as String: Data(token.utf8),
                                    kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query.merging(update) { _, new in new } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw MobileApplicationError(message: "The secure connection could not be saved on this phone.") }
    }
    func remove(account: String) throws {
        guard !account.isEmpty else { return }
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw MobileApplicationError(message: "The saved connection token could not be removed from this phone.")
        }
    }
}

/// Keep the Apple subject in the same device-only Keychain item as its session.
/// Older pairings keep their existing raw tokens and can be restored unchanged.
struct AppleWorkspaceBinding {
    let user: String
    let workspaceID: String
    let context: PhoneWorkspaceActionContext

    var valid: Bool {
        UUID(uuidString: workspaceID) != nil && Self.validUser(user)
    }

    static func validUser(_ user: String) -> Bool {
        !user.isEmpty && user.utf8.count <= 512 && user.utf8.allSatisfy { (33...126).contains($0) }
    }
}

private struct AppleWorkspaceCredential: Codable {
    static let prefix = "apple-v1/"
    let token: String
    let user: String
    let workspaceID: String
}

@MainActor
final class NativeApplicationsStore: ObservableObject {
    typealias ClientFactory = (URL, String?) throws -> any MobileApplicationServing
    typealias SavedCVSearchProjection = (profile: PhoneApplicationProfile, isPartial: Bool)
    // A possible name belongs to one import, never to the saved search or profile.
    struct CVNameChoice: Equatable {
        let source: UUID
        let context: ApplicationProfileEditContext
        let first: String
        let last: String
    }
    @Published private var cvNameChoice: CVNameChoice?
    private struct SearchPlanOwnership {
        let id: String
        let digest: String
        let revision: Int?
        let generation: UUID
        let current: @MainActor () -> Bool
    }
    @Published private var state = PhoneApplicationState()
    var remainingPhoneJobSlots: Int { max(0, 200 - state.jobs.count) }
    @Published private(set) var jobs: [[String: ApplicationValue]] = []
    @Published private(set) var attempts: [[String: ApplicationValue]] = []
    @Published private var hasFreshApplicationHistory = false
    @Published private(set) var plan: [String: ApplicationValue]?
    @Published private var pendingSearchReviewIDs: [String: UUID] = [:]
    private var searchPlanOwnership: SearchPlanOwnership?
    @Published private(set) var approvalResultUnconfirmed = false
    @Published private(set) var activePlanIDs: [String] = []
    @Published private(set) var recoverablePlans: [[String: ApplicationValue]] = []
    @Published private(set) var connected = false
    @Published private(set) var appleUserID: String?
    @Published private(set) var deletingAppleAccount = false
    @Published var appleDeletionNotice: String?
    @Published private(set) var busy = false
    @Published private(set) var readingSavedCV = false
    @Published private(set) var savedCVSearchIssue: String?
    private var savedCVRead: (source: UUID, scope: PhoneRecordScope, connection: UUID, ticket: UUID,
                              task: Task<SavedCVSearchProjection?, Never>)?
    /// The snapshot `addJob` just consumed. A second tap must not write it back.
    private var consumedOpportunityDraft: PhoneOpportunityDraft?
    @Published var message: String?
    @Published private(set) var mode = "local"
    @Published private(set) var liveSubmissionEnabled: Bool?
    @Published private(set) var linkedInProfileSupported: Bool?
    @Published private(set) var supportsApprovedJobIDs = false
    @Published private(set) var linkedInProfileSuggestion: LinkedInProfileSuggestion?
    @Published private(set) var currentSearchWorkspaceUsage: CurrentSearchWorkspaceUsage?
    @Published private(set) var requiresClientContinuation = false
    @Published private(set) var advancingApprovedApplication = false
    private(set) var selectionRevision = UUID()
    @Published var selected = Set<String>() {
        didSet { if selected != oldValue { selectionRevision = UUID() } }
    }
    @Published var answers: [String: [String: ApplicationValue]] = [:]
    @Published var profileEditing = false
    private var client: (any MobileApplicationServing)?
    private var storageReadable = true
    // A failed disconnect write disables this session in memory. The identical state still needs saving.
    private var disconnectWritePending = false
    var needsDisconnectCleanup: Bool {
        !connected && !state.connectionEnabled && (disconnectWritePending || state.credentialAccount != nil)
    }
    private var sessionGeneration = UUID()
    /// Local note editors stay valid across expiry and disconnect. A scope change parks the old id;
    /// clearing the active workspace drops it so a closed editor cannot rewrite removed notes.
    private var retainedDraftConnection = UUID()
    private var parkedDraftConnections: [UUID: Set<PhoneRecordScope>] = [:]
    private var linkedInSuggestionSession: UUID?
    private var linkedInSuggestionScope: PhoneRecordScope?
    private var contentGeneration = UUID()
    private var workspaceMutation = UUID()
    private var refreshTicket: UUID?
    private var operationTicket: UUID?
    private var continuationTicket: UUID?
    private var nextContinuationTime: TimeInterval = 0
    @Published private(set) var recoveryIntegrityFailed = false
    @Published private(set) var journalIntegrityFailed = false
    @Published private(set) var pendingRecovery: ApplicationReadMetadata?
    private var recoveryReferences: [PhoneRecoveryReference] = []
    private var pendingRecoveryOrigin: String?
    private var pendingRecoveryClient: (any MobileApplicationServing)?
    private var recoveryProfileEntries: [ApplicationLegacyText] = []
    private var recoveredDisplayAttempts: [[String: ApplicationValue]] = []
    private var validatedAcknowledgements = Set<String>()
    private var remoteJobs: [[String: ApplicationValue]] = []
    private let folder: URL
    private let credentials: any ApplicationTokenStore
    private let clientFactory: ClientFactory
    private let monotonicTime: () -> TimeInterval

    /// Cached rows are only a presentation source. Operational arrays above stay empty after restart.
    private var boundHistory: PhoneApplicationHistoryCache? {
        guard let history = state.savedApplicationHistory, history.matches(state) else { return nil }
        return history
    }
    var displayAttempts: [[String: ApplicationValue]] {
        guard !recoveryIntegrityFailed else { return hasFreshApplicationHistory ? attempts : [] }
        return hasFreshApplicationHistory ? attempts : boundHistory?.entries.map(\.value) ?? recoveredDisplayAttempts
    }
    var showingSavedApplicationHistory: Bool { !hasFreshApplicationHistory && (boundHistory != nil || !recoveredDisplayAttempts.isEmpty) }
    var hasFreshWorkspace: Bool { connected && hasFreshApplicationHistory }
    var canExportApplicationReceipts: Bool { hasFreshApplicationHistory && !attempts.isEmpty }
    var applicationHistorySavedAt: String? { showingSavedApplicationHistory ? boundHistory?.savedAt : nil }
    /// These counts describe the same display projection as Activity, never dispatch authority.
    var displayConfirmedApplicationCount: Int {
        displayAttempts.filter { MobileApplicationPolicy.isVerified($0) && $0["evidenceMode"]?.string == "live" }.count
    }
    var displayUncertainApplicationCount: Int {
        displayAttempts.filter { MobileApplicationPolicy.displayState($0) == "uncertain" }.count
    }
    /// Saved history is not an operational `attempts` array. Counts stay with those rows after relaunch.
    var showsApplicationActivityMetrics: Bool { !jobs.isEmpty || !displayAttempts.isEmpty }
    var profile: PhoneApplicationProfile { state.profile }
    var opportunityDraft: PhoneOpportunityDraft { state.opportunityDraft }
    var profileNeedsSync: Bool { state.profileNeedsSync }
    var revision: Int? { state.profileRevision }
    var latestServerRevision: Int? { state.latestServerRevision }
    var latestServerProfile: PhoneApplicationProfile? { state.latestServerProfile }
    var profileHasConflict: Bool { state.hasProfileConflict }
    var serviceAddress: String { state.serviceAddress }
    var connectionSetupAddress: String { MobileApplicationPolicy.connectionSetupAddress(state.serviceAddress) }
    var submissionAvailable: Bool { connected && (mode == "test" || liveSubmissionEnabled == true) }
    var workspaceScope: PhoneRecordScope { state.recordScope }
    var searchCVIdentifier: UUID? { state.searchCV?.id }
    var searchCVFilename: String? { state.searchCV?.filename }
    func matchesSearchCVBytes(_ bytes: Data) -> Bool { state.searchCV?.bytes == bytes }
    private var verifiedRetainedApplicationPDFSHA: String? {
        let profile = state.profile
        guard !profile.resumeRemoved, let sha = profile.resumeSHA256?.lowercased() else { return nil }
        if let pdf = profile.resumeData { return ApplicationReadWire.sha256(pdf) == sha ? sha : nil }
        guard !profile.resumeChanged, ApplicationProfileReadiness(profile: profile).resumeReady,
              let server = state.latestServerProfile, !server.resumeRemoved, server.resumeData == nil,
              server.resumeSHA256?.lowercased() == sha,
              server.resumeName == profile.resumeName, server.resumeSize == profile.resumeSize else { return nil }
        return sha
    }
    /// The old paired transition left only B-owned imported fields with no origin flag.
    var legacySeparateSearchFingerprint: String? {
        guard let search = state.searchCV,
              let source = state.profile.cvFieldOwnership.sourceSHA256?.lowercased(),
              let pdfSHA = state.profile.resumeSHA256?.lowercased(), pdfSHA != source,
              state.profile.cvFieldOwnership.fields.values.contains(where: {
                  if case .imported(_, nil) = $0 { return true }
                  return false
              }),
              !state.profile.cvFieldOwnership.fields.values.contains(where: {
                  if case .imported(_, let separate) = $0 { return separate != nil }
                  return false
              }),
              verifiedRetainedApplicationPDFSHA == pdfSHA,
              source == ApplicationReadWire.sha256(search.bytes) else { return nil }
        return source
    }
    /// The last verified A PDF read protects unflagged A fields even if search now points to B.
    var legacyPrimaryApplicationPDF: Bool {
        guard state.profile.cvFieldOwnership.fields.values.contains(where: {
                  if case .imported(_, nil) = $0 { return true }
                  return false
              }),
              let source = state.profile.cvFieldOwnership.sourceSHA256?.lowercased(),
              source == state.profile.resumeSHA256?.lowercased(),
              verifiedRetainedApplicationPDFSHA == source else { return false }
        return true
    }
    var applicationPDFMatchesSearchCV: Bool {
        guard let searchCV = state.searchCV, searchCV.filename.lowercased().hasSuffix(".pdf"),
              !state.profile.resumeRemoved, let resume = state.profile.resumeData,
              let digest = state.profile.resumeSHA256?.lowercased(), resume == searchCV.bytes else { return false }
        return digest == ApplicationReadWire.sha256(searchCV.bytes)
    }
    func canUseProfilePDFForSearch(originalProfile: PhoneApplicationProfile, expectedSearchCV: UUID?) -> Bool {
        guard state.searchCV?.id == expectedSearchCV else { return false }
        guard let searchCV = state.searchCV else { return true }
        guard !originalProfile.resumeRemoved, searchCV.filename.lowercased().hasSuffix(".pdf"),
              searchCV.filename.trimmingCharacters(in: MobileApplicationPolicy.serviceWhitespace)
                == originalProfile.resumeName.trimmingCharacters(in: MobileApplicationPolicy.serviceWhitespace),
              let digest = originalProfile.resumeSHA256?.lowercased() else { return false }
        return digest == ApplicationReadWire.sha256(searchCV.bytes)
    }
    var savedCVSearch: (profile: PhoneApplicationProfile, isPartial: Bool)? {
        guard let saved = state.searchCV,
              saved.queryPrivacyRevision == PhoneSearchCV.currentQueryPrivacyRevision else { return nil }
        return (saved.searchProfile, saved.isPartial)
    }
    func resolveSavedCVSearch(using decode: @escaping @Sendable (Data, String) async throws -> SavedCVSearchProjection) async -> SavedCVSearchProjection? {
        guard let source = state.searchCV else { return nil }
        if let saved = savedCVSearch { return saved }
        guard (source.queryPrivacyRevision ?? 0) < PhoneSearchCV.currentQueryPrivacyRevision else {
            savedCVSearchIssue = "This saved CV needs a newer version of Career Finder."
            return nil
        }
        let scope = state.recordScope, connection = sessionGeneration
        let task: Task<SavedCVSearchProjection?, Never>
        if let pending = savedCVRead, pending.source == source.id,
           pending.scope == scope, pending.connection == connection {
            task = pending.task
        } else {
            cancelSavedCVRead()
            readingSavedCV = true
            let ticket = UUID()
            task = Task { @MainActor in
                defer {
                    if self.savedCVRead?.ticket == ticket {
                        self.savedCVRead = nil
                        self.readingSavedCV = false
                    }
                }
                let read = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    let projection = try await decode(source.bytes, source.filename)
                    try Task.checkCancellation()
                    return projection
                }
                do {
                    let projection = try await withTaskCancellationHandler(operation: {
                        try await read.value
                    }, onCancel: { read.cancel() })
                    guard !Task.isCancelled, self.sessionGeneration == connection,
                          self.state.recordScope == scope, let current = self.state.searchCV,
                          current.id == source.id, current.queryPrivacyRevision == source.queryPrivacyRevision else { return nil }
                    var next = self.state
                    next.searchCV = current.replacingSearchProjection(projection.profile,
                        isPartial: current.isPartial || projection.isPartial)
                    try self.persist(next)
                    self.savedCVSearchIssue = nil
                    return self.savedCVSearch
                } catch {
                    if !Task.isCancelled, self.sessionGeneration == connection,
                       self.state.recordScope == scope, self.state.searchCV?.id == source.id {
                        self.savedCVSearchIssue = error.localizedDescription
                    }
                    return nil
                }
            }
            savedCVRead = (source.id, scope, connection, ticket, task)
        }
        let result = await task.value
        guard !Task.isCancelled, sessionGeneration == connection,
              state.recordScope == scope, state.searchCV?.id == source.id else { return nil }
        return result
    }
    private func cancelSavedCVRead() {
        savedCVRead?.task.cancel()
        savedCVRead = nil
        readingSavedCV = false
        savedCVSearchIssue = nil
    }
    var heldPlanIDs: [String] { state.submissionHolds.filter { $0.scope == state.recordScope }.map(\.planID) }
    var hasSubmissionHold: Bool { activePlanIDs.contains(where: state.holdsSubmission) }
    var workspaceActionContext: PhoneWorkspaceActionContext {
        PhoneWorkspaceActionContext(scope: state.recordScope, connection: sessionGeneration, content: workspaceMutation)
    }
    private var unpairedDraft: PhoneWorkspaceDraft? {
        guard !state.recordScope.isLocal else { return nil }
        return state.workspaceDrafts.first { $0.scope.isLocal }
    }
    var unpairedDraftSummary: (hasProfile: Bool, searchCVFilename: String?)? {
        guard let source = unpairedDraft,
              source.profile.hasContent || !source.jobs.isEmpty || source.opportunityDraft.hasContent || source.searchCV != nil else { return nil }
        return (source.profile.hasContent, source.searchCV?.filename)
    }
    var savedWorkspaceScopes: [PhoneRecordScope] { state.workspaceDrafts.map(\.scope) }
    var unfinishedRecordDrafts: [PhoneRecordDraftCheckpoint] {
        state.recordDrafts.filter { $0.scope == state.recordScope }
    }
    var recoveredRecordDrafts: [PhoneRecordDraftCheckpoint] {
        state.recordDraftAlternatives.filter { $0.scope == state.recordScope }
    }
    var recoveredOpportunityDrafts: [PhoneOpportunityDraft] {
        state.recoveredOpportunityDrafts.filter { $0.scope == state.recordScope }.map(\.draft)
    }
    var profileReadiness: ApplicationProfileReadiness { ApplicationProfileReadiness(profile: profile) }
    var preparationProfileSetup: (title: String, choosePDF: Bool)? {
        if profileNeedsSync || profileEditing { return ("Review your application profile", false) }
        let readiness = profileReadiness
        if !readiness.resumeReady { return ("Choose a PDF CV", true) }
        if !readiness.nameReady || !readiness.emailReady { return (readiness.nextAction, false) }
        return nil
    }
    /// Apple uses a separate workspace. Browser linking can only affect a browser workspace.
    var offersHostedLinkedInSignIn: Bool {
        appleUserID == nil && MobileApplicationPolicy.isHostedService(state.serviceAddress)
    }
    func currentLinkedInSuggestion(for context: ApplicationProfileEditContext) -> LinkedInProfileSuggestion? {
        guard connected, hasFreshWorkspace, offersHostedLinkedInSignIn,
              !hasConflict(for: context),
              context.matches(state), linkedInSuggestionSession == sessionGeneration,
              linkedInSuggestionScope == state.recordScope else { return nil }
        return linkedInProfileSuggestion
    }
    private func recordScope(for job: [String: ApplicationValue]) -> PhoneRecordScope {
        if let id = job["id"]?.string, id.hasPrefix("record-"),
           let record = state.applicationRecords.first(where: { "record-" + $0.id == id }) { return record.scope }
        let identity = MobileApplicationPolicy.savedPresentationIdentity(job["url"]?.string ?? "")
        if job["localOnly"]?.bool == true && !state.recordScope.isLocal,
           !state.applicationRecords.contains(where: { $0.scope == state.recordScope && $0.identity == identity }),
           state.applicationRecords.contains(where: { $0.scope.isLocal && $0.identity == identity }) { return PhoneRecordScope() }
        return state.recordScope
    }
    func recordVersions(for job: [String: ApplicationValue]) -> [PhoneOpportunityRecord] {
        let identity = MobileApplicationPolicy.savedPresentationIdentity(job["url"]?.string ?? ""), scope = recordScope(for: job)
        return state.applicationRecords.filter { $0.scope == scope && $0.identity == identity }
            .sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
    }
    func currentRecord(for job: [String: ApplicationValue]) -> PhoneOpportunityRecord? {
        let active = recordVersions(for: job).filter { !$0.archived }
        return active.count == 1 ? active[0] : nil
    }
    func isMarkedApplied(_ job: [String: ApplicationValue]) -> Bool {
        let strict = MobileApplicationPolicy.jobIdentity(job["url"]?.string ?? "")
        let scope = recordScope(for: job)
        return state.applicationRecords.contains {
            $0.scope == scope && !$0.archived && $0.appliedElsewhere && MobileApplicationPolicy.jobIdentity($0.job.url) == strict
        }
    }
    func canDraftFollowUp(for job: [String: ApplicationValue]) -> Bool {
        let identity = MobileApplicationPolicy.jobIdentity(job["url"]?.string ?? "")
        guard storageReadable, !identity.isEmpty else { return false }
        let active = recordVersions(for: job).filter { !$0.archived }
        guard active.count <= 1 else { return false }
        if let record = active.first {
            guard record.stage != .closed, record.stage != .offer,
                  MobileApplicationPolicy.jobIdentity(record.job.url) == identity else { return false }
            if record.appliedElsewhere && record.stage.marksApplied { return true }
        }
        return displayAttempts.contains { attempt in
            attempt["evidenceMode"]?.string == "live" && MobileApplicationPolicy.isVerified(attempt)
                && ApplicationPostingIdentity.agreedIdentity(attempt, jobs: jobs) == identity
        }
    }
    /// The Saved Applied filter follows the private record shown on the row.
    /// A second link that differs only by query order stays unmarked for application duplicate protection.
    func hasVisibleAppliedRecord(_ job: [String: ApplicationValue]) -> Bool {
        recordVersions(for: job).contains { !$0.archived && $0.appliedElsewhere }
    }
    func followUpDay(for job: [String: ApplicationValue]) -> String? {
        recordVersions(for: job).compactMap(\.activeFollowUp).min()
    }
    private var followUpDaysPerJob: [String] {
        // Saved shows one row per job and workspace, with the earliest active follow-up in a conflict.
        var earliest: [PhoneRecordScope: [String: String]] = [:]
        for record in state.applicationRecords where record.scope.isLocal || record.scope == state.recordScope {
            guard let day = record.activeFollowUp else { continue }
            let previous = earliest[record.scope]?[record.identity] ?? day
            earliest[record.scope, default: [:]][record.identity] = min(previous, day)
        }
        return earliest.values.flatMap { $0.values }
    }
    var activeFollowUpDays: [String] { Set(followUpDaysPerJob).sorted() }
    func dueFollowUpCount(on day: String) -> Int? {
        guard storageReadable else { return nil }
        return followUpDaysPerJob.filter { $0 <= day }.count
    }
    var savedOpportunities: [[String: ApplicationValue]] {
        var values = jobs
        let visible = state.applicationRecords.filter { record in
            (record.scope == state.recordScope || record.scope.isLocal) && !record.archived &&
                (record.meaningful || state.applicationRecords.contains { $0.archived && $0.meaningful && $0.scope == record.scope && $0.identity == record.identity })
        }
        for record in visible {
            if !values.contains(where: { MobileApplicationPolicy.savedPresentationIdentity($0["url"]?.string ?? "") == record.identity
                && recordScope(for: $0) == record.scope }) {
                values.append(record.job.applicationJob(id: "record-" + record.id))
            }
        }
        return values
    }
    func savedOpportunity(_ id: String) -> [String: ApplicationValue]? { savedOpportunities.first { $0["id"]?.string == id } }
    /// A replaced link can reopen its one remaining row while the workspace owner is unchanged.
    /// Two records for that posting stay separate until the person chooses one.
    /// An unrelated workspace switch does not retarget the open detail.
    func savedDetailOpportunity(id: String, rememberedIdentity: String?, rememberedOwner: PhoneSavedComparisonOwner? = nil,
                                rememberedRecordScope: PhoneRecordScope? = nil) -> [String: ApplicationValue]? {
        if let rememberedOwner, rememberedOwner != savedComparisonOwner { return nil }
        let opportunities = savedOpportunities
        if rememberedRecordScope == nil, let current = opportunities.first(where: { $0["id"]?.string == id }) {
            return current
        }
        guard let rememberedIdentity else { return nil }
        let matches = opportunities.filter { job in
            if let rememberedRecordScope, recordScope(for: job) != rememberedRecordScope { return false }
            return MobileApplicationPolicy.savedPresentationIdentity(job["url"]?.string ?? "") == rememberedIdentity
        }
        if let current = matches.first(where: { $0["id"]?.string == id }) { return current }
        return matches.count == 1 ? matches[0] : nil
    }
    var savedComparisonOwner: PhoneSavedComparisonOwner {
        PhoneSavedComparisonOwner(scope: state.recordScope, connection: sessionGeneration)
    }
    /// Selections span the Saved filters and need two usable application links in this workspace.
    var savedComparisonChoices: [String: PhoneSavedComparisonKey] {
        let rows = savedOpportunities
        guard rows.count >= 2 else { return [:] }
        let rowsByID = Dictionary(grouping: rows) { $0["id"]?.string ?? "" }
        var choices: [String: PhoneSavedComparisonKey] = [:]
        for matches in rowsByID.values where matches.count == 1 {
            let row = matches[0]
            guard let key = savedComparisonKey(in: row), PhoneRecordJob(row).valid else { continue }
            choices[key.rowID] = key
        }
        return Set(choices.values.map(\.applicationIdentity)).count >= 2 ? choices : [:]
    }

    func savedComparisonKey(for job: [String: ApplicationValue]) -> PhoneSavedComparisonKey? {
        guard let id = job["id"]?.string, !id.isEmpty, let url = job["url"]?.string,
              MobileApplicationPolicy.jobURL(url) != nil else { return nil }
        let matches = savedOpportunities.filter { $0["id"]?.string == id }
        guard matches.count == 1, let key = savedComparisonKey(in: matches[0]),
              key.identity == MobileApplicationPolicy.savedPresentationIdentity(url) else { return nil }
        return key
    }

    private func savedComparisonKey(in row: [String: ApplicationValue]) -> PhoneSavedComparisonKey? {
        guard let id = row["id"]?.string, !id.isEmpty, let url = row["url"]?.string,
              MobileApplicationPolicy.jobURL(url) != nil, PhoneSavedJobMetadata.valid(row) else { return nil }
        return PhoneSavedComparisonKey(owner: savedComparisonOwner, recordScope: recordScope(for: row), rowID: id,
            identity: MobileApplicationPolicy.savedPresentationIdentity(url), applicationIdentity: MobileApplicationPolicy.jobIdentity(url))
    }

    func savedComparisonItem(for key: PhoneSavedComparisonKey) -> PhoneSavedComparisonItem? {
        guard key.owner == savedComparisonOwner else { return nil }
        let matches = savedOpportunities.filter { $0["id"]?.string == key.rowID }
        guard matches.count == 1, let row = matches.first, savedComparisonKey(in: row) == key else { return nil }
        let active = recordVersions(for: row).filter { !$0.archived }
        let record = active.count == 1 ? active[0] : nil
        let facts = record.map { PhoneSavedJobMetadata.preserving(row, from: $0.job.applicationJob(id: key.rowID)) } ?? row
        let job = PhoneRecordJob(facts)
        guard job.valid else { return nil }
        return PhoneSavedComparisonItem(key: key, job: job, recordOnly: row["recordOnly"]?.bool == true,
            stage: PhoneSavedComparisonFacts.stage(activeRecords: active.count, recorded: record?.stage),
            followUpOn: record?.followUpOn.isEmpty == false ? record?.followUpOn : nil,
            conflictingRecords: active.count > 1)
    }
    /// Reads only: opening a comparison cannot select Apply jobs, write drafts, or contact a service.
    /// Query order can leave two Saved rows for one posting. Those rows stay comparable.
    /// A second copy of the same application link does not.
    func savedComparisonItems(_ keys: [PhoneSavedComparisonKey]) -> [PhoneSavedComparisonItem]? {
        guard keys.count == 2, keys[0].rowID != keys[1].rowID,
              keys[0].applicationIdentity != keys[1].applicationIdentity else { return nil }
        let items = keys.compactMap(savedComparisonItem)
        return items.count == 2 ? items : nil
    }
    private var localAppliedIdentities: Set<String> {
        Set(jobs.filter(isMarkedApplied).compactMap { $0["url"]?.string }.map(MobileApplicationPolicy.jobIdentity))
    }
    private func planContainsMarkedApplication(_ value: [String: ApplicationValue]) -> Bool {
        value["items"]?.array.contains { raw in
            let item = raw.object
            guard ["ready", "rate_limited"].contains(item["state"]?.string ?? "") else { return false }
            let job = jobs.first { $0["id"] == item["jobId"] } ?? item["job"]?.object ?? [:]
            return isMarkedApplied(job)
        } == true
    }
    private func planHasStartedAttempt(_ id: String) -> Bool {
        attempts.contains { row in
            guard row["planId"]?.string == id else { return false }
            // Prepare itself records ready or blocked attempts. Only dispatch or
            // a later outcome makes an unapproved Stop unsafe to infer locally.
            return !["ready", "blocked"].contains(row["state"]?.string ?? "")
                || (row["dispatchCount"]?.integer ?? 0) != 0
                || row["dispatchedAt"]?.string != nil
        }
    }
    /// Older services omit a fully blocked prepare response from the workspace review list.
    /// It can display its reasons and collect edits, but only a new prepare can create ready items.
    private func blockedReviewMissingFromWorkspace(_ review: [String: ApplicationValue],
                                                   checkingHeldUpdate: Bool = false) -> [String: ApplicationValue]? {
        guard let id = review["id"]?.string, !id.isEmpty, review["approvedAt"]?.string == nil,
              let items = review["items"]?.array, !items.isEmpty,
              items.allSatisfy({ $0.object["state"]?.string == "blocked" }),
              checkingHeldUpdate || !state.holdsSubmission(id), !activePlanIDs.contains(id),
              !recoverablePlans.contains(where: { $0["id"]?.string == id }),
              !attempts.contains(where: { $0["planId"]?.string == id }) else { return nil }
        return review
    }
    private func confirmsUnsentReviewStop(_ review: [String: ApplicationValue], id: String) -> Bool {
        let ready = (review["items"]?.array.map(\.object) ?? []).filter { $0["state"]?.string == "ready" }
        let expected = Set(ready.compactMap { ApplicationPostingIdentity.agreedIdentity($0, jobs: jobs) })
        let receipts = attempts.filter { $0["planId"]?.string == id }
        guard !ready.isEmpty, expected.count == ready.count, receipts.count == ready.count,
              receipts.allSatisfy({ $0["state"]?.string == "cancelled" && $0["dispatchCount"]?.integer == 0
                  && ($0["dispatchedAt"] == nil || $0["dispatchedAt"] == .null) }) else { return false }
        return ApplicationPostingIdentity.matchesPreparedBatch(receipts, batchIdentities: expected, jobs: jobs)
    }
    private func holdUnapprovedSearchReview(_ candidate: [String: ApplicationValue], id: String, revision: Int?) -> Bool {
        guard candidate["id"]?.string == id, !id.isEmpty, id.utf16.count <= 200,
              candidate["approvedAt"]?.string == nil,
              !recoverablePlans.contains(where: { $0["id"]?.string == id && $0["digest"] != candidate["digest"] }),
              ApplicationReviewPolicy.current(candidate, revision: revision),
              candidate["items"]?.array.allSatisfy({ ["ready", "blocked"].contains($0.object["state"]?.string ?? "") }) == true,
              !activePlanIDs.contains(id), !planHasStartedAttempt(id) else { return false }
        return retainStopHolds([id], clearReview: false)
    }
    private func continuationConflictsWithPrivateRecords(_ id: String) -> Bool {
        let applied = Set(state.applicationRecords.filter { $0.scope == state.recordScope && !$0.archived && $0.appliedElsewhere }
            .map { MobileApplicationPolicy.jobIdentity($0.job.url) }).union(localAppliedIdentities)
        guard !applied.isEmpty else { return false }
        guard let review = ([plan].compactMap { $0 } + recoverablePlans).first(where: { $0["id"]?.string == id }),
              let items = review["items"]?.array, !items.isEmpty else { return true }
        for raw in items {
            let item = raw.object
            guard ["ready", "rate_limited"].contains(item["state"]?.string ?? "") else { continue }
            let known = jobs.first(where: { $0["id"] == item["jobId"] })
            guard let url = item["job"]?.object["url"]?.string ?? known?["url"]?.string,
                  MobileApplicationPolicy.jobURL(url) != nil else { return true }
            if applied.contains(MobileApplicationPolicy.jobIdentity(url)) { return true }
        }
        return false
    }
    func recordEditContext(for job: [String: ApplicationValue]) -> PhoneRecordEditContext? {
        let active = recordVersions(for: job).filter { !$0.archived }
        guard active.count <= 1 else { return nil }
        let snapshot = PhoneRecordJob(job)
        guard snapshot.valid else { return nil }
        return PhoneRecordEditContext(scope: recordScope(for: job), identity: snapshot.identity, job: snapshot,
            connection: sessionGeneration, recordID: active.first?.id, revision: active.first?.revision)
    }
    func recordChoiceContext(for job: [String: ApplicationValue]) -> PhoneRecordChoiceContext {
        PhoneRecordChoiceContext(scope: recordScope(for: job), identity: MobileApplicationPolicy.savedPresentationIdentity(job["url"]?.string ?? ""),
            connection: sessionGeneration, versions: Dictionary(uniqueKeysWithValues: recordVersions(for: job).map { ($0.id, $0.revision) }))
    }
    private func activeApplicationBlocksRecordChange(_ identity: String) -> Bool {
        let reviews = [plan].compactMap { $0 } + recoverablePlans
        for id in activePlanIDs {
            guard let review = reviews.first(where: { $0["id"]?.string == id }),
                  let items = review["items"]?.array, !items.isEmpty else { return true }
            for raw in items {
                let item = raw.object
                let job = item["job"]?.object ?? [:]
                let known = jobs.first(where: { $0["id"] == item["jobId"] })
                guard let url = job["url"]?.string ?? known?["url"]?.string,
                      MobileApplicationPolicy.jobURL(url) != nil else { return true }
                if MobileApplicationPolicy.savedPresentationIdentity(url) == identity { return true }
            }
        }
        return false
    }
    private func checkUnpairedRecordAdoption(_ identity: String) throws {
        guard !state.recordScope.isLocal else { return }
        let alreadyApplied = state.applicationRecords.contains { $0.scope == state.recordScope && $0.identity == identity && !$0.archived && $0.appliedElsewhere }
        let incomingApplied = state.applicationRecords.contains { $0.scope.isLocal && $0.identity == identity && !$0.archived && $0.appliedElsewhere }
        if incomingApplied && !alreadyApplied && activeApplicationBlocksRecordChange(identity) {
            throw MobileApplicationError(message: "Stop the approved application in Apply before associating this applied record. Its notes, dates and earlier versions stay on this phone.")
        }
    }
    func recordAdoptionContext(for job: [String: ApplicationValue]) -> PhoneRecordAdoptionContext? {
        guard connected, !busy, !state.recordScope.isLocal, recordScope(for: job).isLocal else { return nil }
        let identity = MobileApplicationPolicy.savedPresentationIdentity(job["url"]?.string ?? "")
        let source = state.applicationRecords.filter { $0.scope.isLocal && $0.identity == identity }
        guard !source.isEmpty else { return nil }
        let destination = state.applicationRecords.filter { $0.scope == state.recordScope && $0.identity == identity }
        return PhoneRecordAdoptionContext(identity: identity, destination: state.recordScope, connection: sessionGeneration,
            sourceVersions: Dictionary(uniqueKeysWithValues: source.map { ($0.id, $0.revision) }),
            destinationVersions: Dictionary(uniqueKeysWithValues: destination.map { ($0.id, $0.revision) }))
    }
    /// Saved records are compared in place. Unfinished edits for those same records move with them.
    /// A workspace that already has its own edit keeps that edit current and parks the phone edit for recovery.
    private func carryAdoptedDrafts(identity: String, movedIDs: Set<String>, destination: PhoneRecordScope, into next: inout PhoneApplicationState) throws {
        func belongs(_ draft: PhoneRecordDraftCheckpoint) -> Bool {
            draft.scope.isLocal && draft.identity == identity && (draft.recordID == nil || movedIDs.contains(draft.recordID!))
        }
        let carried = next.recordDrafts.filter(belongs) + next.recordDraftAlternatives.filter(belongs)
        guard !carried.isEmpty else { return }
        let active = next.applicationRecords.filter { $0.scope == destination && $0.identity == identity && !$0.archived }
        var moved: [PhoneRecordDraftCheckpoint] = []
        var sources: [PhoneRecordDraftCheckpoint] = []
        for draft in carried {
            var copy = draft
            copy.scope = destination
            if active.count == 1, copy.recordID == nil || copy.recordID == active[0].id {
                copy.recordID = active[0].id
                copy.revision = active[0].revision
            }
            guard copy.valid else { continue }
            moved.append(copy)
            sources.append(draft)
        }
        guard !moved.isEmpty else { return }
        next.recordDrafts.removeAll { sources.contains($0) }
        next.recordDraftAlternatives.removeAll { sources.contains($0) }
        let destinationHasCurrentDraft = next.recordDrafts.contains { $0.scope == destination && $0.identity == identity }
        for draft in moved where !storesDraftVersion(next, draft) {
            let canRestoreInEditor = active.count == 1 && !destinationHasCurrentDraft
                && !next.recordDrafts.contains { $0.scope == destination && $0.identity == identity }
            if canRestoreInEditor { next.recordDrafts.append(draft) }
            else { next.recordDraftAlternatives.append(draft) }
        }
        guard next.recordDrafts.count + next.recordDraftAlternatives.count <= 200 else {
            throw MobileApplicationError(message: "This phone already keeps 200 unfinished edits. Existing drafts were kept.")
        }
    }
    @discardableResult
    func adoptUnpairedRecord(_ context: PhoneRecordAdoptionContext) -> Bool {
        guard connected, !busy, context.connection == sessionGeneration,
              context.destination == state.recordScope, !context.destination.isLocal else {
            message = "The connection changed. Your separate phone record is kept; reopen it before choosing a workspace."; return false
        }
        let source = state.applicationRecords.filter { $0.scope.isLocal && $0.identity == context.identity }
        let destination = state.applicationRecords.filter { $0.scope == context.destination && $0.identity == context.identity }
        guard !source.isEmpty, Dictionary(uniqueKeysWithValues: source.map { ($0.id, $0.revision) }) == context.sourceVersions,
              Dictionary(uniqueKeysWithValues: destination.map { ($0.id, $0.revision) }) == context.destinationVersions else {
            message = "These private records changed. They are kept; compare their current versions before choosing a workspace."; return false
        }
        do {
            try checkUnpairedRecordAdoption(context.identity)
            var next = state
            for index in next.applicationRecords.indices where context.sourceVersions[next.applicationRecords[index].id] != nil {
                next.applicationRecords[index].scope = context.destination
                next.applicationRecords[index].revision += 1
            }
            // The saved notes stay intact. Carry this posting's unfinished edits into the same workspace
            // so a different saved note does not hide the draft the person had not saved yet.
            try carryAdoptedDrafts(identity: context.identity, movedIDs: Set(context.sourceVersions.keys), destination: context.destination, into: &next)
            try persist(next)
            plan = nil; contentGeneration = UUID(); refreshTicket = nil
            message = "This private record is now kept with the connected workspace on this phone. Its bookmark was not changed, and no notes were uploaded."
            return true
        } catch { message = error.localizedDescription; return false }
    }
    @discardableResult
    func saveRecord(_ draft: PhoneRecordDraft, context: PhoneRecordEditContext, confirmNotApplied: Bool = false, now: Date = Date()) -> Bool {
        if busy || context.connection != sessionGeneration {
            // Commit stays on the current session. An unfinished note for this phone is checkpointed first.
            if context.scope == state.recordScope || context.scope.isLocal {
                if keepRecordDraft(draft, context: context) {
                    message = "The connection changed or is busy. Your record draft is kept; reopen this opportunity before saving."
                }
            } else {
                message = "The workspace changed. Keep this editor open and reconnect to the original workspace before saving its draft."
            }
            return false
        }
        guard savedOpportunities.contains(where: { MobileApplicationPolicy.savedPresentationIdentity($0["url"]?.string ?? "") == context.identity
            && recordScope(for: $0) == context.scope }) else {
            if keepRecordDraft(draft, context: context) {
                message = "This opportunity changed or was removed. Your record draft is kept; reopen its current details before saving."
            }
            return false
        }
        let active = state.applicationRecords.filter { $0.scope == context.scope && $0.identity == context.identity && !$0.archived }
        let base = active.first
        guard active.count <= 1, base?.id == context.recordID, base?.revision == context.revision else {
            if keepRecordDraft(draft, context: context) {
                message = "This record changed. Your draft is kept; compare the saved version before replacing it."
            }
            return false
        }
        guard PhoneRecordDay.valid(draft.appliedOn), PhoneRecordDay.valid(draft.followUpOn),
              draft.appliedOn.isEmpty || draft.appliedOn == base?.appliedOn || draft.appliedOn <= PhoneRecordDay.string(now) else {
            message = "Choose a real date. The application date can be blank, or today or earlier."; return false
        }
        let applied = draft.stage.marksApplied || (base?.appliedElsewhere == true &&
            (draft.stage == .closed || draft.stage == .saved && base?.stage == .saved && !confirmNotApplied))
        if base?.appliedElsewhere == true && !applied && !confirmNotApplied {
            message = "Confirm Mark as not applied before clearing your applied record."; return false
        }
        if applied != (base?.appliedElsewhere ?? false), activeApplicationBlocksRecordChange(context.identity) {
            if keepRecordDraft(draft, context: context) {
                message = "Stop your queued applications in Apply before changing the applied mark. Your notes draft is kept."
            }
            return false
        }
        var record = base ?? PhoneOpportunityRecord(scope: context.scope, job: context.job)
        let facts = PhoneSavedJobMetadata.preserving(context.job.applicationJob(id: "record"), from: record.job.applicationJob(id: "record"))
        record.job.sourceName = facts["sourceName"]?.string; record.job.checkedAt = facts["checkedAt"]?.string
        record.stage = draft.stage; record.appliedElsewhere = applied; record.appliedOn = draft.appliedOn
        record.followUpOn = draft.followUpOn; record.note = draft.note
        guard MobileApplicationPolicy.manualResumeNameIsValid(draft.manualResumeName) else {
            message = MobileApplicationPolicy.manualResumeNameError; return false
        }
        let manualName = draft.manualResumeName?.trimmingCharacters(in: .whitespacesAndNewlines)
        record.manualResumeName = manualName?.isEmpty == false ? manualName : nil
        record.revision = (base?.revision ?? 0) + 1; record.updatedAt = ISO8601DateFormatter().string(from: now)
        guard record.valid else { message = "Keep the note to 2,000 characters and use readable plain text. Your draft is kept."; return false }
        do {
            var next = state
            next.applicationRecords.removeAll { $0.id == record.id }; next.applicationRecords.append(record)
            // This save replaces the open revision only. A refused edit from another revision stays choosable.
            next.recordDrafts.removeAll {
                $0.scope == context.scope && $0.identity == context.identity
                    && $0.recordID == context.recordID && $0.revision == context.revision
            }
            guard next.applicationRecords.count <= 1_000 else { throw MobileApplicationError(message: "This phone has reached its private record limit. Your existing records and this draft are kept.") }
            try persist(next)
            if applied != (base?.appliedElsewhere ?? false) { plan = nil; contentGeneration = UUID(); refreshTicket = nil }
            message = "Your application record is saved on this phone. No employer was contacted."
            return true
        } catch { message = error.localizedDescription; return false }
    }
    @discardableResult
    func useRecordVersion(_ id: String, context: PhoneRecordChoiceContext) -> Bool {
        guard !busy, context.connection == sessionGeneration else { message = "The connection changed. Reopen this record before choosing a version."; return false }
        let versions = state.applicationRecords.filter { $0.scope == context.scope && $0.identity == context.identity }
        guard Dictionary(uniqueKeysWithValues: versions.map { ($0.id, $0.revision) }) == context.versions,
              let chosen = versions.first(where: { $0.id == id }) else {
            message = "These records changed. Review their latest versions before choosing."; return false
        }
        // Choosing historical notes and dates never reverses a deliberate not-applied correction.
        // Only a new explicit stage edit or job import can introduce a new applied mark.
        let applied = versions.contains { !$0.archived && $0.appliedElsewhere }
        do {
            var next = state
            let updatedAt = ISO8601DateFormatter().string(from: Date())
            for index in next.applicationRecords.indices where context.versions[next.applicationRecords[index].id] != nil
                && !next.applicationRecords[index].archived {
                next.applicationRecords[index].archived = chosen.archived || next.applicationRecords[index].id != id
                next.applicationRecords[index].revision += 1
                next.applicationRecords[index].updatedAt = updatedAt
                if next.applicationRecords[index].id == id { next.applicationRecords[index].appliedElsewhere = applied }
            }
            if chosen.archived {
                var restored = chosen
                restored.id = UUID().uuidString; restored.archived = false; restored.revision = 1; restored.updatedAt = updatedAt
                restored.appliedElsewhere = applied
                if !applied && chosen.appliedElsewhere { restored.stage = .saved }
                next.applicationRecords.append(restored)
            }
            guard next.applicationRecords.count <= 1_000 else {
                throw MobileApplicationError(message: "This phone has reached its private record limit. Your current record and earlier versions were kept unchanged.")
            }
            try persist(next); plan = nil; contentGeneration = UUID(); refreshTicket = nil
            message = "Your chosen record is current. Earlier versions are kept on this phone."
            return true
        } catch { message = error.localizedDescription; return false }
    }
    func removalContext(_ id: String) -> PhoneLocalRemovalContext? {
        guard !busy, let job = jobs.first(where: { $0["id"]?.string == id }), job["localOnly"]?.bool == true,
              state.jobs.contains(where: { $0["id"]?.string == id }), activePlanIDs.isEmpty else { return nil }
        let identity = MobileApplicationPolicy.savedPresentationIdentity(job["url"]?.string ?? "")
        let applicationIdentity = MobileApplicationPolicy.jobIdentity(job["url"]?.string ?? "")
        let references = ([plan].compactMap { $0 } + recoverablePlans).contains { review in
            review["items"]?.array.contains { item in
                item.object["jobId"]?.string == id || item.object["job"]?.object["url"]?.string.map(MobileApplicationPolicy.jobIdentity) == applicationIdentity
            } == true
        }
        guard !references else { return nil }
        return PhoneLocalRemovalContext(id: id, identity: identity, connection: sessionGeneration,
            title: job["title"]?.string ?? "Opportunity", company: job["company"]?.string ?? "",
            keepsRecord: recordVersions(for: job).contains(where: \.meaningful))
    }
    @discardableResult
    func removeLocalJob(_ context: PhoneLocalRemovalContext) -> Bool {
        guard context.connection == sessionGeneration, let current = removalContext(context.id), current.identity == context.identity else {
            message = "This opportunity changed or is part of a review. It was kept; refresh before removing it."; return false
        }
        do {
            var next = state
            if let job = jobs.first(where: { $0["id"]?.string == context.id }) {
                let scope = recordScope(for: job)
                for index in next.applicationRecords.indices where next.applicationRecords[index].scope == scope
                    && next.applicationRecords[index].identity == context.identity && !next.applicationRecords[index].archived {
                    var snapshot = next.applicationRecords[index].job
                    let facts = PhoneSavedJobMetadata.preserving(job, from: snapshot.applicationJob(id: context.id))
                    snapshot.sourceName = facts["sourceName"]?.string; snapshot.checkedAt = facts["checkedAt"]?.string
                    if snapshot != next.applicationRecords[index].job {
                        next.applicationRecords[index].job = snapshot
                        next.applicationRecords[index].revision += 1
                        next.applicationRecords[index].updatedAt = ISO8601DateFormatter().string(from: Date())
                    }
                }
            }
            next.jobs.removeAll { $0["id"]?.string == context.id }; try persist(next)
            selected.remove(context.id); answers.removeValue(forKey: context.id); mergeJobs()
            message = current.keepsRecord ? "Saved link removed. Your application record is kept on this phone." : "Saved link removed."
            return true
        } catch { message = error.localizedDescription; return false }
    }
    var availableReviews: [ApplicationReviewSummary] {
        recoverablePlans.compactMap(ApplicationReviewSummary.init).filter {
            !activePlanIDs.contains($0.id) && pendingSearchReviewIDs[$0.id] == nil
                && (searchPlanOwnership?.id != $0.id || searchPlanOwnership?.digest != $0.value["digest"]?.string
                    || searchPlanOwnership?.current() != false)
        }
    }
    var editContext: ApplicationProfileEditContext {
        ApplicationProfileEditContext(serviceAddress: state.serviceAddress, workspaceID: state.workspaceID,
                                      revision: state.profileRevision, connection: sessionGeneration)
    }

    /// Dependency injection exercises this same store on macOS without an app build, Keychain access, or live networking.
    private static let historicalWriteMessage = "Some older text could not be read correctly. The original is kept in a recovery file. Review and repair the affected details before saving or preparing a new application."
    private static let pendingWriteMessage = "An earlier change still needs checking. Refresh this workspace before making another change. Stop remains available."
    private var operationJournal: PhoneOperationJournal? {
        guard !state.recordScope.isLocal else { return nil }
        return PhoneOperationJournal(folder: folder, origin: state.recordScope.origin, workspace: state.recordScope.workspaceID)
    }
    var reconciliationRequired: Bool {
        if journalIntegrityFailed { return true }
        do { return try operationJournal?.pendingIDs().contains { !validatedAcknowledgements.contains($0) } ?? false }
        catch { return true }
    }
    var hasHistoricalRecovery: Bool { !recoveryReferences.isEmpty || pendingRecovery != nil || recoveryIntegrityFailed }
    var historicalRecoveryNotice: String? {
        if recoveryIntegrityFailed { return "The historical recovery file could not be verified. Your existing data is kept. Reconnect and refresh before changing these details." }
        if pendingRecovery != nil { return "Download the complete recovery file to keep these older records. Your saved phone data is unchanged. The file is an archive and cannot be imported or used to apply." }
        if !recoveryReferences.isEmpty { return "Some older text is shown as character codes because it could not be read correctly. The original is kept in a recovery file. Repair the affected details before applying." }
        if reconciliationRequired { return Self.pendingWriteMessage }
        return nil
    }
    private func configure(_ service: any MobileApplicationServing, workspace: String) {
        service.expectedWorkspaceID = workspace
        let journal = PhoneOperationJournal(folder: folder, origin: service.origin.absoluteString, workspace: workspace)
        service.mutationIntentObserver = { [journal] intent in try journal.begin(intent) }
        service.mutationFinishedObserver = { id in PhoneOperationJournal.inFlightIDs.remove(id) }
        service.acknowledgementObserver = { [weak self, journal] receipt in
            // Do not gate durable acknowledgment on the current UI generation or active account.
            do { try journal.append(receipt) }
            catch {
                if self?.state.recordScope.origin == journal.origin && self?.state.workspaceID == journal.workspace { self?.journalIntegrityFailed = true }
                throw error
            }
        }
    }
    private func requireReconciledWrite() throws {
        if reconciliationRequired { throw MobileApplicationError(message: Self.pendingWriteMessage) }
        if recoveryIntegrityFailed { throw MobileApplicationError(message: Self.historicalWriteMessage) }
    }
    private func acceptMutationView(_ result: ApplicationServiceResult) throws {
        guard result.document != nil || result.intent != nil else { return } // Existing injectable check service path.
        let routes = ["profile": "profile", "jobs": "job", "prepare": "plan", "submit": "plan-state", "advance": "plan-state", "stop": "plan-state"]
        let kind = result.document?.kind ?? routes[result.intent?.route ?? ""] ?? ""
        switch kind {
        case "profile":
            let profile = try ApplicationServerProfile(result["profile"]?.object ?? [:])
            if let revision = result.operation?.revision, revision != profile.revision { throw ApplicationReadWire.invalid() }
        case "job":
            let job = result["job"]?.object ?? [:]
            guard let id = job["id"]?.string, let url = job["url"]?.string, MobileApplicationPolicy.jobURL(url) != nil,
                  job["title"]?.string != nil, job["company"]?.string != nil,
                  result.operation?.jobId == nil || result.operation?.jobId == id else { throw ApplicationReadWire.invalid() }
        case "plan", "plan-state":
            let plan = result["plan"]?.object ?? [:]
            guard ApplicationReviewSummary(plan) != nil, let id = plan["id"]?.string, let digest = plan["digest"]?.string,
                  result.operation?.planId == nil || result.operation?.planId == id,
                  result.operation?.digest == nil || result.operation?.digest == digest else { throw ApplicationReadWire.invalid() }
            if kind == "plan-state" {
                guard case .array(let attempts)? = result["attempts"], attempts.allSatisfy({ value in
                    if case .object(let row) = value { return row["state"]?.string != nil && (row["id"]?.string != nil || row["attemptId"]?.string != nil) }; return false
                }), case .array(let active)? = result["activePlanIds"], active.allSatisfy({ $0.string != nil }) else { throw ApplicationReadWire.invalid() }
            }
        default: throw ApplicationReadWire.invalid()
        }
        var next = state
        try retainRecovery(result, into: &next, origin: state.recordScope.origin)
        try persist(next)
    }
    private func validated(_ result: ApplicationServiceResult) {
        if let id = result.mutationID { validatedAcknowledgements.insert(id) }
    }
    /// Copies evidence first; only the caller's later atomic state publication makes its projection current.
    private func retainRecovery(_ result: ApplicationServiceResult, into next: inout PhoneApplicationState, origin: String) throws {
        guard let document = result.document, document.needsRecovery, let metadata = document.metadata else { return }
        let reference = PhoneRecoveryReference(origin: origin, metadata: metadata)
        guard reference.matches(next.recordScope), document.mode == "view" else { throw ApplicationReadWire.invalid() }
        try PhoneRecoveryStorage.retain(reference, file: document.file, in: folder)
        if !next.historicalRecovery.contains(where: { $0.documentFileName == reference.documentFileName }) { next.historicalRecovery.append(reference) }
    }
    private func reloadHistoricalEvidence() {
        recoveryIntegrityFailed = false; recoveryProfileEntries = []; recoveryReferences = []; recoveredDisplayAttempts = []
        guard !state.recordScope.isLocal else { return }
        do {
            let catalog = try PhoneRecoveryStorage.catalog(in: folder).filter { $0.matches(state.recordScope) }
            let referenced = state.historicalRecovery.filter { $0.matches(state.recordScope) }
            recoveryReferences = (catalog + referenced.filter { candidate in !catalog.contains { $0.documentFileName == candidate.documentFileName } }).sorted { $0.asOf > $1.asOf }
            var seen = Set<String>()
            for reference in state.historicalRecovery where reference.matches(state.recordScope) {
                let document = try reference.document(in: folder)
                for entry in document.profileEntries {
                    let key = String(data: try JSONEncoder().encode(entry.path), encoding: .utf8)! + ":" + entry.utf16leBase64
                    if seen.insert(key).inserted { recoveryProfileEntries.append(entry) }
                }
                guard recoveryProfileEntries.count <= 4_096 else { throw ApplicationReadWire.invalid() }
                if state.connectionEnabled, state.historicalWorkspaceProjectionSHA256 == reference.sha256, reference.kind == "workspace" {
                    recoveredDisplayAttempts = try ApplicationWorkspaceSnapshot(document.annotatedValue(), workspaceID: state.workspaceID).attempts
                }
            }
        } catch { recoveryIntegrityFailed = true; recoveredDisplayAttempts = [] }
    }
    private func containsHistoricalProfileText(_ draft: PhoneApplicationProfile) -> Bool {
        if recoveryIntegrityFailed { return true }
        let scalar: [String: String] = ["firstName": draft.firstName, "lastName": draft.lastName, "email": draft.email,
            "phone": draft.phone, "city": draft.city, "headline": draft.headline, "skills": draft.skills, "targetRoles": draft.targetRoles]
        for entry in recoveryProfileEntries {
            guard entry.path.count >= 2, let name = entry.path[1].key else { continue }
            if name == "resume" {
                if !draft.resumeChanged && !draft.resumeRemoved && draft.resumeName == entry.display { return true }
                continue
            }
            guard let current = scalar[name] else { continue }
            // Escapes from known malformed source units are not new input just because another field was edited.
            let units = entry.originalUnits
            var index = 0
            while index < units.count {
                let unit = units[index]
                if (0xd800...0xdbff).contains(unit), index + 1 < units.count, (0xdc00...0xdfff).contains(units[index + 1]) { index += 2; continue }
                if (0xd800...0xdfff).contains(unit), current.contains(String(format: "\\u%04X", unit)) { return true }
                index += 1
            }
        }
        return false
    }
    /// Explicit editor action only. It replaces known original invalid units; no PUT is performed here.
    func repairedHistoricalProfileDraft(_ draft: PhoneApplicationProfile) -> PhoneApplicationProfile {
        var next = draft
        for entry in recoveryProfileEntries {
            guard entry.path.count >= 2, let name = entry.path[1].key else { continue }
            func repair(_ text: String) -> String {
                if ["skills", "targetRoles"].contains(name) { return text.replacingOccurrences(of: entry.display, with: entry.repaired) }
                return text == entry.display ? entry.repaired : text
            }
            switch name {
            case "firstName": next.firstName = repair(next.firstName)
            case "lastName": next.lastName = repair(next.lastName)
            case "email": next.email = repair(next.email)
            case "phone": next.phone = repair(next.phone)
            case "city": next.city = repair(next.city)
            case "headline": next.headline = repair(next.headline)
            case "skills": next.skills = repair(next.skills)
            case "targetRoles": next.targetRoles = repair(next.targetRoles)
            default: break // A historical résumé requires a newly selected PDF or explicit removal.
            }
        }
        return next
    }
    var profileNeedsHistoricalRepair: Bool { containsHistoricalProfileText(profile) }
    var reviewNeedsHistoricalRepair: Bool { plan?["_careerHistoricalText"]?.bool == true }
    var recoveryExportChoices: [PhoneRecoveryReference] { recoveryReferences }
    private func rejectHistoricalJob(_ job: [String: ApplicationValue]) throws {
        if job["_careerHistoricalText"]?.bool == true { throw MobileApplicationError(message: Self.historicalWriteMessage) }
    }
    private func acceptRecoveryFailure(_ failure: ApplicationRecoveryRequiredError, origin: String? = nil) {
        pendingRecovery = failure.metadata; pendingRecoveryOrigin = origin ?? state.recordScope.origin
        if let document = failure.document {
            do {
                let reference = PhoneRecoveryReference(origin: pendingRecoveryOrigin ?? state.recordScope.origin, metadata: failure.metadata)
                try PhoneRecoveryStorage.retain(reference, file: document.file, in: folder)
                reloadHistoricalEvidence()
            } catch { recoveryIntegrityFailed = true }
        }
    }
    /// Separate complete evidence export. It never imports a profile, creates an approval or resumes a mutation.
    func exportHistoricalRecovery(_ selected: PhoneRecoveryReference? = nil) async -> URL? {
        guard !busy else { return nil }
        let generation = sessionGeneration, scope = state.recordScope
        do {
            try Task.checkCancellation()
            if selected == nil, let metadata = pendingRecovery {
                let reference = PhoneRecoveryReference(origin: pendingRecoveryOrigin ?? scope.origin, metadata: metadata)
                if !FileManager.default.fileExists(atPath: folder.appendingPathComponent(reference.documentFileName).path) {
                    guard let client = pendingRecoveryClient ?? client else { throw MobileApplicationError(message: "Reconnect to download this complete recovery file.") }
                    let temporary = folder.appendingPathComponent("recovery-download-" + UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: temporary) }
                    try await client.downloadRecovery(metadata, to: temporary)
                    try Task.checkCancellation()
                    guard generation == sessionGeneration, scope == state.recordScope else { return nil }
                    try PhoneRecoveryStorage.retain(reference, file: temporary, in: folder)
                }
                reloadHistoricalEvidence()
                return try PhoneRecoveryStorage.export(reference, in: folder)
            }
            guard let reference = selected ?? recoveryReferences.first(where: { $0.kind == "workspace" }) ?? recoveryReferences.first,
                  recoveryReferences.contains(reference) else { throw MobileApplicationError(message: "There is no verified historical recovery file to export.") }
            try Task.checkCancellation()
            return try PhoneRecoveryStorage.export(reference, in: folder)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                if generation == sessionGeneration { message = "Recovery download cancelled. Your saved information is unchanged." }
            } else { acceptError(error, generation: generation) }
            return nil
        }
    }

    init(folder: URL? = nil, credentials: (any ApplicationTokenStore)? = nil, clientFactory: ClientFactory? = nil,
         monotonicTime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.folder = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VerifiedApplications", isDirectory: true)
        self.credentials = credentials ?? ApplicationKeychain()
        self.clientFactory = clientFactory ?? { try MobileApplicationClient(origin: $0, token: $1) }
        self.monotonicTime = monotonicTime
        retainedDraftConnection = sessionGeneration
        do {
            #if os(iOS)
            try FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true,
                                                   attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            #else
            try FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
            #endif
            let path = self.folder.appendingPathComponent("phone-draft.json")
            if FileManager.default.fileExists(atPath: path.path) {
                let data = try Data(contentsOf: path)
                guard data.count <= 64 * 1_024 * 1_024 else { throw CocoaError(.coderInvalidValue) }
                state = try JSONDecoder().decode(PhoneApplicationState.self, from: data)
            }
            jobs = state.jobs
        } catch {
            storageReadable = false
            message = (error as? MobileApplicationError)?.message
                ?? "Your saved application draft could not be read. It has been preserved and will not be overwritten."
        }
        reloadHistoricalEvidence()
        restoreConnection()
        if storageReadable && !state.connectionEnabled && state.credentialAccount != nil && message == nil {
            message = "Disconnected for this session. Open connection setup to finish local token cleanup."
        }
    }
    private func restoreConnection() {
        guard storageReadable, client == nil, state.connectionEnabled,
              let origin = MobileApplicationPolicy.serviceURL(state.serviceAddress) else { return }
        do {
            if let stored = try credentials.load(account: state.tokenAccount) {
                let token: String
                let user: String?
                if state.tokenAccount.hasPrefix(AppleWorkspaceCredential.prefix) {
                    guard origin.absoluteString == MobileApplicationPolicy.hostedServiceOrigin,
                          let saved = try? JSONDecoder().decode(AppleWorkspaceCredential.self, from: Data(stored.utf8)),
                          saved.workspaceID == state.workspaceID, UUID(uuidString: saved.workspaceID) != nil,
                          AppleWorkspaceBinding.validUser(saved.user), !saved.token.isEmpty else {
                        throw MobileApplicationError(message: "Couldn’t restore Apple sign-in. Disconnect this phone and sign in again.")
                    }
                    token = saved.token
                    user = saved.user
                } else {
                    token = stored
                    user = nil
                }
                let restored = try clientFactory(origin, token); configure(restored, workspace: state.workspaceID)
                client = restored; appleUserID = user; connected = true
            }
        } catch { message = error.localizedDescription }
    }
    private func persist(_ next: PhoneApplicationState) throws {
        guard storageReadable else { throw MobileApplicationError(message: "The existing phone draft is preserved because it could not be read.") }
        guard next.searchCV?.valid ?? true, next.jobs.allSatisfy(PhoneSavedJobMetadata.valid),
              next.applicationRecordSchema == 1, next.applicationRecords.count <= 1_000,
              next.applicationRecords.allSatisfy(\.valid), Set(next.applicationRecords.map(\.id)).count == next.applicationRecords.count,
              next.workspaceDraftSchema == 1, next.workspaceDrafts.count <= 32, next.workspaceDrafts.allSatisfy(\.valid),
              next.recordDrafts.count + next.recordDraftAlternatives.count <= 200,
              next.recordDrafts.allSatisfy(\.valid), next.recordDraftAlternatives.allSatisfy(\.valid),
              next.recoveredOpportunityDrafts.count <= 200, next.recoveredOpportunityDrafts.allSatisfy(\.valid),
              next.submissionHolds.count <= 500, next.submissionHolds.allSatisfy(\.valid),
              next.reviewAnswerDrafts.count <= PhoneReviewAnswerDraft.maximumCount,
              next.reviewAnswerDrafts.allSatisfy(\.valid),
              next.savedApplicationHistory.map({ $0.valid && $0.matches(next) }) ?? true,
              next.historicalRecovery.count <= 10_000, next.historicalRecovery.allSatisfy(\.valid),
              Set(next.historicalRecovery.map(\.documentFileName)).count == next.historicalRecovery.count else {
            throw MobileApplicationError(message: "The saved application records could not be updated. Your existing phone data is preserved.")
        }
        // Encoder key order is not stable. An unchanged workspace must not rewrite the phone file.
        if next == state && !disconnectWritePending { reloadHistoricalEvidence(); return }
        let data = try JSONEncoder().encode(next)
        guard data.count <= 64 * 1_024 * 1_024 else {
            throw MobileApplicationError(message: "This phone reached its private workspace storage limit. Existing drafts were kept; export and clear an unused workspace before adding another.")
        }
        #if os(iOS)
        try data.write(to: folder.appendingPathComponent("phone-draft.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: folder.appendingPathComponent("phone-draft.json"), options: [.atomic])
        #endif
        if next.profile.hasUserFacingChanges(comparedTo: state.profile)
            || next.searchCV != state.searchCV || next.profileRevision != state.profileRevision || next.jobs != state.jobs
            || next.applicationRecords != state.applicationRecords || next.opportunityDraft != state.opportunityDraft
            || next.recordDrafts != state.recordDrafts || next.recordDraftAlternatives != state.recordDraftAlternatives
            || next.recoveredOpportunityDrafts != state.recoveredOpportunityDrafts
            || next.workspaceDrafts != state.workspaceDrafts
            || next.submissionHolds != state.submissionHolds
            || next.reviewAnswerDrafts != state.reviewAnswerDrafts { workspaceMutation = UUID() }
        let reload = next.historicalRecovery != state.historicalRecovery || next.recordScope != state.recordScope
            || next.historicalWorkspaceProjectionSHA256 != state.historicalWorkspaceProjectionSHA256
        let scopeChanged = next.recordScope != state.recordScope
        disconnectWritePending = false
        if cvNameChoice != nil, scopeChanged || next.searchCV != state.searchCV || next.profile != state.profile
            || next.profileRevision != state.profileRevision || next.hasProfileConflict {
            cvNameChoice = nil
        }
        if next.recordScope != state.recordScope || next.searchCV?.id != state.searchCV?.id { cancelSavedCVRead() }
        state = next
        if scopeChanged { consumedOpportunityDraft = nil }
        if reload { reloadHistoricalEvidence() }
    }
    private func beginOperation() -> UUID? {
        guard !busy else { return nil }
        let ticket = UUID(); operationTicket = ticket; busy = true
        contentGeneration = UUID(); refreshTicket = nil
        return ticket
    }
    private func finishOperation(_ ticket: UUID) {
        if operationTicket == ticket { operationTicket = nil; busy = false }
    }
    private func mergeJobs() {
        let merged = ApplicationJobMerge(remote: remoteJobs, local: state.jobs, selected: selected, answers: answers)
        jobs = merged.jobs; selected = merged.selected; answers = merged.answers
    }
    private func clearRemoteViews() {
        remoteJobs = []; jobs = state.jobs; attempts = []; plan = nil
        hasFreshApplicationHistory = false; recoveredDisplayAttempts = []
        activePlanIDs = []; recoverablePlans = []; selected = []; answers = [:]; mode = "local"
        requiresClientContinuation = false
        liveSubmissionEnabled = nil
        linkedInProfileSupported = nil
        supportsApprovedJobIDs = false
        linkedInProfileSuggestion = nil; linkedInSuggestionSession = nil; linkedInSuggestionScope = nil
        currentSearchWorkspaceUsage = nil
    }
    private func rotateConnection() {
        if !connected { appleUserID = nil }
        cvNameChoice = nil
        sessionGeneration = UUID(); contentGeneration = UUID(); refreshTicket = nil
        cancelSavedCVRead()
        pendingSearchReviewIDs = [:]; searchPlanOwnership = nil
        operationTicket = nil; busy = false
        approvalResultUnconfirmed = false
        continuationTicket = nil; advancingApprovedApplication = false; nextContinuationTime = 0
        validatedAcknowledgements = []; pendingRecovery = nil; pendingRecoveryOrigin = nil; journalIntegrityFailed = false
        pendingRecoveryClient?.invalidate(); pendingRecoveryClient = nil
    }
    private func acceptError(_ error: Error, generation: UUID) {
        guard generation == sessionGeneration else { return }
        if let changed = error as? ApplicationReadAfterMutationError {
            validatedAcknowledgements.remove(changed.acknowledgement.journalID)
            if let recovery = changed.cause as? ApplicationRecoveryRequiredError { acceptRecoveryFailure(recovery) }
            message = changed.localizedDescription; return
        }
        if let recovery = error as? ApplicationRecoveryRequiredError {
            acceptRecoveryFailure(recovery); message = recovery.localizedDescription; return
        }
        if (error as? MobileApplicationError)?.statusCode == 401 {
            let uncertainApproval = approvalResultUnconfirmed
            let retired = detachLocally()
            retired?.invalidate()
            // An expired session cannot establish the result of a prior approval.
            approvalResultUnconfirmed = uncertainApproval
            // The expiry sentence is the next action. A token that stayed in the keychain,
            // or a phone file that could not record the disconnect, stays on that sentence.
            if needsDisconnectCleanup, let retained = message {
                message = error.localizedDescription + " " + retained
            } else {
                message = error.localizedDescription
            }
        } else if !(error is CancellationError) {
            if (error as? MobileApplicationError)?.code == "account_deleting" {
                activePlanIDs = []; recoverablePlans = []; plan = nil; requiresClientContinuation = false; liveSubmissionEnabled = nil; linkedInProfileSupported = nil; supportsApprovedJobIDs = false
            }
            message = error.localizedDescription
        }
    }
    @discardableResult
    private func detachLocally() -> (any MobileApplicationServing)? {
        let retired = client
        client = nil; connected = false; rotateConnection()
        var next = state; next.connectionEnabled = false; next.savedApplicationHistory = nil; next.historicalWorkspaceProjectionSHA256 = nil
        var issues: [String] = []
        do { try credentials.remove(account: state.tokenAccount); next.credentialAccount = nil }
        catch {
            next.credentialAccount = state.tokenAccount
            issues.append(error.localizedDescription)
        }
        do { try persist(next) }
        catch {
            disconnectWritePending = true
            state = next
            issues.append("The phone draft file could not record this change. Its existing contents are preserved.")
        }
        clearRemoteViews()
        message = issues.isEmpty ? "Disconnected on this phone. Existing applications remain with the service."
            : "Disconnected for this session. " + issues.joined(separator: " ")
        return retired
    }
    /// Leading and trailing whitespace is removed. A blank or whitespace-only code is absent.
    static func acceptedPairingCode(_ raw: String) -> String? {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return code.isEmpty ? nil : code
    }
    func connect(address: String, code: String) async -> Bool {
        await connect(address: address, code: code, apple: nil)
    }

    func connect(address: String, code: String, apple: AppleWorkspaceBinding?) async -> Bool {
        guard !deletingAppleAccount else { return false }
        if let apple {
            guard apple.valid, address == MobileApplicationPolicy.hostedServiceOrigin,
                  canStartAppleAction(apple.context), !connected else { return false }
        }
        guard let origin = MobileApplicationPolicy.serviceURL(address) else {
            message = "Enter the HTTPS address from your application-service invitation."; return false
        }
        guard let pairingCode = Self.acceptedPairingCode(code) else {
            message = "Enter the one-time pairing code from your service."; return false
        }
        guard let operation = beginOperation() else {
            // A pairing request is already in flight. Leave the expiry or draft notice in place.
            if message == nil { message = "Please wait before trying this action again." }
            return false
        }
        defer { finishOperation(operation) }
        let generation = sessionGeneration
        var candidate: (any MobileApplicationServing)?
        // The phone file names the token to clean up before a new token enters Keychain.
        // An interrupted pairing can therefore use the existing disconnect retry path.
        var staged = false
        do {
            let created = try clientFactory(origin, nil); candidate = created
            let response = try await created.response("session", method: "POST",
                body: ["pairingCode": .string(pairingCode)])
            guard generation == sessionGeneration else { created.invalidate(); return false }
            guard let token = response["sessionToken"]?.string, !token.isEmpty,
                  let workspace = response["workspaceId"]?.string, !workspace.isEmpty else {
                throw MobileApplicationError(message: "The service did not confirm this workspace. Request a new invitation.")
            }
            created.token = token
            if let apple {
                guard !Task.isCancelled, workspace == apple.workspaceID, apple.context == workspaceActionContext else {
                    throw MobileApplicationError(message: "The service returned a different workspace. The connection was not saved.")
                }
            }
            configure(created, workspace: workspace)
            var initialWorkspace: ApplicationServiceResult?
            let profileObject: [String: ApplicationValue]
            if response["profile"]?.object["revision"] != nil { profileObject = response["profile"]?.object ?? [:] }
            else {
                let workspaceResponse = try await created.response("workspace"); initialWorkspace = workspaceResponse
                _ = try ApplicationWorkspaceSnapshot(workspaceResponse.value, workspaceID: workspace)
                guard workspaceResponse["workspaceId"]?.string == nil || workspaceResponse["workspaceId"]?.string == workspace else {
                    throw MobileApplicationError(message: "The service returned a different workspace. The connection was not saved.")
                }
                profileObject = workspaceResponse["profile"]?.object ?? [:]
            }
            guard generation == sessionGeneration else { created.invalidate(); return false }
            let server = try ApplicationServerProfile(profileObject)
            let account: String
            let savedToken: String
            if let apple {
                guard !Task.isCancelled, apple.context == workspaceActionContext, !profileEditing else {
                    throw CancellationError()
                }
                account = AppleWorkspaceCredential.prefix + UUID().uuidString
                let item = AppleWorkspaceCredential(token: token, user: apple.user, workspaceID: workspace)
                savedToken = String(decoding: try JSONEncoder().encode(item), as: UTF8.self)
            } else {
                account = "workspace/" + workspace + "/" + UUID().uuidString
                savedToken = token
            }
            let previousScope = state.recordScope
            let targetScope = PhoneRecordScope(origin: origin.absoluteString, workspaceID: workspace)
            // A parked workspace may have private CV sections; never copy sections from the workspace being left.
            let targetProfile = previousScope == targetScope ? state.profile
                : state.workspaceDrafts.first(where: { $0.scope == targetScope })?.profile
            var next = state
            next.connect(address: origin.absoluteString, workspace: workspace, account: account, server: server)
            if !next.profileNeedsSync, let targetProfile { next.profile.retainCVSections(from: targetProfile) }
            if let initialWorkspace { try retainRecovery(initialWorkspace, into: &next, origin: origin.absoluteString) }
            let oldClient = client; let oldAccount = state.tokenAccount
            let previous = state
            var pendingOld = previous
            pendingOld.connectionEnabled = false
            pendingOld.credentialAccount = oldAccount.isEmpty ? nil : oldAccount
            pendingOld.savedApplicationHistory = nil
            pendingOld.historicalWorkspaceProjectionSHA256 = nil
            try persist(pendingOld)
            staged = true
            do { try credentials.remove(account: oldAccount) }
            catch {
                // Restore the old connection only when its token can still be read.
                // Otherwise the disabled file keeps the old key for an idempotent retry.
                if (try? credentials.load(account: oldAccount)) != nil,
                   (try? persist(previous)) != nil { staged = false }
                throw error
            }
            var pendingNew = state
            pendingNew.credentialAccount = account
            try persist(pendingNew)
            try credentials.save(savedToken, account: account)
            try persist(next)
            staged = false
            client = created; appleUserID = apple?.user; connected = true; rotateConnection(); clearRemoteViews(); reloadHistoricalEvidence()
            if next.recordScope != previousScope { parkRetiredDraftConnection(scope: previousScope) }
            if let oldClient { retireRemotely(oldClient, reportWhenDisconnected: false) }
            message = profileNeedsSync ? "Connected. Your phone draft is kept; review and save it before applying."
                : "Your application workspace is connected."
            if apple != nil {
                // SwiftUI removes the login row on commit. The connection now
                // owns its initial read, independent of that row's cancellation.
                let committed = sessionGeneration
                let read = Task { [weak self] in
                    guard let self, self.sessionGeneration == committed else { return }
                    _ = await self.refresh()
                }
                await read.value
            } else {
                await refresh()
            }
            return true
        } catch {
            if staged {
                let retired = detachLocally()
                if let retired { retireRemotely(retired, reportWhenDisconnected: false) }
                message = needsDisconnectCleanup
                    ? "Disconnected for this session. The new connection was not saved. Tap Disconnect this phone to finish cleanup before trying again."
                    : "Disconnected on this phone. The new connection was not saved. Try pairing again."
            }
            if let recovery = error as? ApplicationRecoveryRequiredError, let candidate, generation == sessionGeneration {
                pendingRecoveryClient?.invalidate(); pendingRecoveryClient = candidate
                acceptRecoveryFailure(recovery, origin: origin.absoluteString)
                message = recovery.localizedDescription
                return false
            }
            if let candidate, candidate.token != nil { retireRemotely(candidate, reportWhenDisconnected: false) }
            else { candidate?.invalidate() }
            // Cancellation leaves the existing notice, including the one reconnect action after expiry.
            if !staged && generation == sessionGeneration && !(error is CancellationError) {
                message = error.localizedDescription
            }
            return false
        }
    }
    private func retireRemotely(_ retired: any MobileApplicationServing, reportWhenDisconnected: Bool) {
        let generation = sessionGeneration
        Task {
            defer { retired.invalidate() }
            do { _ = try await retired.response("session/revoke", method: "POST", body: [:]) }
            catch {
                if reportWhenDisconnected && generation == sessionGeneration && !connected && !needsDisconnectCleanup {
                    message = "Disconnected on this phone. The service could not confirm remote revocation; existing applications and the old session remain governed by that service."
                }
            }
        }
    }
    func canStartAppleAction(_ context: PhoneWorkspaceActionContext) -> Bool {
        actionMatches(context) && storageReadable && !needsDisconnectCleanup && !deletingAppleAccount
            && !readingSavedCV && !advancingApprovedApplication
            && (!connected || MobileApplicationPolicy.isHostedService(state.serviceAddress))
    }

    /// Compare against the server's one-way reference without exposing a phone token.
    var currentApplePhoneReference: String? {
        guard connected, appleUserID != nil, MobileApplicationPolicy.isHostedService(state.serviceAddress),
              let token = client?.token, !token.isEmpty else { return nil }
        let hash = ApplicationReadWire.sha256(Data(token.utf8))
        let input = "career-apple-session-v1:" + state.workspaceID + ":" + hash
        return ApplicationReadWire.sha256(Data(input.utf8))
    }

    /// When an Apple credential is withdrawn, only retire its original session.
    func endAppleSession(user: String, connection: UUID, deleted: Bool = false) {
        guard connected, appleUserID == user, sessionGeneration == connection else { return }
        let retired = detachLocally()
        if deleted {
            retired?.invalidate()
            if !needsDisconnectCleanup { message = nil }
        } else {
            if let retired { retireRemotely(retired, reportWhenDisconnected: false) }
            if !needsDisconnectCleanup {
                message = deletingAppleAccount ? nil : "Apple access ended. Sign in again to reconnect."
            }
        }
    }

    /// Keep pairing and application mutations out of the confirmation window.
    func deleteAppleWorkspace(context: PhoneWorkspaceActionContext, user: String, workspace: String,
                              perform: () async throws -> Bool) async throws -> Bool {
        guard canStartAppleAction(context),
              !connected || (appleUserID == user && state.workspaceID == workspace),
              let operation = beginOperation() else {
            throw MobileApplicationError(message: "The connection changed. It has been kept.")
        }
        deletingAppleAccount = true
        defer { finishOperation(operation); deletingAppleAccount = false }
        let revoked = try await perform()
        endAppleSession(user: user, connection: context.connection, deleted: true)
        appleDeletionNotice = revoked
            ? "Career Finder account deleted. Your drafts are still on this phone."
            : "Career Finder account deleted. To finish, open Settings, tap your name, then Sign in with Apple and remove Career Finder."
        return revoked
    }

    func disconnect() async {
        if let retired = detachLocally() { retireRemotely(retired, reportWhenDisconnected: true) }
    }
    /// Malformed provider evidence remains explicitly unverified in the last-known
    /// display cache. Raw live attempts and every other cache validation stay intact.
    private static func historyDisplayProjection(_ attempts: [[String: ApplicationValue]]) -> [[String: ApplicationValue]] {
        attempts.map { attempt in
            guard PhoneApplicationHistoryEntry(projecting: attempt) == nil,
                  MobileApplicationPolicy.displayState(attempt) == "uncertain" else { return attempt }
            var display = attempt
            for key in ["applicationId", "dispatchedAt", "confirmedAt"] { display.removeValue(forKey: key) }
            // Validate the original state and all remaining metadata first. Changing
            // the state must not repair an invalid identity, CV, scope or recovery field.
            guard PhoneApplicationHistoryEntry(projecting: display) != nil else { return attempt }
            display["state"] = .string("uncertain")
            return display
        }
    }
    @discardableResult
    func refresh(onVerifiedStoppedReviewUpdate: ((String) -> Void)? = nil) async -> Bool {
        guard !busy, continuationTicket == nil else { return false }
        restoreConnection()
        guard let client, refreshTicket == nil else { return false }
        let ticket = UUID(); refreshTicket = ticket
        let generation = sessionGeneration, content = contentGeneration
        defer { if refreshTicket == ticket { refreshTicket = nil } }
        do {
            let capturedIDs = try operationJournal?.captureReconciliableIDs() ?? []
            let value = try await client.response("workspace")
            guard generation == sessionGeneration, content == contentGeneration else { return false }
            let snapshot = try ApplicationWorkspaceSnapshot(value.value, workspaceID: state.workspaceID)
            let server = snapshot.profile
            guard server.revision >= (state.latestServerRevision ?? 0) else {
                throw MobileApplicationError(message: "The service returned an older profile. Your current draft and review are preserved.")
            }
            var next = state; next.receive(server)
            if !next.profileNeedsSync { next.profile.retainCVSections(from: state.profile) }
            // A complete fresh view retires its prior active projection; archived raw files remain in the catalog.
            // A dirty draft keeps its own prior evidence until the user repairs or replaces that draft.
            if !next.profileNeedsSync { let activeScope = next.recordScope; next.historicalRecovery.removeAll { $0.matches(activeScope) } }
            try retainRecovery(value, into: &next, origin: client.origin.absoluteString)
            next.historicalWorkspaceProjectionSHA256 = value.document?.needsRecovery == true ? value.document?.sha256 : nil
            var history = next.credentialAccount.flatMap { account in
                PhoneApplicationHistoryCache(scope: next.recordScope, credentialAccount: account,
                    attempts: Self.historyDisplayProjection(snapshot.attempts), savedAt: ISO8601DateFormatter().string(from: Date()))
            }
            // Keep the actual saved-snapshot time while unchanged reads avoid needless disk writes.
            if let existing = next.savedApplicationHistory, let candidate = history,
               existing.sameProjection(as: candidate) { history = existing }
            next.savedApplicationHistory = history // A successful empty snapshot replaces old history too.
            let now = Date()
            next.reviewAnswerDrafts.removeAll { $0.expiresAt <= now }
            try persist(next)
            if let metadata = value.document?.metadata {
                try operationJournal?.clear(capturedIDs: capturedIDs, account: metadata.accountId)
                validatedAcknowledgements.subtract(capturedIDs); journalIntegrityFailed = false
            } else {
                // A complete v1 workspace can reconcile only scoped opaque intents, never v2 account-bound ACKs.
                try operationJournal?.clearLegacyIntents(capturedIDs: capturedIDs)
                validatedAcknowledgements.subtract(capturedIDs)
            }
            pendingRecovery = nil
            remoteJobs = snapshot.jobs; attempts = snapshot.attempts; hasFreshApplicationHistory = true
            activePlanIDs = snapshot.activePlanIDs; recoverablePlans = snapshot.recoverablePlans; mode = snapshot.mode
            requiresClientContinuation = snapshot.requiresClientContinuation
            liveSubmissionEnabled = snapshot.liveSubmissionEnabled
            supportsApprovedJobIDs = snapshot.supportsApprovedJobIDs
            linkedInProfileSupported = snapshot.linkedInProfileSupported
            linkedInProfileSuggestion = offersHostedLinkedInSignIn ? snapshot.linkedInProfileSuggestion : nil
            currentSearchWorkspaceUsage = CurrentSearchWorkspaceUsage(value.value["workspaceUsage"])
            linkedInSuggestionSession = linkedInProfileSuggestion == nil ? nil : sessionGeneration
            linkedInSuggestionScope = linkedInProfileSuggestion == nil ? nil : state.recordScope
            mergeJobs()
            if let shown = plan, let id = shown["id"]?.string {
                let searchCurrent = searchPlanOwnership?.current() ?? true
                let checkingHeldUpdate = onVerifiedStoppedReviewUpdate != nil && state.holdsSubmission(id)
                    && searchCurrent && !profileNeedsSync && !profileEditing
                    && !reconciliationRequired && !recoveryIntegrityFailed && !activePlanIDs.contains(id)
                    && shown["approvedAt"]?.string == nil && ApplicationReviewPolicy.current(shown, revision: revision)
                    && ApplicationReviewPolicy.linkedInMatchesProfile(shown, link: profile.linkedin)
                    && !planContainsMarkedApplication(shown)
                let current = recoverablePlans.first { $0["id"]?.string == id }
                    ?? (searchCurrent ? blockedReviewMissingFromWorkspace(shown, checkingHeldUpdate: checkingHeldUpdate) : nil)
                if !profileNeedsSync, let current,
                   ApplicationReviewPolicy.current(current, revision: revision),
                   ApplicationReviewPolicy.linkedInMatchesProfile(current, link: profile.linkedin),
                   !planContainsMarkedApplication(current) { plan = current }
                else {
                    if checkingHeldUpdate && confirmsUnsentReviewStop(shown, id: id) {
                        onVerifiedStoppedReviewUpdate?(id)
                    }
                    plan = nil
                }
            }
            if plan == nil { searchPlanOwnership = nil }
            return true
        } catch {
            if content == contentGeneration && generation == sessionGeneration {
                hasFreshApplicationHistory = false
                currentSearchWorkspaceUsage = nil
                acceptError(error, generation: generation)
            }
            return false
        }
    }
    /// Only a fresh authenticated workspace can authorize continuation of an already approved queue.
    /// This endpoint cannot approve a review, and its response never creates a local receipt.
    func pollApprovedApplications() async {
        guard !Task.isCancelled, continuationTicket == nil, await refresh() else { return }
        guard !Task.isCancelled, !busy, !reconciliationRequired, !recoveryIntegrityFailed, requiresClientContinuation,
              monotonicTime() >= nextContinuationTime, !activePlanIDs.isEmpty,
              let client else { return }
        guard let id = activePlanIDs.first(where: { id in !state.holdsSubmission(id) && !continuationConflictsWithPrivateRecords(id)
            && recoverablePlans.first(where: { $0["id"]?.string == id })?["_careerHistoricalText"]?.bool != true }) else {
            message = hasSubmissionHold ? "Sending is paused on this phone because you requested Stop. Retry Stop to confirm it with the service; this phone will not resume the held review."
                : "A queued application conflicts with a job you marked applied, or its target could not be checked. Review your phone record and stop unsent applications in Apply before continuing."
            return
        }
        let ticket = UUID(), generation = sessionGeneration
        continuationTicket = ticket; advancingApprovedApplication = true
        contentGeneration = UUID(); refreshTicket = nil
        let content = contentGeneration
        func finish() {
            guard continuationTicket == ticket else { return }
            continuationTicket = nil; advancingApprovedApplication = false
            nextContinuationTime = monotonicTime() + 4
        }
        defer { finish() }
        do {
            let result = try await client.response("advance", method: "POST", body: ["planId": .string(id)])
            guard generation == sessionGeneration else { return }
            try acceptMutationView(result); validated(result)
        } catch {
            if content == contentGeneration && !Task.isCancelled { acceptError(error, generation: generation) }
        }
        finish()
        guard generation == sessionGeneration, !Task.isCancelled else { return }
        await refresh()
    }
    func hasConflict(for context: ApplicationProfileEditContext) -> Bool {
        !context.matches(state) || (connected && (state.latestServerRevision == nil || context.revision != state.latestServerRevision))
    }

    func currentCVNameChoice(for context: ApplicationProfileEditContext, draft: PhoneApplicationProfile) -> CVNameChoice? {
        guard let choice = cvNameChoice, choice.source == searchCVIdentifier,
              choice.context == context, context == editContext, workspaceScope.isLocal, !connected,
              !profileHasConflict, !hasHistoricalRecovery, linkedInProfileSuggestion == nil, draft == profile,
              draft.firstName.isEmpty, draft.lastName.isEmpty,
              draft.cvFieldOwnership.fields[CVProfileField.firstName.rawValue] == nil,
              draft.cvFieldOwnership.fields[CVProfileField.lastName.rawValue] == nil else { return nil }
        return choice
    }

    func discardCVNameChoice(for context: ApplicationProfileEditContext, source: UUID?) {
        guard let choice = cvNameChoice, choice.source == source, choice.source == searchCVIdentifier,
              choice.context == context, context == editContext else { return }
        cvNameChoice = nil
    }

    @discardableResult
    func keepCVImport(_ draft: PhoneApplicationProfile, sourceName: String, sourceBytes: Data,
                      searchProfile: PhoneApplicationProfile, isPartial: Bool,
                      context: ApplicationProfileEditContext, originalProfile: PhoneApplicationProfile,
                      nameForReview: (first: String, last: String)? = nil) -> Bool {
        guard canChangeSearchCV(context) else { return false }
        guard state.profile == originalProfile else {
            message = "The workspace or profile changed. Reopen your CV to try again."
            return false
        }
        guard !state.hasProfileConflict, !hasConflict(for: context) else {
            message = "Review the profile conflict before saving this CV."
            return false
        }
        let source = PhoneSearchCV(filename: sourceName, bytes: sourceBytes, profile: searchProfile, isPartial: isPartial)
        guard source.valid else {
            message = "Choose a readable CV no larger than 12 MB with a short filename."
            return false
        }
        do {
            if containsHistoricalProfileText(draft) { throw MobileApplicationError(message: Self.historicalWriteMessage) }
            let freshGuest = workspaceScope.isLocal && !connected && !state.connectionEnabled && !needsDisconnectCleanup
                && state.searchCV == nil && !profileNeedsSync && revision == nil && latestServerProfile == nil
                && latestServerRevision == nil && !hasHistoricalRecovery && linkedInProfileSuggestion == nil
                && originalProfile == PhoneApplicationProfile()
            var next = state
            if draft != originalProfile { next.retainDraft(draft, basedOn: context.revision) }
            next.searchCV = source
            try persist(next)
            if let name = nameForReview, freshGuest, !isPartial,
               !name.first.isEmpty, !name.last.isEmpty, draft.linkedInSections.isEmpty, draft.linkedin.isEmpty,
               draft.cvFieldOwnership.sourceSHA256 == ApplicationReadWire.sha256(sourceBytes),
               (sourceName.lowercased().hasSuffix(".pdf") ? draft.resumeName == sourceName && applicationPDFMatchesSearchCV
                   : draft.resumeName.isEmpty && draft.resumeData == nil && draft.resumeSHA256 == nil && !draft.resumeRemoved) {
                cvNameChoice = CVNameChoice(source: source.id, context: context, first: name.first, last: name.last)
            }
            if draft.hasUserFacingChanges(comparedTo: originalProfile) { plan = nil }
            message = nil
            return true
        } catch { message = error.localizedDescription; return false }
    }

    /// Called only after the editor's explicit Save or Save draft succeeded locally.
    @discardableResult
    func keepProfilePDFForSearch(sourceName: String, sourceBytes: Data, searchProfile: PhoneApplicationProfile,
                                 isPartial: Bool, originalProfile: PhoneApplicationProfile,
                                 expectedSearchCV: UUID?, context: ApplicationProfileEditContext) -> Bool {
        guard context.matches(state), context.connection == sessionGeneration else { return false }
        guard !state.hasProfileConflict else {
            savedCVSearchIssue = "Your phone draft was saved, but job matching is paused. Resolve profile changes, then choose the matching PDF again."
            return false
        }
        guard !busy, canUseProfilePDFForSearch(originalProfile: originalProfile, expectedSearchCV: expectedSearchCV),
              !state.profile.resumeRemoved,
              state.profile.resumeName.trimmingCharacters(in: MobileApplicationPolicy.serviceWhitespace)
                == sourceName.trimmingCharacters(in: MobileApplicationPolicy.serviceWhitespace),
              state.profile.resumeSize == sourceBytes.count,
              state.profile.resumeSHA256?.lowercased() == ApplicationReadWire.sha256(sourceBytes),
              MobileApplicationPolicy.resumeError(sourceBytes, filename: sourceName) == nil else {
            savedCVSearchIssue = "Your profile was saved, but job matching could not start. Choose the CV again from Start."
            return false
        }
        let source = PhoneSearchCV(filename: sourceName, bytes: sourceBytes, profile: searchProfile, isPartial: isPartial)
        guard source.valid else {
            savedCVSearchIssue = "Your profile was saved, but job matching could not start. Choose the CV again from Start."
            return false
        }
        do {
            var next = state; next.searchCV = source
            try persist(next)
            savedCVSearchIssue = nil
            return true
        } catch {
            savedCVSearchIssue = "Your profile was saved, but job matching could not start. Choose the CV again from Start."
            return false
        }
    }

    @discardableResult
    func removeSearchCV(context: ApplicationProfileEditContext) -> Bool {
        guard canChangeSearchCV(context) else { return false }
        do {
            var next = state; next.searchCV = nil
            try persist(next)
            message = nil
            return true
        } catch { message = error.localizedDescription; return false }
    }

    private func canChangeSearchCV(_ context: ApplicationProfileEditContext) -> Bool {
        guard context == editContext else {
            message = "The workspace or profile changed. Reopen your CV to try again."
            return false
        }
        guard !busy else { message = "Please wait before trying this action again."; return false }
        guard !profileEditing else {
            message = "Finish editing your profile before changing the saved CV."
            return false
        }
        return true
    }

    @discardableResult
    func keepProfileDraft(_ draft: PhoneApplicationProfile, context: ApplicationProfileEditContext) -> Bool {
        guard context.matches(state), !busy else {
            message = "The workspace changed. Keep this editor open and reconnect to the original workspace before saving its draft."; return false
        }
        do {
            var draft = draft
            draft.recordUntrackedCVClears(from: state.profile)
            let fieldsChanged = draft.hasUserFacingChanges(comparedTo: state.profile)
            var next = state; next.retainDraft(draft, basedOn: context.revision)
            try persist(next)
            if fieldsChanged { plan = nil }
            return true
        } catch { message = error.localizedDescription; return false }
    }
    /// A successful read with no field changes only records local work; it does not dirty or upload the profile.
    @discardableResult
    func completeLocalCVAutofill(for fingerprint: String, context: ApplicationProfileEditContext,
                                 originalProfile: PhoneApplicationProfile, ownership: CVFieldOwnership? = nil) -> Bool {
        guard context == editContext, !busy, !hasConflict(for: context),
              state.profile == originalProfile, state.profile.resumeData != nil,
              state.profile.resumeSHA256?.lowercased() == fingerprint.lowercased() else { return false }
        do {
            var next = state
            next.profile.completeCVAutofill(for: fingerprint)
            if let ownership { next.profile.cvFieldOwnership = ownership }
            try persist(next)
            return true
        } catch { message = error.localizedDescription; return false }
    }
    func discardCheckpoint(restoring original: PhoneApplicationProfile, wasDirty: Bool, context: ApplicationProfileEditContext) -> Bool {
        guard context.matches(state), !busy else { return false }
        do {
            var next = state
            if wasDirty { next.retainDraft(original, basedOn: context.revision) }
            else if next.useLatestProfile() { next.profile.retainCVSections(from: original) }
            else { next.profile = original; next.profileNeedsSync = false; next.profileRevision = context.revision }
            try persist(next)
            return true
        } catch { message = error.localizedDescription; return false }
    }
    func useLatestProfile(context: ApplicationProfileEditContext) -> Bool {
        guard context.matches(state), !busy else { return false }
        do {
            var next = state
            guard next.useLatestProfile() else { throw MobileApplicationError(message: "Refresh the service profile before replacing your draft.") }
            next.profile.retainCVSections(from: state.profile)
            try persist(next); plan = nil; return true
        } catch { message = error.localizedDescription; return false }
    }
    func keepDraftAfterReview(_ draft: PhoneApplicationProfile, context: ApplicationProfileEditContext, serverRevision: Int) -> Bool {
        guard context.matches(state), !busy else { return false }
        do {
            var next = state; next.retainDraft(draft, basedOn: context.revision)
            guard next.keepDraft(afterReviewing: serverRevision) else {
                throw MobileApplicationError(message: "The service profile changed again. Refresh and review its latest version.")
            }
            try persist(next); plan = nil; return true
        } catch { message = error.localizedDescription; return false }
    }
    func saveProfile(_ draft: PhoneApplicationProfile, context: ApplicationProfileEditContext) async -> Bool {
        guard context.matches(state), let operation = beginOperation() else { return false }
        defer { finishOperation(operation) }
        let generation = sessionGeneration
        do {
            try requireReconciledWrite()
            guard !containsHistoricalProfileText(draft) else { throw MobileApplicationError(message: Self.historicalWriteMessage) }
            var draft = draft
            draft.recordUntrackedCVClears(from: state.profile)
            if !draft.website.isEmpty {
                guard let link = MobileApplicationPolicy.newProfileWebsiteURL(draft.website) else {
                    throw MobileApplicationError(message: "Use a shorter public HTTPS portfolio link. Your edits are kept in this editor.")
                }
                draft.website = link.absoluteString
            }
            if !draft.linkedin.isEmpty {
                guard let link = MobileApplicationPolicy.linkedInProfileURL(draft.linkedin) else {
                    throw MobileApplicationError(message: "Use an HTTPS LinkedIn personal profile link, such as https://www.linkedin.com/in/your-name. Your edits are kept in this editor.")
                }
                draft.linkedin = link.absoluteString
            }
            if draft.resumeChanged, !draft.resumeRemoved {
                guard let data = draft.resumeData else { throw MobileApplicationError(message: "Choose your PDF again before saving this draft.") }
                if let error = MobileApplicationPolicy.resumeError(data, filename: draft.resumeName) { throw MobileApplicationError(message: error) }
            }
            let localOnly = !state.profileNeedsSync && !draft.hasUserFacingChanges(comparedTo: state.profile)
                && draft.cvFieldOwnership != state.profile.cvFieldOwnership
            var next = state; next.retainDraft(draft, basedOn: context.revision)
            try persist(next)
            if localOnly { message = "Your application draft is saved on this phone."; return true }
            plan = nil
            guard let client else { message = "Your application draft is saved on this phone."; return true }
            guard linkedInProfileSupported == true || (draft.linkedin.isEmpty && (state.latestServerProfile?.linkedin.isEmpty ?? true)) else {
                throw MobileApplicationError(message: "This service has not confirmed support for LinkedIn profile links. Your edits are kept on this phone. Refresh the connection or ask its operator to update the service.")
            }
            guard let expected = context.revision, !hasConflict(for: context) else {
                throw MobileApplicationError(message: "Your phone draft is kept. Compare the latest service profile and choose which version to keep.")
            }
            let saved = try await client.response("profile", method: "PUT",
                body: ["expectedRevision": .number(Double(expected)), "profile": .object(draft.payload(includeLinkedIn: linkedInProfileSupported == true))])
            guard generation == sessionGeneration else { return false }
            let server = try ApplicationServerProfile(saved["profile"]?.object ?? [:])
            guard server.revision == expected + 1 else {
                throw MobileApplicationError(message: "The service did not confirm the expected profile version. Your phone draft is kept.")
            }
            guard linkedInProfileSupported != true || server.profile.linkedin == draft.linkedin else {
                throw MobileApplicationError(message: "The service did not confirm your LinkedIn profile change. Your phone draft is kept; refresh before applying.")
            }
            guard draft.confirmsResumeChange(in: server.profile) else {
                throw MobileApplicationError(message: "The service did not confirm the CV change. Refresh the online profile and review your draft.")
            }
            var acknowledged = state; acknowledged.acknowledge(server)
            acknowledged.profile.retainCVSections(from: draft)
            try retainRecovery(saved, into: &acknowledged, origin: client.origin.absoluteString)
            do { try persist(acknowledged) }
            catch {
                message = "The service saved your profile, but this phone could not save the confirmation. Your draft is preserved; refresh before applying."
                return false
            }
            validated(saved)
            recoverablePlans = []; plan = nil
            if saved.mutationID != nil { finishOperation(operation); _ = await refresh() }
            message = "Application details saved. Review each application before sending."
            return true
        } catch {
            acceptError(error, generation: generation)
            finishOperation(operation)
            if (error as? MobileApplicationError)?.statusCode == 409 { await refresh() }
            return false
        }
    }
    private func rememberImported(_ imported: [String: ApplicationValue], localID: String) throws {
        try rejectHistoricalJob(imported)
        guard let index = state.jobs.firstIndex(where: { $0["id"]?.string == localID }) else { return }
        guard let importedURL = imported["url"]?.string, MobileApplicationPolicy.jobURL(importedURL) != nil,
              MobileApplicationPolicy.jobIdentity(importedURL) == MobileApplicationPolicy.jobIdentity(state.jobs[index]["url"]?.string ?? "") else {
            throw MobileApplicationError(message: "The service returned a different opportunity. Your saved link and private record are kept.")
        }
        try checkUnpairedRecordAdoption(MobileApplicationPolicy.savedPresentationIdentity(importedURL))
        var next = state
        var backup = imported.filter { ["url", "title", "company", "location", "country", "provider", "workMode"].contains($0.key) }
        backup = PhoneSavedJobMetadata.preserving(backup, from: state.jobs[index])
        backup["id"] = .string(localID); backup["localOnly"] = .bool(true)
        next.jobs[index] = backup
        // Synchronizing a bookmark never moves a separate person's private records.
        // Copy/association has its own captured-scope confirmation and preserves conflicts.
        try persist(next)
    }
    @discardableResult
    func keepOpportunityDraft(_ draft: PhoneOpportunityDraft) -> Bool {
        if let error = draft.storageError { message = error; return false }
        // Add already removed this exact snapshot. A second tap must not write it back
        // while that opportunity is still saved. Removing the link allows the draft again.
        if draft.hasContent, draft == consumedOpportunityDraft, state.opportunityDraft != draft,
           containsOpportunity(url: draft.url) { return true }
        do {
            var next = state; next.opportunityDraft = draft; try persist(next)
            return true
        } catch { message = error.localizedDescription; return false }
    }
    func containsOpportunity(url: String) -> Bool {
        savedBookmark(for: url) != nil
    }
    func savedBookmark(for url: String) -> [String: ApplicationValue]? {
        let identity = MobileApplicationPolicy.jobIdentity(url)
        guard !identity.isEmpty else { return nil }
        return jobs.first { MobileApplicationPolicy.jobIdentity($0["url"]?.string ?? "") == identity }
    }
    static func needsEmployerBeforeReview(_ job: [String: ApplicationValue]) -> Bool {
        job["localOnly"]?.bool == true && job["sourceName"]?.string == "Headcount Labs"
            && (job["company"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
    private var markedApplicationIdentities: Set<String> {
        var identities = Set<String>()
        for record in state.applicationRecords where (record.scope == state.recordScope || record.scope.isLocal)
            && !record.archived && record.appliedElsewhere {
            let identity = MobileApplicationPolicy.jobIdentity(record.job.url)
            if !identity.isEmpty { identities.insert(identity) }
        }
        return identities
    }
    var applicationHistoryIdentities: Set<String> {
        // Only attribute an attempt to a role when the receipt and saved job agree.
        markedApplicationIdentities.union(attempts.compactMap { ApplicationPostingIdentity.agreedIdentity($0, jobs: jobs) })
    }
    func hasPriorApplicationOrMarked(url: String) -> Bool {
        let identity = MobileApplicationPolicy.jobIdentity(url)
        guard !identity.isEmpty else { return false }
        return attempts.contains { ApplicationPostingIdentity.postingIdentities($0, jobs: jobs).contains(identity) }
            || markedApplicationIdentities.contains(identity)
    }
    func hasRecordedApplicationMark(url: String) -> Bool {
        let identity = MobileApplicationPolicy.jobIdentity(url)
        return !identity.isEmpty && (markedApplicationIdentities.contains(identity) || localAppliedIdentities.contains(identity))
    }
    func addJob(url: String, title: String, company: String, location: String, country: String,
                sourceName: String? = nil, checkedAt: String? = nil, posting: PhoneSavedPosting? = nil,
                allowUnknownHeadcountEmployer: Bool = false) async -> Bool {
        guard let valid = MobileApplicationPolicy.newJobURL(url) else {
            message = MobileApplicationPolicy.invalidJobLinkMessage; return false
        }
        guard let operation = beginOperation() else {
            message = "Please wait before trying this action again."; return false
        }
        defer { finishOperation(operation) }
        let generation = sessionGeneration
        let unknownHeadcountEmployer = allowUnknownHeadcountEmployer && sourceName == "Headcount Labs" &&
            company.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var fields: [String: ApplicationValue] = ["url": .string(valid.absoluteString)]
        for (key, value) in [("title", title), ("company", company), ("location", location), ("country", country.uppercased())]
            where !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields[key] = .string(value.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if unknownHeadcountEmployer { fields["company"] = .string("") }
        do {
            try requireReconciledWrite()
            let identity = MobileApplicationPolicy.jobIdentity(valid.absoluteString)
            guard !jobs.contains(where: { MobileApplicationPolicy.jobIdentity($0["url"]?.string ?? "") == identity }) else {
                throw MobileApplicationError(message: MobileApplicationPolicy.duplicateOpportunityMessage)
            }
            if client != nil { try checkUnpairedRecordAdoption(MobileApplicationPolicy.savedPresentationIdentity(valid.absoluteString)) }
            let lever = ["jobs.lever.co", "jobs.eu.lever.co"].contains(valid.host?.lowercased() ?? "")
            if client == nil || !lever {
                guard fields["title"]?.string != nil, fields["company"]?.string != nil else {
                    throw MobileApplicationError(message: MobileApplicationPolicy.missingOpportunityDetailsMessage)
                }
            }
            // Service jobs in the merged list are not part of this phone's backup. Count the draft.
            guard remainingPhoneJobSlots > 0 else {
                throw MobileApplicationError(message: "The merged shortlist exceeds 200 links. Nothing was replaced.")
            }
            let localID = "local-" + UUID().uuidString
            var local = fields; local["id"] = .string(localID); local["localOnly"] = .bool(true)
            if let sourceName { local["sourceName"] = .string(sourceName) }
            if let checkedAt { local["checkedAt"] = .string(checkedAt) }
            if let posting { local[PhoneSavedPosting.key] = posting.value }
            guard PhoneSavedJobMetadata.valid(local) else {
                throw MobileApplicationError(message: "The saved application records could not be updated. Your existing phone data is preserved.")
            }
            var next = state; next.jobs.append(local)
            let submitted = PhoneOpportunityDraft(url: url, title: title, company: company, location: location, country: country)
            let consumed = next.opportunityDraft == submitted
            if consumed { next.opportunityDraft = PhoneOpportunityDraft() }
            try persist(next); mergeJobs()
            if consumed { consumedOpportunityDraft = submitted }
            if unknownHeadcountEmployer {
                message = "Saved on this phone only. Employer not shown here. Check the original posting before applying."
                return true
            }
            guard let client else { message = "Opportunity saved on this phone."; return true }
            do {
                let response = try await client.response("jobs", method: "POST", body: fields)
                guard generation == sessionGeneration else { return true }
                let imported = response["job"]?.object ?? [:]
                guard imported["id"]?.string != nil else { throw MobileApplicationError(message: "The service did not confirm this opportunity.") }
                try acceptMutationView(response)
                try rememberImported(imported, localID: localID); validated(response)
                message = "Opportunity saved."
                finishOperation(operation); await refresh()
            } catch {
                acceptError(error, generation: generation)
                if generation == sessionGeneration { message = "The link is saved on this phone. " + error.localizedDescription }
            }
            return true
        } catch { acceptError(error, generation: generation); return false }
    }
    func removeLocalJob(_ id: String) {
        if let context = removalContext(id) { _ = removeLocalJob(context) }
    }
    func clearCurrentSearchSelection(_ expected: Set<String>, revision: UUID) {
        guard selected == expected, selectionRevision == revision else { return }
        selected = []
    }
    func prepare(manualAppliedURLs: Set<String> = [], replacingUnapprovedReview: Bool = false,
                 searchStillCurrent: (@MainActor () -> Bool)? = nil,
                 onInterruptedReplacement: ((String) -> Void)? = nil) async {
        let ownedSearch = searchPlanOwnership.flatMap { owner -> (@MainActor () -> Bool)? in
            guard replacingUnapprovedReview, owner.generation == sessionGeneration,
                  plan?["id"]?.string == owner.id, plan?["digest"]?.string == owner.digest else { return nil }
            return owner.current
        }
        let searchStillCurrent = searchStillCurrent ?? ownedSearch
        guard searchStillCurrent?() ?? true else { await retireLostSearchReview(); return }
        let chosen = jobs.filter { selected.contains($0["id"]?.string ?? "") }
        guard !chosen.contains(where: Self.needsEmployerBeforeReview) else {
            message = "Saved on this phone only. Employer not shown here. Check the original posting before applying."
            return
        }
        guard let client else { message = "Connect your application service to review automatic submissions."; return }
        guard !profileNeedsSync, !profileEditing else { message = "Save or close your profile draft before preparing applications."; return }
        guard profile.linkedin.isEmpty || linkedInProfileSupported == true else {
            message = "Refresh the service connection before preparing an application with a LinkedIn profile link."; return
        }
        guard !selected.isEmpty, let operation = beginOperation() else { message = "Select the opportunities you want to review."; return }
        defer { finishOperation(operation) }
        let generation = sessionGeneration
        let previousPlan = plan
        var replacementStopAcknowledged = false
        let chosenAnswers = answers, chosenSelection = selected, chosenSelectionRevision = selectionRevision
        let chosenProfile = profile, chosenRevision = revision
        let chosenAppliedIdentities = localAppliedIdentities
        func inputsAreCurrent() -> Bool {
            generation == sessionGeneration && chosenAnswers == answers && chosenSelection == selected
                && (searchStillCurrent == nil || chosenSelectionRevision == selectionRevision)
                && chosenProfile == profile && chosenRevision == revision && !profileNeedsSync && !profileEditing
                && chosenAppliedIdentities == localAppliedIdentities
        }
        func retireStaleSearchReview(_ returned: [String: ApplicationValue]?) async {
            guard generation == sessionGeneration else { return }
            let obsoleteID = returned?["id"]?.string
            if let returned, let obsoleteID, holdUnapprovedSearchReview(returned, id: obsoleteID, revision: chosenRevision) {
                _ = try? await client.response("stop", method: "POST", body: ["planId": .string(obsoleteID), "onlyIfUnapproved": .bool(true)])
            }
            guard generation == sessionGeneration else { return }
            if plan?["id"]?.string == obsoleteID && plan?["digest"] == returned?["digest"] { plan = nil }
            message = "Your profile, CV, connection or search changed. Start this review again."
            finishOperation(operation); await refresh()
        }
        do {
            try requireReconciledWrite()
            guard !containsHistoricalProfileText(profile), previousPlan?["_careerHistoricalText"]?.bool != true,
                  !chosen.contains(where: { $0["_careerHistoricalText"]?.bool == true }) else { throw MobileApplicationError(message: Self.historicalWriteMessage) }
            if replacingUnapprovedReview {
                guard let previousPlan, previousPlan["approvedAt"]?.string == nil,
                      let previousID = previousPlan["id"]?.string,
                      ApplicationReviewPolicy.current(previousPlan, revision: revision),
                      previousPlan["items"]?.array.allSatisfy({ ["ready", "blocked"].contains($0.object["state"]?.string ?? "") }) == true else {
                    throw MobileApplicationError(message: "This review has already started or changed. Stop it explicitly before creating a different review.")
                }
                guard retainStopHolds([previousID], clearReview: false) else { return }
                let stopped = try await client.response("stop", method: "POST", body: ["planId": .string(previousID), "onlyIfUnapproved": .bool(true)])
                guard generation == sessionGeneration else { return }
                try acceptMutationView(stopped); validated(stopped)
                replacementStopAcknowledged = true
            }
            // Keep the disabled, held review mounted until its exact replacement is ready.
            // A transient nil would dismiss the review sheet during the network request.
            if !replacingUnapprovedReview { plan = nil }
            var ids: [String] = []; var manualIDs: [String] = []
            var mappedAnswers: [String: ApplicationValue] = [:]
            let manualIdentities = Set(manualAppliedURLs.map(MobileApplicationPolicy.jobIdentity)).union(chosenAppliedIdentities)
            for job in chosen {
                var id = job["id"]?.string ?? ""
                if job["localOnly"]?.bool == true {
                    try checkUnpairedRecordAdoption(MobileApplicationPolicy.savedPresentationIdentity(job["url"]?.string ?? ""))
                    guard let url = job["url"]?.string, MobileApplicationPolicy.newJobURL(url) != nil else {
                        throw MobileApplicationError(message: "This historical job link is kept exactly as saved. Add a shorter public HTTPS link before creating a new service opportunity.")
                    }
                    let fields = job.filter { ["url", "title", "company", "location", "country"].contains($0.key) }
                    let result = try await client.response("jobs", method: "POST", body: fields)
                    guard generation == sessionGeneration else { return }
                    let imported = result["job"]?.object ?? [:]
                    guard let savedID = imported["id"]?.string else { throw MobileApplicationError(message: "An opportunity could not be synchronized. No application was sent.") }
                    try acceptMutationView(result)
                    try rememberImported(imported, localID: id); validated(result); id = savedID
                }
                guard !id.isEmpty, !ids.contains(id) else { continue }
                ids.append(id)
                if let answer = chosenAnswers[id] ?? chosenAnswers[job["id"]?.string ?? ""] { mappedAnswers[id] = .object(answer) }
                if manualIdentities.contains(MobileApplicationPolicy.jobIdentity(job["url"]?.string ?? "")) { manualIDs.append(id) }
            }
            guard !ids.isEmpty, ids.count <= 20 else { throw MobileApplicationError(message: "Choose from one to twenty current opportunities.") }
            guard inputsAreCurrent(), searchStillCurrent?() ?? true else {
                throw MobileApplicationError(message: "Your choices changed while this review was being prepared. Review the current selection again.")
            }
            var body: [String: ApplicationValue] = [
                "jobIds": .array(ids.map(ApplicationValue.string)), "answers": .object(mappedAnswers),
                "manualAppliedJobIds": .array(manualIDs.map(ApplicationValue.string))
            ]
            if !chosenProfile.linkedin.isEmpty { body["reviewSchema"] = .number(3) }
            let value = try await client.response("prepare", method: "POST", body: body)
            guard generation == sessionGeneration else { return }
            if searchStillCurrent?() == false {
                await retireStaleSearchReview(value["plan"]?.object)
                return
            }
            guard inputsAreCurrent() else {
                if let obsoleteID = value["plan"]?.object["id"]?.string {
                    if retainStopHolds([obsoleteID]) {
                        _ = try? await client.response("stop", method: "POST", body: ["planId": .string(obsoleteID), "onlyIfUnapproved": .bool(true)])
                    }
                }
                guard generation == sessionGeneration else { return }
                plan = nil; message = "Your choices changed. The older review will not be approved; prepare your current selection again."
                finishOperation(operation); await refresh()
                return
            }
            guard let prepared = value["plan"]?.object, prepared["id"]?.string != nil, prepared["digest"]?.string != nil,
                  ApplicationReviewPolicy.current(prepared, revision: revision),
                  ApplicationReviewPolicy.linkedInMatchesProfile(prepared, link: chosenProfile.linkedin) else {
                throw MobileApplicationError(message: "The application review could not be prepared with your current profile.")
            }
            try acceptMutationView(value); validated(value)
            if let searchStillCurrent {
                // Search cannot expose a plan while its final workspace read may suspend.
                guard let preparedID = prepared["id"]?.string, let preparedDigest = prepared["digest"]?.string else { return }
                let pendingTicket = UUID()
                pendingSearchReviewIDs[preparedID] = pendingTicket
                defer {
                    if pendingSearchReviewIDs[preparedID] == pendingTicket {
                        pendingSearchReviewIDs.removeValue(forKey: preparedID)
                    }
                }
                finishOperation(operation)
                let refreshed = await refresh()
                guard generation == sessionGeneration else { return }
                let current = recoverablePlans.first { $0["id"]?.string == preparedID && $0["digest"]?.string == preparedDigest }
                    ?? blockedReviewMissingFromWorkspace(prepared)
                let currentIDs = current?["items"]?.array.compactMap { $0.object["jobId"]?.string }
                guard refreshed, inputsAreCurrent(), searchStillCurrent(),
                      let current, current["approvedAt"]?.string == nil,
                      !activePlanIDs.contains(preparedID),
                      !planHasStartedAttempt(preparedID),
                      currentIDs?.count == ids.count, Set(currentIDs ?? []) == Set(ids),
                      ApplicationReviewPolicy.current(current, revision: revision),
                      ApplicationReviewPolicy.linkedInMatchesProfile(current, link: profile.linkedin),
                      !planContainsMarkedApplication(current) else {
                    await retireStaleSearchReview(prepared)
                    return
                }
                searchPlanOwnership = SearchPlanOwnership(id: preparedID, digest: preparedDigest, revision: revision,
                    generation: generation, current: searchStillCurrent)
                plan = current; selected = Set(ids)
                adoptShownChoices(from: current)
            } else {
                searchPlanOwnership = nil
                plan = prepared; selected = Set(ids)
                adoptShownChoices(from: prepared)
                finishOperation(operation); await refresh()
            }
        } catch {
            // Once Stop was acknowledged, the old review is no longer current.
            let stoppedID = replacementStopAcknowledged && generation == sessionGeneration
                ? previousPlan?["id"]?.string : nil
            if stoppedID != nil { plan = nil }
            acceptError(error, generation: generation)
            if let stoppedID, inputsAreCurrent(), searchStillCurrent?() == true, !(error is CancellationError) {
                onInterruptedReplacement?(stoppedID)
            }
            finishOperation(operation)
            if (error as? MobileApplicationError)?.statusCode == 409 { await refresh() }
        }
    }
    @discardableResult
    func retireLostSearchReview() async -> Bool {
        guard let owner = searchPlanOwnership, owner.generation == sessionGeneration, !owner.current(), let client else { return false }
        let candidate = plan.flatMap { $0["id"]?.string == owner.id && $0["digest"]?.string == owner.digest ? $0 : nil }
            ?? recoverablePlans.first { $0["id"]?.string == owner.id && $0["digest"]?.string == owner.digest }
        guard let candidate, holdUnapprovedSearchReview(candidate, id: owner.id, revision: owner.revision) else { return false }
        if plan?["id"]?.string == owner.id && plan?["digest"]?.string == owner.digest { plan = nil }
        searchPlanOwnership = nil
        message = "Your profile, CV, connection or search changed. Start this review again."
        _ = try? await client.response("stop", method: "POST",
            body: ["planId": .string(owner.id), "onlyIfUnapproved": .bool(true)])
        if owner.generation == sessionGeneration { await refresh() }
        return true
    }
    @discardableResult
    func submitReviewed(approval: ApplicationReviewPolicy.Approval?) async -> Bool {
        if let owner = searchPlanOwnership, plan?["id"]?.string == owner.id,
           plan?["digest"]?.string == owner.digest, !owner.current() {
            await retireLostSearchReview()
            return false
        }
        guard submissionAvailable else {
            message = "Automatic submission is unavailable for this connection. Refresh availability or apply on the employer's website."
            return false
        }
        guard !reconciliationRequired, !recoveryIntegrityFailed else { message = Self.pendingWriteMessage; return false }
        guard plan?["_careerHistoricalText"]?.bool != true, !containsHistoricalProfileText(profile) else { message = Self.historicalWriteMessage; return false }
        guard !profileNeedsSync, !profileEditing else { message = "Save your current application details before approving a submission."; return false }
        if let plan, planContainsMarkedApplication(plan) {
            message = "You marked a job in this review as already applied. Prepare a new review before continuing."; return false
        }
        if plan?["items"]?.array.contains(where: { row in
            ApplicationReviewPolicy.eligible(row.object) && ApplicationPostingIdentity.postingIdentities(row.object, jobs: jobs).count > 1
        }) == true {
            message = "This review no longer matches the prepared jobs. No application was sent."
            return false
        }
        guard let approval else {
            message = "Review the eligible jobs before approving."
            return false
        }
        let now = Date()
        let currentApproval = plan.flatMap {
            ApplicationReviewPolicy.approval(for: $0, revision: revision, at: now, requireGeneration: supportsApprovedJobIDs)
        }
        guard approval == currentApproval, editedReviewAnswerJobIDs.isEmpty else {
            message = "This review changed. Check the jobs and approve again."
            return false
        }
        if !supportsApprovedJobIDs, let items = plan?["items"]?.array,
           ApplicationReviewPolicy.retryDates(items.map(\.object)).contains(where: { $0 > now }) {
            message = "This connection can approve these jobs after the remaining retry wait ends."
            return false
        }
        guard let client, let plan, ApplicationReviewPolicy.current(plan, revision: revision),
              ApplicationReviewPolicy.linkedInMatchesProfile(plan, link: profile.linkedin),
              let id = plan["id"]?.string, let digest = plan["digest"]?.string,
              !state.holdsSubmission(id),
              plan["items"]?.array.contains(where: { ApplicationReviewPolicy.eligible($0.object) }) == true,
              let operation = beginOperation() else { message = "Refresh this review before approving it."; return false }
        defer { finishOperation(operation) }
        let generation = sessionGeneration
        do {
            var body: [String: ApplicationValue] = ["planId": .string(id), "digest": .string(digest), "approved": .bool(true)]
            if supportsApprovedJobIDs, let generation = approval.generation {
                body["approvedJobIds"] = .array(approval.jobIDs.sorted().map(ApplicationValue.string))
                body["expectedApprovalGeneration"] = .number(Double(generation))
            }
            if ApplicationReviewPolicy.includesLinkedIn(plan) { body["reviewSchema"] = .number(3) }
            let result = try await client.response("submit", method: "POST", body: body)
            guard generation == sessionGeneration else { return false }
            guard result["ok"] == .bool(true) else { throw ApplicationReadWire.invalid() }
            try acceptMutationView(result); validated(result)
            approvalResultUnconfirmed = false
            self.plan = nil; searchPlanOwnership = nil
            message = "Your approved applications are processing. Confirmed receipts will appear here."
        } catch {
            guard generation == sessionGeneration else { return false }
            if let response = error as? MobileApplicationError, response.statusCode == 409, response.code == "approval_scope_changed" {
                finishOperation(operation)
                await refresh()
                if generation == sessionGeneration {
                    message = "This review changed. Check the jobs and approve again."
                }
                return false
            }
            self.plan = nil; searchPlanOwnership = nil
            acceptError(error, generation: generation)
            approvalResultUnconfirmed = generation == sessionGeneration
            if connected { message = "Checking the result before any further submission. " + error.localizedDescription }
            finishOperation(operation); await refresh()
            return false
        }
        finishOperation(operation); await refresh()
        return true
    }
    func acknowledgeUnconfirmedApproval() {
        plan = nil
        approvalResultUnconfirmed = false
    }
    func stop() async {
        let ids = activePlanIDs
        guard retainStopHolds(ids), let client, let operation = beginOperation() else { return }
        defer { finishOperation(operation) }
        let generation = sessionGeneration
        do {
            for id in ids {
                let result = try await client.response("stop", method: "POST", body: ["planId": .string(id)])
                guard generation == sessionGeneration else { return }
                try acceptMutationView(result); validated(result)
            }
            message = "Unsent applications were stopped. Applications already sending will keep their actual result."
            finishOperation(operation); await refresh()
        } catch { acceptError(error, generation: generation) }
    }
    @discardableResult
    func resumeReview(_ review: [String: ApplicationValue]) -> Bool {
        if let owner = searchPlanOwnership, review["id"]?.string == owner.id,
           review["digest"]?.string == owner.digest, !owner.current() {
            message = "This review is no longer current. Refresh your applications."; return false
        }
        if let id = review["id"]?.string, pendingSearchReviewIDs[id] != nil {
            message = "This review is no longer current. Refresh your applications."; return false
        }
        if let id = review["id"]?.string, state.holdsSubmission(id) {
            message = "This review is held because you requested Stop. Retry Stop to confirm it with the service, then prepare a new review if you still want to apply."; return false
        }
        guard !busy, !profileNeedsSync, !profileEditing else { message = "Save or close your profile draft before continuing a review."; return false }
        let shownBlockedReview = plan.flatMap { shown in
            shown["id"] == review["id"] && shown["digest"] == review["digest"] ? blockedReviewMissingFromWorkspace(shown) : nil
        }
        guard let id = review["id"]?.string,
              !state.holdsSubmission(id),
              let current = recoverablePlans.first(where: { $0["id"]?.string == id && $0["digest"] == review["digest"] }) ?? shownBlockedReview,
              ApplicationReviewPolicy.current(current, revision: revision),
              ApplicationReviewPolicy.linkedInMatchesProfile(current, link: profile.linkedin),
              !planContainsMarkedApplication(current) else {
            message = "This review is no longer current. Refresh your applications."; return false
        }
        plan = current
        if current["_careerHistoricalText"]?.bool == true {
            selected = []; answers = [:]; message = Self.historicalWriteMessage; return true
        }
        adoptShownChoices(from: current, edited: restoredReviewAnswers(for: current))
        selected = Set(current["items"]?.array.compactMap { $0.object["jobId"]?.string } ?? [])
        return true
    }
    func discardReviewAnswerEdits(planID: String, digest: String, context: PhoneWorkspaceActionContext) -> Bool {
        guard actionMatches(context), let shown = plan,
              shown["id"]?.string == planID, shown["digest"]?.string == digest else {
            message = "This review is no longer current. Refresh your applications."; return false
        }
        // Restoring the editor must leave any pending Stop reconciliation and submission hold intact.
        do {
            var next = state
            next.reviewAnswerDrafts.removeAll { isCurrentReviewDraft($0, planID: planID) && $0.digest == digest }
            if next.reviewAnswerDrafts != state.reviewAnswerDrafts { try persist(next) }
            adoptShownChoices(from: shown)
            return true
        } catch {
            message = "This phone could not save your review edits."
            return false
        }
    }

    var editedReviewAnswerJobIDs: Set<String> {
        guard let plan, plan["approvedAt"]?.string == nil else { return [] }
        return Set(shownReviewAnswers(plan).compactMap { id, shown in answers[id, default: [:]] == shown ? nil : id })
    }

    func keepReviewAnswerDraft() -> Bool {
        let now = Date()
        guard let plan, let id = plan["id"]?.string, let digest = plan["digest"]?.string,
              let expiry = ApplicationReviewPolicy.date(plan["expiresAt"]?.string),
              plan["approvedAt"]?.string == nil, plan["_careerHistoricalText"]?.bool != true,
              ApplicationReviewPolicy.current(plan, revision: revision, at: now),
              connected, !state.recordScope.isLocal else { return true }
        let shown = shownReviewAnswers(plan)
        var edited: [String: [String: ApplicationValue]] = [:]
        for id in shown.keys { edited[id] = answers[id, default: [:]] }
        var next = state
        next.reviewAnswerDrafts.removeAll { $0.expiresAt <= now || isCurrentReviewDraft($0, planID: id) }
        if edited != shown {
            next.reviewAnswerDrafts.append(PhoneReviewAnswerDraft(scope: state.recordScope, credentialAccount: state.tokenAccount,
                planID: id, digest: digest, expiresAt: expiry, answers: edited))
        }
        do { try persist(next); return true }
        catch {
            message = "This phone could not save your review edits."
            return false
        }
    }

    private func isCurrentReviewDraft(_ draft: PhoneReviewAnswerDraft, planID: String) -> Bool {
        draft.scope == state.recordScope && draft.credentialAccount == state.tokenAccount && draft.planID == planID
    }

    private func restoredReviewAnswers(for review: [String: ApplicationValue]) -> [String: [String: ApplicationValue]]? {
        guard let id = review["id"]?.string, let digest = review["digest"]?.string, review["approvedAt"]?.string == nil else { return nil }
        let now = Date()
        let drafts = state.reviewAnswerDrafts.filter {
            isCurrentReviewDraft($0, planID: id) && $0.digest == digest && $0.expiresAt > now
        }
        guard drafts.count == 1, let draft = drafts.first,
              Set(draft.answers.keys) == Set(shownReviewAnswers(review).keys) else { return nil }
        return draft.answers
    }

    private func shownReviewAnswers(_ review: [String: ApplicationValue]) -> [String: [String: ApplicationValue]] {
        var result: [String: [String: ApplicationValue]] = [:]
        for item in review["items"]?.array.map(\.object) ?? [] {
            guard let id = item["jobId"]?.string else { continue }
            result[id] = (item["payloadSummary"]?.object ?? [:]).filter {
                PhoneReviewAnswerDraft.supports($0.key, value: $0.value)
            }
        }
        return result
    }

    private func adoptShownChoices(from review: [String: ApplicationValue], edited: [String: [String: ApplicationValue]]? = nil) {
        let historical = review["_careerHistoricalText"]?.bool == true
        var restored = answers
        for (id, value) in edited ?? shownReviewAnswers(review) {
            restored[id] = historical ? nil : value
        }
        answers = restored
    }
    @discardableResult
    func stopReview(_ id: String, onlyIfUnapproved: Bool = false) async -> Bool {
        guard retainStopHolds([id]), let client, let operation = beginOperation() else { return false }
        defer { finishOperation(operation) }
        let generation = sessionGeneration
        do {
            var body: [String: ApplicationValue] = ["planId": .string(id)]
            if onlyIfUnapproved { body["onlyIfUnapproved"] = .bool(true) }
            let result = try await client.response("stop", method: "POST", body: body)
            guard generation == sessionGeneration else { return false }
            try acceptMutationView(result); validated(result)
            if plan?["id"]?.string == id { plan = nil; searchPlanOwnership = nil }
            message = "This review was stopped. Provider cooldowns still apply to rejected attempts."
            finishOperation(operation); await refresh()
            return true
        } catch { acceptError(error, generation: generation); return false }
    }
    /// Explicit receipt Stop. The hold is saved first. The receipt state changes only when a later workspace read says so.
    func stopAndCheckReceipt(planID: String, attemptID: String) async {
        let serving = client
        let generation = sessionGeneration
        let scope = state.recordScope
        guard !scope.isLocal, !planID.isEmpty, planID.utf16.count <= 200,
              !attemptID.isEmpty, attemptID.utf16.count <= 200, let serving else { return }
        guard attempts.contains(where: { row in
            let id = row["attemptId"]?.string ?? row["id"]?.string ?? ""
            return id == attemptID && row["state"]?.string == "dispatching" && row["planId"]?.string == planID
        }) else { return }
        guard retainStopHolds([planID]) else { return }
        guard sessionGeneration == generation, (client as AnyObject?) === (serving as AnyObject), state.recordScope == scope else { return }
        guard let operation = beginOperation() else { return }
        defer { finishOperation(operation) }
        do {
            let result = try await serving.response("stop", method: "POST", body: [
                "planId": .string(planID), "onlyIfUnapproved": .bool(false)])
            guard sessionGeneration == generation, (client as AnyObject?) === (serving as AnyObject), state.recordScope == scope else { return }
            try acceptMutationView(result); validated(result)
            message = "Stop requested. Jobs already dispatched still need a confirmed outcome."
            finishOperation(operation)
            if sessionGeneration == generation && !busy { await refresh() }
        } catch {
            acceptError(error, generation: generation)
        }
    }
    /// Persist intent before networking. A lost response or 401 never restores local permission to send.
    private func retainStopHolds(_ ids: [String], clearReview: Bool = true) -> Bool {
        guard !state.recordScope.isLocal, !ids.isEmpty else { return false }
        do {
            var next = state; next.holdSubmissions(ids); try persist(next)
            if clearReview, let id = plan?["id"]?.string, ids.contains(id) { plan = nil }
            message = "Sending is paused on this phone. Checking whether the service stopped unsent work."
            return true
        } catch {
            state.holdSubmissions(ids)
            let retired = detachLocally(); retired?.invalidate()
            message = "Stop could not be saved safely, so this phone disconnected and sent no Stop request. Use Account to revoke the connection or retry after storage is available. " + error.localizedDescription
            return false
        }
    }
    private func actionMatches(_ context: PhoneWorkspaceActionContext) -> Bool {
        context == workspaceActionContext && !busy && !profileEditing
    }
    func restoredRecordDraft(for context: PhoneRecordEditContext) -> PhoneRecordDraft? {
        state.recordDrafts.first { $0.scope == context.scope && $0.identity == context.identity
            && $0.recordID == context.recordID && $0.revision == context.revision }?.draft
    }
    /// A refused save keeps its draft under the editor revision that wrote it. The current editor
    /// does not restore that revision, so the follow-up stays available for an explicit choice.
    /// A later checkpoint parks that draft with the other recovered edits; the newest one stays choosable.
    func recoverableRecordDraft(for job: [String: ApplicationValue]) -> PhoneRecordDraftCheckpoint? {
        guard let context = recordEditContext(for: job) else { return nil }
        let matches: (PhoneRecordDraftCheckpoint) -> Bool = {
            $0.scope == context.scope && $0.identity == context.identity
                && ($0.recordID != context.recordID || $0.revision != context.revision)
        }
        return state.recordDrafts.first(where: matches) ?? state.recordDraftAlternatives.last(where: matches)
    }
    private func draftVersionMatches(_ left: PhoneRecordDraftCheckpoint, _ right: PhoneRecordDraftCheckpoint) -> Bool {
        left.scope == right.scope && left.identity == right.identity && left.draft == right.draft && left.revision == right.revision
    }
    private func storesDraftVersion(_ state: PhoneApplicationState, _ draft: PhoneRecordDraftCheckpoint) -> Bool {
        state.recordDrafts.contains { draftVersionMatches($0, draft) } || state.recordDraftAlternatives.contains { draftVersionMatches($0, draft) }
    }
    private func retainDistinctDraft(_ draft: PhoneRecordDraftCheckpoint, into next: inout PhoneApplicationState) {
        guard draft.valid, !storesDraftVersion(next, draft) else { return }
        if next.recordDrafts.contains(where: { $0.scope == draft.scope && $0.identity == draft.identity }) {
            next.recordDraftAlternatives.append(draft)
        } else {
            next.recordDrafts.append(draft)
        }
    }
    /// A 401, explicit disconnect, or workspace switch rotates the session. The unfinished note
    /// remains local and is stored under the editor's original scope.
    static func endedConnectionNotice(connected: Bool, message: String?) -> String? {
        guard !connected, let message, !message.isEmpty else { return nil }
        let expired = "Your connection has expired or been revoked. Open connection setup and request a new code for the same workspace. Your phone draft is kept."
        if message == expired || message.hasPrefix(expired + " ")
            || message.hasPrefix("Disconnected on this phone")
            || message.hasPrefix("Disconnected for this session")
            || message.hasPrefix("Phone data cleared and reconnect disabled.")
            || message.hasPrefix("Opened the saved phone workspace.") {
            return message
        }
        return nil
    }
    /// The connection sheet already shows an ended-session notice in its header.
    /// A failed attempt should repeat that notice only when the failure is a different message.
    static func connectionFailureIssue(connected: Bool, message: String?) -> String? {
        guard endedConnectionNotice(connected: connected, message: message) == nil else { return nil }
        return message
    }
    private func parkRetiredDraftConnection(scope: PhoneRecordScope) {
        var scopes: Set<PhoneRecordScope> = [scope]
        if !scope.isLocal { scopes.insert(PhoneRecordScope()) }
        parkedDraftConnections[retainedDraftConnection] = scopes
        retainedDraftConnection = sessionGeneration
    }
    private func acceptsRecordDraftContext(_ context: PhoneRecordEditContext) -> Bool {
        if context.connection == sessionGeneration { return true }
        if context.connection == retainedDraftConnection {
            return context.scope == state.recordScope || context.scope.isLocal
        }
        return parkedDraftConnections[context.connection]?.contains(context.scope) == true
    }
    @discardableResult
    func keepRecordDraft(_ draft: PhoneRecordDraft, context: PhoneRecordEditContext) -> Bool {
        guard acceptsRecordDraftContext(context) else {
            message = "The workspace changed. Keep this editor open and reconnect to the original workspace before saving its draft."
            return false
        }
        guard MobileApplicationPolicy.manualResumeNameIsValid(draft.manualResumeName) else {
            message = MobileApplicationPolicy.manualResumeNameError; return false
        }
        let checkpoint = PhoneRecordDraftCheckpoint(scope: context.scope, identity: context.identity, job: context.job,
            recordID: context.recordID, revision: context.revision, draft: draft)
        guard checkpoint.valid else { message = "This unfinished record could not be saved. Keep the note within 2,000 characters and use valid dates."; return false }
        do {
            var next = state
            next.recordDraftAlternatives.removeAll { draftVersionMatches($0, checkpoint) }
            if let index = next.recordDrafts.firstIndex(where: { $0.scope == context.scope && $0.identity == context.identity }) {
                let current = next.recordDrafts[index]
                if !draftVersionMatches(current, checkpoint) {
                    next.recordDrafts[index] = checkpoint
                    if !storesDraftVersion(next, current) { next.recordDraftAlternatives.append(current) }
                }
            } else {
                next.recordDrafts.append(checkpoint)
            }
            guard next.recordDrafts.count + next.recordDraftAlternatives.count <= 200 else {
                throw MobileApplicationError(message: "This phone already keeps 200 unfinished edits. Existing drafts were kept.")
            }
            try persist(next); return true
        } catch { message = error.localizedDescription; return false }
    }
    /// Drops the checkpoint for this editor revision. A refused edit stored under another revision stays.
    @discardableResult
    func discardRecordDraft(context: PhoneRecordEditContext) -> Bool {
        guard acceptsRecordDraftContext(context) else {
            message = "The workspace changed. Keep this editor open and reconnect to the original workspace before saving its draft."
            return false
        }
        do {
            var next = state
            next.recordDrafts.removeAll {
                $0.scope == context.scope && $0.identity == context.identity
                    && $0.recordID == context.recordID && $0.revision == context.revision
            }
            try persist(next); return true
        } catch { message = error.localizedDescription; return false }
    }
    /// The open editor matches the saved record again. Drop checkpoints for this revision only.
    /// A refused edit stored under an older revision stays available.
    @discardableResult
    func releaseUnchangedRecordDraft(context: PhoneRecordEditContext) -> Bool {
        guard acceptsRecordDraftContext(context) else {
            message = "The workspace changed. Keep this editor open and reconnect to the original workspace before saving its draft."
            return false
        }
        let matches: (PhoneRecordDraftCheckpoint) -> Bool = {
            $0.scope == context.scope && $0.identity == context.identity
                && $0.recordID == context.recordID && $0.revision == context.revision
        }
        guard state.recordDrafts.contains(where: matches) || state.recordDraftAlternatives.contains(where: matches) else { return true }
        do {
            var next = state
            next.recordDrafts.removeAll(where: matches)
            next.recordDraftAlternatives.removeAll(where: matches)
            try persist(next)
            return true
        } catch { message = error.localizedDescription; return false }
    }
    @discardableResult
    func useRecoveredRecordDraft(_ checkpoint: PhoneRecordDraftCheckpoint) -> Bool {
        guard !busy, checkpoint.valid, checkpoint.scope == state.recordScope,
              state.recordDraftAlternatives.contains(checkpoint) || state.recordDrafts.contains(checkpoint) else { return false }
        let active = state.applicationRecords.filter {
            $0.scope == checkpoint.scope && $0.identity == checkpoint.identity && !$0.archived
        }
        guard active.count <= 1 else {
            message = "Compare the saved record versions before editing this opportunity."
            return false
        }
        // Explicit selection prepares these values for review against the current record.
        // Keep the original base as an alternative; ordinary editor/save revision guards stay strict.
        var selected = checkpoint
        selected.recordID = active.first?.id
        selected.revision = active.first?.revision
        do {
            var next = state
            next.recordDraftAlternatives.removeAll { $0 == checkpoint || draftVersionMatches($0, selected) }
            if let index = next.recordDrafts.firstIndex(where: { $0.scope == checkpoint.scope && $0.identity == checkpoint.identity }) {
                let current = next.recordDrafts[index]
                next.recordDrafts[index] = selected
                retainDistinctDraft(current, into: &next)
            } else {
                next.recordDrafts.append(selected)
            }
            retainDistinctDraft(checkpoint, into: &next)
            guard next.recordDrafts.count + next.recordDraftAlternatives.count <= 200 else {
                throw MobileApplicationError(message: "This phone already keeps 200 unfinished edits. Existing drafts were kept.")
            }
            try persist(next)
            message = "Recovered edit selected. Open its record to review and save; earlier draft versions are kept."
            return true
        } catch { message = error.localizedDescription; return false }
    }
    @discardableResult
    func restoreRecoveredOpportunityDraft(_ draft: PhoneOpportunityDraft) -> Bool {
        let scope = state.recordScope
        guard state.recoveredOpportunityDrafts.contains(where: { $0.scope == scope && $0.draft == draft }) else {
            message = "This unfinished opportunity changed. Reopen the draft list."
            return false
        }
        // An old phone file can still hold an over-limit current link. Parking it would make the next launch unloadable.
        if state.opportunityDraft.hasContent, state.opportunityDraft != draft, let error = state.opportunityDraft.storageError {
            message = error
            return false
        }
        do {
            var next = state
            next.recoveredOpportunityDrafts.removeAll { $0.scope == scope && $0.draft == draft }
            if next.opportunityDraft.hasContent && next.opportunityDraft != draft {
                let parked = PhoneRecoveredOpportunity(scope: scope, draft: next.opportunityDraft)
                if !next.recoveredOpportunityDrafts.contains(parked) { next.recoveredOpportunityDrafts.append(parked) }
            }
            next.opportunityDraft = draft
            guard next.recoveredOpportunityDrafts.count <= 200 else {
                throw MobileApplicationError(message: "This phone already keeps 200 unfinished edits. Existing drafts were kept.")
            }
            try persist(next)
            message = "Unfinished opportunity kept on this phone."
            return true
        } catch { message = error.localizedDescription; return false }
    }
    @discardableResult
    func importUnpairedDraft(context: PhoneWorkspaceActionContext) -> Bool {
        guard actionMatches(context), let source = unpairedDraft else {
            message = "The destination or its draft changed. Review the import again."; return false
        }
        let backup = PhoneWorkspaceBackup(draft: source, records: state.applicationRecords.filter { $0.scope.isLocal },
            recordDrafts: state.recordDrafts.filter { $0.scope.isLocal } + state.recordDraftAlternatives.filter { $0.scope.isLocal }, submissionHolds: [],
            recoveredOpportunityDrafts: state.recoveredOpportunityDrafts.filter { $0.scope.isLocal }.map(\.draft))
        return mergeBackup(backup, context: context, replaceProfile: source.profile.hasContent, unpairedSearchCV: source.searchCV)
    }
    @discardableResult
    func openPhoneWorkspace(_ scope: PhoneRecordScope, context: PhoneWorkspaceActionContext) -> Bool {
        guard actionMatches(context), scope != state.recordScope,
              let restored = state.workspaceDrafts.first(where: { $0.scope == scope }) else {
            message = "The saved workspace changed. Reopen its current details."; return false
        }
        do {
            let leaving = state.recordScope
            var next = state; let previous = next.activeDraft, account = next.tokenAccount, retired = client
            next.workspaceDrafts.removeAll { $0.scope == scope || $0.scope == previous.scope }
            next.workspaceDrafts.append(previous); next.loadDraft(restored)
            next.serviceAddress = scope.origin; next.workspaceID = scope.workspaceID
            next.connectionEnabled = false; next.credentialAccount = account.isEmpty ? nil : account
            try persist(next)
            client = nil; connected = false; rotateConnection(); clearRemoteViews()
            parkRetiredDraftConnection(scope: leaving)
            do {
                try credentials.remove(account: account)
                next.credentialAccount = nil
                try persist(next)
            } catch {
                if let retired { retireRemotely(retired, reportWhenDisconnected: false) }
                message = "Disconnected for this session. " + error.localizedDescription
                return true
            }
            if let retired { retireRemotely(retired, reportWhenDisconnected: false) }
            message = "Opened the saved phone workspace. Connect it again to access its service; no data was copied between workspaces."
            return true
        } catch { message = error.localizedDescription; return false }
    }
    /// This export includes only this scope; no tokens, active approvals, or invented provider receipts.
    func exportWorkspace(context: PhoneWorkspaceActionContext, discoverySnapshot: Data? = nil) -> URL? {
        guard actionMatches(context) else { message = "The workspace changed. Review the export target again."; return nil }
        // An unreadable phone file stays on disk. Do not write a backup of the empty in-memory workspace.
        guard storageReadable else {
            if message == nil { message = "The existing phone draft is preserved because it could not be read." }
            return nil
        }
        do {
            guard !containsHistoricalProfileText(state.profile), !state.jobs.contains(where: { $0["_careerHistoricalText"]?.bool == true }) else {
                throw MobileApplicationError(message: "Some older text needs repair before it can be included in a usable backup. Keep a complete recovery archive, or repair the affected details first.")
            }
            guard state.jobs.count <= 200 else {
                throw MobileApplicationError(message: "The merged shortlist exceeds 200 links. Nothing was replaced.")
            }
            // A saved draft can already hold two locals with the same identity.
            // Import would keep the first title and drop the second. Write nothing and delete nothing.
            var seenJobIdentities = Set<String>()
            for (index, job) in state.jobs.enumerated() {
                let identity = job["url"]?.string.map(MobileApplicationPolicy.jobIdentity) ?? "unidentified-\(index)"
                guard seenJobIdentities.insert(identity).inserted else {
                    throw MobileApplicationError(message: "The backup contains duplicate saved links.")
                }
            }
            let scope = state.recordScope
            let scopedDrafts = state.recordDrafts.filter { $0.scope == scope } + state.recordDraftAlternatives.filter { $0.scope == scope }
            guard scopedDrafts.count <= 200 else {
                throw MobileApplicationError(message: "This phone already keeps 200 unfinished edits. Existing drafts were kept.")
            }
            let scopedRecovered = state.recoveredOpportunityDrafts.filter { $0.scope == scope }
            guard scopedRecovered.count <= 200 else {
                throw MobileApplicationError(message: "This phone already keeps 200 unfinished edits. Existing drafts were kept.")
            }
            // One over-long unfinished link makes the importer reject the whole file. Write nothing.
            if let error = state.opportunityDraft.storageError ?? scopedRecovered.compactMap(\.draft.storageError).first {
                throw MobileApplicationError(message: error)
            }
            let backup = PhoneWorkspaceBackup(draft: state.activeDraft,
                records: state.applicationRecords.filter { $0.scope == scope },
                recordDrafts: scopedDrafts,
                submissionHolds: state.submissionHolds.filter { $0.scope == scope }, discoverySnapshot: discoverySnapshot,
                recoveredOpportunityDrafts: scopedRecovered.map(\.draft))
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let bytes = try encoder.encode(backup)
            guard bytes.count <= 64 * 1_024 * 1_024 else { throw MobileApplicationError(message: "This backup exceeds the supported 64 MiB size. Existing phone data is unchanged.") }
            let output = folder.appendingPathComponent("Career-Finder-Phone-Workspace-" + UUID().uuidString + ".json")
            #if os(iOS)
            try bytes.write(to: output, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try bytes.write(to: output, options: .atomic)
            #endif
            return output
        } catch { message = error.localizedDescription; return nil }
    }
    nonisolated static func readWorkspaceBackup(at url: URL) throws -> PhoneWorkspaceBackup {
        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
        let bytes = try file.read(upToCount: 64 * 1_024 * 1_024 + 1) ?? Data()
        guard bytes.count <= 64 * 1_024 * 1_024 else { throw MobileApplicationError(message: "This backup exceeds the 64 MiB import limit. Existing phone data is unchanged.") }
        let backup = try JSONDecoder().decode(PhoneWorkspaceBackup.self, from: bytes)
        guard backup.valid else { throw MobileApplicationError(message: "This file is damaged or uses an unsupported backup version. Existing phone data is unchanged.") }
        if let pdf = backup.draft.profile.resumeData {
            var verified = backup.draft.profile
            try verified.selectResume(pdf, filename: verified.resumeName)
            guard verified.resumeSHA256 == backup.draft.profile.resumeSHA256, verified.resumeSize == backup.draft.profile.resumeSize else {
                throw MobileApplicationError(message: "The backup's CV does not match its recorded fingerprint. Existing phone data is unchanged.")
            }
        }
        return backup
    }
    /// Keep this workspace's current opportunity text. Park a different incoming draft here and leave other workspaces alone.
    private func retainOpportunityDrafts(from backup: PhoneWorkspaceBackup, into next: inout PhoneApplicationState) throws {
        let scope = next.recordScope
        let incoming = backup.draft.opportunityDraft
        var current = next.opportunityDraft
        if !current.hasContent, incoming.hasContent, incoming.storageError == nil { current = incoming }
        var parked = next.recoveredOpportunityDrafts
        for draft in backup.recoveredOpportunityDrafts + (current.hasContent ? [incoming] : []) {
            guard draft.hasContent, draft.storageError == nil, draft != current else { continue }
            let recovered = PhoneRecoveredOpportunity(scope: scope, draft: draft)
            guard !parked.contains(recovered) else { continue }
            parked.append(recovered)
        }
        guard parked.count <= 200, parked.filter({ $0.scope == scope }).count <= 200 else {
            throw MobileApplicationError(message: "This phone already keeps 200 unfinished edits. Existing drafts were kept.")
        }
        next.opportunityDraft = current
        next.recoveredOpportunityDrafts = parked
    }
    /// The confirmation explicitly replaces the local profile, merges links/history and uploads nothing.
    @discardableResult
    func mergeBackup(_ backup: PhoneWorkspaceBackup, context: PhoneWorkspaceActionContext, replaceProfile: Bool = true) -> Bool {
        var backup = backup
        // A file without local CV provenance restores the chosen snapshot, including blank values.
        if replaceProfile, backup.draft.profile.cvFieldOwnership.sourceSHA256 == nil {
            for field in CVProfileField.allCases { backup.draft.profile.cvFieldOwnership.fields[field.rawValue] = .manual }
        }
        return mergeBackup(backup, context: context, replaceProfile: replaceProfile, unpairedSearchCV: nil)
    }
    private func mergeBackup(_ backup: PhoneWorkspaceBackup, context: PhoneWorkspaceActionContext, replaceProfile: Bool,
                             unpairedSearchCV: PhoneSearchCV?) -> Bool {
        guard actionMatches(context), backup.valid else {
            message = "The destination changed or the backup is not supported. Nothing was imported."; return false
        }
        guard activePlanIDs.isEmpty else {
            message = "Stop active applications before replacing this phone's profile with a backup. Existing data is unchanged."; return false
        }
        // Skipping a repeated identity would drop that row's title. Reject the file before any edit.
        var seenIncomingJobs = Set<String>()
        for job in backup.draft.jobs {
            let identity = MobileApplicationPolicy.jobIdentity(job["url"]?.string ?? "")
            guard seenIncomingJobs.insert(identity).inserted else {
                message = "The backup contains duplicate saved links."; return false
            }
        }
        do {
            var next = state, imported = backup.draft.profile
            if imported.resumeData == nil { imported.removeResume() }
            else { imported.resumeChanged = true; imported.resumeRemoved = false }
            if replaceProfile { next.retainDraft(imported, basedOn: next.latestServerRevision ?? next.profileRevision) }
            if next.searchCV == nil { next.searchCV = unpairedSearchCV }
            for job in backup.draft.jobs {
                let identity = MobileApplicationPolicy.jobIdentity(job["url"]?.string ?? "")
                if let existing = next.jobs.firstIndex(where: { MobileApplicationPolicy.jobIdentity($0["url"]?.string ?? "") == identity }) {
                    if next.jobs[existing][PhoneSavedPosting.key] == nil, let posting = PhoneSavedPosting(job: job) {
                        next.jobs[existing][PhoneSavedPosting.key] = posting.value
                    }
                    continue
                }
                var local = job.filter { ["url", "title", "company", "location", "country", "sourceName", "checkedAt",
                                          PhoneSavedPosting.key].contains($0.key) }
                local["id"] = .string("local-" + UUID().uuidString); local["localOnly"] = .bool(true); next.jobs.append(local)
            }
            // An already-loaded shortlist can take a profile or a repeated link. A new link past 200 is refused.
            guard next.jobs.count <= 200 || next.jobs.count <= state.jobs.count else {
                throw MobileApplicationError(message: "The merged shortlist exceeds 200 links. Nothing was replaced.")
            }
            try retainOpportunityDrafts(from: backup, into: &next)
            var importedIDs: [String: String] = [:]
            for original in backup.records {
                var record = original; record.scope = next.recordScope
                if let same = next.applicationRecords.first(where: { old in var comparable = old; comparable.id = record.id; return comparable == record }) {
                    importedIDs[original.id] = same.id; continue
                }
                if next.applicationRecords.contains(where: { $0.id == record.id }) { record.id = UUID().uuidString }
                importedIDs[original.id] = record.id; next.applicationRecords.append(record)
            }
            for original in backup.recordDrafts {
                var draft = original; draft.scope = next.recordScope
                if let id = draft.recordID, let replacement = importedIDs[id] { draft.recordID = replacement }
                retainDistinctDraft(draft, into: &next)
            }
            guard next.recordDrafts.count + next.recordDraftAlternatives.count <= 200 else {
                throw MobileApplicationError(message: "This phone already keeps 200 unfinished edits. Existing drafts were kept.")
            }
            // Restore only restrictive Stop intent; importing can never authorize dispatch.
            if !next.recordScope.isLocal && backup.draft.scope == next.recordScope {
                for hold in backup.submissionHolds { next.holdSubmissions([hold.planID]) }
            }
            if next == state {
                message = "Phone data imported. Review the profile before saving online. Saved links and record history were merged; no application was approved or sent."
                return true
            }
            guard !containsHistoricalProfileText(next.profile), !next.jobs.contains(where: { $0["_careerHistoricalText"]?.bool == true }) else {
                throw MobileApplicationError(message: "This file contains older text that needs repair, but its original records are missing. Keep the complete recovery archive or repair the affected details before importing.")
            }
            try persist(next); plan = nil; selected = []; answers = [:]; mergeJobs()
            contentGeneration = UUID(); refreshTicket = nil
            message = "Phone data imported. Review the profile before saving online. Saved links and record history were merged; no application was approved or sent."
            return true
        } catch { message = error.localizedDescription; return false }
    }
    @discardableResult
    func clearWorkspaceOnPhone(context: PhoneWorkspaceActionContext) -> Bool {
        guard actionMatches(context) else { message = "The workspace changed. Review the clear action again."; return false }
        do {
            var next = state
            // Retain every Stop hold, including active service plans, across a deliberate local clear.
            if !next.recordScope.isLocal { next.holdSubmissions(activePlanIDs) }
            next.profile = PhoneApplicationProfile(); next.searchCV = nil; next.profileNeedsSync = false; next.profileRevision = nil
            next.latestServerRevision = nil; next.latestServerProfile = nil; next.jobs = []; next.opportunityDraft = PhoneOpportunityDraft()
            next.applicationRecords.removeAll { $0.scope == context.scope }
            next.recordDrafts.removeAll { $0.scope == context.scope }
            next.recordDraftAlternatives.removeAll { $0.scope == context.scope }
            next.recoveredOpportunityDrafts.removeAll { $0.scope == context.scope }
            next.workspaceDrafts.removeAll { $0.scope == context.scope }
            next.reviewAnswerDrafts.removeAll { $0.scope == context.scope }
            let account = state.tokenAccount, retired = client
            next.connectionEnabled = false; next.credentialAccount = account.isEmpty ? nil : account
            next.savedApplicationHistory = nil
            try persist(next)
            client = nil; connected = false; rotateConnection(); clearRemoteViews()
            let cleared = context.scope
            parkedDraftConnections = parkedDraftConnections.reduce(into: [:]) { result, entry in
                var scopes = entry.value
                scopes.remove(cleared)
                if !scopes.isEmpty { result[entry.key] = scopes }
            }
            retainedDraftConnection = sessionGeneration
            do { try credentials.remove(account: account) }
            catch {
                message = "Phone data cleared and reconnect disabled. Secure token removal needs another attempt: " + error.localizedDescription
                retired?.invalidate()
                return true
            }
            next.credentialAccount = nil
            do { try persist(next) }
            catch {
                if let retired { retireRemotely(retired, reportWhenDisconnected: false) }
                message = "Phone data cleared and reconnect disabled. The saved token was removed, but the phone file could not finish cleanup. Retry disconnect in connection setup."
                return true
            }
            if let retired { retireRemotely(retired, reportWhenDisconnected: false) }
            message = "This workspace's private phone data was cleared and its phone connection disabled. Other workspaces, exported files and employer/cloud records are unchanged. Stop holds were retained."
            return true
        } catch { message = error.localizedDescription; return false }
    }
    func exportReceipts() async -> URL? {
        guard let client, let operation = beginOperation() else { return nil }
        defer { finishOperation(operation) }
        let generation = sessionGeneration
        do {
            let value = try await client.response("receipts")
            guard generation == sessionGeneration else { return nil }
            if let document = value.document, document.needsRecovery, let metadata = document.metadata {
                let reference = PhoneRecoveryReference(origin: client.origin.absoluteString, metadata: metadata)
                try PhoneRecoveryStorage.retain(reference, file: document.file, in: folder); reloadHistoricalEvidence()
                return try PhoneRecoveryStorage.export(reference, in: folder)
            }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let output = folder.appendingPathComponent("Career-Finder-Application-Receipts.json")
            #if os(iOS)
            try encoder.encode(value.value).write(to: output, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try encoder.encode(value.value).write(to: output, options: [.atomic])
            #endif
            return output
        } catch { acceptError(error, generation: generation); return nil }
    }
}

extension NativeApplicationsStore {
    func saveDiscoveredOpportunity(_ job: DiscoveryJob) async -> Bool {
        let posting = PhoneSavedPosting.capturing(excerpt: job.summary, sourceName: job.sourceName,
                                                  checkedAt: job.checkedAt, url: job.url)
        return await addJob(url: job.url, title: job.title, company: job.company,
                            location: job.location, country: job.country ?? "",
                            sourceName: job.sourceName, checkedAt: job.checkedAt, posting: posting,
                            allowUnknownHeadcountEmployer: job.provider == "headcount" && job.company.isEmpty)
    }
}
#endif
