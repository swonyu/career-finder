import Foundation

enum CareerFeed {
    static func saudiDay(_ date: Date) -> String {
        let format = dayFormatter()
        return format.string(from: date)
    }

    private static func dayFormatter() -> DateFormatter {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = TimeZone(identifier: "Asia/Riyadh")
        format.dateFormat = "yyyy-MM-dd"
        format.isLenient = false
        return format
    }

    static func parsedDate(_ value: String) -> Date? {
        if value.count != 10 { return isoDate(value) }
        let format = dayFormatter()
        guard let date = format.date(from: value), format.string(from: date) == value else { return nil }
        return date
    }

    static func isoDate(_ value: String) -> Date? {
        let grammar = "^[0-9]{4}-[0-9]{2}-[0-9]{2}T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\\.[0-9]+)?(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])\\z"
        guard value.count <= 80, value.range(of: grammar, options: .regularExpression) != nil,
              parsedDate(String(value.prefix(10))) != nil else { return nil }
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    static func dateIsEligible(_ value: String, now: Date, closing: Bool) -> Bool {
        if value.isEmpty { return true }
        guard let parsed = parsedDate(value) else { return false }
        if value.count == 10 { return closing ? value >= saudiDay(now) : value <= saudiDay(now) }
        return closing ? parsed >= now : parsed <= now
    }

    static func json(_ request: URLRequest, session: URLSession) async throws -> [String: Any] {
        let data = try await responseData(request, session: session)
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw FeedError.invalidResponse }
        return value
    }

    static func responseData(_ request: URLRequest, session: URLSession, limit: Int = 8_000_000) async throws -> Data {
        guard !MobileApplicationPolicy.isPlaceholder(request.url) else { throw URLError(.notConnectedToInternet) }
        let (bytes, response) = try await session.bytes(for: request)
        // Cancel rejected/oversized streams rather than buffering the entire response first.
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw FeedError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw FeedError.http(http.statusCode) }
        guard response.expectedContentLength<=limit else {throw FeedError.tooLarge}
        var data=Data()
        data.reserveCapacity(min(max(Int(response.expectedContentLength),0),limit))
        for try await byte in bytes {
            guard data.count<limit else {throw FeedError.tooLarge}
            data.append(byte)
        }
        try Task.checkCancellation()
        return data
    }

    private enum FeedError: LocalizedError {
        case invalidResponse, tooLarge, http(Int)
        var errorDescription: String? {
            switch self {
            case .invalidResponse: return "The employer returned an unreadable response."
            case .tooLarge: return "The employer response exceeded the safe size limit."
            case .http(let status): return "Employer request failed (HTTP \(status))."
            }
        }
    }
}
