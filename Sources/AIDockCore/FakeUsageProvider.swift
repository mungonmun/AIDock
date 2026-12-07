import Foundation

/// Provider that produces fake data for phases 1-2. Never touches the network.
/// Usage grows by 1% on every `fetch()` call, so refreshes are visible.
public actor FakeUsageProvider: UsageProvider {
    public struct Seed: Sendable {
        public let label: String
        public let startFraction: Double
        public let resetsIn: TimeInterval

        public init(label: String, startFraction: Double, resetsIn: TimeInterval) {
            self.label = label
            self.startFraction = startFraction
            self.resetsIn = resetsIn
        }
    }

    public nonisolated let id: String
    public nonisolated let displayName: String
    private let seeds: [Seed]
    private let step: Double
    private let now: @Sendable () -> Date
    private var fetchCount = 0

    public init(
        id: String,
        displayName: String,
        seeds: [Seed],
        step: Double = 0.01,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.id = id
        self.displayName = displayName
        self.seeds = seeds
        self.step = step
        self.now = now
    }

    public func authState() async -> AuthState { .signedIn }

    public func signIn() async throws {}

    public func fetch() async throws -> UsageSnapshot {
        let drift = step * Double(fetchCount)
        fetchCount += 1
        let date = now()
        let windows = seeds.map { seed in
            UsageWindow(
                label: seed.label,
                usedFraction: min(1, max(0, seed.startFraction + drift)),
                resetsAt: date.addingTimeInterval(seed.resetsIn)
            )
        }
        return UsageSnapshot(providerID: id, fetchedAt: date, windows: windows, planName: L("Fake data"))
    }
}

extension FakeUsageProvider {
    public static func claude() -> FakeUsageProvider {
        FakeUsageProvider(id: "claude", displayName: "Claude", seeds: [
            Seed(label: L("Session (5 hours)"), startFraction: 0.62, resetsIn: 2 * 3600),
            Seed(label: L("Weekly"), startFraction: 0.40, resetsIn: 3 * 86400),
        ])
    }

    public static func chatgpt() -> FakeUsageProvider {
        FakeUsageProvider(id: "chatgpt", displayName: "ChatGPT", seeds: [
            Seed(label: L("Session"), startFraction: 0.25, resetsIn: 3600),
            Seed(label: L("Weekly"), startFraction: 0.10, resetsIn: 5 * 86400),
        ])
    }
}
