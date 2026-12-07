import Foundation

/// The information about an installed app needed to decide its category.
public struct AppDescriptor: Sendable, Hashable, Identifiable {
    public let bundleID: String
    public let name: String
    public let path: String
    /// `LSApplicationCategoryType`, e.g. "public.app-category.finance".
    public let lsCategory: String?

    public var id: String { bundleID }

    public init(bundleID: String, name: String, path: String, lsCategory: String?) {
        self.bundleID = bundleID
        self.name = name
        self.path = path
        self.lsCategory = lsCategory
    }
}

/// Sorts apps into categories. Order: user assignment → known bundle ID →
/// name keyword → `LSApplicationCategoryType` → Utilities.
public enum Categorizer {
    static let knownBundles: [String: AppCategory] = {
        var map: [String: AppCategory] = [:]
        let groups: [(AppCategory, [String])] = [
            (.ai, [
                "com.anthropic.claudefordesktop", "com.openai.chat", "com.google.GeminiMacOS",
                "com.anysphere.sand", "app.openbot.desktop", "com.steipete.codexbar",
                "ai.perplexity.mac", "com.microsoft.copilot-mac", "com.x.grok", "ai.elementlabs.lmstudio",
                "com.electron.ollama",
            ]),
            (.messages, [
                "com.apple.MobileSMS", "net.whatsapp.WhatsApp", "desktop.WhatsApp", "ru.keepcoder.Telegram",
                "org.telegram.desktop", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "org.whispersystems.signal-desktop",
                "com.facebook.archon", "com.apple.mail", "com.apple.FaceTime", "com.apple.mobilephone",
                "us.zoom.xos", "com.microsoft.teams2",
            ]),
            (.browsers, [
                "com.apple.Safari", "com.google.Chrome", "com.brave.Browser", "org.mozilla.firefox",
                "company.thebrowser.Browser", "com.microsoft.edgemac", "com.operasoftware.Opera",
                "com.vivaldi.Vivaldi", "app.zen-browser.zen", "com.kagi.kagimacOS",
            ]),
            (.productivity, [
                "com.google.drivefs", "com.google.drivefs.shortcuts.docs", "com.google.drivefs.shortcuts.sheets",
                "com.google.drivefs.shortcuts.slides", "com.apple.Notes", "com.apple.reminders", "com.apple.iCal",
                "com.apple.freeform", "com.apple.iWork.Pages", "com.apple.iWork.Numbers", "com.apple.iWork.Keynote",
                "notion.id", "com.linguee.DeepLCopyTranslator", "com.apple.Stickies", "com.apple.TextEdit",
                "com.apple.Preview", "com.apple.journal", "com.apple.AddressBook", "com.apple.Dictionary",
            ]),
            (.finance, ["com.apple.stocks", "com.tradingview.tradingviewapp.desktop"]),
            (.media, [
                "com.apple.Music", "com.apple.TV", "com.apple.podcasts", "com.apple.Photos", "com.apple.iBooksX",
                "com.apple.QuickTimePlayerX", "com.apple.PhotoBooth", "com.apple.VoiceMemos", "com.spotify.client",
                "com.apple.news", "com.apple.games", "com.apple.Chess",
            ]),
            (.development, ["com.apple.dt.Xcode", "com.apple.Terminal", "com.microsoft.VSCode", "com.google.antigravity"]),
        ]
        for (category, ids) in groups {
            for id in ids { map[id] = category }
        }
        return map
    }()

    static let nameKeywords: [(AppCategory, [String])] = [
        (.ai, ["ai", "gpt", "claude", "gemini", "grok", "copilot", "perplexity", "ollama", "llm", "bot"]),
        (.finance, ["coin", "crypto", "bitcoin", "trading", "stock", "borsa", "wallet"]), // l10n-ignore
        (.browsers, ["browser"]),
        // Chrome/Safari web apps report no LS category; they are recognized by name (Turkish names included).
        (.messages, ["gmail", "outlook", "messenger", "slack", "discord"]),
        (.productivity, ["docs", "dokümanlar", "sheets", "tablolar", "slides", "slaytlar", "drive", "notion", "calendar"]), // l10n-ignore
    ]

    static let lsCategories: [String: AppCategory] = [
        "social-networking": .messages,
        "finance": .finance,
        "developer-tools": .development,
        "productivity": .productivity,
        "business": .productivity,
        "graphics-design": .productivity,
        "reference": .productivity,
        "education": .productivity,
        "music": .media,
        "video": .media,
        "photography": .media,
        "entertainment": .media,
        "news": .media,
        "games": .media,
        "utilities": .utilities,
    ]

    /// Apps that are never shown: uninstallers and AIDock's own bundles.
    public static func isHidden(_ app: AppDescriptor) -> Bool {
        app.bundleID.hasPrefix("com.local.aidock")
            || app.name.localizedCaseInsensitiveContains("uninstaller")
    }

    public static func category(for app: AppDescriptor, overrides: [String: AppCategory] = [:]) -> AppCategory {
        if let override = overrides[app.bundleID] { return override }
        if let known = knownBundles[app.bundleID] { return known }

        let words = Set(app.name.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty })
        for (category, keywords) in nameKeywords where keywords.contains(where: words.contains) {
            return category
        }

        if let ls = app.lsCategory?.lowercased() {
            let key = ls.replacingOccurrences(of: "public.app-category.", with: "")
            if let category = lsCategories[key] { return category }
            // Subtypes such as "public.app-category.music-games".
            if key.hasSuffix("-games") { return .media }
        }
        return .utilities
    }

    /// Apps in the given category, sorted by name.
    public static func apps(
        in category: AppCategory,
        from all: [AppDescriptor],
        overrides: [String: AppCategory] = [:]
    ) -> [AppDescriptor] {
        all.filter { !isHidden($0) && self.category(for: $0, overrides: overrides) == category }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
