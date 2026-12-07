import Foundation
import Testing
@testable import AIDockCore

@Suite struct CategorizerTests {
    private func app(_ id: String, _ name: String, _ ls: String? = nil) -> AppDescriptor {
        AppDescriptor(bundleID: id, name: name, path: "/Applications/\(name).app", lsCategory: ls)
    }

    @Test func knownBundlesWinOverLSCategory() {
        // Claude reports itself as "developer-tools"; the known bundle ID wins.
        #expect(Categorizer.category(for: app("com.anthropic.claudefordesktop", "Claude", "public.app-category.developer-tools")) == .ai)
        #expect(Categorizer.category(for: app("com.brave.Browser", "Brave Browser")) == .browsers)
        #expect(Categorizer.category(for: app("net.whatsapp.WhatsApp", "WhatsApp", "public.app-category.social-networking")) == .messages)
    }

    @Test func nameKeywordsAreWholeWords() {
        #expect(Categorizer.category(for: app("x.siri", "Siri AI")) == .ai)
        #expect(Categorizer.category(for: app("x.coin", "Coin Stats")) == .finance)
        // "Mail" contains "ai", but not as a word.
        #expect(Categorizer.category(for: app("x.mailer", "Mailer")) == .utilities)
    }

    @Test func webAppsByName() {
        #expect(Categorizer.category(for: app("com.google.Chrome.app.x", "Gmail")) == .messages)
        #expect(Categorizer.category(for: app("com.google.Chrome.app.y", "E-Tablolar")) == .productivity)
    }

    @Test func lsCategoryFallback() {
        #expect(Categorizer.category(for: app("a", "Foo", "public.app-category.finance")) == .finance)
        #expect(Categorizer.category(for: app("b", "Bar", "public.app-category.music-games")) == .media)
        #expect(Categorizer.category(for: app("c", "Baz", "public.app-category.developer-tools")) == .development)
        #expect(Categorizer.category(for: app("d", "Qux")) == .utilities)
    }

    @Test func overridesAndHiding() {
        let tv = app("com.tradingview.tradingviewapp.desktop", "TradingView")
        #expect(Categorizer.category(for: tv, overrides: [tv.bundleID: .productivity]) == .productivity)
        let all = [tv, app("com.local.aidock.finance", "Finance Dock"), app("x", "Chrome Host Uninstaller", "public.app-category.finance")]
        #expect(Categorizer.apps(in: .finance, from: all).map(\.bundleID) == [tv.bundleID])
    }

    @Test func listParsing() {
        #expect(AppSettings.list(" a, b,,c ") == ["a", "b", "c"])
    }
}

@Suite struct DockGroupTests {
    @Test func defaultIsEmptyAndRoundTrips() {
        let defaults = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        #expect(GroupStorage.load(from: defaults).isEmpty)
        var group = DockGroup(name: "AI", symbol: "sparkles")
        group.add(.app(bundleID: "com.anthropic.claudefordesktop"))
        group.add(.widget(.clock))
        GroupStorage.save([group], to: defaults)
        #expect(GroupStorage.load(from: defaults) == [group])
    }

    @Test func addIgnoresDuplicatesAndSplitsKinds() {
        var group = DockGroup(name: "X")
        group.add(.app(bundleID: "a"))
        group.add(.app(bundleID: "a"))
        group.add(.widget(.market))
        group.add(.app(bundleID: "b"))
        #expect(group.items.count == 3)
        #expect(group.appBundleIDs == ["a", "b"])
        #expect(group.widgets == [.market])
    }

    @Test func moveAndRemove() {
        var group = DockGroup(name: "X", items: [.app(bundleID: "a"), .app(bundleID: "b"), .widget(.clock)])
        group.move(.widget(.clock), by: -1)
        #expect(group.items == [.app(bundleID: "a"), .widget(.clock), .app(bundleID: "b")])
        group.move(.app(bundleID: "a"), by: -1) // at the boundary: unchanged
        #expect(group.items.first == .app(bundleID: "a"))
        group.remove(.app(bundleID: "b"))
        #expect(group.items == [.app(bundleID: "a"), .widget(.clock)])
    }
}

@Suite struct TypedStreamTests {
    private func blob(_ text: String) -> Data {
        let utf8 = Array(text.utf8)
        var bytes: [UInt8] = [0x04, 0x0B] + Array("streamtyped".utf8) + [0x81, 0xE8, 0x03, 0x84, 0x01, 0x40, 0x84, 0x84, 0x84]
        bytes += Array("NSMutableAttributedString".utf8) + [0x00, 0x84, 0x84]
        bytes += Array("NSString".utf8) + [0x01, 0x94, 0x84, 0x01, 0x2B]
        if utf8.count < 0x80 {
            bytes.append(UInt8(utf8.count))
        } else {
            bytes += [0x81, UInt8(utf8.count & 0xFF), UInt8(utf8.count >> 8)]
        }
        bytes += utf8 + [0x86, 0x84]
        return Data(bytes)
    }

