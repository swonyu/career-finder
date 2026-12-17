#if DEBUG
import Foundation
import CryptoKit

/// A separately enabled UUID fixture for Saved comparison. It owns no HTTP
/// implementation, accepts no request, and never rewrites an existing draft.
@MainActor
final class AcceptanceSavedComparison: MobileApplicationServing {
    let origin = URL(string: "https://career-ui.example")!
    var token: String?
    private let root: URL
    private let recordedAt = "2026-11-21T18:00:00Z"
    private let recordA = "CF300000-0000-4000-8000-000000000001"
    private let recordB = "CF300000-0000-4000-8000-000000000002"
    private let longNameLocale = ProcessInfo.processInfo.environment["CAREER_UI_SAVED_COMPARISON_LONG"]
    private var longNames: Bool { longNameLocale == "1" || longNameLocale == "ar" }
    private var longTitle: String {
        longNameLocale == "ar" ? "مصمم خدمات أول لأدوات توظيف عامة يسهل الوصول إليها"
            : "Senior Service Designer for Accessible Public Career Tools"
    }
    private var longCompany: String {
        longNameLocale == "ar" ? "استوديو الميناء للمنتجات والأبحاث المهنية في المملكة العربية السعودية"
            : "Synthetic Harbor Product and Research Studio in Saudi Arabia"
    }
    private var firstSourceName: String {
        if longNameLocale == "ar" {
            return "لوحة الميناء الاصطناعية للوظائف العامة والبحوث في المملكة العربية السعودية"
        }
        return longNames ? "Synthetic Harbor public careers and product research board in Saudi Arabia" : "Synthetic Harbor board"
    }

    init(root: URL) { self.root = root }

