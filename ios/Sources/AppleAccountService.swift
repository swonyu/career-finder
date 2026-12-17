import Foundation
import CryptoKit

/// A short-lived Apple account grant never becomes a phone session or a stored credential.
struct AppleAccountService: Sendable {
    struct Overview: Equatable, Sendable {
        let sessions: [Session]
        let documents: [Document]
        let canRecover: Bool
    }

    struct Session: Identifiable, Equatable, Sendable {
        let id: String
        let createdAt: Date
        let expiresAt: Date
        let reference: String
    }

    struct Document: Identifiable, Equatable, Sendable {
        let name: String
        let sha256: String
        let bytes: Int
        let available: Bool
        let removable: Bool
        var id: String { sha256 }
    }

    struct Recovery: Equatable, Sendable {
        let recovered: Int
        let retryRequired: Int
    }

    enum Failure: Error, Equatable {
        case invalid, unavailable, expired, changed, missing, busy, deleting, limited, uncertain, integrity, documentChanged, tooLarge
    }

    private enum Action: String {
        case overview, disconnect, remove, recover, export, document
        var mutates: Bool { self == .disconnect || self == .remove || self == .recover }
        var resultLimit: Int {
            switch self {
            case .export: return 32 * 1024 * 1024
            case .document: return MobileApplicationPolicy.maximumResumeBytes
            default: return AppleAccountService.metadataLimit
            }
        }
        var attachment: String? {
            switch self {
            case .export: return "attachment; filename=\"career-finder-records.json\""
            case .document: return "attachment; filename=\"career-finder-cv.pdf\""
            default: return nil
            }
        }
    }

    private typealias Fields = [String: ApplicationValue]
    private static let metadataLimit = 16_384
    private let workspace: String
    private let ticket: String

    init(workspace: String, ticket: String) throws {
        guard Self.uuid(workspace), Self.hex(ticket) else { throw Failure.invalid }
        self.workspace = workspace
        self.ticket = ticket
    }

    func overview() async throws -> Overview {
        try await perform(.overview) { data in
            let reply = try Self.json(data, keys: ["ok", "sessions", "documents", "canRecover"])
            guard case .array(let rows)? = reply["sessions"], rows.count <= 10,
                  case .bool(let canRecover)? = reply["canRecover"] else { throw Failure.invalid }
            let sessions = try rows.map { row -> Session in
                let fields = row.object
                guard Set(fields.keys) == ["id", "createdAt", "expiresAt", "reference"],
                      let id = fields["id"]?.string, Self.uuid(id),
                      let reference = fields["reference"]?.string, Self.hex(reference),
                      let start = Self.date(fields["createdAt"]), let end = Self.date(fields["expiresAt"]),
                      start < end else { throw Failure.invalid }
                return Session(id: id, createdAt: start, expiresAt: end, reference: reference)
            }
            guard Set(sessions.map(\.id)).count == sessions.count,
                  Set(sessions.map(\.reference)).count == sessions.count else { throw Failure.invalid }
            return Overview(sessions: sessions, documents: try Self.documents(reply["documents"]), canRecover: canRecover)
        }
    }

    func disconnect(_ session: Session) async throws {
        guard Self.uuid(session.id), Self.hex(session.reference), session.createdAt < session.expiresAt else {
            throw Failure.invalid
        }
        try await perform(.disconnect, target: session.id) { data in
            let reply = try Self.json(data, keys: ["ok", "disconnected"])
            guard reply["disconnected"] == .bool(true) else { throw Failure.invalid }
        }
    }

    func remove(_ document: Document) async throws {
        guard document.removable else { throw Failure.busy }
        guard Self.valid(document) else { throw Failure.invalid }
        try await perform(.remove, target: document.sha256) { data in
            let reply = try Self.json(data, keys: ["ok", "removed"])
            guard reply["removed"] == .bool(true) else { throw Failure.invalid }
        }
    }

    func recover() async throws -> Recovery {
        try await perform(.recover) { data in
            let reply = try Self.json(data, keys: ["ok", "recovered", "retryRequired"])
            guard let recovered = reply["recovered"]?.integer, (0...5).contains(recovered),
                  let retry = reply["retryRequired"]?.integer, (0...(5 - recovered)).contains(retry) else {
                throw Failure.invalid
            }
            return Recovery(recovered: recovered, retryRequired: retry)
        }
    }