    @Test func shortAndLongText() {
        #expect(TypedStreamText.extract(blob("Hello 👋")) == "Hello 👋")
        let long = String(repeating: "long message ", count: 30)
        #expect(TypedStreamText.extract(blob(long)) == long)
    }

    @Test func garbageReturnsNil() {
        #expect(TypedStreamText.extract(Data([1, 2, 3])) == nil)
        #expect(TypedStreamText.extract(Data("NSString".utf8)) == nil)
    }
}

@Suite struct FirefoxTests {
    @Test func lz4LiteralsAndMatch() throws {
        // "abcabcabcabc": 3 literals + (offset 3, length 9 = 4 + 5).
        let block: [UInt8] = [0x35, 0x61, 0x62, 0x63, 0x03, 0x00, 0x00]
        // The last sequence must be literals: without appending a 0-literal end marker, the decoder stops after the match.
        let out = try MozLz4.lz4Block(Array(block.dropLast()), expectedSize: 12)
        #expect(String(decoding: out, as: UTF8.self) == "abcabcabcabc")
    }

    @Test func mozHeaderAndSession() throws {
        let json = #"{"selectedWindow":1,"windows":[{"selected":2,"tabs":[{"entries":[{"url":"https://a.com","title":"A"}],"index":1},{"entries":[{"url":"https://x.com","title":"Old"},{"url":"https://www.github.com/x","title":"GitHub"}],"index":2}]}]}"#
        let raw = Array(json.utf8)
        // Single literal sequence: length 15 + extension bytes.
        var block: [UInt8] = [0xF0]
        var remaining = raw.count - 15
        while remaining >= 255 { block.append(255); remaining -= 255 }
        block.append(UInt8(remaining))
        block += raw
        var file = Array("mozLz40\0".utf8)
        let n = raw.count
        file += [UInt8(n & 0xFF), UInt8((n >> 8) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8(n >> 24)]
        file += block

        let decoded = try MozLz4.decompress(Data(file))
        let tab = try #require(FirefoxSession.activeTab(fromJSON: decoded))
        #expect(tab.title == "GitHub")
        #expect(tab.host == "github.com")
        #expect(tab.tabCount == 2)
        #expect(throws: MozLz4.DecodeError.badHeader) { try MozLz4.decompress(Data("nope".utf8)) }
    }
}

@Suite struct DockTileTests {
    @Test func storageRoundTripAndDefaults() {
        let defaults = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        #expect(TileStorage.load(from: defaults).isEmpty)
        #expect(TileStorage.showMain(in: defaults))
        #expect(TileStorage.mainIcon(in: defaults).kind == .symbol)

        let group = DockGroup(name: "AI", symbol: "sparkles")
        let tile = DockTileItem(target: .group(group.id), name: "AI", icon: .defaultFor(group: group))
        let clock = DockTileItem(target: .widget(.clock), name: "Clock", icon: .defaultFor(widget: .clock))
        TileStorage.save([tile, clock], to: defaults)
        #expect(TileStorage.load(from: defaults) == [tile, clock])
        #expect(TileStorage.tile(for: .widget(.clock), in: [tile, clock])?.id == clock.id)
        #expect(TileStorage.tile(for: .widget(.market), in: [tile, clock]) == nil)

        var style = IconStyle.mainDefault
        style.kind = .text
        style.text = "AI"
        TileStorage.setMainIcon(style, in: defaults)
        #expect(TileStorage.mainIcon(in: defaults) == style)
    }

    @Test func defaultsFollowTarget() {
        let group = DockGroup(name: "X", symbol: "globe")
        #expect(IconStyle.defaultFor(group: group).symbol == "globe")
        #expect(IconStyle.defaultFor(group: group).kind == .symbol)
        #expect(IconStyle.defaultFor(widget: .weather).kind == .live)
    }

    @Test func helperIdentityAndFileName() {
        let id = UUID(uuidString: "ABCDEF12-0000-0000-0000-000000000000")!
        var tile = DockTileItem(id: id, target: .widget(.clock), name: "Clock / Weather: TR", icon: .mainDefault)
        #expect(tile.helperBundleID == "com.local.aidock.tile.abcdef12")
        #expect(tile.fileSafeName == "Clock - Weather- TR")
        tile.name = "   "
        #expect(tile.fileSafeName == "AIDock Item")
    }
}

@Suite struct GroupDragTests {
    private func ids(_ g: DockGroup) -> [String] { g.items.map(\.id) }

