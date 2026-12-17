import Foundation
#if os(iOS)
import AppIntents
import Combine
#endif

@MainActor
enum CareerShortcutApplicationReview {
    struct Review: Equatable {
        let workspace: PhoneWorkspaceActionContext
        let id: String
        let digest: String
        let count: Int

        fileprivate init?(_ summary: ApplicationReviewSummary, workspace: PhoneWorkspaceActionContext) {
            guard let digest = summary.value["digest"]?.string, !digest.isEmpty, !summary.items.isEmpty,
                  summary.value["approvedAt"]?.string == nil else { return nil }
            self.workspace = workspace
            id = summary.id
            self.digest = digest
            count = summary.items.count
        }

        @MainActor
        func open(in store: NativeApplicationsStore) -> Bool {
            guard store.workspaceActionContext == workspace, store.hasFreshWorkspace,
                  let matching = store.availableReviews.first(where: {
                      $0.id == id && $0.value["digest"]?.string == digest && $0.value["approvedAt"]?.string == nil
                  }) else { return false }
            return store.resumeReview(matching.value)
        }
    }

    struct Selection {
        let workspace: PhoneWorkspaceActionContext
        let selectionRevision: UUID
        let profile: PhoneApplicationProfile
        let profileRevision: Int?
        let answers: [String: [String: ApplicationValue]]
        let jobs: [[String: ApplicationValue]]
        let manualAppliedURLs: Set<String>
        let selected: Set<String>

        @MainActor
        private static func selectedJobs(_ store: NativeApplicationsStore) -> [[String: ApplicationValue]] {
            store.jobs.filter { store.selected.contains($0["id"]?.string ?? "") }
        }

        @MainActor
        fileprivate init?(_ store: NativeApplicationsStore, manualAppliedURLs: Set<String>) {
            let jobs = Self.selectedJobs(store)
            let ids = Set(jobs.compactMap { $0["id"]?.string })
            guard (1...20).contains(jobs.count), jobs.count == ids.count, ids == store.selected,
                  jobs.allSatisfy({ job in
                      job["localOnly"]?.bool != true && job["_careerHistoricalText"]?.bool != true &&
                      MobileApplicationPolicy.jobURL(job["url"]?.string ?? "") != nil
                  }) else { return nil }
            workspace = store.workspaceActionContext
            selectionRevision = store.selectionRevision
            profile = store.profile
            profileRevision = store.revision
            answers = store.answers
            self.jobs = jobs
            self.manualAppliedURLs = manualAppliedURLs
            selected = ids
        }

        @MainActor
        fileprivate func isCurrent(_ store: NativeApplicationsStore, manualAppliedURLs: Set<String>) -> Bool {
            !Task.isCancelled && store.workspaceActionContext == workspace && store.selectionRevision == selectionRevision
                && store.selected == selected && store.profile == profile && store.revision == profileRevision
                && !store.profileNeedsSync && !store.profileEditing
                && Self.selectedJobs(store) == jobs && manualAppliedURLs == self.manualAppliedURLs
        }
    }

    enum Preflight {
        case issue(String)
        case existing(Review)
        case confirm(Selection)
    }

    static func preflight(in store: NativeApplicationsStore, manualAppliedURLs: Set<String>) -> Preflight {
        if store.jobs.isEmpty && store.recoverablePlans.isEmpty { return .issue("No saved jobs yet") }
        guard store.hasFreshWorkspace else { return .issue("Open Apply and refresh the connected workspace first.") }
        guard !store.busy, !store.reconciliationRequired, !store.recoveryIntegrityFailed,
              store.activePlanIDs.isEmpty, !store.approvalResultUnconfirmed else {
            return .issue("Open Apply to check the current application activity before preparing a review.")
        }
        if !store.recoverablePlans.isEmpty || store.plan != nil {
            if store.availableReviews.count == 1, let current = store.availableReviews.first,
               !store.profileEditing, !store.profileNeedsSync, !store.heldPlanIDs.contains(current.id),
               ApplicationReviewPolicy.current(current.value, revision: store.revision),
               ApplicationReviewPolicy.linkedInMatchesProfile(current.value, link: store.profile.linkedin),
               store.selected.isEmpty || store.selected == Set(current.items.compactMap { $0["jobId"]?.string }),
               let review = Review(current, workspace: store.workspaceActionContext) {
                return .existing(review)
            }
            return .issue("Choose an existing review in Apply before preparing another one.")
        }
        guard !store.selected.isEmpty else { return .issue("Select the opportunities you want to review.") }
        guard !store.profileNeedsSync, !store.profileEditing else {
            return .issue("Save or close your profile draft before preparing applications.")
        }
        guard store.profileReadiness.ready else { return .issue(store.profileReadiness.nextAction) }
        guard let selection = Selection(store, manualAppliedURLs: manualAppliedURLs) else {
            return .issue("Check your selected opportunities in Apply before preparing a review.")
        }
        return .confirm(selection)
    }

