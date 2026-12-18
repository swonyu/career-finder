import XCTest
@testable import CareerFinder

/// Drives CareerSearchAlerts through configure, attach, startWatching, and checkIfDue.
/// The acceptance sink records posts in the fixture folder. No system notification is sent.
@MainActor
final class SearchAlertWriteRecoveryTests: XCTestCase {
    func testArabicNativeCopyKeepsLatinPhrasesTogetherAndPunctuationOutside() {
        let copy = NativeCopy(locale: Locale(identifier: "ar"))
        let profileKey = "LinkedIn profile suggestions require a paired Career Finder workspace. Your custom service and its profile stay separate."
        XCTAssertEqual(copy(profileKey),
            "لعرض اقتراحات \u{2068}LinkedIn\u{2069}، اربط الهاتف بمساحة عمل في \u{2068}Career Finder\u{2069}. تبقى خدمتك المخصصة وملفها الشخصي منفصلين.")
        XCTAssertEqual(copy("Career Finder"), "\u{2068}Career Finder\u{2069}")

        XCTAssertEqual(copy("The latest saved PDF will be used: CV.pdf"),
            "سيُستخدم أحدث ملف \u{2068}PDF\u{2069} محفوظ: \u{2068}CV.pdf\u{2069}")
        XCTAssertEqual(copy.format("Career Finder · {0}", ["مراجعة الملف"]),
            "\u{2068}Career Finder\u{2069} · \u{2068}مراجعة الملف\u{2069}")

        // Punctuation belongs to the surrounding sentence, not to the Latin phrase.
        for punctuation in [".", ",", ":", ";", "!", "?", "،", "؛", "؟", "…"] {
            XCTAssertEqual(copy.format("قبل Career Finder\(punctuation) بعد", []),
                "قبل \u{2068}Career Finder\u{2069}\(punctuation) بعد", punctuation)
        }
        XCTAssertEqual(copy.format("راجع (Career Finder) و«Google Mobile Ads».", []),
            "راجع (\u{2068}Career Finder\u{2069}) و«\u{2068}Google Mobile Ads\u{2069}».")
        XCTAssertEqual(copy.format("راجع Node.js وملف CV.pdf. ثم iOS 27.2: {0}", ["Team {1}.pdf"]),
            "راجع \u{2068}Node.js\u{2069} وملف \u{2068}CV.pdf\u{2069}. ثم \u{2068}iOS 27.2\u{2069}: \u{2068}Team {1}.pdf\u{2069}")

        for space in [" ", "  ", "\u{00A0}", "\u{202F}"] {
            XCTAssertEqual(copy.format("قبل Career\(space)Finder بعد", []),
                "قبل \u{2068}Career\(space)Finder\u{2069} بعد")
        }
        for separator in ["\n", "\t"] {
            XCTAssertEqual(copy.format("قبل Career\(separator)Finder بعد", []),
                "قبل \u{2068}Career\u{2069}\(separator)\u{2068}Finder\u{2069} بعد")
        }

        // Compare bytes: Swift String equality alone permits canonical normalization.
        let payloads = [
            "CV: Fictional Candidate — Cafe\u{0301} / SQL\r\nالسيرة الذاتية",
            "Employer: Career Finder. Apply via https://example.test/jobs/123?q=C%2B%2B",
            "Original \u{2068}Career Finder\u{2069} and {1}.",
            "Career Finder",
            "The latest saved PDF will be used: CV.pdf"
        ]
        for payload in payloads {
            XCTAssertEqual(Array(copy.displayValue(.string(payload)).utf8), Array(payload.utf8))
            XCTAssertEqual(Array(copy.format("Role words: {0}", [payload]).utf8),
                Array(("كلمات الوظيفة: \u{2068}" + payload + "\u{2069}").utf8))
        }
        let english = NativeCopy(locale: Locale(identifier: "en"))
        XCTAssertEqual(english(profileKey), profileKey)
        XCTAssertEqual(english.format("Career Finder · {0}", ["QA.pdf"]), "Career Finder · QA.pdf")
    }

    private struct Fixture {
        let root: URL
        let discovery: CareerDiscoveryStore
        let alerts: CareerSearchAlerts
        var alertsFile: URL { root.appendingPathComponent("alerts/search-watch-v1.json") }
    }

