import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif
#if os(iOS)
import AppIntents
import SwiftUI
import UIKit
#endif

/// Host-testable classification of a local notification. The request identifier
/// is kept whole. Notification title and body are never stored.
enum CareerNotificationActions {
    static let defaultTap = "com.apple.UNNotificationDefaultActionIdentifier"
    static let dismiss = "com.apple.UNNotificationDismissActionIdentifier"
    /// Explicit Open control. A body tap keeps the system default identifier.
    static let open = "career.notification.open"
    static let category = "career.notification"
}

enum CareerNotificationSignal: String, Equatable {
    case cardTap, openAction, foreground, dismissed, ignored
}

struct CareerNotificationDiagnostic: Equatable {
    var signal: CareerNotificationSignal
    var identifier: String
    /// Set only when the user chose to open. Foreground delivery does not navigate.
    var routeIdentifier: String?
}

enum CareerNotificationDiagnostics {
    static func foreground(identifier: String) -> CareerNotificationDiagnostic {
        CareerNotificationDiagnostic(signal: .foreground, identifier: identifier, routeIdentifier: nil)
    }

    static func response(actionIdentifier: String, requestIdentifier: String) -> CareerNotificationDiagnostic {
        let signal: CareerNotificationSignal
        switch actionIdentifier {
        case CareerNotificationActions.defaultTap: signal = .cardTap
        case CareerNotificationActions.open: signal = .openAction
        case CareerNotificationActions.dismiss: signal = .dismissed
        default: signal = .ignored
        }
        let routes = (signal == .cardTap || signal == .openAction) && !requestIdentifier.isEmpty
        return CareerNotificationDiagnostic(signal: signal, identifier: requestIdentifier,
            routeIdentifier: routes ? requestIdentifier : nil)
    }
}

#if canImport(UserNotifications)
/// Build the same system category and content on iOS and in the Mac host check.
enum CareerNotificationPresentation {
    static func category(openTitle: String) -> UNNotificationCategory {
        let open = UNNotificationAction(identifier: CareerNotificationActions.open,
            title: openTitle, options: [.foreground])
        return UNNotificationCategory(identifier: CareerNotificationActions.category,
            actions: [open], intentIdentifiers: [], options: [])
    }

    static func content(title: String, body: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = CareerNotificationActions.category
        return content
    }
}
#endif

#if os(iOS)
@MainActor
final class CareerNotificationRoutes: ObservableObject {
    static let shared = CareerNotificationRoutes()
    @Published var identifier: String?
    private(set) var lastDiagnostic: CareerNotificationDiagnostic?

    func record(_ diagnostic: CareerNotificationDiagnostic) {
        lastDiagnostic = diagnostic
        if let route = diagnostic.routeIdentifier { identifier = route }
    }
}

enum CareerNotificationCategories {
    @MainActor static func install(locale: Locale) {
        let category = CareerNotificationPresentation.category(openTitle: NativeCopy(locale: locale)("Open"))
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    @MainActor static func installForCurrentLanguage() {
        let stored = UserDefaults.standard.string(forKey: NativeLanguage.storageKey) ?? NativeLanguage.system.rawValue
        install(locale: (NativeLanguage(rawValue: stored) ?? .system).locale)
    }
}

final class CareerNotificationAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    // Register before launch callbacks so a killed app can receive the response.
    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    func application(_ application: UIApplication, willFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        #if DEBUG
        assert(CareerNotificationActions.defaultTap == UNNotificationDefaultActionIdentifier)
        assert(CareerNotificationActions.dismiss == UNNotificationDismissActionIdentifier)
        #endif
        Task { @MainActor in CareerNotificationCategories.installForCurrentLanguage() }
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let action = response.actionIdentifier
        let normalized = action == UNNotificationDefaultActionIdentifier ? CareerNotificationActions.defaultTap
            : action == UNNotificationDismissActionIdentifier ? CareerNotificationActions.dismiss : action
        let decision = CareerNotificationDiagnostics.response(actionIdentifier: normalized,
            requestIdentifier: response.notification.request.identifier)
        await MainActor.run { CareerNotificationRoutes.shared.record(decision) }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let decision = CareerNotificationDiagnostics.foreground(identifier: notification.request.identifier)
        await MainActor.run { CareerNotificationRoutes.shared.record(decision) }
        return [.banner, .list, .sound]
    }
}

#endif

