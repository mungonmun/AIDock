import Foundation

/// A single limit window: e.g. "Session (5 hours)" or "Weekly".
public struct UsageWindow: Codable, Hashable, Sendable {
    public let label: String
    /// Used fraction, 0...1.
    public let usedFraction: Double
    public let resetsAt: Date?

    public init(label: String, usedFraction: Double, resetsAt: Date?) {
        self.label = label
        self.usedFraction = usedFraction
        self.resetsAt = resetsAt
    }
}

/// Normalized usage state read from a provider in one go.
public struct UsageSnapshot: Codable, Hashable, Sendable {
    public let providerID: String
    public let fetchedAt: Date
    public let windows: [UsageWindow]
    public let planName: String?

    public init(providerID: String, fetchedAt: Date, windows: [UsageWindow], planName: String?) {
        self.providerID = providerID
        self.fetchedAt = fetchedAt
        self.windows = windows
        self.planName = planName
    }
}

public enum AuthState: Sendable, Equatable {
    case signedOut, signedIn, expired
}

/// Contract implemented by every provider adapter. The UI only knows about this.
public protocol UsageProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    func authState() async -> AuthState
    func signIn() async throws
    func fetch() async throws -> UsageSnapshot
}

/// An app to show in the panel.
public struct DockedApp: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var bundleID: String
    /// The provider's ID if usage data is connected.
    public var providerID: String?

    public init(id: UUID = UUID(), bundleID: String, providerID: String? = nil) {
        self.id = id
        self.bundleID = bundleID
        self.providerID = providerID
    }
}