    @Test func insertBeforeTargetAndAfterLastApp() {
        var g = DockGroup(name: "X", items: [.app(bundleID: "a"), .app(bundleID: "b"), .widget(.clock)])
        g.insertApps(["n"], before: "b")
        #expect(ids(g) == ["app:a", "app:n", "app:b", "widget:clock"])
        g.insertApps(["m", "m"])
        #expect(ids(g) == ["app:a", "app:n", "app:b", "app:m", "widget:clock"])
        // An app already in the group moves to the new position and is not duplicated.
        g.insertApps(["m"], before: "a")
        #expect(ids(g) == ["app:m", "app:a", "app:n", "app:b", "widget:clock"])
        // Dropping onto itself does nothing.
        g.insertApps(["a"], before: "a")
        #expect(g.items.count == 5)
    }

    @Test func insertIntoEmptyOrWidgetOnlyGroup() {
        var g = DockGroup(name: "X", items: [.widget(.clock)])
        g.insertApps(["a"])
        #expect(ids(g) == ["app:a", "widget:clock"])
    }

    @Test func moveLeftAndRight() {
        var g = DockGroup(name: "X", items: [.app(bundleID: "a"), .app(bundleID: "b"), .app(bundleID: "c")])
        g.moveApp("a", to: "c")
        #expect(ids(g) == ["app:b", "app:c", "app:a"])
        g.moveApp("a", to: "b")
        #expect(ids(g) == ["app:a", "app:b", "app:c"])
        g.moveApp("zzz", to: "a")
        #expect(ids(g) == ["app:a", "app:b", "app:c"])
    }
}

@Suite struct ThemeTests {
    @Test func presetsAreUniqueAndFallBackToSystem() {
        #expect(Set(PanelTheme.presets.map(\.id)).count == PanelTheme.presets.count)
        #expect(PanelTheme.preset("yok").id == "system")
        #expect(PanelTheme.preset(nil).isSystem)
    }

    @Test func glassControlsTint() {
        #expect(GroupAppearance(themeID: "system", glass: 0).tintOpacity == 0)
        #expect(GroupAppearance(themeID: "ocean", glass: 1).tintOpacity == 0)
        #expect(abs(GroupAppearance(themeID: "ocean", glass: 0).tintOpacity - 0.95) < 0.0001)
        #expect(GroupAppearance(themeID: "ocean", glass: 5).tintOpacity == 0) // clamped
    }

    @Test func iconMatchesThemeKeepingKind() {
        var style = IconStyle(kind: .text, text: "AI")
        style = style.matching(PanelTheme.preset("paper"))
        #expect(style.kind == .text)
        #expect(style.text == "AI")
        #expect(style.topColor == "FBFAF6")
        #expect(style.glyphColor == "1F2937")
        let unchanged = IconStyle(kind: .symbol, topColor: "123456").matching(.system)
        #expect(unchanged.topColor == "123456")
    }

    @Test func oldGroupsDecodeWithoutAppearance() throws {
        let json = #"{"id":"11111111-1111-1111-1111-111111111111","name":"A","symbol":"x","items":[],"layout":"list"}"#
        let group = try JSONDecoder().decode(DockGroup.self, from: Data(json.utf8))
        #expect(group.appearance == nil)
        #expect(group.effectiveAppearance.theme.isSystem)
        #expect(group.effectiveLayout == .list)
    }
}

@Suite struct StackTests {
    @Test func targetFromWidgetList() {
        #expect(TileTarget.widgets([]) == nil)
        #expect(TileTarget.widgets([.clock]) == .widget(.clock))
        #expect(TileTarget.widgets([.clock, .market, .clock]) == .stack([.clock, .market]))
        #expect(TileTarget.stack([.clock, .weather]).widgetKinds == [.clock, .weather])
        #expect(TileTarget.group(UUID()).widgetKinds.isEmpty)
    }

    @Test func rotationFollowsClock() {
        let base = Date(timeIntervalSince1970: 1000)  // 1000/10 = 100 → 100 % 3 = 1
        #expect(StackRotation.index(at: base, interval: 10, count: 3) == 1)
        #expect(StackRotation.index(at: base.addingTimeInterval(9.9), interval: 10, count: 3) == 1)
        #expect(StackRotation.index(at: base.addingTimeInterval(10), interval: 10, count: 3) == 2)
        #expect(StackRotation.index(at: base, interval: 10, count: 1) == 0)
        #expect(StackRotation.index(at: base, interval: 0, count: 3) == 0)
    }