struct FollowUpSchedule: Equatable {
    let enabled: Bool
    let days: [String]
    let locale: Locale
    static let prefix = "career.followup."
    static func obsoleteDelivered(_ identifiers: [String], schedule: FollowUpSchedule, allowed: Bool) -> [String] {
        // Delivered reminders can outlive their scheduled time. Keep every active
        // day, including overdue and shared days, while a local/current-scope job owns it.
        let retained: Set<String> = schedule.enabled && allowed
            ? Set(schedule.days.filter(PhoneRecordDay.valid).map { prefix + $0 }) : []
        return identifiers.filter { $0.hasPrefix(prefix) && !retained.contains($0) }
    }
    static func upcoming(_ days: [String], now: Date, zone: TimeZone, limit: Int) -> [(id: String, time: DateComponents)] {
        let calendar = PhoneRecordDay.calendar(zone: zone)
        return Set(days).sorted().compactMap { day -> (String, DateComponents)? in
            guard let date = PhoneRecordDay.date(day, zone: zone) else { return nil }
            var time = calendar.dateComponents([.year, .month, .day], from: date)
            time.hour = 9
            time.minute = 0
            guard let fire = calendar.date(from: time), fire > now else { return nil }
            // Use the Gregorian civil date in the device's current time zone when it fires.
            var floatingCalendar = Calendar(identifier: .gregorian)
            floatingCalendar.timeZone = .autoupdatingCurrent
            time.calendar = floatingCalendar
            return (prefix + day, time)
        }.prefix(max(0, limit)).map { $0 }
    }
    /// Leave ten slots for saved-search alerts, and never take more than the remaining system slots or 50.
    static func notificationCapacity(otherCount: Int, searchCount: Int) -> Int {
        min(50, 64 - otherCount - max(10, searchCount))
    }
    /// A future follow-up left unqueued because the center has less room than the 50-date cap.
    /// Callers pass at most 50 future days, so the product cap itself is not a failure.
    static func reportsCapacityFailure(capacity: Int, futureCount: Int) -> Bool {
        futureCount > max(0, capacity)
    }
}

enum CareerNotificationRoute: Equatable {
    case watchedSearch, savedFollowUp, waitingForWatch, none

    static let searchPrefix = "career.search."

    static func matchesWatchedSearch(_ identifier: String, watchID: UUID) -> Bool {
        let prefix = searchPrefix + watchID.uuidString + "."
        guard identifier.hasPrefix(prefix) else { return false }
        let timestamp = identifier.utf8.dropFirst(prefix.utf8.count)
        return !timestamp.isEmpty && timestamp.allSatisfy { (48...57).contains($0) }
    }

    static func destination(for identifier: String, activeWatchID: UUID?, watchFileCanRestore: Bool = false) -> Self {
        if identifier.hasPrefix(FollowUpSchedule.prefix) { return .savedFollowUp }
        if let activeWatchID, matchesWatchedSearch(identifier, watchID: activeWatchID) { return .watchedSearch }
        if activeWatchID == nil, watchFileCanRestore, identifier.hasPrefix(searchPrefix) {
            let parts = identifier.dropFirst(searchPrefix.count).split(separator: ".", omittingEmptySubsequences: false)
            if parts.count == 2, let watchID = UUID(uuidString: String(parts[0])),
               matchesWatchedSearch(identifier, watchID: watchID) { return .waitingForWatch }
        }
        return .none
    }
}

#if os(iOS)
@MainActor
final class FollowUpReminders: ObservableObject {
    static let shared = FollowUpReminders()
    @Published private(set) var permissionRevision = 0
    @Published private(set) var denied = false
    @Published private(set) var schedulingFailed = false
    private let center = UNUserNotificationCenter.current()
    private var next: FollowUpSchedule?
    private var worker: Task<Void, Never>?

    static var storageKey: String { NativeAppearance.storageKey + ".followUpReminders" }

