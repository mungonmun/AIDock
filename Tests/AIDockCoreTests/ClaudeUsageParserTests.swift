import Foundation
import Testing
@testable import AIDockCore

@Suite struct ClaudeUsageParserTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func parsesFiveHourAndSevenDay() throws {
        let json = """
        {"five_hour":{"utilization":32,"resets_at":"2026-11-16T14:10:00.096988+00:00"},
         "seven_day":{"utilization":42,"resets_at":"2026-11-21T07:00:00+00:00"},
         "seven_day_oauth_apps":null}
        """
        let snapshot = try ClaudeUsageParser.snapshot(from: Data(json.utf8), fetchedAt: now)
        #expect(snapshot.providerID == "claude")
        #expect(snapshot.windows.map(\.label) == ["Session (5 hours)", "Weekly"])
        #expect(snapshot.windows[0].usedFraction == 0.32)
        #expect(snapshot.windows[1].usedFraction == 0.42)
        #expect(snapshot.windows[0].resetsAt != nil)
        #expect(snapshot.windows[1].resetsAt != nil)
    }

    @Test func skipsNullWindowsAndClamps() throws {
        let json = #"{"five_hour":null,"seven_day":{"utilization":130,"resets_at":null}}"#
        let snapshot = try ClaudeUsageParser.snapshot(from: Data(json.utf8), fetchedAt: now)
        #expect(snapshot.windows.count == 1)
        #expect(snapshot.windows[0].usedFraction == 1)
        #expect(snapshot.windows[0].resetsAt == nil)
    }

    @Test func throwsWhenNoWindowsOrBadJSON() {
        #expect(throws: ClaudeUsageParser.ParseError.noWindows) {
            try ClaudeUsageParser.snapshot(from: Data("{}".utf8), fetchedAt: now)
        }
        #expect(throws: ClaudeUsageParser.ParseError.invalidJSON) {
            try ClaudeUsageParser.snapshot(from: Data("nope".utf8), fetchedAt: now)
        }
    }

    @Test func extractsOrganizationID() {
        let id = "51009760-c425-4285-b76b-539dfaccfba0"
        #expect(ClaudeUsageParser.organizationID(fromUsageURL: "https://claude.ai/api/organizations/\(id)/usage?skip_spend=1") == id)
        #expect(ClaudeUsageParser.organizationID(fromUsageURL: "https://claude.ai/api/other") == nil)
    }
}
