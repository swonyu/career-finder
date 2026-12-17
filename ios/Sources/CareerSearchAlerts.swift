#if os(iOS)
import BackgroundTasks
import Combine
import CryptoKit
import Foundation
import UIKit
import UserNotifications

enum SearchAlertSchedule {
    static let identifier = "org.example.careerfinder.search-refresh"
    static let notificationPrefix = CareerNotificationRoute.searchPrefix
    static let interval: TimeInterval = 6 * 60 * 60
    static let failedRetry: TimeInterval = 60 * 60
    // Mirrors hosted discovery's ten-minute board-cache freshness window.
    static let maximumSourceAge: TimeInterval = 10 * 60
    static let maximumPending = 10
    static let maximumSavedAlerts = 10
    static let maximumSavedRoles = DiscoveryPolicy.maximumStoredJobs
    static let maximumWatchBytes = 12 * 1_024 * 1_024
    static let maximumWatches = 4

    static func notificationID(watchID: UUID, checkedAt: Date) -> String {
        notificationPrefix + watchID.uuidString + "."
            + String(format: "%013lld", Int64(checkedAt.timeIntervalSince1970 * 1_000))
    }

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let work = Task { @MainActor in
                let success = await CareerSearchAlerts.shared.checkIfDue()
                refresh.setTaskCompleted(success: success)
                CareerSearchAlerts.shared.scheduleBackgroundRefresh()
            }
            refresh.expirationHandler = { work.cancel() }
        }
    }

    static func cancel() { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
}

enum SearchAlertPermission: Equatable { case unknown, allowed, denied }

@MainActor
protocol SearchAlertNotificationDelivering: AnyObject {
    func permission() async -> SearchAlertPermission
    func requestPermission() async -> SearchAlertPermission
    func pendingIDs() async -> [String]
    func deliveredIDs() async -> [String]
    func removePending(_ ids: [String])
    func removeDelivered(_ ids: [String])
    func post(id: String, title: String, body: String) async throws
}

@MainActor
private final class SystemSearchAlertDelivery: SearchAlertNotificationDelivering {
    private let center = UNUserNotificationCenter.current()