    @Test func currentWidgetAndRoundTrip() throws {
        let tile = DockTileItem(target: .stack([.clock, .weather, .market]), name: "Stack",
                                icon: .defaultFor(widget: .clock), stackInterval: 10)
        #expect(tile.currentWidget(at: Date(timeIntervalSince1970: 1000)) == .weather)
        let data = try JSONEncoder().encode([tile])
        #expect(try JSONDecoder().decode([DockTileItem].self, from: data) == [tile])
        // An old record (no interval) decodes and uses the default interval.
        let old = DockTileItem(target: .widget(.clock), name: "Clock", icon: .defaultFor(widget: .clock))
        #expect(old.effectiveStackInterval == StackRotation.defaultInterval)
        #expect(old.currentWidget(at: Date()) == .clock)
    }
}

@Suite struct SuggestionTests {
    private func app(_ id: String, _ name: String, _ ls: String? = nil) -> AppDescriptor {
        AppDescriptor(bundleID: id, name: name, path: "/Applications/\(name).app", lsCategory: ls)
    }

    private var apps: [AppDescriptor] {
        [
            app("com.anthropic.claudefordesktop", "Claude"), app("com.google.GeminiMacOS", "Gemini"),
            app("com.apple.Safari", "Safari"), app("com.google.Chrome", "Google Chrome"),
            app("net.whatsapp.WhatsApp", "WhatsApp"),
            app("x.a", "Tool A", "public.app-category.utilities"), app("x.b", "Tool B", "public.app-category.utilities"),
        ]
    }

    @Test func suggestsCategoriesWithTwoOrMoreApps() {
        let suggestions = GroupSuggestions.make(apps: apps, groups: [])
        #expect(suggestions.map(\.category) == [.ai, .browsers]) // only one messaging app, utilities excluded
        #expect(suggestions.first?.bundleIDs.count == 2)
        let group = suggestions[0].makeGroup()
        #expect(group.name == "AI")
        #expect(group.effectiveAppearance.themeID == "violet")
        #expect(group.appBundleIDs.count == 2)
    }

    @Test func skipsAlreadyGroupedOrSameName() {
        let ai = DockGroup(name: "Mine", items: [.app(bundleID: "com.anthropic.claudefordesktop"), .app(bundleID: "com.google.GeminiMacOS")])
        let browsers = DockGroup(name: "browsers")
        let suggestions = GroupSuggestions.make(apps: apps, groups: [ai, browsers])
        #expect(suggestions.isEmpty)
    }

    @Test func moveAnyItem() {
        var g = DockGroup(name: "X", items: [.app(bundleID: "a"), .widget(.clock), .app(bundleID: "b")])
        g.moveItem(.widget(.clock), to: .app(bundleID: "a"))
        #expect(g.items == [.widget(.clock), .app(bundleID: "a"), .app(bundleID: "b")])
        g.moveItem(.widget(.clock), to: .app(bundleID: "b"))
        #expect(g.items == [.app(bundleID: "a"), .app(bundleID: "b"), .widget(.clock)])
    }
}

@Suite struct WidgetOptionsTests {
    @Test func defaultsRoundTripAndPartialDecode() throws {
        let defaults = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        #expect(WidgetOptions.load(from: defaults) == WidgetOptions())
        var options = WidgetOptions()
        options.clock24h = false
        options.setCardStyle(.theme("ocean"), for: .weather)
        options.setCardStyle(.clear, for: .clock)
        options.save(to: defaults)
        let loaded = WidgetOptions.load(from: defaults)
        #expect(loaded == options)
        #expect(loaded.cardStyle(for: .weather) == .theme("ocean"))
        #expect(loaded.cardStyle(for: .market) == .automatic)
        // Switching back to automatic removes the entry.
        options.setCardStyle(.automatic, for: .weather)
        #expect(options.cardStyles["weather"] == nil)
        // Old record with missing fields: defaults.
        let partial = try JSONDecoder().decode(WidgetOptions.self, from: Data(#"{"clock24h":false}"#.utf8))
        #expect(partial.clock24h == false)
        #expect(partial.weatherShowHighLow == true)
    }

    @Test func temperatureUnits() {
        var options = WidgetOptions()
        #expect(options.temperature(10.4) == 10)
        options.weatherFahrenheit = true
        #expect(options.temperature(10) == 50)
    }
}
