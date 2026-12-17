import Foundation

/// An ad is a separate row after six visible job rows, and only when a seventh
/// job row follows it. Search totals and job indexes never include this row.
enum SearchInlineAdPlacement {
    static func insertionIndex(visibleJobCount: Int, currentResults: Bool) -> Int? {
        currentResults && visibleJobCount > 6 ? 6 : nil
    }

    /// A lazy List may mount and measure rows below the glass tab bar. Only
    /// close an empty slot once its insertion point has actually come into view.
    static func reachedSlot(rowBottom: CGFloat, visibleBottom: CGFloat) -> Bool {
        visibleBottom.isFinite && visibleBottom > 0 && rowBottom.isFinite && rowBottom <= visibleBottom
    }

    static func fits(creativeWidth: CGFloat?, available: CGFloat) -> Bool {
        guard let creativeWidth else { return true } // Flexible offline fixture.
        return available.isFinite && creativeWidth.isFinite && creativeWidth > 0 && creativeWidth <= available
    }

    /// Count only job rows, across both sections. Keep a section's heading with its first job.
    static func precedingCVJob<Job>(matches: [Job], related: [Job], current: Bool,
                                    licensed: (Job) -> Bool) -> Job? {
        guard let index = insertionIndex(visibleJobCount: matches.count + related.count, currentResults: current),
              matches.allSatisfy(licensed), related.allSatisfy(licensed) else { return nil }
        return index <= matches.count ? matches[index - 1] : related[index - matches.count - 1]
    }
}

/// Navigation owns one opportunity for the lifetime of a CV search, including retries and tab changes.
/// Only a random identifier and the measured width reach the ad provider.
@MainActor
final class CVSearchAdSession {
    let id = UUID()
    private(set) var token: UUID?
    private(set) var impressed = false
    private var retired = false

    var canPrepare: Bool { !impressed && !retired && token == nil }

    /// Never insert a late creative under a reader already at the insertion point.
    func passedUnfilledPlacement() {
        if token == nil { retired = true }
    }

    /// A banner has a fixed width. Retire a wide load even if its callback arrived after rotation.
    func accepts(creativeWidth: CGFloat?, available: CGFloat, in ledger: SearchAdImpressionLedger) -> Bool {
        guard !retired else { return false }
        if SearchInlineAdPlacement.fits(creativeWidth: creativeWidth, available: available) { return true }
        guard available.isFinite, available > 0 else { return false } // The list has not been measured yet.
        releasePending(in: ledger)
        token = nil
        retired = true
        return false
    }

    func reserve(in ledger: SearchAdImpressionLedger) -> UUID? {
        if canPrepare { token = ledger.reserve() }
        return token
    }

    func releasePending(in ledger: SearchAdImpressionLedger) {
        guard let token, !impressed else { return }
        ledger.release(token)
        self.token = nil
    }

    func confirm(_ reservation: UUID, current: Bool, in ledger: SearchAdImpressionLedger) {
        guard token == reservation, !impressed else { return }
        guard current else { releasePending(in: ledger); return }
        impressed = ledger.confirmRenderedImpression(reservation)
        if !impressed { token = nil; retired = true }
    }
}

/// Device-local, account-independent frequency cap. A candidate or a reserved
/// slot is not an impression: only the provider's rendered-impression callback
/// may commit the timestamp. An invalid stored value fails closed.
@MainActor
final class SearchAdImpressionLedger {
    static let rollingWindow: TimeInterval = 24 * 60 * 60
    static let dailyLimit = 5
    static let storageKey = "career.search.ad.lastImpression"
    private let defaults: UserDefaults
    private let key: String
    private var activeReservation: UUID?
    private var storageFailed = false

    init(defaults: UserDefaults = .standard, key: String = "career.search.ad.lastImpression") {
        self.defaults = defaults
        self.key = key
    }

    func canReserve(now: Date = Date()) -> Bool {
        guard activeReservation == nil, !storageFailed, let recent = recentImpressions(at: now) else { return false }
        return recent.count < Self.dailyLimit
    }

    private func recentImpressions(at now: Date) -> [Date]? {
        guard now.timeIntervalSince1970.isFinite else { return nil }
        guard let stored = defaults.object(forKey: key) else { return [] }
        let dates: [Date]
        if let previous = stored as? Date { // Older versions stored a single impression.
            dates = [previous]
        } else if let history = stored as? [Date] {
            dates = history
        } else {
            return nil
        }
        guard dates.count <= Self.dailyLimit,
              dates.allSatisfy({ $0.timeIntervalSince1970.isFinite && $0 <= now }) else { return nil }
        return dates.filter { now.timeIntervalSince($0) < Self.rollingWindow }
    }

    /// Only one Search screen can hold an uncommitted unit at a time.
    func reserve(now: Date = Date()) -> UUID? {
        guard canReserve(now: now) else { return nil }
        let token = UUID()
        activeReservation = token
        return token
    }

    func release(_ token: UUID) {
        if activeReservation == token { activeReservation = nil }
    }

    /// Call exactly once from the chosen provider's real impression callback.
    /// Each impression expires independently, exactly 24 hours after it was shown.
    @discardableResult
    func confirmRenderedImpression(_ token: UUID, now: Date = Date()) -> Bool {
        guard activeReservation == token else { return false }
        activeReservation = nil
        guard !storageFailed, var recent = recentImpressions(at: now), recent.count < Self.dailyLimit else { return false }
        recent.append(now)
        defaults.set(recent, forKey: key)
        guard defaults.synchronize(), defaults.array(forKey: key) as? [Date] == recent else {
            storageFailed = true
            return false
        }
        return true
    }
}