    func download(_ document: Document) async throws -> Data {
        guard document.available else { throw Failure.missing }
        guard Self.valid(document) else { throw Failure.invalid }
        return try await perform(.document, target: document.sha256, byteLimit: document.bytes) { data in
            guard data.count == document.bytes, data.count >= 8, data.starts(with: "%PDF-".utf8),
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == document.sha256 else {
                throw Failure.integrity
            }
            return data
        }
    }

    func export() async throws -> Data {
        try await perform(.export) { data in
            let reply = try Self.json(data, keys: ["ok", "schemaVersion", "workspaceId", "exportedAt", "profile",
                                                  "jobs", "plans", "attempts", "documents", "includesPDFBytes"])
            guard reply["workspaceId"] == .string(workspace) else { throw Failure.changed }
            guard reply["schemaVersion"]?.integer == 1, reply["includesPDFBytes"] == .bool(false),
                  data.range(of: Data(ticket.utf8)) == nil,
                  Self.date(reply["exportedAt"]) != nil, Self.profile(reply["profile"]) else { throw Failure.invalid }
            _ = try Self.documents(reply["documents"])
            for (key, limit) in [("jobs", 200), ("plans", 100), ("attempts", 500)] {
                guard case .array(let rows)? = reply[key], rows.count <= limit else { throw Failure.invalid }
                var ids = Set<String>()
                for row in rows {
                    guard let id = row.object["id"]?.string, Self.uuid(id), ids.insert(id).inserted,
                          Self.validRecord(row.object, kind: key) else { throw Failure.invalid }
                }
            }
            return data
        }
    }

    private static func uuid(_ text: String) -> Bool {
        text.utf8.count == 36 && UUID(uuidString: text)?.uuidString.lowercased() == text
    }

