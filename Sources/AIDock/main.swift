import AIDockCore
import AppKit
import SwiftUI

// `--render-icon <folder>`: generates the .iconset PNGs for the app icon and exits.
// The build script uses this to create AppIcon.icns.
let arguments = CommandLine.arguments

// Helper for a group/widget added to the Dock: the same binary, with `AIDockTileID` in Info.plist.
if let tileID = Bundle.main.object(forInfoDictionaryKey: "AIDockTileID") as? String {
    let app = NSApplication.shared
    let helper = TileHelperDelegate(tileID: tileID)
    app.delegate = helper
    app.setActivationPolicy(.regular)
    app.run()
    exit(0)
}
// `--localize <key>`: prints the translation of a UI string in the current language (localization check).
if let flagIndex = arguments.firstIndex(of: "--localize"), arguments.count > flagIndex + 1 {
    print(L(arguments[flagIndex + 1]))
    exit(0)
}
if let flagIndex = arguments.firstIndex(of: "--render-icon"), arguments.count > flagIndex + 1 {
    do {
        try IconExporter.writeIconset(to: URL(fileURLWithPath: arguments[flagIndex + 1]))
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("Could not render the icon: \(error)\n".utf8))
        exit(1)
    }
}

// `--render-tile <file.png> <used fraction>`: writes an image of the live Dock icon to a file (debugging).
if let flagIndex = arguments.firstIndex(of: "--render-tile"), arguments.count > flagIndex + 2,
   let used = Double(arguments[flagIndex + 2]) {
    let snapshot = UsageSnapshot(
        providerID: "debug",
        fetchedAt: Date(),
        windows: [UsageWindow(label: "debug", usedFraction: used, resetsAt: nil)],
        planName: nil
    )
    guard let image = TileImage.render(TileState.make(snapshots: [snapshot]), scale: 4),
          let tiff = image.tiffRepresentation,
          let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
          (try? png.write(to: URL(fileURLWithPath: arguments[flagIndex + 1]))) != nil
    else { exit(1) }
    exit(0)
}

// `--render-panel <file.png>`: writes the panel content with sample data to a file (debugging).
if let flagIndex = arguments.firstIndex(of: "--render-panel"), arguments.count > flagIndex + 1 {
    let now = Date()
    let store = UsageStore(providers: [], initialSnapshots: [
        UsageSnapshot(providerID: "claude", fetchedAt: now, windows: [
            UsageWindow(label: "Session (5 h)", usedFraction: 0.86, resetsAt: now.addingTimeInterval(7500)),
            UsageWindow(label: "Weekly", usedFraction: 0.40, resetsAt: now.addingTimeInterval(273_600)),
        ], planName: nil),
        UsageSnapshot(providerID: "chatgpt", fetchedAt: now, windows: [
            UsageWindow(label: "Session", usedFraction: 0.25, resetsAt: now.addingTimeInterval(3600)),
            UsageWindow(label: "Weekly", usedFraction: 0.10, resetsAt: now.addingTimeInterval(432_000)),
        ], planName: nil),
    ])
    // Sample group: Claude + Safari + Messages + clock and system widgets.
    let model = PanelModel()
    AppSettings.registerSharedDefaults(in: AppSettings.shared)
    // `--layout list|large|grid`, `--many`: layout and paging test.
    let layoutArg = arguments.firstIndex(of: "--layout").flatMap { arguments.count > $0 + 1 ? PanelLayout(rawValue: arguments[$0 + 1]) : nil }
    var items: [GroupItem] = [
        .app(bundleID: "com.anthropic.claudefordesktop"), .app(bundleID: "com.google.GeminiMacOS"),
        .app(bundleID: "org.mozilla.firefox"), .app(bundleID: "com.apple.MobileSMS"),
    ]
    if arguments.contains("--many") {
        AppCatalog.shared.reload()
        items += AppCatalog.shared.selectableApps().prefix(16).map { .app(bundleID: $0.bundleID) }
    } else {
        items += [.widget(.clock), .widget(.system)]
    }
    let sample = DockGroup(name: "Sample", symbol: "sparkles", items: items, layout: layoutArg)
    model.groups = [sample, DockGroup(name: "Messages", symbol: "bubble.left.and.bubble.right.fill")]
    model.selectedGroupID = sample.id
    model.tiles = PanelController.makeTiles(for: sample)
    model.isShown = true
    let widgets = WidgetStore()
    widgets.refreshSystem()
    let renderer = ImageRenderer(content: RootPanelView(model: model, store: store, widgets: widgets, actions: PanelActions())
        .background(Color(nsColor: .windowBackgroundColor)))
    renderer.scale = 2
    guard let cgImage = renderer.cgImage,
          let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]),
          (try? png.write(to: URL(fileURLWithPath: arguments[flagIndex + 1]))) != nil
    else { exit(1) }
    exit(0)
}

