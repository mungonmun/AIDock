import Foundation
import Observation

/// Holds the last successful data from providers; the panel and the Dock icon read from here.
@MainActor
@Observable
public final class UsageStore {
    public struct ProviderInfo: Identifiable, Sendable, Equatable {
        public let id: String
        public let displayName: String
    }

    public private(set) var snapshots: [String: UsageSnapshot] = [:]
    /// Providers whose last refresh failed, with the error text.
    public private(set) var errors: [String: String] = [:]
    public let providerInfos: [ProviderInfo]

    @ObservationIgnored private let providers: [any UsageProvider]

    /// `initialSnapshots`: previously known data (e.g. read from disk) to show immediately at launch.
    public init(providers: [any UsageProvider], initialSnapshots: [UsageSnapshot] = []) {
        self.providers = providers
        self.snapshots = Dictionary(initialSnapshots.map { ($0.providerID, $0) }, uniquingKeysWith: { _, last in last })
        self.providerInfos = providers.map { ProviderInfo(id: $0.id, displayName: $0.displayName) }
    }

    /// Refreshes all providers. If one provider fails, the others are unaffected
    /// and the failing one's last successful data stays in place.
    public func refresh() async {
        for provider in providers {
            do {
                snapshots[provider.id] = try await provider.fetch()
                errors[provider.id] = nil
            } catch {
                errors[provider.id] = String(describing: error)
            }
        }
    }

    public func tileState(warningThreshold: Double, criticalThreshold: Double) -> TileState {
        TileState.make(
            snapshots: Array(snapshots.values),
            warningThreshold: warningThreshold,
            criticalThreshold: criticalThreshold
        )
    }
}