    override func tearDown() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        CareerSearchAlerts.shared.configure(file: root.appendingPathComponent("reset.json"),
            service: AcceptanceDiscoveryHistory(root: root, sequence: .unavailable),
            acceptanceRoot: root)
    }

    func testPausedEmployerBoardsPreserveDueWatchWithoutCheckingOrPosting() async throws {
        let fixture = try await startedWatch()
        let due = try makeDue(fixture)
        let alerts = CareerSearchAlerts.shared
        let original = try XCTUnwrap(fixture.alerts.watch)
        var ordinaryDue = original
        ordinaryDue.pendingSummary = nil
        let ordinaryFile = due.directory.appendingPathComponent("ordinary.json")
        try JSONEncoder().encode(ordinaryDue).write(to: ordinaryFile)
        let receipt = fixture.root.appendingPathComponent("search-history-fixture.json")
        let sourceCalls = try Data(contentsOf: receipt)
        for file in [ordinaryFile, due.file] {
            let watchBytes = try Data(contentsOf: file)
            alerts.configure(file: file, service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .ab),
                             acceptanceRoot: fixture.root)
            XCTAssertEqual(alerts.watch?.id, original.id)
            let delivery = DelayedDelivery()
            alerts.useTestDelivery(delivery)
            for permission in [SearchAlertPermission.allowed, .denied] {
                delivery.status = permission
                await alerts.refreshPermission()
                let finished = await alerts.checkIfDue()
                XCTAssertTrue(finished)
                alerts.scheduleBackgroundRefresh()
                await alerts.openWatchedSearch(in: fixture.discovery, watchID: original.id)
                await alerts.startWatching(fixture.discovery)
                guard case .incomplete = await alerts.checkNow(watchID: original.id) else {
                    XCTFail("A paused watch must not report a completed manual check")
                    return
                }
                XCTAssertEqual(try Data(contentsOf: file), watchBytes)
                XCTAssertEqual(try Data(contentsOf: receipt), sourceCalls)
                XCTAssertTrue(delivery.delivered.isEmpty)
            }
        }
        let watchBytes = try Data(contentsOf: due.file)
        let other = PhoneRecordScope(origin: "https://example.org", workspaceID: "another-workspace")
        alerts.attach(to: other)
        XCTAssertNil(alerts.watch)
        XCTAssertFalse(alerts.canStillRestoreWatch)
        await alerts.stopWatching()
        alerts.clearForSearchReset()
        XCTAssertEqual(try Data(contentsOf: due.file), watchBytes)
        alerts.attach(to: original.scope)
        XCTAssertEqual(alerts.watch?.id, original.id)
        await alerts.stopWatching(id: original.id)
        XCTAssertNil(alerts.watch)
        XCTAssertFalse(FileManager.default.fileExists(atPath: due.file.path))
    }

    func testEachAlertRetainsItsAdvertisedRoleAfterLaterCheckAndRelaunch() async throws {
        let fixture = try await startedWatch()
        let original = try XCTUnwrap(fixture.alerts.watch)
        let legacyID = "career.search." + original.id.uuidString + ".1733184000000"
        await fixture.alerts.openWatchedSearch(in: fixture.discovery, notificationID: legacyID)
        XCTAssertEqual(fixture.alerts.openedAlert?.id, legacyID)
        XCTAssertNil(fixture.alerts.openedAlert?.roles,
            "A legacy card with only a count must never claim the latest roles were its original matches")

        let firstDate: TimeInterval = 2_000_000_000
        let secondDate: TimeInterval = firstDate + 22_000
        setenv("CAREER_UI_SEARCH_ALERT_NOW", String(Int(firstDate)), 1)
        defer { unsetenv("CAREER_UI_SEARCH_ALERT_NOW") }
        let firstFile = fixture.root.appendingPathComponent("alerts/first.json")
        try Data(contentsOf: fixture.alertsFile).write(to: firstFile)
        fixture.alerts.configure(file: firstFile,
            service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .bc), acceptanceRoot: fixture.root)
        let firstCheck = await fixture.alerts.checkIfDue()
        XCTAssertTrue(firstCheck)
        let first = try XCTUnwrap(fixture.alerts.watch?.alertRecords?.first)
        XCTAssertEqual(first.roles.map(\.title), ["Senior Service Designer"])
        XCTAssertTrue(first.roles[0].id.hasSuffix("000000000103"))
        XCTAssertTrue(first.roles[0].url?.hasSuffix("000000000103") == true)
        XCTAssertEqual(sinkPosts(fixture.root), 1)

        setenv("CAREER_UI_SEARCH_ALERT_NOW", String(Int(secondDate)), 1)
        let secondFile = fixture.root.appendingPathComponent("alerts/second.json")
        try Data(contentsOf: firstFile).write(to: secondFile)
        fixture.alerts.configure(file: secondFile,
            service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .bd), acceptanceRoot: fixture.root)
        let secondCheck = await fixture.alerts.checkIfDue()
        XCTAssertTrue(secondCheck)
        let records = try XCTUnwrap(fixture.alerts.watch?.alertRecords)
        XCTAssertEqual(records.count, 2)
        XCTAssertNotEqual(records[0].id, records[1].id)
        XCTAssertEqual(records[1].roles.map(\.title), ["Product Researcher"])
        XCTAssertTrue(records[1].roles[0].id.hasSuffix("000000000104"))
        XCTAssertEqual(sinkPosts(fixture.root), 2)

        let restoredDiscovery = CareerDiscoveryStore(file: fixture.root.appendingPathComponent("restored-discovery.json"),
            service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .bd))
        restoredDiscovery.attach(to: original.scope)
        fixture.alerts.configure(file: firstFile,
            service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .bd), acceptanceRoot: fixture.root)
        fixture.alerts.configure(file: secondFile,
            service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .bd), acceptanceRoot: fixture.root)
        await fixture.alerts.openWatchedSearch(in: restoredDiscovery, notificationID: first.id)
        XCTAssertEqual(fixture.alerts.openedAlert?.roles, first.roles)
        XCTAssertFalse(Set(restoredDiscovery.jobs.map(\.id)).contains(first.roles[0].id),
            "The earlier role disappeared from current results but remains named by its own alert")
        await fixture.alerts.openWatchedSearch(in: restoredDiscovery, notificationID: records[1].id)
        XCTAssertEqual(fixture.alerts.openedAlert?.roles, records[1].roles)

        var replacement = try XCTUnwrap(fixture.alerts.watch)
        replacement.id = UUID()
        replacement.alertRecords = nil
        let replacementFile = fixture.root.appendingPathComponent("alerts/replacement.json")
        try JSONEncoder().encode(replacement).write(to: replacementFile)
        fixture.alerts.configure(file: replacementFile,
            service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .bd), acceptanceRoot: fixture.root)
        XCTAssertNil(fixture.alerts.openedAlert)
        await fixture.alerts.openWatchedSearch(in: restoredDiscovery, notificationID: first.id)
        XCTAssertNil(fixture.alerts.openedAlert, "A replaced watch must reject an older watch's card")
    }

    func testNotificationLoadsLiveAdvertisedRoleOnLaterSearchPage() async throws {
        let fixture = try await startedWatch()
        var saved = try XCTUnwrap(fixture.alerts.watch)
        let initial = try await AcceptanceDiscoveryHistory(root: fixture.root, sequence: .ab)
            .search(saved.query, cursor: nil)
        let laterJob = try XCTUnwrap(initial.jobs.last)
        let role = try XCTUnwrap(SearchAlertAdvertisedRole(job: laterJob))
        let record = SearchAlertNotificationRecord(
            id: CareerNotificationRoute.searchPrefix + saved.id.uuidString + "."
                + String(format: "%013lld", Int64(saved.lastCheckedAt.timeIntervalSince1970 * 1_000)),
            checkedAt: saved.lastCheckedAt, roles: [role])
        saved.alertRecords = [record]
        XCTAssertTrue(saved.valid)
        let discovery = CareerDiscoveryStore(file: fixture.root.appendingPathComponent("paged-discovery.json"),
            service: PagedDiscovery(root: fixture.root))
        let watchFile = fixture.root.appendingPathComponent("alerts/paged-watch.json")
        try JSONEncoder().encode(saved).write(to: watchFile)
        fixture.alerts.configure(file: watchFile,
            service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .ab), acceptanceRoot: fixture.root)
        discovery.attach(to: saved.scope)
        XCTAssertNotNil(fixture.alerts.watch)

        await fixture.alerts.openWatchedSearch(in: discovery, notificationID: record.id)

        XCTAssertEqual(fixture.alerts.openedAlert?.roles, [role])
        XCTAssertTrue(discovery.jobs.contains(where: { $0.id == laterJob.id }),
            "A still-live advertised role on page two must become reachable in Search")

        await fixture.alerts.openWatchedSearch(in: discovery)
        XCTAssertNil(fixture.alerts.openedAlert, "Manual View remains the whole watched board")
        XCTAssertEqual(discovery.jobs.count, 1, "Manual View must leave later pages under the user's control")
        XCTAssertTrue(discovery.canLoadMore)
    }

    func testNotificationOpensOnlyItsOwnWatchBeforeAndAfterRestore() async throws {
        let fixture = try await startedWatch()
        let original = try XCTUnwrap(fixture.alerts.watch)
        let originalNotification = "career.search." + original.id.uuidString + ".1733184000000"
        let unrelatedNotification = "career.search." + UUID().uuidString + ".1733184000000"
        let receiptFile = fixture.root.appendingPathComponent("search-history-fixture.json")
        let beforeWarm = try Data(contentsOf: receiptFile)

        XCTAssertEqual(fixture.alerts.activeNotificationWatchID, original.id)
        await fixture.alerts.openWatchedSearch(in: fixture.discovery, notificationID: unrelatedNotification)
        XCTAssertEqual(try Data(contentsOf: receiptFile), beforeWarm,
            "A warm app must not search from another watch's notification")
        await fixture.alerts.openWatchedSearch(in: fixture.discovery, notificationID: originalNotification)
        XCTAssertNotEqual(try Data(contentsOf: receiptFile), beforeWarm,
            "A warm app opens the notification's current watched search")

        var replacement = original
        replacement.id = UUID()
        try JSONEncoder().encode(replacement).write(to: fixture.alertsFile, options: .atomic)
        let restoredDiscovery = CareerDiscoveryStore(file: fixture.root.appendingPathComponent("discovery.json"),
            service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .bc))
        let restoredAlerts = CareerSearchAlerts.legacyTestInstance()
        restoredAlerts.configure(file: fixture.alertsFile,
            service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .bc), acceptanceRoot: fixture.root)
        restoredDiscovery.attach(to: replacement.scope)
        XCTAssertEqual(restoredAlerts.activeNotificationWatchID, replacement.id)
        let beforeCold = try Data(contentsOf: receiptFile)

        await restoredAlerts.openWatchedSearch(in: restoredDiscovery, notificationID: originalNotification)
        XCTAssertEqual(try Data(contentsOf: receiptFile), beforeCold,
            "A cold restored app must not open a replacement watch from an old card")
        let replacementNotification = "career.search." + replacement.id.uuidString + ".1733184000001"
        await restoredAlerts.openWatchedSearch(in: restoredDiscovery, notificationID: replacementNotification)
        XCTAssertNotEqual(try Data(contentsOf: receiptFile), beforeCold,
            "A cold restored app opens the card for its current watch")
    }

    func testColdTapWaitsForLocalWatchAndRejectsReplacedOrDeletedWatch() async throws {
        let fixture = try await startedWatch()
        let original = try XCTUnwrap(fixture.alerts.watch)
        let notification = "career.search." + original.id.uuidString + ".1733184000000"
        let coldFile = fixture.root.appendingPathComponent("alerts/cold-watch.json")
        try Data(contentsOf: fixture.alertsFile).write(to: coldFile)
        let preference = "career.search.activeScope." + fixture.root.lastPathComponent
        UserDefaults.standard.removeObject(forKey: preference)
        defer { UserDefaults.standard.removeObject(forKey: preference) }

        fixture.alerts.configure(file: coldFile,
            service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .bc), acceptanceRoot: fixture.root)
        XCTAssertNil(fixture.alerts.activeNotificationWatchID)
        XCTAssertTrue(fixture.alerts.canStillRestoreWatch)
        XCTAssertEqual(CareerNotificationRoute.destination(for: notification, activeWatchID: nil,
            watchFileCanRestore: fixture.alerts.canStillRestoreWatch), .waitingForWatch)

        fixture.alerts.attach(to: original.scope)
        XCTAssertEqual(fixture.alerts.activeNotificationWatchID, original.id)
        XCTAssertEqual(CareerNotificationRoute.destination(for: notification,
            activeWatchID: fixture.alerts.activeNotificationWatchID), .watchedSearch)

        var replacement = original
        replacement.id = UUID()
        let replacementFile = fixture.root.appendingPathComponent("alerts/replacement-watch.json")
        try JSONEncoder().encode(replacement).write(to: replacementFile)
        fixture.alerts.configure(file: replacementFile,
            service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .bc), acceptanceRoot: fixture.root)
        XCTAssertEqual(fixture.alerts.activeNotificationWatchID, replacement.id)
        XCTAssertEqual(CareerNotificationRoute.destination(for: notification,
            activeWatchID: fixture.alerts.activeNotificationWatchID), .none)

        await fixture.alerts.stopWatching()
        XCTAssertFalse(FileManager.default.fileExists(atPath: replacementFile.path))
        XCTAssertFalse(fixture.alerts.canStillRestoreWatch)
        XCTAssertEqual(CareerNotificationRoute.destination(for: notification, activeWatchID: nil,
            watchFileCanRestore: fixture.alerts.canStillRestoreWatch), .none)
    }

    func testTemporaryWriteFailureRecoversWhenStorageBecomesWritable() async throws {
        let fixture = try await startedWatch()
        let due = try makeDue(fixture)
        let before = try Data(contentsOf: due.file)
        try lock(due.directory)
        defer { unlock(due.directory) }

        let failed = await fixture.alerts.checkIfDue()
        let wedged = try JSONDecoder().decode(SearchAlertWatch.self, from: Data(contentsOf: due.file))
        let postsAfterFailure = sinkPosts(fixture.root)
        print("BEFORE_RECOVERY id=\(wedged.id.uuidString) pending=\(wedged.pendingSummary?.count ?? 0) posts=\(postsAfterFailure) stored=\(fixture.alerts.storageProblem) check=\(failed) bytesSame=\(try Data(contentsOf: due.file) == before)")
        XCTAssertFalse(failed)
        XCTAssertTrue(fixture.alerts.storageProblem)
        XCTAssertEqual(try Data(contentsOf: due.file), before, "A failed write must leave the readable watch untouched")
        XCTAssertEqual(wedged.pendingSummary?.count, 1)
        XCTAssertEqual(postsAfterFailure, 1)
        XCTAssertEqual(fixture.alerts.statusKey, "New matches were found, but iPhone could not schedule the alert.")

        unlock(due.directory)
        async let firstRetry = fixture.alerts.checkIfDue()
        async let overlappingRetry = fixture.alerts.checkIfDue()
        let recovered = await firstRetry
        let overlap = await overlappingRetry
        let after = try JSONDecoder().decode(SearchAlertWatch.self, from: Data(contentsOf: due.file))
        let postsAfterRecovery = sinkPosts(fixture.root)
        print("AFTER_RECOVERY old=\(due.originalID.uuidString) recovered=\(after.id.uuidString) pending=\(after.pendingSummary?.count ?? 0) posts=\(postsAfterRecovery) stored=\(fixture.alerts.storageProblem) check=\(recovered)")
        XCTAssertEqual(after.id, due.originalID)
        XCTAssertEqual(after.scope, PhoneRecordScope())
        XCTAssertFalse(fixture.alerts.storageProblem, "A later check must clear the latch once the folder accepts writes")
        XCTAssertNil(after.pendingSummary)
        XCTAssertEqual(postsAfterRecovery, 1, "The accepted alert must not be posted a second time")
        XCTAssertGreaterThan(after.nextEligibleAt, after.lastCheckedAt)
        XCTAssertTrue(recovered)
        XCTAssertTrue(overlap)
    }

    func testUnreadableAndMismatchedPendingSnapshotsStayPreserved() async throws {
        let fixture = try await startedWatch()
        let garbage = fixture.root.appendingPathComponent("alerts-unreadable/search-watch-v1.json")
        try FileManager.default.createDirectory(at: garbage.deletingLastPathComponent(), withIntermediateDirectories: true)
        let garbageBytes = Data("not a watch".utf8)
        try garbageBytes.write(to: garbage)
        fixture.alerts.configure(file: garbage, service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .ab), acceptanceRoot: fixture.root)
        XCTAssertTrue(fixture.alerts.storageProblem)
        XCTAssertNil(fixture.alerts.watch)
        XCTAssertEqual(fixture.alerts.statusKey, "The saved search alert watch could not be read. It was preserved.")

        _ = await fixture.alerts.checkIfDue()
        await fixture.alerts.startWatching(fixture.discovery)
        XCTAssertEqual(try Data(contentsOf: garbage), garbageBytes)
        XCTAssertTrue(fixture.alerts.storageProblem)
        await fixture.alerts.stopWatching()
        XCTAssertFalse(FileManager.default.fileExists(atPath: garbage.path), "Clear unreadable watch must still remove the preserved file")
        XCTAssertFalse(fixture.alerts.storageProblem)
        XCTAssertEqual(fixture.alerts.statusKey, "Search alerts are off.")

        let second = try await startedWatch()
        let mismatched = try makeDue(second)
        var broken = try JSONDecoder().decode(SearchAlertWatch.self, from: Data(contentsOf: mismatched.file))
        broken.pendingSummary = SearchAlertPendingSummary(count: 1, checkedAt: broken.lastCheckedAt.addingTimeInterval(5))
        let brokenFile = mismatched.directory.appendingPathComponent("pending-mismatch.json")
        let brokenBytes = try JSONEncoder().encode(broken)
        try brokenBytes.write(to: brokenFile)
        second.alerts.configure(file: brokenFile, service: AcceptanceDiscoveryHistory(root: second.root, sequence: .unavailable), acceptanceRoot: second.root)
        XCTAssertTrue(second.alerts.storageProblem)
        XCTAssertNil(second.alerts.watch)
        XCTAssertEqual(second.alerts.statusKey, "The saved search alert watch could not be read. It was preserved.")
        _ = await second.alerts.checkIfDue()
        await second.alerts.startWatching(second.discovery)
        XCTAssertEqual(try Data(contentsOf: brokenFile), brokenBytes)
        XCTAssertTrue(second.alerts.storageProblem)
        await second.alerts.stopWatching()
        XCTAssertFalse(FileManager.default.fileExists(atPath: brokenFile.path))
        XCTAssertFalse(second.alerts.storageProblem)
        XCTAssertEqual(second.alerts.statusKey, "Search alerts are off.")
    }

    func testMismatchedWorkspaceSnapshotStaysPreservedDuringRecovery() async throws {
        let fixture = try await startedWatch()
        let due = try makeDue(fixture)
        try lock(due.directory)
        _ = await fixture.alerts.checkIfDue()
        unlock(due.directory)
        XCTAssertTrue(fixture.alerts.storageProblem, "The readable watch is latched before the snapshot is swapped")

        var other = try JSONDecoder().decode(SearchAlertWatch.self, from: Data(contentsOf: due.file))
        other.scope = PhoneRecordScope(origin: "https://career-ui.example", workspaceID: "other-workspace")
        XCTAssertTrue(other.valid)
        XCTAssertNotEqual(other.scope, PhoneRecordScope())
        let preserved = try JSONEncoder().encode(other)
        try preserved.write(to: due.file)

        _ = await fixture.alerts.checkIfDue()
        XCTAssertEqual(try Data(contentsOf: due.file), preserved, "Recovery must not replace another workspace snapshot")
        XCTAssertTrue(fixture.alerts.storageProblem)
    }

    func testNewerSameIDAndScopeSnapshotStaysPreservedDuringRecovery() async throws {
        let fixture = try await startedWatch()
        let due = try makeDue(fixture)
        try lock(due.directory)
        _ = await fixture.alerts.checkIfDue()
        unlock(due.directory)
        XCTAssertTrue(fixture.alerts.storageProblem)
        let acceptedPosts = sinkPosts(fixture.root)
        XCTAssertEqual(acceptedPosts, 1)

        var newer = try JSONDecoder().decode(SearchAlertWatch.self, from: Data(contentsOf: due.file))
        newer.pendingSummary = nil
        newer.nextEligibleAt = newer.lastCheckedAt.addingTimeInterval(7200)
        XCTAssertTrue(newer.valid)
        XCTAssertEqual(newer.id, due.originalID)
        XCTAssertEqual(newer.scope, fixture.alerts.watch?.scope)
        let preserved = try JSONEncoder().encode(newer)
        try preserved.write(to: due.file, options: .atomic)

        _ = await fixture.alerts.checkIfDue()
        XCTAssertEqual(try Data(contentsOf: due.file), preserved,
            "A same-ID writer that retired the accepted alert must keep its newer snapshot")
        XCTAssertTrue(fixture.alerts.storageProblem)
        XCTAssertEqual(sinkPosts(fixture.root), acceptedPosts)
    }

    func testFailedExplicitStopCannotBecomeWriteRecovery() async throws {
        let fixture = try await startedWatch()
        let due = try makeDue(fixture)
        try lock(due.directory)
        _ = await fixture.alerts.checkIfDue()
        XCTAssertTrue(fixture.alerts.storageProblem)
        let preserved = try Data(contentsOf: due.file)
        await fixture.alerts.stopWatching()
        XCTAssertEqual(fixture.alerts.statusKey,
            "The search alert watch could not be cleared from this phone. Try again.")
        unlock(due.directory)

        _ = await fixture.alerts.checkIfDue()
        XCTAssertEqual(try Data(contentsOf: due.file), preserved,
            "A failed explicit stop must not silently resume and rewrite the watch")
        XCTAssertTrue(fixture.alerts.storageProblem)
        await fixture.alerts.stopWatching()
        XCTAssertFalse(FileManager.default.fileExists(atPath: due.file.path))
        XCTAssertFalse(fixture.alerts.storageProblem)
    }

    func testRegrantWhileDeniedCleanupWaitsPreservesCurrentAlerts() async throws {
        let fixture = try await startedWatch()
        let delivery = DelayedDelivery()
        fixture.alerts.useTestDelivery(delivery)
        let gate = Gate()
        delivery.deliveredGate = gate
        delivery.status = .denied
        let first = Task { await fixture.alerts.refreshPermission() }
        await fulfillment(of: [gate.entered], timeout: 5)
        delivery.status = .allowed
        await fixture.alerts.refreshPermission()
        delivery.delivered = ["career.search.current", "reminder.unrelated"]
        gate.release()
        await first.value
        XCTAssertEqual(fixture.alerts.permission, .allowed)
        XCTAssertEqual(delivery.delivered, ["career.search.current", "reminder.unrelated"])

        delivery.status = .denied
        await fixture.alerts.refreshPermission()
        XCTAssertEqual(delivery.delivered, ["reminder.unrelated"])
    }

    func testEarlierDeniedReadCannotOverrideNewerGrant() async throws {
        let fixture = try await startedWatch()
        let delivery = DelayedDelivery()
        fixture.alerts.useTestDelivery(delivery)
        let gate = Gate()
        delivery.permissionGate = gate
        delivery.status = .denied
        let background = Task { await fixture.alerts.checkIfDue() }
        await fulfillment(of: [gate.entered], timeout: 5)
        delivery.status = .allowed
        await fixture.alerts.refreshPermission()
        delivery.delivered = ["career.search.current"]
        gate.release()
        _ = await background.value
        XCTAssertEqual(fixture.alerts.permission, .allowed)
        XCTAssertEqual(delivery.delivered, ["career.search.current"])
    }

    func testNewerGrantReadCanFinishAfterOverlappingDenialTakesEffect() async throws {
        let fixture = try await startedWatch()
        let delivery = DelayedDelivery()
        fixture.alerts.useTestDelivery(delivery)
        let denial = Gate(), grant = Gate()
        delivery.permissionGate = denial
        delivery.status = .denied
        let earlier = Task { await fixture.alerts.refreshPermission() }
        await fulfillment(of: [denial.entered], timeout: 5)
        delivery.permissionGate = grant
        delivery.status = .allowed
        let later = Task { await fixture.alerts.refreshPermission() }
        await fulfillment(of: [grant.entered], timeout: 5)
        denial.release()
        await earlier.value
        XCTAssertEqual(fixture.alerts.permission, .denied)
        grant.release()
        await later.value
        XCTAssertEqual(fixture.alerts.permission, .allowed)
    }

    func testForegroundRefreshWhilePermissionPromptIsOpenPreservesExplicitWatch() async throws {
        let fixture = try await startedWatch()
        let previous = try XCTUnwrap(fixture.alerts.watch?.id)
        fixture.discovery.query.location = "Toronto"
        await fixture.discovery.search()
        let delivery = DelayedDelivery()
        fixture.alerts.useTestDelivery(delivery)
        let gate = Gate()
        delivery.requestGate = gate
        delivery.status = .unknown
        let start = Task { await fixture.alerts.startWatching(fixture.discovery) }
        await fulfillment(of: [gate.entered], timeout: 5)
        await fixture.alerts.refreshPermission()
        delivery.status = .allowed
        gate.release()
        await start.value
        XCTAssertEqual(fixture.alerts.permission, .allowed)
        XCTAssertEqual(fixture.alerts.watches.map(\.query.location), ["", "Toronto"])
        XCTAssertEqual(fixture.alerts.watch?.id, previous)
    }

    func testSeparateWatchesRestoreAndPreserveOnlyTheFailedBaseline() async throws {
        let fixture = try await startedWatch()
        let first = try XCTUnwrap(fixture.alerts.watch)
        XCTAssertEqual(try JSONDecoder().decode(SearchAlertWatch.self, from: Data(contentsOf: fixture.alertsFile)), first)
        fixture.discovery.query.location = "Toronto"
        await fixture.discovery.search()
        await fixture.alerts.startWatching(fixture.discovery)
        XCTAssertEqual(fixture.alerts.watches.map(\.query.location), ["", "Toronto"])
        let second = try XCTUnwrap(fixture.alerts.watches.last)
        let two = try Data(contentsOf: fixture.alertsFile)
        await fixture.alerts.startWatching(fixture.discovery)
        XCTAssertEqual(try Data(contentsOf: fixture.alertsFile), two, "Watching the same search again keeps both baselines and IDs")

        var due = fixture.alerts.watches
        for index in due.indices { due[index].nextEligibleAt = due[index].lastCheckedAt }
        let file = fixture.root.appendingPathComponent("dual-watch-relaunch.json")
        let rows = try JSONSerialization.jsonObject(with: JSONEncoder().encode(due))
        try JSONSerialization.data(withJSONObject: ["schemaVersion": 2, "watches": rows]).write(to: file)
        fixture.alerts.configure(file: file, service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .torontoUnavailable),
                                 acceptanceRoot: fixture.root)
        XCTAssertEqual(fixture.alerts.watches.map(\.id), [first.id, second.id])
        guard case .chooseWatch = await fixture.alerts.checkNow() else {
            XCTFail("A manual check without a selection must not choose a different saved query")
            return
        }

        let allSucceeded = await fixture.alerts.checkIfDue()
        XCTAssertFalse(allSucceeded)
        let updated = try XCTUnwrap(fixture.alerts.watch(id: first.id))
        let failed = try XCTUnwrap(fixture.alerts.watch(id: second.id))
        XCTAssertEqual(failed.history, second.history)
        XCTAssertEqual(failed.lastCheckedAt, second.lastCheckedAt)
        XCTAssertGreaterThan(failed.nextEligibleAt, failed.lastCheckedAt)
        let card = try XCTUnwrap(updated.alertRecords?.last)
        XCTAssertEqual(card.roles.map(\.title), ["Senior Service Designer"])
        XCTAssertEqual(sinkPosts(fixture.root), 1)
        XCTAssertEqual(fixture.alerts.watch(forNotification: card.id)?.id, first.id)
        await fixture.alerts.openWatchedSearch(in: fixture.discovery, watchID: second.id)
        XCTAssertEqual(fixture.discovery.query.location, "Toronto")
        await fixture.alerts.openWatchedSearch(in: fixture.discovery, notificationID: card.id)
        XCTAssertEqual(fixture.discovery.query.location, "")

        await fixture.alerts.stopWatching(id: first.id)
        XCTAssertNil(fixture.alerts.watch(forNotification: card.id))
        XCTAssertEqual(fixture.alerts.watches.map(\.id), [second.id])
        XCTAssertEqual(try JSONDecoder().decode(SearchAlertWatch.self, from: Data(contentsOf: file)), failed)
    }

    func testSharedRequestLimitDefersBothWatchesAndKeepsTheirBaselines() async throws {
        let fixture = try await startedWatch()
        fixture.discovery.query.location = "Toronto"
        await fixture.discovery.search()
        await fixture.alerts.startWatching(fixture.discovery)
        var due = fixture.alerts.watches
        XCTAssertEqual(due.count, 2)
        for index in due.indices { due[index].nextEligibleAt = due[index].lastCheckedAt }
        let file = fixture.root.appendingPathComponent("shared-cooldown.json")
        let rows = try JSONSerialization.jsonObject(with: JSONEncoder().encode(due))
        try JSONSerialization.data(withJSONObject: ["schemaVersion": 2, "watches": rows]).write(to: file)
        fixture.alerts.configure(file: file, service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .quotaLimited),
                                 acceptanceRoot: fixture.root)

        let check = await fixture.alerts.checkIfDue()
        XCTAssertFalse(check)
        XCTAssertEqual(fixture.alerts.statusKey, DiscoveryFailure.searchBusyMessage)
        let paused = fixture.alerts.watches
        XCTAssertEqual(paused.map(\.history), due.map(\.history))
        XCTAssertEqual(paused.map(\.lastCheckedAt), due.map(\.lastCheckedAt))
        let deadline = try XCTUnwrap(paused.first?.nextEligibleAt)
        XCTAssertEqual(paused.map(\.nextEligibleAt), [deadline, deadline])
        XCTAssertGreaterThan(deadline, Date())
        let second = try XCTUnwrap(paused.last?.id)
        guard case .rateLimited(let manualDeadline) = await fixture.alerts.checkNow(watchID: second) else {
            XCTFail("Checking the other search should return the same public-search cooldown")
            return
        }
        XCTAssertEqual(manualDeadline, deadline)
        _ = await fixture.alerts.checkIfDue()
        let eventsFile = fixture.root.appendingPathComponent("search-history-fixture.json")
        let receipt = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: eventsFile)) as? [String: Any])
        let events = try XCTUnwrap(receipt["events"] as? [[String: Any]])
        XCTAssertEqual(events.filter { $0["kind"] as? String == "rateLimited" }.count, 1)
        XCTAssertEqual(sinkPosts(fixture.root), 0)
        let restoredFile = fixture.root.appendingPathComponent("shared-cooldown-restored.json")
        try Data(contentsOf: file).write(to: restoredFile)
        fixture.alerts.configure(file: restoredFile, service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .bc),
                                 acceptanceRoot: fixture.root)
        XCTAssertEqual(fixture.alerts.watches, paused, "Both deferred schedules must survive being loaded again")
    }

    func testStopCleanupCannotRemoveReplacementWatchNotification() async throws {
        let fixture = try await startedWatch()
        let delivery = DelayedDelivery()
        fixture.alerts.useTestDelivery(delivery)
        let gate = Gate()
        delivery.deliveredGate = gate
        let stop = Task { await fixture.alerts.stopWatching() }
        await fulfillment(of: [gate.entered], timeout: 5)
        await fixture.alerts.startWatching(fixture.discovery)
        let replacement = try XCTUnwrap(fixture.alerts.watch?.id)
        delivery.delivered = ["career.search." + replacement.uuidString]
        gate.release()
        await stop.value
        XCTAssertEqual(fixture.alerts.watch?.id, replacement)
        XCTAssertEqual(delivery.delivered, ["career.search." + replacement.uuidString])
    }

    func testManualSiriCheckReturnsNewCountOnceAndKeepsIncompleteBaseline() async throws {
        let fixture = try await startedWatch()
        let watchFile = fixture.alertsFile
        fixture.alerts.configure(file: watchFile,
            service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .bc), acceptanceRoot: fixture.root)
        guard case .complete(let firstCount, let titles, _) = await fixture.alerts.checkNow() else {
            XCTFail("A complete manual check should return its new matches")
            return
        }
        XCTAssertEqual(firstCount, 1)
        XCTAssertEqual(titles, ["Senior Service Designer"])
        guard case .complete(let secondCount, let secondTitles, _) = await fixture.alerts.checkNow() else {
            XCTFail("The repeated complete check should return its actual delta")
            return
        }
        XCTAssertEqual(secondCount, 0)
        XCTAssertTrue(secondTitles.isEmpty)

        let beforeFailure = try Data(contentsOf: watchFile)
        fixture.alerts.configure(file: watchFile,
            service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .unavailable), acceptanceRoot: fixture.root)
        guard case .incomplete = await fixture.alerts.checkNow() else {
            XCTFail("An incomplete source result must not be reported as a complete check")
            return
        }
        XCTAssertEqual(try Data(contentsOf: watchFile), beforeFailure,
            "An incomplete search must not advance the saved comparison baseline")
    }

    func testManualSiriCheckRequiresAnExistingWatch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let alerts = CareerSearchAlerts.legacyTestInstance()
        alerts.configure(file: root.appendingPathComponent("no-watch.json"),
            service: AcceptanceDiscoveryHistory(root: root, sequence: .ab), acceptanceRoot: root)
        guard case .noSavedSearch = await alerts.checkNow() else {
            XCTFail("Missing saved search must be an explicit no-watch result")
            return
        }
    }

    @MainActor private final class Gate {
        let entered = XCTestExpectation(description: "Notification callback suspended")
        private var continuation: CheckedContinuation<Void, Never>?
        func suspend() async {
            await withCheckedContinuation {
                continuation = $0
                entered.fulfill()
            }
        }
        func release() { continuation?.resume(); continuation = nil }
    }

    @MainActor private final class DelayedDelivery: SearchAlertNotificationDelivering {
        var status: SearchAlertPermission = .allowed
        var permissionGate: Gate?
        var requestGate: Gate?
        var deliveredGate: Gate?
        var delivered: [String] = []
        func permission() async -> SearchAlertPermission {
            let sample = status, gate = permissionGate
            permissionGate = nil
            await gate?.suspend()
            return sample
        }
        func requestPermission() async -> SearchAlertPermission {
            let gate = requestGate
            requestGate = nil
            await gate?.suspend()
            return status
        }
        func pendingIDs() async -> [String] { [] }
        func deliveredIDs() async -> [String] {
            let gate = deliveredGate
            deliveredGate = nil
            await gate?.suspend()
            return delivered
        }
        func removePending(_ ids: [String]) {}
        func removeDelivered(_ ids: [String]) { delivered.removeAll { ids.contains($0) } }
        func post(id: String, title: String, body: String) async throws { delivered.append(id) }
    }

    private final class PagedDiscovery: CareerDiscoveryServing {
        private let base: AcceptanceDiscoveryHistory
        init(root: URL) { base = AcceptanceDiscoveryHistory(root: root, sequence: .ab) }
        func catalog() async throws -> DiscoveryCatalog { try await base.catalog() }
        func search(_ query: DiscoveryQuery, cursor: String?) async throws -> DiscoveryPage {
            let page = try await base.search(query, cursor: nil)
            guard page.jobs.count == 2 else { throw DiscoveryFailure(message: "The paged fixture needs two roles.") }
            let index: Int
            if cursor == nil { index = 0 }
            else if cursor == "second" { index = 1 }
            else { throw DiscoveryFailure(message: "Unexpected fixture cursor.") }
            return DiscoveryPage(ok: page.ok, version: page.version, generatedAt: page.generatedAt,
                status: page.status, jobs: [page.jobs[index]], sources: page.sources,
                nextCursor: index == 0 ? "second" : nil, totalMatches: 2,
                limited: page.limited, notice: page.notice)
        }
    }

    private func startedWatch() async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let discovery = CareerDiscoveryStore(file: root.appendingPathComponent("discovery.json"),
            service: AcceptanceDiscoveryHistory(root: root, sequence: .ab))
        let watchFile = root.appendingPathComponent("alerts/search-watch-v1.json")
        let alerts = CareerSearchAlerts.legacyTestInstance()
        alerts.configure(file: watchFile, service: AcceptanceDiscoveryHistory(root: root, sequence: .ab), acceptanceRoot: root)
        alerts.attach(to: PhoneRecordScope())
        discovery.attach(to: PhoneRecordScope())
        await discovery.search()
        XCTAssertNotNil(discovery.watchableQuery, "The offline search must produce a watchable query. \(discovery.error ?? "")")
        await alerts.startWatching(discovery)
        XCTAssertEqual(alerts.statusKey, "Watching this search. Earlier matches will not trigger an alert.")
        XCTAssertNotNil(alerts.watch)
        XCTAssertFalse(alerts.storageProblem)
        return Fixture(root: root, discovery: discovery, alerts: alerts)
    }

    private struct DueWatch {
        let directory: URL
        let file: URL
        let originalID: UUID
    }

    private func makeDue(_ fixture: Fixture) throws -> DueWatch {
        let saved = try JSONDecoder().decode(SearchAlertWatch.self, from: Data(contentsOf: fixture.alertsFile))
        var due = saved
        due.nextEligibleAt = saved.lastCheckedAt
        due.pendingSummary = SearchAlertPendingSummary(count: 1, checkedAt: saved.lastCheckedAt)
        let directory = fixture.root.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("search-watch-v1.json")
        try JSONEncoder().encode(due).write(to: file)
        fixture.alerts.configure(file: file, service: AcceptanceDiscoveryHistory(root: fixture.root, sequence: .unavailable), acceptanceRoot: fixture.root)
        XCTAssertEqual(fixture.alerts.watch?.id, saved.id)
        XCTAssertEqual(fixture.alerts.watch?.nextEligibleAt, saved.lastCheckedAt)
        XCTAssertFalse(fixture.alerts.storageProblem)
        return DueWatch(directory: directory, file: file, originalID: saved.id)
    }

    private func lock(_ directory: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
    }

    private func unlock(_ directory: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
    }

    private struct SinkEvent: Codable { let kind: String; let id: String; let title: String; let body: String }
    private func sinkPosts(_ root: URL) -> Int {
        let url = root.appendingPathComponent("search-alert-notifications.json")
        guard let bytes = try? Data(contentsOf: url),
              let events = try? JSONDecoder().decode([SinkEvent].self, from: bytes) else { return 0 }
        return events.filter { $0.kind == "post" }.count
    }
}
