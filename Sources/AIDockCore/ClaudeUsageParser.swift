import Foundation

/// Converts the claude.ai `/api/organizations/{org}/usage` response into a normalized `UsageSnapshot`.
///
/// The response format comes from a real response observed in the user's own session (`observations.json`):
/// the `five_hour` and `seven_day` objects carry `utilization` (0-100 percent) and `resets_at` (ISO 8601).
/// Unknown or empty (`null`) windows are skipped; if there are no windows at all, an error is thrown.
public enum ClaudeUsageParser {
    public enum ParseError: Error, Equatable, CustomStringConvertible {
        case invalidJSON
        /// The response is valid but `five_hour`/`seven_day` are empty: the site currently reports no limit for this account.
        case noWindows

        public var description: String {
            switch self {
            case .invalidJSON: L("Could not read the claude.ai response")
            case .noWindows: L("claude.ai currently reports no usage limit for this account")
            }
        }
    }

    private static var windowKeys: [(key: String, label: String)] {
        [
            ("five_hour", L("Session (5 hours)")),
            ("seven_day", L("Weekly")),
        ]
    }

    public static func snapshot(from data: Data, fetchedAt: Date) throws -> UsageSnapshot {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ParseError.invalidJSON
        }
        var windows: [UsageWindow] = []
        for (key, label) in windowKeys {
            guard let window = object[key] as? [String: Any],
                  let utilization = (window["utilization"] as? NSNumber)?.doubleValue else { continue }
            let resets = (window["resets_at"] as? String).flatMap(RequestObservation.parseDate)
            windows.append(UsageWindow(label: label, usedFraction: min(1, max(0, utilization / 100)), resetsAt: resets))
        }
        guard !windows.isEmpty else { throw ParseError.noWindows }
        return UsageSnapshot(providerID: "claude", fetchedAt: fetchedAt, windows: windows, planName: nil)
    }

    /// Extracts the organization ID from the saved usage URL: `/api/organizations/<uuid>/usage`.
    public static func organizationID(fromUsageURL url: String) -> String? {
        guard let range = url.range(of: "/api/organizations/[0-9a-fA-F-]{36}/usage", options: .regularExpression) else { return nil }
        return String(url[range]).split(separator: "/").dropFirst(2).first.map(String.init)
    }
}