    static func prepare(_ selection: Selection, in store: NativeApplicationsStore,
                        manualAppliedURLs: @escaping @MainActor () -> Set<String>) async -> Review? {
        guard selection.isCurrent(store, manualAppliedURLs: manualAppliedURLs()),
              store.answers == selection.answers,
              case .confirm = preflight(in: store, manualAppliedURLs: manualAppliedURLs()) else { return nil }
        let stillCurrent: @MainActor () -> Bool = { [weak store] in
            guard let store else { return false }
            return selection.isCurrent(store, manualAppliedURLs: manualAppliedURLs())
        }
        await store.prepare(manualAppliedURLs: selection.manualAppliedURLs, searchStillCurrent: stillCurrent)
        guard stillCurrent(), let value = store.plan,
              let summary = ApplicationReviewSummary(value),
              Set(summary.items.compactMap { $0["jobId"]?.string }) == selection.selected,
              let review = Review(summary, workspace: store.workspaceActionContext) else { return nil }
        return review
    }
}

extension NativeCareerStore {
    @MainActor var manualAppliedApplicationURLs: Set<String> {
        Set(workspace.snapshots.values.filter { job in
            ["Applied", "Interviewing", "Offer received"].contains(workspace.statuses[job.id] ?? "")
        }.map(\.url))
    }
}

#if os(iOS)
@MainActor
final class CareerApplicationReviewRoutes: ObservableObject {
    struct Request: Identifiable {
        let id = UUID()
        let review: CareerShortcutApplicationReview.Review?
    }

    static let shared = CareerApplicationReviewRoutes()
    @Published private(set) var request: Request?

    func open(_ review: CareerShortcutApplicationReview.Review? = nil) { request = Request(review: review) }

    func take(_ id: UUID) -> Request? {
        guard let current = request, current.id == id else { return nil }
        request = nil
        return current
    }
}

struct ReviewSelectedApplicationsIntent: AppIntent {
    static let title: LocalizedStringResource = "Prepare selected applications"
    static let description = IntentDescription("Prepare the selected opportunities for review in Career Finder.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let store = CareerAppEnvironment.applications
        let career = CareerAppEnvironment.career
        let language = NativeLanguage(rawValue: UserDefaults.standard.string(forKey: NativeLanguage.storageKey) ?? "system") ?? .system
        let copy = NativeCopy(locale: language.locale)
        let routes = CareerApplicationReviewRoutes.shared
        func result(_ count: Int, _ message: String) -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
            .result(value: count, dialog: IntentDialog(stringLiteral: message))
        }
        func countText(_ count: Int) -> String {
            CurrentSearchApplicationPolicy.countText(count, locale: copy.locale)
        }

        switch CareerShortcutApplicationReview.preflight(in: store, manualAppliedURLs: career.manualAppliedApplicationURLs) {
        case .issue(let message):
            routes.open()
            throw CareerIntentLocalizedFailure(message: copy(message), locale: copy.locale)
        case .existing(let review):
            routes.open(review)
            return result(review.count, copy.format("Open the existing review for {0} selected applications.", [countText(review.count)]))
        case .confirm(let selection):
            let prompt = copy.format("Prepare {0} selected applications using your connected application service? You can choose what to approve in Career Finder.", [countText(selection.selected.count)])
            if #available(iOS 18.0, *) {
                try await requestConfirmation(dialog: IntentDialog(stringLiteral: prompt))
            } else {
                routes.open()
                throw CareerIntentLocalizedFailure(
                    message: copy("Open Apply to confirm and prepare your selected applications."), locale: copy.locale)
            }
            guard let review = await CareerShortcutApplicationReview.prepare(selection, in: store,
                manualAppliedURLs: { career.manualAppliedApplicationURLs }) else {
                routes.open()
                throw CareerIntentLocalizedFailure(
                    message: copy("The review could not be prepared. Check your selection and connection in Apply."), locale: copy.locale)
            }
            routes.open(review)
            return result(review.count, copy.format("Review prepared for {0} selected applications. Open Career Finder to confirm any submissions.", [countText(review.count)]))
        }
    }
}
#endif