    private static func hex(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func date(_ value: ApplicationValue?) -> Date? {
        guard let text = value?.string, text.utf8.count == 24, text.hasSuffix("Z") else { return nil }
        return ApplicationReadWire.date(text)
    }

    // The name is display metadata, never an on-disk path. Keep Arabic, combining marks and emoji.
    private static func pdfName(_ text: String) -> String? {
        let normalized = text.precomposedStringWithCanonicalMapping
        guard text.utf16.count <= 180, ApplicationReadWire.originalFilenameValid(Array(normalized.utf16)),
              !normalized.unicodeScalars.contains(where: {
                  (0x80...0x9F).contains($0.value) || (0x2028...0x202E).contains($0.value)
                      || (0x2066...0x2069).contains($0.value) || [0x061C, 0x200E, 0x200F, 0xFEFF].contains($0.value)
              }) else { return nil }
        return String(normalized.dropLast(4)) + ".pdf"
    }

    private static func valid(_ document: Document) -> Bool {
        hex(document.sha256) && (1...MobileApplicationPolicy.maximumResumeBytes).contains(document.bytes)
            && pdfName(document.name) != nil
    }

    private static func documents(_ value: ApplicationValue?) throws -> [Document] {
        guard case .array(let rows)? = value, rows.count <= 5 else { throw Failure.invalid }
        var hashes = Set<String>()
        return try rows.map { row in
            let fields = row.object
            guard Set(fields.keys) == ["name", "sha256", "bytes", "available", "removable"],
                  let raw = fields["name"]?.string, let name = pdfName(raw),
                  let hash = fields["sha256"]?.string, hex(hash), hashes.insert(hash).inserted,
                  let bytes = fields["bytes"]?.integer, (1...MobileApplicationPolicy.maximumResumeBytes).contains(bytes),
                  case .bool(let available)? = fields["available"], case .bool(let removable)? = fields["removable"]
            else { throw Failure.invalid }
            return Document(name: name, sha256: hash, bytes: bytes, available: available, removable: removable)
        }
    }

    private static func profile(_ value: ApplicationValue?) -> Bool {
        guard case .object(let fields)? = value else { return false }
        let strings = ["firstName", "lastName", "email", "phone", "city", "country", "headline", "experienceLevel", "website", "linkedin"]
        let lists = ["skills", "targetRoles", "targetCountries", "workModes"]
        guard Set(fields.keys) == Set(strings + lists + ["resume", "revision"]),
              strings.allSatisfy({ fields[$0]?.string != nil }), let revision = fields["revision"]?.integer, revision >= 0,
              lists.allSatisfy({ key in
                  guard case .array(let items)? = fields[key] else { return false }
                  return items.allSatisfy { $0.string != nil }
              }) else { return false }
        return resume(fields["resume"])
    }

    private static func resume(_ value: ApplicationValue?) -> Bool {
        if value == .null { return true }
        guard case .object(let cv)? = value, Set(cv.keys) == ["name", "mime", "size", "sha256"],
              let name = cv["name"]?.string, pdfName(name) != nil, cv["mime"] == .string("application/pdf"),
              let hash = cv["sha256"]?.string, hex(hash), let size = cv["size"]?.integer else { return false }
        return (1...MobileApplicationPolicy.maximumResumeBytes).contains(size)
    }

    // Historical attempts can contain nullable fields. Restrict their wire keys recursively so a
    // new server field cannot quietly add account identifiers, tickets, session metadata or PDF data.
    private static let jobKeys: Set<String> = [
        "id", "key", "provider", "url", "title", "company", "location", "country", "region", "site",
        "postingId", "workMode", "metadataHash"
    ]
    private static let planKeys: Set<String> = [
        "id", "digest", "profileRevision", "createdAt", "expiresAt", "stopped", "approvedAt", "approvalGeneration", "items"
    ]
    private static let attemptKeys: Set<String> = [
        "id", "attemptId", "planId", "jobId", "provider", "region", "employerSite", "site", "postingId", "company",
        "title", "url", "state", "createdAt", "dispatchedAt", "confirmedAt", "applicationId", "profileRevision", "resumeName",
        "resumeSHA256", "payloadSHA256", "requirementsRevision", "responseSHA256", "mode", "evidenceMode", "retryAt",
        "dispatchCount", "error", "submittedProfile", "answers", "requirements"
    ]
    private static let nestedKeys: [String: Set<String>] = [
        "items": ["jobId", "job", "title", "company", "state", "reason", "payloadSummary", "resume",
                  "privacyPolicyUrl", "requirementsRevision", "attemptId", "applicationId", "retryAt"],
        "job": ["id", "title", "company", "url", "location", "country"],
        "payloadSummary": ["name", "email", "phone", "website", "linkedin", "comments", "consentStore", "consentMarketing"],
        "answers": ["comments", "consentStore", "consentMarketing"],
        "requirements": ["revision", "reviewedAt", "expiresAt", "hasCustomQuestions", "requiredFields", "privacyPolicyUrl"],
        "error": ["code", "message"]
    ]

    private static func validRecord(_ fields: Fields, kind: String) -> Bool {
        let allowed: Set<String>
        switch kind {
        case "jobs":
            guard fields["url"]?.string != nil, fields["title"]?.string != nil else { return false }
            allowed = jobKeys
        case "plans":
            guard case .array(let items)? = fields["items"], items.count <= 20,
                  let digest = fields["digest"]?.string, hex(digest) else { return false }
            allowed = planKeys
        case "attempts":
            guard fields["attemptId"] == fields["id"], fields["submittedProfile"] != nil else { return false }
            allowed = attemptKeys
        default:
            guard let keys = nestedKeys[kind] else { return false }
            allowed = keys
        }
        return fields.allSatisfy { key, value in
            guard allowed.contains(key) else { return false }
            if key == "submittedProfile" { return profile(value) }
            if key == "resume" { return resume(value) }
            if key == "resumeName" { return value == .null || value.string.flatMap(pdfName) != nil }
            switch value {
            case .object(let child):
                return validRecord(child, kind: key)
            case .array(let items):
                if key == "requiredFields" { return items.allSatisfy { $0.string != nil } }
                return key == "items" && items.allSatisfy {
                    if case .object(let item) = $0 { return validRecord(item, kind: "items") }
                    return false
                }
            default: return true
            }
        }
    }

    private static func json(_ data: Data, keys: Set<String>) throws -> Fields {
        guard let reply = try? JSONDecoder().decode(Fields.self, from: data),
              Set(reply.keys) == keys, reply["ok"] == .bool(true) else { throw Failure.invalid }
        // JSONDecoder otherwise keeps just one occurrence of a duplicate key. The exact bytes
        // of an export are shared, so reject any discarded members, including in nested objects.
        var quoted = false, escaped = false, members = 0
        for byte in data {
            if escaped { escaped = false }
            else if quoted && byte == 92 { escaped = true }
            else if byte == 34 { quoted.toggle() }
            else if !quoted && byte == 58 { members += 1 }
            else if byte == 0 { throw Failure.invalid }
        }
        func count(_ value: ApplicationValue) -> Int {
            switch value {
            case .object(let object): return object.values.reduce(object.count) { $0 + count($1) }
            case .array(let values): return values.reduce(0) { $0 + count($1) }
            default: return 0
            }
        }
        guard members == count(.object(reply)) else { throw Failure.invalid }
        return reply
    }

    private static func failure(status: Int, data: Data, mutates: Bool) -> Failure {
        guard let reply = try? JSONDecoder().decode(Fields.self, from: data), Set(reply.keys) == ["ok", "error"],
              reply["ok"] == .bool(false), case .object(let error)? = reply["error"],
              Set(error.keys) == ["code", "message"], error["message"]?.string != nil,
              let code = error["code"]?.string else { return mutates ? .uncertain : .unavailable }
        switch (status, code) {
        case (401, "invalid_ticket"): return .expired
        case (404, "account_not_found"), (404, "file_not_found"): return .missing
        case (409, "account_changed"): return .changed
        case (409, "document_changed"): return .documentChanged
        case (409, "account_deleting"): return .deleting
        // Retiring one interrupted upload can also leave a file deletion pending.
        case (503, "deletion_pending"): return .uncertain
        case (409, "resume_in_use"), (409, "upload_in_progress"), (409, "upload_retired"): return .busy
        case (413, "export_too_large"): return .tooLarge
        case (422, "invalid_identifier"), (422, "invalid_action"): return .invalid
        case (429, "rate_limited"): return .limited
        case (503, "file_unavailable"), (503, "auth_unavailable"),
             (503, "file_storage_unavailable"), (503, "export_unavailable"): return .unavailable
        default: return mutates ? .uncertain : .unavailable
        }
    }

    static func configuration(timeout: TimeInterval) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource = timeout
        #if APPLE_ACCOUNT_CHECKS
        // The standalone host check replaces all HTTP(S) traffic with its in-memory fixture.
        config.protocolClasses = [AppleAccountStub.self]
        #endif
        return config
    }