    private func job(_ id: String, city: String, title: String = "Service Designer", path: String? = nil) -> [String: ApplicationValue] {
        ["id": .string(id), "url": .string("https://example.com/synthetic/saved-comparison/" + (path ?? city.lowercased())),
         "title": .string(longNames && id != "local-comparison-c" ? longTitle : title),
         "company": .string(longNames && id != "local-comparison-c" ? longCompany : "Synthetic Harbor Studio"),
         "location": .string(city),
         "country": .string(city == "Amman" ? "JO" : "SA"), "localOnly": .bool(true)]
    }
    private func organizationSeedBytes() throws -> Data {
        var state = PhoneApplicationState()
        let companies = ["Synthetic Cedar", "Synthetic Beacon", "شركة تجريبية", ""]
        for index in 0..<120 {
            let title = index == 0 ? "Accountant 2" : index == 1 ? "Accountant 10"
                : index == 119 ? "محاسب الرواتب Payroll" : "Fictional role \(index)"
            let company = index == 2 ? "Synthetic Beacon" : index == 119 ? "شركة تجريبية" : companies[index % 4]
            let row: [String: ApplicationValue] = [
                "id": .string(String(format: "local-organization-%03d", index)),
                "url": .string("https://example.com/synthetic/saved-organization/\(index)"),
                "title": .string(title), "company": .string(company),
                "location": .string(index % 2 == 0 ? "Riyadh" : "Jeddah"),
                "country": .string("SA"), "localOnly": .bool(true)]
            state.jobs.append(row)
            if index < 3 {
                var record = PhoneOpportunityRecord(scope: PhoneRecordScope(), job: PhoneRecordJob(row))
                record.id = String(format: "CF320000-0000-4000-8000-%012d", index)
                record.updatedAt = recordedAt
                record.stage = index == 0 ? .applied : index == 1 ? .interview : .closed
                record.appliedElsewhere = record.stage.marksApplied
                record.appliedOn = record.appliedElsewhere ? "2026-11-20" : ""
                record.followUpOn = index == 0 ? "2030-01-20" : index == 1 ? "2030-01-10" : ""
                record.note = "Fictional saved organization record \(index)"
                state.applicationRecords.append(record)
            }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(state)
    }
    private func seedBytes() throws -> Data {
        if ProcessInfo.processInfo.environment["CAREER_UI_SAVED_COMPARISON"] == "organization" {
            return try organizationSeedBytes()
        }
        var a = job("local-comparison-a", city: "Riyadh")
        a["sourceName"] = .string(firstSourceName); a["checkedAt"] = .string(recordedAt)
        let mode = ProcessInfo.processInfo.environment["CAREER_UI_SAVED_COMPARISON"]
        let sameCity = mode == "same-city"
        var b = job("local-comparison-b", city: sameCity ? "Riyadh" : "Jeddah", path: sameCity ? "second-riyadh" : nil)
        if sameCity { b["company"] = .string("Synthetic Beacon Studio") }
        let c = job("local-comparison-c", city: "Amman", title: "Support coordinator")
        var state = PhoneApplicationState()
        state.jobs = [a, b, c]
        var first = PhoneOpportunityRecord(scope: PhoneRecordScope(), job: PhoneRecordJob(a))
        first.id = recordA; first.updatedAt = recordedAt
        first.stage = .applied; first.appliedElsewhere = true
        first.appliedOn = "2026-11-20"; first.followUpOn = "2030-01-10"
        var second = PhoneOpportunityRecord(scope: PhoneRecordScope(), job: PhoneRecordJob(b))
        second.id = recordB; second.updatedAt = recordedAt
        second.stage = mode == "closed-filter" ? .closed : .interview
        second.appliedElsewhere = true
        second.appliedOn = "2026-11-19"; second.followUpOn = "2030-02-20"
        state.applicationRecords = [first, second]
        // Add the same optional public facts to both builds' encoded fixture.
        // The genuine before record decoder does not expose these new fields.
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as! [String: Any]
        var records = object["applicationRecords"] as! [[String: Any]]
        var firstJob = records[0]["job"] as! [String: Any]
        firstJob["sourceName"] = firstSourceName; firstJob["checkedAt"] = recordedAt
        records[0]["job"] = firstJob; object["applicationRecords"] = records
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private struct Receipt: Codable {
        let schemaVersion: Int
        let fixtureID: String
        let networkImplementation: Bool
        let seedSHA256: String
        let seedBytes: Int
        var rejectedRequests: Int
    }
    private var receiptFile: URL { root.appendingPathComponent("saved-comparison-fixture.json") }
    private func readReceipt() throws -> Receipt {
        let bytes = try Data(contentsOf: receiptFile)
        guard bytes.count <= 8_192 else { throw CocoaError(.coderInvalidValue) }
        let value = try JSONDecoder().decode(Receipt.self, from: bytes)
        guard value.schemaVersion == 1, value.fixtureID == root.lastPathComponent,
              !value.networkImplementation, (0..<64).contains(value.rejectedRequests),
              value.seedSHA256.count == 64, value.seedBytes > 0 else { throw CocoaError(.coderInvalidValue) }
        return value
    }
    func seedIfAbsent(folder: URL) throws {
        guard UUID(uuidString: root.lastPathComponent) != nil else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bytes = try seedBytes(), hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let file = folder.appendingPathComponent("phone-draft.json")
        if FileManager.default.fileExists(atPath: file.path) {
            let receipt = try readReceipt()
            guard receipt.seedSHA256 == hash, receipt.seedBytes == bytes.count else { throw CocoaError(.coderInvalidValue) }
            return
        }
        guard !FileManager.default.fileExists(atPath: receiptFile.path) else { throw CocoaError(.fileWriteFileExists) }
        try bytes.write(to: file, options: .withoutOverwriting)
        let value = Receipt(schemaVersion: 1, fixtureID: root.lastPathComponent, networkImplementation: false,
                            seedSHA256: hash, seedBytes: bytes.count, rejectedRequests: 0)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(value).write(to: receiptFile, options: .withoutOverwriting)
    }
    func request(_ route: String, method: String, body: [String: ApplicationValue]?) async throws -> [String: ApplicationValue] {
        var receipt = try readReceipt()
        guard receipt.rejectedRequests < 63 else { throw CocoaError(.coderInvalidValue) }
        receipt.rejectedRequests += 1
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(receipt).write(to: receiptFile, options: .atomic)
        throw MobileApplicationError(message: "The synthetic Saved comparison is offline. No service request is permitted.")
    }
    func invalidate() {}
}
#endif