    func permission() async -> SearchAlertPermission {
        let settings = await withCheckedContinuation { continuation in
            center.getNotificationSettings { continuation.resume(returning: $0) }
        }
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return .allowed
        case .denied: return .denied
        case .notDetermined: return .unknown
        @unknown default: return .denied
        }
    }
    func requestPermission() async -> SearchAlertPermission {
        _ = await withCheckedContinuation { continuation in
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
        return await permission()
    }
    func pendingIDs() async -> [String] {
        await withCheckedContinuation { continuation in
            center.getPendingNotificationRequests { continuation.resume(returning: $0.map(\.identifier)) }
        }
    }
    func deliveredIDs() async -> [String] {
        await withCheckedContinuation { continuation in
            center.getDeliveredNotifications { continuation.resume(returning: $0.map { $0.request.identifier }) }
        }
    }
    func removePending(_ ids: [String]) { center.removePendingNotificationRequests(withIdentifiers: ids) }
    func removeDelivered(_ ids: [String]) { center.removeDeliveredNotifications(withIdentifiers: ids) }
    func post(id: String, title: String, body: String) async throws {
        CareerNotificationCategories.installForCurrentLanguage()
        let content = CareerNotificationPresentation.content(title: title, body: body)
        try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}

#if DEBUG
/// A UUID-scoped, offline notification sink for UI acceptance. It never calls iOS notification APIs.
@MainActor
private final class AcceptanceSearchAlertDelivery: SearchAlertNotificationDelivering {
    private struct Event: Codable { let kind: String; let id: String; let title: String; let body: String }
    private let file: URL
    private let failedOnceFile: URL
    private let acceptedThenFailedFile: URL
    init(root: URL) {
        file = root.appendingPathComponent("search-alert-notifications.json")
        failedOnceFile = root.appendingPathComponent("search-alert-failed-once")
        acceptedThenFailedFile = root.appendingPathComponent("search-alert-accepted-then-failed-once")
    }
    func permission() async -> SearchAlertPermission {
        ProcessInfo.processInfo.environment["CAREER_UI_SEARCH_ALERT_PERMISSION"] == "denied" ? .denied : .allowed
    }
    func requestPermission() async -> SearchAlertPermission { await permission() }
    func pendingIDs() async -> [String] { [] }
    func deliveredIDs() async -> [String] {
        let events = (try? recordedEvents()) ?? []
        var delivered = Set<String>()
        for event in events {
            if event.kind == "post" { delivered.insert(event.id) }
            if event.kind == "removeDelivered" { delivered.remove(event.id) }
        }
        return Array(delivered)
    }
    func removePending(_ ids: [String]) { for id in ids { try? record(Event(kind: "removePending", id: id, title: "", body: "")) } }
    func removeDelivered(_ ids: [String]) { for id in ids { try? record(Event(kind: "removeDelivered", id: id, title: "", body: "")) } }
    func post(id: String, title: String, body: String) async throws {
        if ProcessInfo.processInfo.environment["CAREER_UI_SEARCH_ALERT_FAIL_ONCE"] == "1",
           !FileManager.default.fileExists(atPath: failedOnceFile.path) {
            try FileManager.default.createDirectory(at: failedOnceFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: failedOnceFile, options: .atomic)
            throw CocoaError(.fileWriteUnknown)
        }
        if ProcessInfo.processInfo.environment["CAREER_UI_SEARCH_ALERT_ACCEPT_THEN_FAIL_ONCE"] == "1",
           !FileManager.default.fileExists(atPath: acceptedThenFailedFile.path) {
            try record(Event(kind: "post", id: id, title: title, body: body))
            try Data().write(to: acceptedThenFailedFile, options: .atomic)
            throw CocoaError(.fileWriteUnknown)
        }
        try record(Event(kind: "post", id: id, title: title, body: body))
    }
    private func recordedEvents() throws -> [Event] {
        if FileManager.default.fileExists(atPath: file.path) {
            let bytes = try Data(contentsOf: file)
            guard bytes.count < 64 * 1_024 else { throw CocoaError(.coderInvalidValue) }
            return try JSONDecoder().decode([Event].self, from: bytes)
        }
        return []
    }
    private func record(_ event: Event) throws {
        var events = try recordedEvents()
        guard events.count < 64 else { throw CocoaError(.coderInvalidValue) }
        events.append(event)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(events).write(to: file, options: .atomic)
    }
}

/// A partial board that includes a new-looking role. It must not advance the
/// watch baseline or produce a notification in the isolated UI journey.
@MainActor
private final class AcceptanceSearchAlertPartialService: CareerDiscoveryServing {
    private let source = DiscoverySource(id: "lever:global:synthetic-harbor-research",
        name: "Synthetic Harbor Research Studio", provider: "lever", region: "global",
        board: "synthetic-harbor-research", boardUrl: "https://jobs.lever.co/synthetic-harbor-research")
    func catalog() async throws -> DiscoveryCatalog {
        DiscoveryCatalog(ok: true, version: 1, defaultSources: [source.id], sources: [source],
            limits: DiscoveryLimits(maxSources: 4, pageSize: 50, maxJobsPerSource: 500), notice: "Offline synthetic partial-board fixture.")
    }
    func search(_ query: DiscoveryQuery, cursor: String?) async throws -> DiscoveryPage {
        guard cursor == nil, query.sources == [source.id] else { throw SearchAlertCheckFailure.incomplete }
        let checked = "2026-11-21T18:00:00.000Z"
        let jobs = [102, 103].map { number in
            let posting = "10000000-0000-4000-8000-" + String(format: "%012d", number)
            return DiscoveryJob(id: source.id + ":" + posting, sourceId: source.id, sourceName: source.name,
                provider: "lever", title: number == 102 ? "Service Designer" : "Senior Service Designer",
                company: source.name, url: source.boardUrl + "/" + posting, location: "Remote",
                country: "GB", remote: true, summary: "Synthetic partial-board observation only.",
                publishedAt: nil, updatedAt: nil, checkedAt: checked, stale: false)
        }
        return DiscoveryPage(ok: true, version: 1, generatedAt: checked, status: "partial", jobs: jobs,
            sources: [DiscoverySourceStatus(id: source.id, name: source.name, provider: source.provider,
                boardUrl: source.boardUrl, status: "fresh", checkedAt: checked, availableCount: 3,
                matchedCount: 2, limited: true, error: nil)], nextCursor: nil, totalMatches: 2,
            limited: true, notice: "Offline synthetic partial-board fixture.")
    }
}

@MainActor
private final class AcceptanceSearchAlertDelayedService: CareerDiscoveryServing {
    private let base: any CareerDiscoveryServing
    init(base: any CareerDiscoveryServing) { self.base = base }
    func catalog() async throws -> DiscoveryCatalog { try await base.catalog() }
    func search(_ query: DiscoveryQuery, cursor: String?) async throws -> DiscoveryPage {
        try await Task.sleep(nanoseconds: 500_000_000)
        return try await base.search(query, cursor: cursor)
    }
}

private func searchAlertFixtureJob(_ job: DiscoveryJob, checkedAt: String, stale: Bool? = nil) -> DiscoveryJob {
    DiscoveryJob(id: job.id, sourceId: job.sourceId, sourceName: job.sourceName, provider: job.provider,
        title: job.title, company: job.company, url: job.url, location: job.location,
        country: job.country, remote: job.remote, summary: job.summary, publishedAt: job.publishedAt,
        updatedAt: job.updatedAt, checkedAt: checkedAt, stale: stale ?? job.stale,
        autoApplySupported: job.autoApplySupported, publishedPay: job.publishedPay)
}

/// A cached snapshot only one minute older than the saved server watermark.
/// Its server-reported age is valid, so the rollback guard must preserve the baseline.
@MainActor
private final class AcceptanceSearchAlertStaleCachedService: CareerDiscoveryServing {
    private let base: any CareerDiscoveryServing
    init(base: any CareerDiscoveryServing) { self.base = base }
    func catalog() async throws -> DiscoveryCatalog { try await base.catalog() }
    func search(_ query: DiscoveryQuery, cursor: String?) async throws -> DiscoveryPage {
        let page = try await base.search(query, cursor: cursor)
        let checked = "2026-11-21T17:59:00.000Z"
        let sources = page.sources.map { source in
            DiscoverySourceStatus(id: source.id, name: source.name, provider: source.provider,
                boardUrl: source.boardUrl, status: "cached", checkedAt: checked,
                availableCount: source.availableCount, matchedCount: source.matchedCount,
                limited: source.limited, error: source.error)
        }
        let jobs = page.jobs.map { searchAlertFixtureJob($0, checkedAt: checked) }
        return DiscoveryPage(ok: page.ok, version: page.version, generatedAt: page.generatedAt,
            status: page.status, jobs: jobs, sources: sources, nextCursor: page.nextCursor,
            totalMatches: page.totalMatches, limited: page.limited, notice: page.notice)
    }
}

/// Mirrors hosted 50+1 paging with either cached continuation or fresh no-store
/// observations. Its v1 cursor binds content independently of transport timestamps.
@MainActor
private final class AcceptanceSearchAlertPaginatedService: CareerDiscoveryServing {
    private let base: any CareerDiscoveryServing
    private let noStore: Bool
    private let changedContinuation: Bool
    private let serverOffset: TimeInterval
    init(base: any CareerDiscoveryServing, noStore: Bool = false,
         changedContinuation: Bool = false, serverOffset: TimeInterval = 0) {
        self.base = base; self.noStore = noStore; self.changedContinuation = changedContinuation
        self.serverOffset = serverOffset.isFinite && (0...3_600).contains(serverOffset) ? serverOffset : 0
    }
    func catalog() async throws -> DiscoveryCatalog { try await base.catalog() }
    func search(_ query: DiscoveryQuery, cursor: String?) async throws -> DiscoveryPage {
        let page = try await base.search(query, cursor: nil)
        guard page.status == "complete", page.jobs.count == 2, page.sources.count == 1,
              let source = page.sources.first, let checked = source.checkedAt,
              let observed = ApplicationReviewPolicy.date(checked),
              let generated = ApplicationReviewPolicy.date(page.generatedAt) else {
            throw SearchAlertCheckFailure.incomplete
        }
        let filler = (201...249).map { number in
            let posting = "10000000-0000-4000-8000-" + String(format: "%012d", number)
            return DiscoveryJob(id: source.id + ":" + posting, sourceId: source.id, sourceName: source.name,
                provider: source.provider, title: "Fictional research role \(number)", company: source.name,
                url: source.boardUrl + "/" + posting, location: "Riyadh", country: "SA", remote: false,
                summary: "Offline synthetic pagination fixture.", publishedAt: nil, updatedAt: nil,
                checkedAt: checked, stale: false)
        }
        let jobs = [page.jobs[1]] + filler + [page.jobs[0]]
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let content = jobs.map { searchAlertFixtureJob($0, checkedAt: noStore ? "" : $0.checkedAt) }
        let snapshot = SHA256.hash(data: try encoder.encode(content)).map { String(format: "%02x", $0) }.joined()
        let queryHash = SHA256.hash(data: try encoder.encode(query)).map { String(format: "%02x", $0) }.joined()
        let cursorBytes = try JSONSerialization.data(withJSONObject: ["v": 1, "o": 50, "q": queryHash, "s": snapshot], options: [.sortedKeys])
        let continuation = cursorBytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        guard cursor == nil || cursor == continuation, !(cursor != nil && changedContinuation) else {
            throw DiscoveryFailure(message: "These employer results changed. Start a new search before loading another page.", statusCode: 409)
        }
        let laterPage = cursor != nil
        let stamp = noStore ? observed.addingTimeInterval(serverOffset + (laterPage ? 2 : 0)) : observed
        let sourceStamp = ISO8601DateFormatter().string(from: stamp)
        let responseTime = noStore ? stamp : generated.addingTimeInterval(laterPage ? 1 : 0)
        let visible = laterPage ? Array(jobs.suffix(1)) : Array(jobs.prefix(50))
        return DiscoveryPage(ok: page.ok, version: page.version,
            generatedAt: ISO8601DateFormatter().string(from: responseTime),
            status: page.status, jobs: visible.map { searchAlertFixtureJob($0, checkedAt: sourceStamp) },
            sources: [DiscoverySourceStatus(id: source.id, name: source.name, provider: source.provider,
                boardUrl: source.boardUrl, status: noStore || !laterPage ? "fresh" : "cached", checkedAt: sourceStamp,
                availableCount: jobs.count, matchedCount: jobs.count, limited: false, error: nil)],
            nextCursor: laterPage ? nil : continuation, totalMatches: jobs.count, limited: false,
            notice: "Offline synthetic hosted pagination. No employer requests.")
    }
}

/// A historical two-board watch. Neither watched refresh sees both boards fresh;
/// the second board is eventually renewed by another fictional client.
@MainActor
private final class AcceptanceSearchAlertMigrationService: CareerDiscoveryServing {
    enum Stage: String { case baseline, checkpoint, firstFresh, failed, renewed, repeatCheck = "repeat" }
    private struct Observation: Codable {
        let stage: String
        let sourceCheckedAt: [String: Date]?
        let sourceEvidenceAfter: Date?
        let lastCheckedAt: Date?
        let seenIDs: [String]
    }
    private let base: any CareerDiscoveryServing
    private let stage: Stage
    private let root: URL
    private let watchFile: URL
    private let primaryID = "lever:global:synthetic-harbor-research"
    private let secondary = DiscoverySource(id: "lever:global:synthetic-lagoon-research",
        name: "Fictional Lagoon Research Studio", provider: "lever", region: "global",
        board: "synthetic-lagoon-research", boardUrl: "https://jobs.lever.co/synthetic-lagoon-research")
    var sourceIDs: [String] { [primaryID, secondary.id].sorted() }
    init(base: any CareerDiscoveryServing, stage: Stage, root: URL, watchFile: URL) {
        self.base = base; self.stage = stage; self.root = root; self.watchFile = watchFile
    }
    func catalog() async throws -> DiscoveryCatalog {
        let catalog = try await base.catalog()
        return DiscoveryCatalog(ok: catalog.ok, version: catalog.version, defaultSources: sourceIDs,
            sources: catalog.sources + [secondary], limits: catalog.limits, notice: catalog.notice)
    }
    func search(_ query: DiscoveryQuery, cursor: String?) async throws -> DiscoveryPage {
        guard cursor == nil, query.sources.sorted() == sourceIDs,
              UUID(uuidString: root.lastPathComponent) != nil,
              watchFile.path.hasPrefix(root.path + "/") else { throw SearchAlertCheckFailure.incomplete }
        let saved = (try? Data(contentsOf: watchFile)).flatMap { try? JSONDecoder().decode(SearchAlertWatch.self, from: $0) }
        let receipt = root.appendingPathComponent("search-alert-migration-evidence.json")
        var observations = (try? Data(contentsOf: receipt)).flatMap { try? JSONDecoder().decode([Observation].self, from: $0) } ?? []
        guard observations.count < 16 else { throw SearchAlertCheckFailure.incomplete }
        observations.append(Observation(stage: stage.rawValue, sourceCheckedAt: saved?.sourceCheckedAt,
            sourceEvidenceAfter: saved?.sourceEvidenceAfter, lastCheckedAt: saved?.lastCheckedAt,
            seenIDs: saved?.history.searches.flatMap { $0.boards.flatMap(\.seenIds) }.sorted() ?? []))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(observations).write(to: receipt, options: .atomic)

        var primaryQuery = query; primaryQuery.sources = [primaryID]
        let page = try await base.search(primaryQuery, cursor: nil)
        guard let primary = page.sources.first, let checked = primary.checkedAt,
              let start = ApplicationReviewPolicy.date(checked) else { throw SearchAlertCheckFailure.incomplete }
        let times: (response: TimeInterval, primary: TimeInterval, secondary: TimeInterval)
        switch stage {
        case .baseline: times = (0, 0, 0)
        case .checkpoint: times = (590, 0, 300)
        case .firstFresh: times = (601, 601, 300)
        case .failed: times = (901, 601, 300)
        case .renewed: times = (966, 601, 965)
        case .repeatCheck: times = (967, 601, 965)
        }
        func stamp(_ offset: TimeInterval) -> String { ISO8601DateFormatter().string(from: start.addingTimeInterval(offset)) }
        let failing = stage == .failed
        let posting = "20000000-0000-4000-8000-000000000201"
        let extra = DiscoveryJob(id: secondary.id + ":" + posting, sourceId: secondary.id, sourceName: secondary.name,
            provider: secondary.provider, title: "Fictional research assistant", company: secondary.name,
            url: secondary.boardUrl + "/" + posting, location: "Riyadh", country: "SA", remote: false,
            summary: "Offline migration fixture.", publishedAt: nil, updatedAt: nil,
            checkedAt: stamp(times.secondary), stale: failing)
        let jobs = page.jobs.map { searchAlertFixtureJob($0, checkedAt: stamp(times.primary)) } + [extra]
        return DiscoveryPage(ok: true, version: 1, generatedAt: stamp(times.response),
            status: failing ? "partial" : "complete", jobs: jobs,
            sources: [
                DiscoverySourceStatus(id: primary.id, name: primary.name, provider: primary.provider,
                    boardUrl: primary.boardUrl, status: stage == .baseline || stage == .firstFresh ? "fresh" : "cached",
                    checkedAt: stamp(times.primary), availableCount: page.jobs.count, matchedCount: page.jobs.count, limited: false, error: nil),
                DiscoverySourceStatus(id: secondary.id, name: secondary.name, provider: secondary.provider,
                    boardUrl: secondary.boardUrl, status: failing ? "stale" : stage == .baseline ? "fresh" : "cached",
                    checkedAt: stamp(times.secondary), availableCount: 1, matchedCount: 1, limited: false,
                    error: failing ? DiscoveryProviderIssue(code: "source_unavailable", message: "Fictional source failure.") : nil)
            ], nextCursor: nil, totalMatches: jobs.count, limited: false,
            notice: "Offline two-board migration fixture. No employer requests.")
    }
}
#endif

struct SearchAlertPendingSummary: Codable, Equatable {
    let count: Int
    let checkedAt: Date
}

/// Private, bounded evidence of the roles named by a particular notification.
/// The link is the original public employer URL and may no longer be live.
struct SearchAlertAdvertisedRole: Codable, Equatable {
    let id: String
    let title: String
    let company: String
    let url: String?

    init?(job: DiscoveryJob) {
        guard job.title.utf8.count <= 1_024, job.company.utf8.count <= 1_024 else { return nil }
        id = job.id
        title = job.title
        company = job.company
        url = job.url.utf8.count <= 1_024 && DiscoveryPolicy.supportedBoardURL(job.url) != nil ? job.url : nil
    }

    func valid(sources: [String]) -> Bool {
        !id.isEmpty && id.utf16.count <= 250
            && !id.unicodeScalars.contains { $0.value <= 0x1f || $0.value == 0x7f }
            && sources.contains { id.hasPrefix($0 + ":") }
            && !title.isEmpty && !company.isEmpty
            && title.utf8.count <= 1_024 && company.utf8.count <= 1_024
            && (url == nil || (url!.utf8.count <= 1_024 && DiscoveryPolicy.supportedBoardURL(url!) != nil))
    }
}

struct SearchAlertNotificationRecord: Codable, Equatable {
    let id: String
    let checkedAt: Date
    let roles: [SearchAlertAdvertisedRole]
}

struct SearchAlertOpenedNotification: Equatable {
    let id: String
    /// Nil means an older or evicted notification has no saved role association.
    let roles: [SearchAlertAdvertisedRole]?
}

struct SearchAlertWatch: Codable, Equatable, Identifiable {
    var schemaVersion = 1
    var id: UUID
    var scope: PhoneRecordScope
    var query: DiscoveryQuery
    var sources: [String]
    var history: DiscoverySearchHistory
    var lastCheckedAt: Date
    var nextEligibleAt: Date
    var pendingSummary: SearchAlertPendingSummary? = nil
    var alertRecords: [SearchAlertNotificationRecord]? = nil
    // Older watches retain their seen IDs while learning server evidence across
    // complete checks. Device time is used only for local scheduling and records.
    var sourceCheckedAt: [String: Date]? = nil
    // Fixed server response time while a legacy watch learns missing board evidence.
    // A later cache can prove a refresh after this checkpoint without reporting fresh.
    var sourceEvidenceAfter: Date? = nil

    var valid: Bool {
        guard schemaVersion == 1, scope.valid, query.validationError == nil,
              sources == Array(Set(sources)).sorted(),
              DiscoveryHistoryPolicy.sourceIDs(for: query, defaults: []) == sources,
              let key = DiscoveryHistoryPolicy.key(for: query, sourceIDs: sources),
              DiscoveryHistoryPolicy.valid(history), history.searches.count == 1,
              let search = history.searches.first, search.key == key,
              Set(search.boards.map(\.sourceId)) == Set(sources), search.boards.allSatisfy(\.ready),
              lastCheckedAt.timeIntervalSince1970.isFinite, nextEligibleAt.timeIntervalSince1970.isFinite,
              lastCheckedAt.timeIntervalSince1970 >= 0, lastCheckedAt.timeIntervalSince1970 <= 253_402_300_799,
              nextEligibleAt >= lastCheckedAt else { return false }
        let learnedSources = Set(sourceCheckedAt?.keys.map { $0 } ?? [])
        let validServerDate: (Date) -> Bool = {
            $0.timeIntervalSince1970.isFinite && $0.timeIntervalSince1970 >= 0
                && $0.timeIntervalSince1970 <= 253_402_300_799
        }
        guard learnedSources.isSubset(of: Set(sources)),
              sourceCheckedAt?.values.allSatisfy(validServerDate) ?? true else { return false }
        if let sourceEvidenceAfter {
            guard validServerDate(sourceEvidenceAfter), sourceCheckedAt != nil,
                  learnedSources != Set(sources) else { return false }
        } else if sourceCheckedAt != nil, learnedSources != Set(sources) {
            return false
        }
        if let pendingSummary {
            guard pendingSummary.count > 0, pendingSummary.count <= DiscoveryPolicy.maximumStoredJobs,
                  pendingSummary.checkedAt == lastCheckedAt else { return false }
        }
        if let alertRecords {
            guard alertRecords.count <= SearchAlertSchedule.maximumSavedAlerts,
                  alertRecords.reduce(0, { $0 + $1.roles.count }) <= SearchAlertSchedule.maximumSavedRoles,
                  Set(alertRecords.map(\.id)).count == alertRecords.count else { return false }
            for record in alertRecords {
                guard record.checkedAt.timeIntervalSince1970.isFinite,
                      record.checkedAt.timeIntervalSince1970 >= 0,
                      record.checkedAt <= lastCheckedAt,
                      record.id == SearchAlertSchedule.notificationID(watchID: id, checkedAt: record.checkedAt),
                      !record.roles.isEmpty,
                      Set(record.roles.map(\.id)).count == record.roles.count,
                      record.roles.allSatisfy({ $0.valid(sources: sources) }) else { return false }
            }
        }
        return true
    }
}

private struct StoredSearchAlerts: Codable {
    var schemaVersion = 2
    let watches: [SearchAlertWatch]

    var valid: Bool {
        guard schemaVersion == 2, !watches.isEmpty, watches.count <= SearchAlertSchedule.maximumWatches,
              Set(watches.map(\.id)).count == watches.count,
              let scope = watches.first?.scope, watches.allSatisfy({ $0.scope == scope && $0.valid }) else { return false }
        return Set(watches.compactMap { $0.history.searches.first?.key }).count == watches.count
    }
}

/// The hosted cursor binds board content. Delivery status and observation times
/// can change for cached and no-store responses without changing this identity.
private struct SearchAlertBoardSnapshot: Equatable {
    let provider: String
    let boardURL: String
    let availableCount: Int
    let matchedCount: Int
}

private struct SearchAlertSnapshot {
    let page: DiscoveryPage
    let jobs: [DiscoveryJob]
    let sources: [String]
    let sourceCheckedAt: [String: Date]
    let freshSources: Set<String>
    let generatedAt: Date
}

enum SearchAlertManualCheckOutcome {
    case noSavedSearch, chooseWatch, busy, unreadable, incomplete
    case rateLimited(Date)
    case complete(count: Int, titles: [String], earlierPendingCount: Int)
}

private enum SearchAlertCheckFailure: Error { case incomplete }

@MainActor
final class CareerSearchAlerts: ObservableObject {
    static let shared = CareerSearchAlerts()

    @Published private(set) var watches: [SearchAlertWatch] = []
    @Published private(set) var permission: SearchAlertPermission = .unknown
    @Published private(set) var busy = false
    @Published private(set) var statusKey: String?
    @Published private(set) var newCount: Int?
    @Published private(set) var storageProblem = false
    @Published private(set) var openedAlert: SearchAlertOpenedNotification?

    var watch: SearchAlertWatch? { watches.first }
    var canAddWatch: Bool { watches.count < SearchAlertSchedule.maximumWatches }

    private var file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("CareerFinder/search-watch-v1.json")
    private var scopePreferenceKey = "career.search.activeScope"
    private var service: any CareerDiscoveryServing = CareerDiscoveryClient()
    private var delivery: any SearchAlertNotificationDelivering = SystemSearchAlertDelivery()
    private var now: () -> Date = Date.init
    private var generation = 0
    private var openedAlertRequest = 0
    private var serviceRetryAfter: Date?
    // Notification settings callbacks can arrive in a different order than the reads began.
    private var permissionRead = 0
    private var acceptedPermissionRead = 0
    private var writeRecoveryPending = false

    private let employerBoardSearchUnavailable: Bool

    private init(employerBoardSearchUnavailable: Bool = CareerDiscoveryStore.publicEmployerBoardSearchUnavailable) {
        self.employerBoardSearchUnavailable = employerBoardSearchUnavailable
        reload()
    }

    #if DEBUG
    static func legacyTestInstance() -> CareerSearchAlerts {
        CareerSearchAlerts(employerBoardSearchUnavailable: false)
    }

    func useTestDelivery(_ delivery: any SearchAlertNotificationDelivering) { self.delivery = delivery }
    #endif

    static func registerBackgroundRefresh() { SearchAlertSchedule.register() }

    func configure(file: URL, service: any CareerDiscoveryServing, acceptanceRoot: URL? = nil) {
        self.service = service
        #if DEBUG
        if let root = acceptanceRoot,
           let stage = ProcessInfo.processInfo.environment["CAREER_UI_SEARCH_ALERT_LEGACY_STAGE"].flatMap(AcceptanceSearchAlertMigrationService.Stage.init(rawValue:)) {
            self.service = AcceptanceSearchAlertMigrationService(base: service, stage: stage, root: root, watchFile: file)
        } else if acceptanceRoot != nil && ProcessInfo.processInfo.environment["CAREER_UI_SEARCH_ALERT_PAGINATED"] == "1" {
            self.service = AcceptanceSearchAlertPaginatedService(base: service,
                noStore: ProcessInfo.processInfo.environment["CAREER_UI_SEARCH_ALERT_NO_STORE"] == "1",
                changedContinuation: ProcessInfo.processInfo.environment["CAREER_UI_SEARCH_ALERT_CHANGED_CONTINUATION"] == "1",
                serverOffset: TimeInterval(ProcessInfo.processInfo.environment["CAREER_UI_SEARCH_ALERT_SERVER_OFFSET"] ?? "") ?? 0)
        } else if acceptanceRoot != nil && ProcessInfo.processInfo.environment["CAREER_UI_SEARCH_ALERT_STALE_CACHED"] == "1" {
            self.service = AcceptanceSearchAlertStaleCachedService(base: service)
        } else if acceptanceRoot != nil && ProcessInfo.processInfo.environment["CAREER_UI_SEARCH_ALERT_PARTIAL"] == "1" {
            self.service = AcceptanceSearchAlertPartialService()
        } else if acceptanceRoot != nil && ProcessInfo.processInfo.environment["CAREER_UI_SEARCH_ALERT_PARALLEL_CHECKS"] == "1" {
            self.service = AcceptanceSearchAlertDelayedService(base: service)
        }
        #endif
        guard self.file != file else { return }
        generation += 1
        invalidatePermissionReads()
        self.file = file
        if let acceptanceRoot {
            scopePreferenceKey = "career.search.activeScope." + acceptanceRoot.lastPathComponent
            #if DEBUG
            delivery = AcceptanceSearchAlertDelivery(root: acceptanceRoot)
            if let raw = ProcessInfo.processInfo.environment["CAREER_UI_SEARCH_ALERT_NOW"],
               let value = TimeInterval(raw), value.isFinite, value >= 0 {
                now = { Date(timeIntervalSince1970: value) }
            }
            #endif
        } else {
            scopePreferenceKey = "career.search.activeScope"
            delivery = SystemSearchAlertDelivery()
            now = Date.init
        }
        reload()
    }

    private func scopeTag(_ scope: PhoneRecordScope) -> String {
        SHA256.hash(data: Data((scope.origin + "\u{0}" + scope.workspaceID).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
    private func activeScopeMatches(_ state: SearchAlertWatch) -> Bool {
        UserDefaults.standard.string(forKey: scopePreferenceKey) == scopeTag(state.scope)
    }

    func watch(id: UUID) -> SearchAlertWatch? { watches.first { $0.id == id && activeScopeMatches($0) } }

    func watch(forNotification id: String) -> SearchAlertWatch? {
        watches.first { activeScopeMatches($0) && CareerNotificationRoute.matchesWatchedSearch(id, watchID: $0.id) }
    }

    func watch(matching query: DiscoveryQuery, sources: [String]) -> SearchAlertWatch? {
        guard let key = DiscoveryHistoryPolicy.key(for: query, sourceIDs: sources) else { return nil }
        return watches.first { activeScopeMatches($0) && $0.history.searches.first?.key == key }
    }

    private func isCurrent(_ saved: SearchAlertWatch, ticket: Int) -> Bool {
        ticket == generation && watch(id: saved.id) != nil
    }

    private func reload() {
        watches = []; storageProblem = false; writeRecoveryPending = false; statusKey = nil; newCount = nil; openedAlert = nil
        serviceRetryAfter = nil
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            watches = try readWatches().filter { activeScopeMatches($0) }
        } catch {
            storageProblem = true
            statusKey = "The saved search alert watch could not be read. It was preserved."
        }
    }

    var canStillRestoreWatch: Bool {
        !employerBoardSearchUnavailable && watch == nil && !storageProblem && FileManager.default.fileExists(atPath: file.path)
    }

    func attach(to scope: PhoneRecordScope) {
        guard scope.valid else { return }
        let tag = scopeTag(scope)
        let changed = UserDefaults.standard.string(forKey: scopePreferenceKey) != tag
        UserDefaults.standard.set(tag, forKey: scopePreferenceKey)
        if employerBoardSearchUnavailable {
            // Inactive watches stay private until their original workspace reopens or clears them.
            if changed { generation += 1; reload() }
            return
        }
        if canStillRestoreWatch { reload() }
        if let watch {
            if watch.scope != scope {
                discardWatch(reason: "The earlier search alert watch was cleared after changing workspaces.")
            }
        } else if !storageProblem && FileManager.default.fileExists(atPath: file.path) {
            // A saved watch for a different active scope was suppressed on
            // reload. Remove its private query when this workspace attaches.
            discardWatch(reason: "The earlier search alert watch was cleared after changing workspaces.")
        }
    }

    func clearForSearchReset() {
        if employerBoardSearchUnavailable && watch == nil && !storageProblem { return }
        guard watch != nil || FileManager.default.fileExists(atPath: file.path) else { return }
        discardWatch(reason: "Search alerts are off.")
    }

    private func discardWatch(reason: String) {
        generation += 1
        let ticket = generation
        invalidatePermissionReads()
        watches = []
        openedAlert = nil
        writeRecoveryPending = false
        statusKey = reason
        newCount = nil
        do { try FileManager.default.removeItem(at: file) }
        catch { storageProblem = true }
        SearchAlertSchedule.cancel()
        Task { await clearOwnNotifications(ifCurrentGeneration: ticket) }
    }

    private func invalidatePermissionReads() {
        permissionRead += 1
        acceptedPermissionRead = permissionRead
    }

    @discardableResult
    private func readPermission(requestIfUnknown: Bool = false) async -> Bool {
        permissionRead += 1
        let sample = permissionRead, ticket = generation
        var status = await delivery.permission()
        guard !Task.isCancelled else { return false }
        if requestIfUnknown && ticket == generation && status == .unknown
            && (sample >= acceptedPermissionRead || permission == .unknown) {
            status = await delivery.requestPermission()
            guard !Task.isCancelled, ticket == generation else { return false }
            // A foreground read can finish while the permission dialog is still open.
            if sample < acceptedPermissionRead && permission == .unknown { return await readPermission() }
        }
        guard sample >= acceptedPermissionRead else { return false }
        acceptedPermissionRead = sample
        permission = status
        return true
    }

    func refreshPermission() async {
        guard !employerBoardSearchUnavailable else {
            SearchAlertSchedule.cancel()
            return
        }
        guard await readPermission() else { return }
        switch permission {
        case .denied: _ = await pauseForDeniedPermission()
        case .allowed: scheduleBackgroundRefresh()
        case .unknown: break
        }
    }

    func startWatching(_ discovery: CareerDiscoveryStore) async {
        guard !employerBoardSearchUnavailable else { return }
        guard !busy, let captured = discovery.watchableQuery else {
            statusKey = "Complete a successful search before turning on job alerts."
            return
        }
        busy = true; statusKey = nil; newCount = nil
        defer { busy = false }
        let scope = discovery.currentScope
        let revision = discovery.searchRevision
        let ticket = generation
        if let sources = discovery.lastSearchSources, watch(matching: captured, sources: sources) != nil {
            statusKey = "This search is already watched."
            return
        }
        guard canAddWatch else {
            statusKey = "Stop watching one search to add another."
            return
        }
        if let serviceRetryAfter, serviceRetryAfter > now() {
            statusKey = DiscoveryFailure.searchBusyMessage
            return
        }
        await readPermission(requestIfUnknown: true)
        guard !Task.isCancelled, ticket == generation, discovery.currentScope == scope,
              discovery.searchRevision == revision, discovery.watchableQuery == captured else { return }
        guard permission == .allowed else {
            statusKey = "Notifications are off. Enable them in iPhone Settings to watch a search."
            return
        }
        do {
            var watchedQuery = captured
            var expectedSources = discovery.lastSearchSources
            #if DEBUG
            // Seed the historical multi-board fixture through the normal watch save.
            if let fixture = service as? AcceptanceSearchAlertMigrationService {
                watchedQuery.sources = fixture.sourceIDs
                expectedSources = fixture.sourceIDs
            }
            #endif
            let snapshot = try await fetchComplete(query: watchedQuery, expectedSources: expectedSources)
            guard !Task.isCancelled, ticket == generation, discovery.currentScope == scope,
                  discovery.searchRevision == revision, discovery.watchableQuery == captured else { return }
            var fixed = watchedQuery
            fixed.sources = snapshot.sources
            let stamp = now()
            let baseline = DiscoveryHistoryPolicy.evaluate(history: DiscoverySearchHistory(), query: fixed,
                page: snapshot.page, jobs: snapshot.jobs, now: Int64(stamp.timeIntervalSince1970 * 1_000))
            guard let result = baseline.result, baseline.sources == snapshot.sources,
                  result.newIds.isEmpty, result.comparedSourceIds.isEmpty,
                  Set(result.baselinedSourceIds) == Set(snapshot.sources), result.pendingSourceIds.isEmpty,
                  !result.coverageLimited, !result.baselineReset else { throw SearchAlertCheckFailure.incomplete }
            var added = SearchAlertWatch(id: UUID(), scope: scope, query: fixed, sources: snapshot.sources,
                history: baseline.history, lastCheckedAt: stamp, nextEligibleAt: stamp.addingTimeInterval(SearchAlertSchedule.interval),
                sourceCheckedAt: snapshot.sourceCheckedAt)
            #if DEBUG
            // Only the UUID-scoped offline service can write a pre-upgrade fixture.
            if (service is AcceptanceSearchAlertPaginatedService || service is AcceptanceSearchAlertMigrationService),
               ProcessInfo.processInfo.environment["CAREER_UI_SEARCH_ALERT_LEGACY_WATCH"] == "1" {
                added.sourceCheckedAt = nil
            }
            #endif
            try save(added)
            generation += 1
            statusKey = "Watching this search. Earlier matches will not trigger an alert."
            scheduleBackgroundRefresh()
        } catch let failure as DiscoveryFailure where failure.statusCode == 429 {
            guard ticket == generation, !Task.isCancelled else { return }
            _ = rememberServiceCooldown(failure, at: now())
            scheduleBackgroundRefresh()
        } catch {
            statusKey = error is SearchAlertCheckFailure
                ? "Every selected board needs a complete check before alerts can start. Try the search again later."
                : "The search alert watch could not start. Check your connection and try again."
        }
    }

    func stopWatching(id: UUID? = nil) async {
        if employerBoardSearchUnavailable && watch == nil && !storageProblem { return }
        if let id, watch(id: id) == nil { return }
        generation += 1
        invalidatePermissionReads()
        do {
            if let id, watches.count > 1 {
                try save(watches.filter { $0.id != id })
            } else {
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                watches = []; storageProblem = false; writeRecoveryPending = false
            }
        } catch {
            storageProblem = true
            writeRecoveryPending = false
            statusKey = "The search alert watch could not be cleared from this phone. Try again."
            return
        }
        newCount = nil
        if id == nil || openedAlert.map({ watch(forNotification: $0.id) == nil }) == true { clearOpenedAlert() }
        statusKey = watches.isEmpty ? "Search alerts are off." : "Stopped watching that search."
        scheduleBackgroundRefresh()
        await clearOwnNotifications(ifCurrentGeneration: generation, watchID: id)
    }

    var activeNotificationWatchID: UUID? {
        guard let watch, activeScopeMatches(watch) else { return nil }
        return watch.id
    }

    func clearOpenedAlert() {
        openedAlertRequest += 1
        openedAlert = nil
    }

    /// The notification route and the visible Search action both use the
    /// ordinary public search path, with the exact board IDs frozen in the watch.
    func openWatchedSearch(in discovery: CareerDiscoveryStore, watchID: UUID? = nil, notificationID: String? = nil) async {
        guard !employerBoardSearchUnavailable else { return }
        let chosen: SearchAlertWatch?
        if let notificationID { chosen = watch(forNotification: notificationID) }
        else if let watchID { chosen = watch(id: watchID) }
        else { chosen = watch }
        guard let saved = chosen, activeScopeMatches(saved) else { return }
        openedAlertRequest += 1
        let request = openedAlertRequest
        let ticket = generation
        // A cold-start notification may arrive before the root view attaches
        // its restored application workspace to Discovery.
        for _ in 0..<20 {
            if discovery.currentScope == saved.scope { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard isCurrent(saved, ticket: ticket) else { return }
        }
        guard isCurrent(saved, ticket: ticket), request == openedAlertRequest,
              discovery.currentScope == saved.scope else { return }
        discovery.query = saved.query
        openedAlert = notificationID.map { id in
            SearchAlertOpenedNotification(id: id, roles: saved.alertRecords?.first(where: { $0.id == id })?.roles)
        }
        let advertisedIDs = Set(openedAlert?.roles?.map(\.id) ?? [])
        await discovery.search()
        guard isCurrent(saved, ticket: ticket), request == openedAlertRequest, discovery.currentScope == saved.scope,
              discovery.query == saved.query, discovery.lastQuery == saved.query,
              discovery.error == nil, !Task.isCancelled else { return }
        // The original card stays visible even when the role has moved off the
        // first page. Load only this notification's still-live roles for native
        // details; an unavailable role keeps its original employer link above.
        var pages = 0
        while !advertisedIDs.isEmpty, discovery.canLoadMore, pages < 40,
              !advertisedIDs.isSubset(of: Set(discovery.jobs.map(\.id))) {
            pages += 1
            await discovery.search(more: true)
            guard isCurrent(saved, ticket: ticket), request == openedAlertRequest, discovery.currentScope == saved.scope,
                  discovery.query == saved.query, discovery.lastQuery == saved.query,
                  discovery.error == nil, !Task.isCancelled else { return }
        }
    }

    @discardableResult
    func checkIfDue() async -> Bool {
        guard !employerBoardSearchUnavailable, !busy, let first = watch, activeScopeMatches(first) else { return true }
        busy = true
        let ticket = generation
        defer {
            busy = false
            scheduleBackgroundRefresh()
        }
        await readPermission()
        guard !Task.isCancelled, isCurrent(first, ticket: ticket) else { return false }
        guard permission == .allowed else {
            if permission == .denied { return await pauseForDeniedPermission() }
            return true
        }
        let stamp = now()
        let due = watches.filter { nextCheck(for: $0) <= stamp }.sorted { lhs, rhs in
            if lhs.nextEligibleAt == rhs.nextEligibleAt { return lhs.id.uuidString < rhs.id.uuidString }
            return lhs.nextEligibleAt < rhs.nextEligibleAt
        }
        var allSucceeded = true
        for saved in due {
            guard !Task.isCancelled, permission == .allowed, ticket == generation,
                  let current = watch(id: saved.id) else { return false }
            let stamp = now()
            if nextCheck(for: current) <= stamp, !(await checkDueWatch(current, at: stamp, ticket: ticket)) {
                allSucceeded = false
            }
        }
        if !due.isEmpty, watches.count > 1, ticket == generation, !Task.isCancelled {
            newCount = nil
            if let serviceRetryAfter, serviceRetryAfter > now() {
                statusKey = DiscoveryFailure.searchBusyMessage
            } else {
                statusKey = allSucceeded ? nil : "Some job alerts could not finish. Their saved results are kept."
            }
        }
        return allSucceeded && !Task.isCancelled && ticket == generation
    }

    private func checkDueWatch(_ watch: SearchAlertWatch, at stamp: Date, ticket: Int) async -> Bool {
        var saved = watch
        if let pending = saved.pendingSummary {
            do {
                guard try await postPendingSummary(saved, ticket: ticket),
                      let current = self.watch(id: saved.id) else { return false }
                saved = current
                newCount = pending.count
                statusKey = nil
            } catch {
                guard isCurrent(saved, ticket: ticket) else { return false }
                delayPendingDelivery(saved, at: stamp)
                return false
            }
            guard stamp >= nextCheck(for: saved) else { return true }
        }
        statusKey = "Checking watched search for new matches…"; newCount = nil
        do {
            let snapshot = try await fetchComplete(query: saved.query, expectedSources: saved.sources,
                previousSourceChecks: saved.sourceCheckedAt)
            try Task.checkCancellation()
            guard isCurrent(saved, ticket: ticket) else { return false }
            if let learning = awaitingSourceEvidence(saved, snapshot: snapshot, checkedAt: stamp) {
                try save(learning)
                newCount = nil
                statusKey = "The watched boards could not be checked completely. No alert was sent."
                return false
            }
            let (checked, roles) = try updatedWatch(saved, snapshot: snapshot, checkedAt: stamp)
            var updated = checked
            if !roles.isEmpty {
                updated.pendingSummary = SearchAlertPendingSummary(count: roles.count, checkedAt: stamp)
            }
            // Commit seen IDs and the retryable summary together before scheduling.
            try save(updated)
            newCount = roles.count
            statusKey = roles.isEmpty ? "No new matches in the latest complete check." : nil
            if updated.pendingSummary != nil {
                do {
                    guard try await postPendingSummary(updated, ticket: ticket) else { return false }
                } catch {
                    guard isCurrent(updated, ticket: ticket) else { return false }
                    delayPendingDelivery(updated, at: stamp)
                    return false
                }
            }
            return true
        } catch {
            guard isCurrent(saved, ticket: ticket) else { return false }
            if let failure = error as? DiscoveryFailure, rememberServiceCooldown(failure, at: stamp) != nil { return false }
            // If one search runs out of background time, other due searches
            // should get a turn before the same boards are retried.
            if Task.isCancelled && watches.count == 1 { return false }
            var delayed = saved
            let retry = (error as? DiscoveryFailure)?.retryAfter ?? stamp.addingTimeInterval(SearchAlertSchedule.failedRetry)
            delayed.nextEligibleAt = max(stamp.addingTimeInterval(SearchAlertSchedule.failedRetry), retry)
            do { try save(delayed) }
            catch { storageProblem = true }
            statusKey = "The watched boards could not be checked completely. No alert was sent."
            return false
        }
    }

    /// An explicit check scans only the selected saved query, does not
    /// request notification permission, and commits only a complete comparison.
    func checkNow(watchID: UUID? = nil) async -> SearchAlertManualCheckOutcome {
        guard !employerBoardSearchUnavailable else { return .incomplete }
        guard !busy else { return .busy }
        guard !storageProblem else { return .unreadable }
        if watchID == nil, watches.count > 1 { return .chooseWatch }
        let selected: SearchAlertWatch?
        if let watchID { selected = watch(id: watchID) } else { selected = watch }
        guard let saved = selected, activeScopeMatches(saved) else { return .noSavedSearch }
        let stamp = now()
        if let serviceRetryAfter, serviceRetryAfter > stamp { return .rateLimited(serviceRetryAfter) }
        // Keep a retryable notification summary intact; it may already have
        // been delivered, so replacing its timestamp could send it twice.
        guard saved.pendingSummary == nil else { return .incomplete }
        busy = true
        let ticket = generation
        defer { busy = false }
        do {
            let snapshot = try await fetchComplete(query: saved.query, expectedSources: saved.sources,
                previousSourceChecks: saved.sourceCheckedAt)
            guard !Task.isCancelled, isCurrent(saved, ticket: ticket) else { return .incomplete }
            if let learning = awaitingSourceEvidence(saved, snapshot: snapshot, checkedAt: stamp) {
                try save(learning)
                newCount = nil
                statusKey = "The watched boards could not be checked completely. No alert was sent."
                scheduleBackgroundRefresh()
                return .incomplete
            }
            let (updated, roles) = try updatedWatch(saved, snapshot: snapshot, checkedAt: stamp)
            try save(updated)
            newCount = roles.count
            statusKey = roles.isEmpty && watches.count == 1 ? "No new matches in the latest complete check." : nil
            scheduleBackgroundRefresh()
            return .complete(count: roles.count, titles: roles.map(\.title), earlierPendingCount: 0)
        } catch {
            if !Task.isCancelled, isCurrent(saved, ticket: ticket),
               let failure = error as? DiscoveryFailure, let retry = rememberServiceCooldown(failure, at: now()) {
                scheduleBackgroundRefresh()
                return .rateLimited(retry)
            }
            return .incomplete
        }
    }

    private func rememberServiceCooldown(_ failure: DiscoveryFailure, at stamp: Date) -> Date? {
        guard let reported = failure.searchCooldownDeadline(at: stamp) else { return nil }
        let deadline = max(reported, serviceRetryAfter ?? .distantPast)
        statusKey = DiscoveryFailure.searchBusyMessage
        newCount = nil
        guard deadline > stamp else { return deadline }
        serviceRetryAfter = deadline
        let delayed = watches.map { watch in
            // A notification already backed by saved results needs no network.
            guard watch.pendingSummary == nil, watch.nextEligibleAt < deadline else { return watch }
            var deferred = watch
            deferred.nextEligibleAt = deadline
            return deferred
        }
        if delayed != watches {
            do { try save(delayed) }
            catch { storageProblem = true }
        }
        return deadline
    }

    private func nextCheck(for watch: SearchAlertWatch) -> Date {
        guard watch.pendingSummary == nil, let serviceRetryAfter else { return watch.nextEligibleAt }
        return max(watch.nextEligibleAt, serviceRetryAfter)
    }

    /// Only a wholly validated cursor chain can stage migration evidence. Keep
    /// the original job baseline until every board has a comparable server check.
    private func awaitingSourceEvidence(_ saved: SearchAlertWatch, snapshot: SearchAlertSnapshot, checkedAt stamp: Date)
        -> SearchAlertWatch? {
        var learned = saved.sourceCheckedAt ?? [:]
        for (sourceID, checkedAt) in snapshot.sourceCheckedAt {
            if learned[sourceID] != nil || snapshot.freshSources.contains(sourceID)
                || saved.sourceEvidenceAfter.map({ checkedAt > $0 }) == true {
                learned[sourceID] = checkedAt
            }
        }
        guard Set(learned.keys) != Set(saved.sources) else { return nil }
        var learning = saved
        learning.sourceCheckedAt = learned
        learning.sourceEvidenceAfter = saved.sourceEvidenceAfter ?? snapshot.generatedAt
        learning.nextEligibleAt = max(saved.lastCheckedAt, stamp.addingTimeInterval(SearchAlertSchedule.failedRetry))
        return learning
    }

    private func updatedWatch(_ saved: SearchAlertWatch, snapshot: SearchAlertSnapshot, checkedAt stamp: Date) throws
        -> (SearchAlertWatch, [SearchAlertAdvertisedRole]) {
        let comparison = DiscoveryHistoryPolicy.evaluate(history: saved.history, query: saved.query,
            page: snapshot.page, jobs: snapshot.jobs, now: Int64(stamp.timeIntervalSince1970 * 1_000))
        guard let result = comparison.result, comparison.sources == saved.sources,
              !result.coverageLimited, !result.baselineReset, result.pendingSourceIds.isEmpty,
              Set(result.comparedSourceIds) == Set(saved.sources) else { throw SearchAlertCheckFailure.incomplete }
        let jobsByID = Dictionary(uniqueKeysWithValues: snapshot.jobs.map { ($0.id, $0) })
        let roles = result.newIds.compactMap { jobsByID[$0].flatMap { SearchAlertAdvertisedRole(job: $0) } }
        guard roles.count == result.newIds.count else { throw SearchAlertCheckFailure.incomplete }
        var updated = saved
        updated.history = comparison.history
        updated.sourceCheckedAt = snapshot.sourceCheckedAt
        updated.sourceEvidenceAfter = nil
        updated.lastCheckedAt = stamp
        updated.nextEligibleAt = max(saved.nextEligibleAt, stamp.addingTimeInterval(SearchAlertSchedule.interval))
        if !roles.isEmpty {
            var records = updated.alertRecords ?? []
            records.append(SearchAlertNotificationRecord(
                id: SearchAlertSchedule.notificationID(watchID: saved.id, checkedAt: stamp), checkedAt: stamp, roles: roles))
            while records.count > SearchAlertSchedule.maximumSavedAlerts
                || records.reduce(0, { $0 + $1.roles.count }) > SearchAlertSchedule.maximumSavedRoles {
                records.removeFirst()
            }
            updated.alertRecords = records
        }
        return (updated, roles)
    }

    private func delayPendingDelivery(_ saved: SearchAlertWatch, at stamp: Date) {
        var retry = saved
        retry.nextEligibleAt = stamp.addingTimeInterval(SearchAlertSchedule.failedRetry)
        do { try save(retry) }
        catch { storageProblem = true }
        statusKey = "New matches were found, but iPhone could not schedule the alert."
    }

    func scheduleBackgroundRefresh() {
        SearchAlertSchedule.cancel()
        guard !employerBoardSearchUnavailable, permission == .allowed,
              let next = watches.filter({ activeScopeMatches($0) }).map(nextCheck).min() else { return }
        let request = BGAppRefreshTaskRequest(identifier: SearchAlertSchedule.identifier)
        request.earliestBeginDate = max(next, now().addingTimeInterval(15 * 60))
        try? BGTaskScheduler.shared.submit(request)
    }

    private func readWatches() throws -> [SearchAlertWatch] {
        let bytes = try Data(contentsOf: file)
        guard bytes.count <= SearchAlertSchedule.maximumWatchBytes else { throw CocoaError(.coderInvalidValue) }
        let decoder = JSONDecoder()
        if let legacy = try? decoder.decode(SearchAlertWatch.self, from: bytes), legacy.valid {
            return [legacy]
        }
        let stored = try decoder.decode(StoredSearchAlerts.self, from: bytes)
        guard stored.valid else { throw CocoaError(.coderInvalidValue) }
        return stored.watches
    }

    private func save(_ value: SearchAlertWatch) throws {
        var next = watches
        if let index = next.firstIndex(where: { $0.id == value.id }) { next[index] = value }
        else { next.append(value) }
        try save(next)
    }

    private func save(_ next: [SearchAlertWatch]) throws {
        let stored = StoredSearchAlerts(watches: next)
        guard stored.valid, let first = next.first, activeScopeMatches(first) else { throw CocoaError(.coderInvalidValue) }
        // Retry only a failed write against the very same on-disk snapshot.
        // Never overwrite a damaged file, a newer snapshot or another account.
        if storageProblem {
            guard writeRecoveryPending, (try? readWatches()) == watches else { throw CocoaError(.coderInvalidValue) }
        }
        let encoder = JSONEncoder()
        let bytes: Data
        if next.count == 1 { bytes = try encoder.encode(first) }
        else { bytes = try encoder.encode(stored) }
        guard bytes.count <= SearchAlertSchedule.maximumWatchBytes else { throw CocoaError(.coderInvalidValue) }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            if !watches.isEmpty { writeRecoveryPending = true }
            throw error
        }
        storageProblem = false
        writeRecoveryPending = false
        watches = next
    }

    private func fetchComplete(query: DiscoveryQuery, expectedSources: [String]?,
                               previousSourceChecks: [String: Date]? = nil) async throws -> SearchAlertSnapshot {
        let outgoing = DiscoveryPolicy.serviceQuery(query)
        var cursor: String?
        var usedCursors = Set<String>()
        var firstBoards: [String: SearchAlertBoardSnapshot]?
        var sourceChecks: [String: Date] = [:]
        var previousFreshSources = Set<String>()
        var freshSources = Set<String>()
        var latestGeneratedAt: Date?
        var total: Int?
        var jobs: [DiscoveryJob] = []
        var seen = Set<String>()
        var finalPage: DiscoveryPage?
        for _ in 0..<40 {
            try Task.checkCancellation()
            let page = try await service.search(outgoing, cursor: cursor)
            try DiscoveryPolicy.validate(page)
            guard page.status == "complete", !page.limited, page.totalMatches <= DiscoveryPolicy.maximumStoredJobs,
                  let generatedAt = ApplicationReviewPolicy.date(page.generatedAt),
                  page.jobs.allSatisfy({ !$0.stale }) else { throw SearchAlertCheckFailure.incomplete }
            latestGeneratedAt = max(latestGeneratedAt ?? generatedAt, generatedAt)
            var boards: [String: SearchAlertBoardSnapshot] = [:]
            var currentFreshSources = Set<String>()
            for source in page.sources {
                guard ["fresh", "cached"].contains(source.status), !source.limited, source.error == nil,
                      let checkedAt = source.checkedAt.flatMap(ApplicationReviewPolicy.date),
                      source.matchedCount <= source.availableCount,
                      checkedAt <= generatedAt,
                      generatedAt.timeIntervalSince(checkedAt) <= SearchAlertSchedule.maximumSourceAge,
                      (previousSourceChecks?[source.id]).map({ checkedAt >= $0 }) ?? true
                else { throw SearchAlertCheckFailure.incomplete }
                if let earlier = sourceChecks[source.id], checkedAt != earlier {
                    // No-store boards re-fetch on each page. The server validates
                    // the incoming content-bound cursor and returns 409 if jobs change.
                    // Cached transitions must still name the identical cached snapshot.
                    guard cursor != nil, previousFreshSources.contains(source.id),
                          source.status == "fresh", checkedAt > earlier else { throw SearchAlertCheckFailure.incomplete }
                }
                sourceChecks[source.id] = checkedAt
                if source.status == "fresh" {
                    currentFreshSources.insert(source.id)
                    freshSources.insert(source.id)
                }
                // Age and rollback evidence use server time, never device time.
                boards[source.id] = SearchAlertBoardSnapshot(provider: source.provider, boardURL: source.boardUrl,
                    availableCount: source.availableCount, matchedCount: source.matchedCount)
            }
            guard firstBoards == nil || firstBoards == boards,
                  total == nil || total == page.totalMatches else { throw SearchAlertCheckFailure.incomplete }
            firstBoards = boards; total = page.totalMatches
            previousFreshSources = currentFreshSources
            for job in page.jobs {
                guard seen.insert(job.id).inserted else { throw SearchAlertCheckFailure.incomplete }
                jobs.append(job)
            }
            guard jobs.count <= page.totalMatches else { throw SearchAlertCheckFailure.incomplete }
            finalPage = page
            guard let next = page.nextCursor else { break }
            guard usedCursors.insert(next).inserted else { throw SearchAlertCheckFailure.incomplete }
            cursor = next
        }
        guard let page = finalPage, let generatedAt = latestGeneratedAt,
              page.nextCursor == nil, jobs.count == page.totalMatches,
              let sources = DiscoveryHistoryPolicy.sourceIDs(for: query, defaults: page.sources.map(\.id)),
              sources == page.sources.map(\.id).sorted(),
              expectedSources == nil || expectedSources == sources,
              page.sources.allSatisfy({ source in jobs.filter { $0.sourceId == source.id }.count == source.matchedCount })
        else { throw SearchAlertCheckFailure.incomplete }
        return SearchAlertSnapshot(page: page, jobs: jobs, sources: sources,
            sourceCheckedAt: sourceChecks, freshSources: freshSources, generatedAt: generatedAt)
    }

    private func postPendingSummary(_ saved: SearchAlertWatch, ticket: Int) async throws -> Bool {
        guard let summary = saved.pendingSummary else { return true }
        let identifier = SearchAlertSchedule.notificationID(watchID: saved.id, checkedAt: summary.checkedAt)
        let pending = await delivery.pendingIDs()
            .filter { $0.hasPrefix(SearchAlertSchedule.notificationPrefix) }
        guard isCurrent(saved, ticket: ticket) else { return false }
        let delivered = await delivery.deliveredIDs()
        guard isCurrent(saved, ticket: ticket) else { return false }
        if !pending.contains(identifier) && !delivered.contains(identifier) {
            if pending.count >= SearchAlertSchedule.maximumPending {
                let ordered = pending.sorted { lhs, rhs in
                    let left = Int64(lhs.split(separator: ".").last ?? "") ?? 0
                    let right = Int64(rhs.split(separator: ".").last ?? "") ?? 0
                    return left == right ? lhs < rhs : left < right
                }
                delivery.removePending(Array(ordered.prefix(pending.count - SearchAlertSchedule.maximumPending + 1)))
            }
            let locale = (NativeLanguage(rawValue: UserDefaults.standard.string(forKey: NativeLanguage.storageKey) ?? "system") ?? .system).locale
            let copy = NativeCopy(locale: locale)
            let body = summary.count == 1 ? copy("One new role matches your watched search. Open Search to review.")
                : copy.format("{0} new roles match your watched search. Open Search to review.", [String(summary.count)])
            try await delivery.post(id: identifier, title: copy("New matching jobs"), body: body)
            if !isCurrent(saved, ticket: ticket) {
                delivery.removePending([identifier])
                delivery.removeDelivered([identifier])
                return false
            }
        }
        try save(retiringPendingSummary(saved))
        return true
    }

    private func retiringPendingSummary(_ saved: SearchAlertWatch) -> SearchAlertWatch {
        var cleared = saved
        cleared.pendingSummary = nil
        cleared.nextEligibleAt = max(cleared.nextEligibleAt, cleared.lastCheckedAt.addingTimeInterval(SearchAlertSchedule.interval))
        return cleared
    }

    private func pauseForDeniedPermission() async -> Bool {
        generation += 1
        SearchAlertSchedule.cancel()
        if watches.contains(where: { $0.pendingSummary != nil }) {
            // Retire the retry before removing iOS's evidence that it may have already been delivered.
            let cleared = watches.map { $0.pendingSummary == nil ? $0 : retiringPendingSummary($0) }
            do { try save(cleared) }
            catch { return false }
        }
        newCount = nil
        await clearOwnNotifications(ifCurrentGeneration: generation, whileDenied: true)
        return permission == .denied
    }

    private func clearOwnNotifications(ifCurrentGeneration ticket: Int, whileDenied: Bool = false, watchID: UUID? = nil) async {
        let prefix = SearchAlertSchedule.notificationPrefix + (watchID.map { $0.uuidString + "." } ?? "")
        let sink = delivery
        let pending = await sink.pendingIDs().filter { $0.hasPrefix(prefix) }
        let delivered = await sink.deliveredIDs().filter { $0.hasPrefix(prefix) }
        guard sink === delivery, !whileDenied || permission == .denied else { return }
        if let watchID {
            guard watch(id: watchID) == nil else { return }
        } else {
            guard ticket == generation else { return }
        }
        if !pending.isEmpty { sink.removePending(pending) }
        if !delivered.isEmpty { sink.removeDelivered(delivered) }
    }
}
#endif