    private func perform<Output>(_ action: Action, target: String? = nil, byteLimit: Int? = nil,
                                 validate: (Data) throws -> Output) async throws -> Output {
        try Task.checkCancellation()
        let url = URL(string: MobileApplicationPolicy.hostedServiceOrigin + "/api/auth/apple/account")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(action == .document ? "application/pdf, application/json" : "application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        var fields = ["accountTicket": ticket, "expectedWorkspaceId": workspace, "action": action.rawValue]
        if let target { fields[action == .disconnect ? "sessionId" : "sha256"] = target }
        request.httpBody = try JSONEncoder().encode(fields)
        guard (request.httpBody?.count ?? 0) <= 1_024 else { throw Failure.invalid }

        let session = URLSession(configuration: Self.configuration(timeout: request.timeoutInterval),
                                 delegate: ApplicationNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let malformed = action.mutates ? Failure.uncertain : .invalid
        do {
            guard !MobileApplicationPolicy.isPlaceholder(request.url) else { throw URLError(.notConnectedToInternet) }
            let (stream, response) = try await session.bytes(for: request)
            defer { stream.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.url == request.url else { throw malformed }
            let success = http.statusCode == 200
            let pdf = success && action == .document
            let type = http.value(forHTTPHeaderField: "Content-Type")?.lowercased()
            let validJSON = type == "application/json" || type == "application/json; charset=utf-8" || type == "application/json;charset=utf-8"
            guard pdf ? type == "application/pdf" : validJSON,
                  http.value(forHTTPHeaderField: "Content-Disposition") == (success ? action.attachment : nil) else {
                throw malformed
            }
            let limit = success ? min(byteLimit ?? action.resultLimit, action.resultLimit) : Self.metadataLimit
            let overflow = pdf ? Failure.integrity : success && action == .export ? Failure.tooLarge : malformed
            guard response.expectedContentLength <= limit else { throw overflow }
            var data = Data()
            if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
            for try await byte in stream {
                guard data.count < limit else { throw overflow }
                if data.count.isMultiple(of: 65_536) { try Task.checkCancellation() }
                data.append(byte)
            }
            try Task.checkCancellation()
            guard success else {
                throw Self.failure(status: http.statusCode, data: data, mutates: action.mutates)
            }
            do {
                let output = try validate(data)
                try Task.checkCancellation()
                return output
            } catch Failure.invalid { throw malformed }
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if let failure = error as? Failure { throw failure }
            throw action.mutates ? Failure.uncertain : .unavailable
        }
    }
}