    func requestPermission() async -> Bool {
        let allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) == true
        denied = (await center.notificationSettings()).authorizationStatus == .denied
        permissionRevision += 1
        return allowed
    }

    // Only one writer touches this prefix. Edits or opt-outs that arrive during an await run next.
    @discardableResult func update(_ schedule: FollowUpSchedule) -> Task<Void, Never> {
        next = schedule
        if let worker { return worker }
        let task = Task {
            while let schedule = next {
                next = nil
                await reconcile(schedule)
            }
            worker = nil
        }
        worker = task
        return task
    }

    private func reconcile(_ schedule: FollowUpSchedule) async {
        let status = (await center.notificationSettings()).authorizationStatus
        denied = status == .denied
        let allowed = [.authorized, .provisional, .ephemeral].contains(status)
        let pending = await center.pendingNotificationRequests()
        let ours = pending.filter { $0.identifier.hasPrefix(FollowUpSchedule.prefix) }
        // Reserve ten slots for matching-job alerts even when they have no queued requests.
        let otherCount = pending.filter { !$0.identifier.hasPrefix(FollowUpSchedule.prefix) && !$0.identifier.hasPrefix("career.search.") }.count
        let searchCount = pending.count - ours.count - otherCount
        let capacity = FollowUpSchedule.notificationCapacity(otherCount: otherCount, searchCount: searchCount)
        let future = schedule.enabled && allowed
            ? FollowUpSchedule.upcoming(schedule.days, now: Date(), zone: .current, limit: 50) : []
        let desired = Array(future.prefix(max(0, capacity)))
        let identifiers = Set(desired.map(\.id))
        let obsolete = ours.map(\.identifier).filter { !identifiers.contains($0) }
        center.removePendingNotificationRequests(withIdentifiers: obsolete)
        let delivered = await center.deliveredNotifications()
        // A workspace/toggle change during the await belongs to the next pass.
        guard next == nil else { return }
        let stale = FollowUpSchedule.obsoleteDelivered(delivered.map(\.request.identifier), schedule: schedule, allowed: allowed)
        if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }
        let copy = NativeCopy(locale: schedule.locale)
        CareerNotificationCategories.install(locale: schedule.locale)
        let content = CareerNotificationPresentation.content(title: copy("Job follow-up"),
            body: copy("Open your saved follow-ups for today."))
        var failed = false
        for (id, time) in desired {
            if let existing = ours.first(where: { $0.identifier == id }),
               existing.content.title == content.title, existing.content.body == content.body,
               existing.content.categoryIdentifier == content.categoryIdentifier,
               let trigger = existing.trigger as? UNCalendarNotificationTrigger,
               trigger.nextTriggerDate() == UNCalendarNotificationTrigger(dateMatching: time, repeats: false).nextTriggerDate() { continue }
            do {
                try await center.add(UNNotificationRequest(identifier: id, content: content,
                    trigger: UNCalendarNotificationTrigger(dateMatching: time, repeats: false)))
            } catch { failed = true }
        }
        schedulingFailed = failed || FollowUpSchedule.reportsCapacityFailure(capacity: capacity, futureCount: future.count)
    }
}
private extension NativeCopy {
    @MainActor static var followUpIntentCopy: NativeCopy {
        let saved = UserDefaults.standard.string(forKey: NativeLanguage.storageKey) ?? ""
        return NativeCopy(locale: (NativeLanguage(rawValue: saved) ?? .system).locale)
    }
}

struct CountDueFollowUpsIntent: AppIntent {
    static var title: LocalizedStringResource = "Count due job follow-ups"

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let copy = NativeCopy.followUpIntentCopy
        guard let count = CareerAppEnvironment.applications.dueFollowUpCount(on: PhoneRecordDay.string(Date())) else {
            throw MobileApplicationError(message: copy("Your saved follow-ups could not be read. Open Career Finder and try again."))
        }
        let reply = copy.format("Saved jobs due for follow-up today or earlier: {0}.", [count.formatted(.number.locale(copy.locale))])
        return .result(value: count, dialog: "\(reply)")
    }
}

struct EnableFollowUpRemindersIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn on job follow-up reminders"
    static var openAppWhenRun: Bool { true }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let copy = NativeCopy.followUpIntentCopy
        let store = CareerAppEnvironment.applications
        guard store.dueFollowUpCount(on: PhoneRecordDay.string(Date())) != nil else {
            throw MobileApplicationError(message: copy("Your saved follow-ups could not be read. Open Career Finder and try again."))
        }
        let reminders = FollowUpReminders.shared
        let defaults = UserDefaults.standard
        let key = FollowUpReminders.storageKey
        defaults.set(true, forKey: key)
        guard await reminders.requestPermission() else {
            throw MobileApplicationError(message: copy("Allow Career Finder notifications in iPhone Settings to receive follow-up reminders."))
        }
        guard defaults.bool(forKey: key) else { return .result(value: false, dialog: "\(copy("Follow-up reminders are off."))") }
        await reminders.update(FollowUpSchedule(enabled: true, days: store.activeFollowUpDays, locale: copy.locale)).value
        guard defaults.bool(forKey: key) else { return .result(value: false, dialog: "\(copy("Follow-up reminders are off."))") }
        guard !reminders.schedulingFailed, !reminders.denied else {
            throw MobileApplicationError(message: copy("Some follow-up reminders could not be scheduled. Check notification settings in Career Finder."))
        }
        return .result(value: true, dialog: "\(copy("Follow-up reminders are on for upcoming dates at 9 AM local time."))")
    }
}
#endif
