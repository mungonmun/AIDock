import Foundation
import Testing
@testable import AIDockCore

private struct FailingProvider: UsageProvider {
    struct Failure: Error {}
    let id: String
    let displayName = "Broken"
    func authState() async -> AuthState { .expired }
    func signIn() async throws {}
    func fetch() async throws -> UsageSnapshot { throw Failure() }
}

/// Succeeds on the first call, fails on later ones.
private actor FlakyProvider: UsageProvider {
    struct Failure: Error {}
    nonisolated let id = "flaky"
    nonisolated let displayName = "Flaky"
    private var calls = 0
    func authState() async -> AuthState { .signedIn }
    func signIn() async throws {}
    func fetch() async throws -> UsageSnapshot {
        calls += 1
        guard calls == 1 else { throw Failure() }
        return UsageSnapshot(
            providerID: id,
            fetchedAt: Date(timeIntervalSince1970: 0),
            windows: [UsageWindow(label: "Session", usedFraction: 0.5, resetsAt: nil)],
            planName: nil
        )
    }
}

private func snapshot(_ id: String, _ fractions: [Double]) -> UsageSnapshot {
    UsageSnapshot(
        providerID: id,
        fetchedAt: Date(timeIntervalSince1970: 0),
        windows: fractions.map { UsageWindow(label: "w", usedFraction: $0, resetsAt: nil) },
        planName: nil
    )
}

@Suite struct TileStateTests {
    @Test func emptyWhenNoData() {
        #expect(TileState.make(snapshots: []) == .empty)
        #expect(TileState.make(snapshots: [snapshot("a", [])]) == .empty)
        #expect(TileState.empty.remainingPercentText == nil)
    }

    @Test func picksFullestWindowAcrossProviders() {
        let state = TileState.make(snapshots: [snapshot("chatgpt", [0.25, 0.10]), snapshot("claude", [0.62, 0.40])])
        #expect(state.providerID == "claude")
        #expect(state.usedFraction == 0.62)
        #expect(state.remainingPercentText == "38")
        #expect(state.level == .normal)
    }

    @Test func tieIsStableRegardlessOfInputOrder() {
        let a = TileState.make(snapshots: [snapshot("b", [0.5]), snapshot("a", [0.5])])
        let b = TileState.make(snapshots: [snapshot("a", [0.5]), snapshot("b", [0.5])])
        #expect(a.providerID == "a")
        #expect(a == b)
    }

    @Test(arguments: [
        (0.79, UsageLevel.normal), (0.80, .warning), (0.94, .warning), (0.95, .critical), (1.0, .critical),
    ])
    func thresholds(used: Double, expected: UsageLevel) {
        #expect(TileState.make(snapshots: [snapshot("a", [used])]).level == expected)
    }

    @Test func clampsOutOfRangeFractions() {
        #expect(TileState.make(snapshots: [snapshot("a", [1.7])]).usedFraction == 1)
        #expect(TileState.make(snapshots: [snapshot("a", [-0.3])]).remainingPercentText == "100")
    }
}

@Suite struct FakeProviderTests {
    @Test func driftsOnePercentPerFetchAndStaysInRange() async throws {
        let fixed = Date(timeIntervalSince1970: 1_000)
        let provider = FakeUsageProvider(
            id: "x",
            displayName: "X",
            seeds: [.init(label: "Session", startFraction: 0.98, resetsIn: 60)],
            now: { fixed }
        )
        let first = try await provider.fetch()
        #expect(first.providerID == "x")
        #expect(first.fetchedAt == fixed)
        #expect(first.windows[0].usedFraction == 0.98)
        #expect(first.windows[0].resetsAt == fixed.addingTimeInterval(60))

        var last = first
        for _ in 0..<5 { last = try await provider.fetch() }
        #expect(last.windows[0].usedFraction == 1.0)
    }
}

@MainActor
@Suite struct UsageStoreTests {
    @Test func failingProviderDoesNotBlockOthers() async {
        let store = UsageStore(providers: [FailingProvider(id: "bad"), FakeUsageProvider.claude()])
        await store.refresh()
        #expect(store.snapshots["bad"] == nil)
        #expect(store.errors["bad"] != nil)
        #expect(store.snapshots["claude"] != nil)
        #expect(store.errors["claude"] == nil)
        #expect(store.providerInfos.map(\.id) == ["bad", "claude"])
    }

    @Test func keepsLastGoodSnapshotAfterFailure() async {
        let store = UsageStore(providers: [FlakyProvider()])
        await store.refresh()
        let good = store.snapshots["flaky"]
        #expect(good != nil)
        await store.refresh()
        #expect(store.snapshots["flaky"] == good)
        #expect(store.errors["flaky"] != nil)
    }

    @Test func tileStateUsesGivenThresholds() async {
        let store = UsageStore(providers: [FakeUsageProvider.claude()])
        await store.refresh()
        #expect(store.tileState(warningThreshold: 0.8, criticalThreshold: 0.95).level == .normal)
        #expect(store.tileState(warningThreshold: 0.6, criticalThreshold: 0.95).level == .warning)
    }
}

@Suite struct AppSettingsTests {
    private func scratchDefaults() -> UserDefaults {
        let name = "aidock-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func registersSpecDefaults() {
        let defaults = scratchDefaults()
        AppSettings.registerDefaults(in: defaults)
        #expect(defaults.double(forKey: AppSettings.Key.refreshInterval) == 60)
        #expect(defaults.double(forKey: AppSettings.Key.openDelay) == 200)
        #expect(defaults.double(forKey: AppSettings.Key.closeDelay) == 300)
        #expect(defaults.double(forKey: AppSettings.Key.warningThreshold) == 0.80)
        #expect(defaults.double(forKey: AppSettings.Key.criticalThreshold) == 0.95)
    }

    @Test func dockedAppsDefaultAndRoundTrip() {
        let defaults = scratchDefaults()
        let initial = AppSettings.dockedApps(in: defaults)
        #expect(initial.map(\.bundleID) == [
            "com.anthropic.claudefordesktop", "com.openai.chat", "com.google.GeminiMacOS",
        ])
        #expect(initial.map(\.providerID) == ["claude", "chatgpt", nil])

        let custom = [DockedApp(bundleID: "com.example.app", providerID: nil)]
        AppSettings.setDockedApps(custom, in: defaults)
        #expect(AppSettings.dockedApps(in: defaults) == custom)
    }
}