// `--render-settings <file.png>`: draws the Groups tab of Settings in a real window and writes it to a file.
if let flagIndex = arguments.firstIndex(of: "--render-settings"), arguments.count > flagIndex + 1 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        AppSettings.registerSharedDefaults(in: AppSettings.shared)
        // When run unbundled, the standard domain is the process name; read the app's saved groups.
        let groups = GroupsModel(defaults: UserDefaults(suiteName: "com.local.aidock") ?? .standard)
        groups.reload()
        // Page: Dock unless the arguments contain "data" or "general".
        let page: SettingsPage = arguments.contains("general") ? .general : arguments.contains("data") ? .data : .dock
        let content: AnyView = arguments.contains("widgetsonly")
            ? AnyView(WidgetSettingsTab(model: WidgetSettingsModel()).frame(width: 900, height: 640).padding())
            : arguments.contains("full")
            ? AnyView(SettingsView(store: UsageStore(providers: []), groups: groups,
                                   navigation: { let n = SettingsNavigation(); n.page = page; return n }())
                .frame(width: 1120, height: 720))
            : AnyView(GroupsSettingsTab(model: groups).frame(width: 1000, height: 640).padding())
        let view = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: NSRect(x: -3000, y: 0, width: 1140, height: 760), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = view
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: arguments[flagIndex + 1]))
    }
    exit(0)
}

// `--render-stack <folder>`: writes the three frames of the smart stack icon (clock, weather, market).
if let flagIndex = arguments.firstIndex(of: "--render-stack"), arguments.count > flagIndex + 1 {
    do {
        AppSettings.registerSharedDefaults(in: AppSettings.shared)
        let widgets = WidgetStore()
        // Sample data (without waiting on the network).
        widgets.weather = WeatherInfo(city: "Istanbul", temperature: 11, code: 2, high: 15, low: 9)
        widgets.quotes = [Quote(id: "c-bitcoin", label: "Bitcoin", price: 65140, changePercent: 1.2, currency: "$")]
        let dir = URL(fileURLWithPath: arguments[flagIndex + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let kinds: [WidgetKind] = [.clock, .weather, .market]
        for (i, kind) in kinds.enumerated() {
            let view = IconView(style: IconStyle.defaultFor(widget: kind).matching(PanelTheme.preset("midnight")),
                                live: TileIcons.live(kind, widgets: widgets), stackDots: (i, kinds.count))
            _ = try? IconRenderer.writePNG(view, to: dir.appendingPathComponent("stack-\(i).png"), pixels: 256)
        }
    }
    exit(0)
}

// `--render-ring <file.png> <fraction>`: Claude icon + usage strip (debugging). Fraction < 0: icon only.
if let flagIndex = arguments.firstIndex(of: "--render-ring"), arguments.count > flagIndex + 2,
   let used = Double(arguments[flagIndex + 2]) {
    MainActor.assumeIsolated {
        let model = UsageRingModel()
        model.display = UsageRing.display(
            snapshot: UsageSnapshot(providerID: "claude", fetchedAt: Date(),
                                    windows: [UsageWindow(label: "debug", usedFraction: used, resetsAt: nil)], planName: nil),
            now: Date())
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: UsageRingController.claudeBundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage()
        let renderer = ImageRenderer(content: ZStack {
            Image(nsImage: icon).resizable()
            if used >= 0 { UsageRingView(model: model) }
        }.frame(width: 128, height: 128).background(Color(white: 0.85)))
        renderer.scale = 2
        guard let cgImage = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]),
              (try? png.write(to: URL(fileURLWithPath: arguments[flagIndex + 1]))) != nil
        else { exit(1) }
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// Regular Dock app: the icon shows in the Dock and can be pinned with "Keep in Dock" (F1).
app.setActivationPolicy(.regular)
app.run()
