import AIDockCore
import Foundation
import WebKit

/// Reads Claude usage from the claude.ai session the user signed in to.
/// The URL comes from a real usage request observed in the session (`/api/organizations/{org}/usage`);
/// the request runs in the site's own page context with the session cookies. The body is never written to disk or logged.
@MainActor
final class ClaudeUsageProvider: UsageProvider {
    enum FetchError: Error, CustomStringConvertible {
        case notSignedIn, pageNotLoaded, http(Int), badResponse

        var description: String {
            switch self {
            case .notSignedIn: L("Not signed in to Claude")
            case .pageNotLoaded: L("Could not load the claude.ai page")
            case .http(let code): L("claude.ai returned HTTP %ld", code)
            case .badResponse: L("Could not read the claude.ai response")
            }
        }
    }

    nonisolated let id = "claude"
    nonisolated let displayName = "Claude"

    private let session: ClaudeWebSession
    private let defaults: UserDefaults

    init(session: ClaudeWebSession, defaults: UserDefaults) {
        self.session = session
        self.defaults = defaults
    }

    /// The most recently observed organization (the list is ordered oldest to newest).
    private var organizationID: String? {
        (defaults.stringArray(forKey: ClaudeWebSession.observedUsageURLsKey) ?? [])
            .reversed().lazy.compactMap(ClaudeUsageParser.organizationID(fromUsageURL:)).first
    }

    func authState() async -> AuthState { organizationID == nil ? .signedOut : .signedIn }

    func signIn() async throws {}

    func fetch() async throws -> UsageSnapshot {
        guard let org = organizationID else { throw FetchError.notSignedIn }
        guard await session.ensureClaudePageLoaded() else { throw FetchError.pageNotLoaded }

        let script = """
        const r = await fetch('/api/organizations/' + org + '/usage', {credentials: 'include', headers: {'Accept': 'application/json'}});
        return JSON.stringify({status: r.status, body: await r.text()});
        """
        let result = try await session.webView.callAsyncJavaScript(
            script, arguments: ["org": org], in: nil, contentWorld: .page)
        guard let text = result as? String,
              let envelope = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let status = envelope["status"] as? Int,
              let body = envelope["body"] as? String else { throw FetchError.badResponse }
        guard status == 200 else { throw status == 401 || status == 403 ? FetchError.notSignedIn : FetchError.http(status) }
        return try ClaudeUsageParser.snapshot(from: Data(body.utf8), fetchedAt: Date())
    }
}
