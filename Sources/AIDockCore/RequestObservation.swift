import Foundation

/// Helpers to document the provider site's own network requests (the "no invented endpoints" rule).
/// Everything recorded is stripped of personal data: IDs and free text become placeholders,
/// only structure (keys, types), numbers and dates remain.
public enum RequestObservation {
    private static let uuidPattern = "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"

    /// Replaces IDs and query values in the URL with placeholders.
    public static func sanitizeURL(_ string: String) -> String {
        guard var components = URLComponents(string: string) else { return "{invalid-url}" }
        let queryNames = components.queryItems?.map(\.name) ?? []
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        guard let plain = components.string else { return "{invalid-url}" }
        // Placeholders written into URL components get percent-encoded, so they are replaced last, in plain text.
        let base = plain.replacingOccurrences(of: uuidPattern, with: "{uuid}", options: .regularExpression)
        // Curly braces in the placeholder are not valid query characters; append the query by hand.
        return queryNames.isEmpty ? base : base + "?" + queryNames.map { "\($0)={v}" }.joined(separator: "&")
    }

    /// Structure of a JSON value: key → type for objects, the first element's structure for arrays.
    public static func shape(of value: Any) -> Any {
        switch value {
        case let dictionary as [String: Any]:
            var result: [String: Any] = [:]
            for (key, item) in dictionary { result[sanitizeKey(key)] = shape(of: item) }
            return result
        case let array as [Any]:
            return array.first.map { [shape(of: $0)] } ?? []
        case is NSNull:
            return "null"
        case let number as NSNumber:
            return isBoolean(number) ? "bool" : "number"
        case let string as String:
            return isDate(string) ? "date" : "string"
        default:
            return "unknown"
        }
    }

    /// Sanitized copy of the body: numbers, booleans, null and dates remain;
    /// other strings become "<string>". Arrays are limited to at most `arrayLimit` elements.
    public static func sanitizedBody(_ value: Any, arrayLimit: Int = 20) -> Any {
        switch value {
        case let dictionary as [String: Any]:
            var result: [String: Any] = [:]
            for (key, item) in dictionary { result[sanitizeKey(key)] = sanitizedBody(item, arrayLimit: arrayLimit) }
            return result
        case let array as [Any]:
            return array.prefix(arrayLimit).map { sanitizedBody($0, arrayLimit: arrayLimit) }
        case let string as String:
            return isDate(string) ? string : "<string>"
        default:
            return value
        }
    }

    static func sanitizeKey(_ key: String) -> String {
        if key.contains("@") { return "{email}" }
        if key.range(of: "^\(uuidPattern)$", options: .regularExpression) != nil { return "{uuid}" }
        return key
    }

    static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    /// ISO 8601 date-time (with or without fractional seconds).
    public static func isDate(_ string: String) -> Bool {
        parseDate(string) != nil
    }

    public static func parseDate(_ string: String) -> Date? {
        guard string.count >= 20, string.count <= 40 else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: string) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: string)
    }
}
