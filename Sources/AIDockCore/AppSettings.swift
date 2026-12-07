import Foundation

/// `UserDefaults` keys and default values. The UI uses the same keys via `@AppStorage`.
public enum AppSettings {
    public enum Key {
        public static let refreshInterval = "refreshIntervalSeconds"
        public static let openDelay = "hoverOpenDelayMilliseconds"
        public static let closeDelay = "hoverCloseDelayMilliseconds"
        public static let warningThreshold = "warningThreshold"
        public static let criticalThreshold = "criticalThreshold"
        public static let dockedApps = "dockedApps"
        /// Open the panel on mouse hover (false: only on click).
        public static let openOnHover = "openOnHover"
        /// Usage ring on top of Claude's Dock icon (sends background requests to claude.ai).
        public static let claudeUsageRing = "claudeUsageRing"
    }

    public enum Defaults {
        public static let refreshInterval: Double = 60
        public static let openDelay: Double = 200
        public static let closeDelay: Double = 300
        public static let warningThreshold: Double = 0.80
        public static let criticalThreshold: Double = 0.95

        public static func dockedApps() -> [DockedApp] {
            [
                DockedApp(bundleID: "com.anthropic.claudefordesktop", providerID: "claude"),
                DockedApp(bundleID: "com.openai.chat", providerID: "chatgpt"),
                DockedApp(bundleID: "com.google.GeminiMacOS", providerID: nil),
            ]
        }
    }

    public static func registerDefaults(in defaults: UserDefaults) {
        defaults.register(defaults: [
            Key.refreshInterval: Defaults.refreshInterval,
            Key.openDelay: Defaults.openDelay,
            Key.closeDelay: Defaults.closeDelay,
            Key.warningThreshold: Defaults.warningThreshold,
            Key.criticalThreshold: Defaults.criticalThreshold,
            Key.openOnHover: true,
            Key.claudeUsageRing: false,
        ])
    }

    public static func dockedApps(in defaults: UserDefaults) -> [DockedApp] {
        guard let data = defaults.data(forKey: Key.dockedApps),
              let apps = try? JSONDecoder().decode([DockedApp].self, from: data)
        else { return Defaults.dockedApps() }
        return apps
    }

    // MARK: - Widget settings

    /// Domain holding widget settings. Standard domain, since there is a single app.
    public static var shared: UserDefaults { .standard }

    public enum SharedKey {
        public static let weatherCity = "weatherCity"
        public static let weatherLatitude = "weatherLatitude"
        public static let weatherLongitude = "weatherLongitude"
        /// Comma-separated time zone identifiers.
        public static let worldClocks = "worldClocks"
        /// Comma-separated CoinGecko IDs.
        public static let cryptoIDs = "cryptoIDs"
        /// Comma-separated Yahoo Finance symbols.
        public static let stockSymbols = "stockSymbols"
    }

    public enum SharedDefaults {
        public static let weatherCity = "Istanbul"
        public static let weatherLatitude = 41.01
        public static let weatherLongitude = 28.98
        public static let worldClocks = "Europe/London,America/New_York,Asia/Tokyo"
        public static let cryptoIDs = "bitcoin,ethereum,solana"
        public static let stockSymbols = "XU100.IS,USDTRY=X,AAPL"
    }

    public static func registerSharedDefaults(in defaults: UserDefaults) {
        defaults.register(defaults: [
            SharedKey.weatherCity: SharedDefaults.weatherCity,
            SharedKey.weatherLatitude: SharedDefaults.weatherLatitude,
            SharedKey.weatherLongitude: SharedDefaults.weatherLongitude,
            SharedKey.worldClocks: SharedDefaults.worldClocks,
            SharedKey.cryptoIDs: SharedDefaults.cryptoIDs,
            SharedKey.stockSymbols: SharedDefaults.stockSymbols,
        ])
    }

    /// "a, b,,c" → ["a", "b", "c"]
    public static func list(_ value: String?) -> [String] {
        (value ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    public static func setDockedApps(_ apps: [DockedApp], in defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(apps) else { return }
        defaults.set(data, forKey: Key.dockedApps)
    }
}
