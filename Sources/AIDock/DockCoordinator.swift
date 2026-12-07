import AIDockCore
import AppKit

/// Builds icon views: app icons for groups, live data for widgets.
@MainActor
enum TileIcons {
    static func appIcons(for group: DockGroup?) -> [NSImage] {
        guard let group else { return [] }
        return group.appBundleIDs.prefix(4).compactMap { id in
            (AppCatalog.shared.app(for: id).map(\.path)
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path)
                .map { NSWorkspace.shared.icon(forFile: $0) }
        }
    }

    static func view(for tile: DockTileItem, groups: [DockGroup], widgets: WidgetStore) -> IconView {
        switch tile.target {
        case .group(let id):
            let group = groups.first { $0.id == id }
            // Live icon: data from the group's widget; with several widgets it rotates by time.
            if tile.icon.kind == .live, let live = tile.liveWidget(in: group, at: Date()) {
                return IconView(style: tile.icon, live: self.live(live.kind, widgets: widgets),
                                stackDots: live.count > 1 ? (live.index, live.count) : nil)
            }
            return IconView(style: tile.icon, appIcons: appIcons(for: group))
        case .widget(let kind):
            return IconView(style: tile.icon, live: live(kind, widgets: widgets))
        case .stack(let kinds):
            // Stack: the current widget by time; dots at the bottom show which one is shown.
            let now = Date()
            let index = StackRotation.index(at: now, interval: tile.effectiveStackInterval, count: kinds.count)
            let kind = kinds.isEmpty ? WidgetKind.clock : kinds[index]
            return IconView(style: tile.icon, live: live(kind, widgets: widgets),
                            stackDots: kinds.count > 1 ? (index, kinds.count) : nil, stackSymbol: kind.symbolName)
        }
    }

    static func live(_ kind: WidgetKind, widgets: WidgetStore) -> LiveIconContent {
        let now = Date()
        let options = WidgetOptions.load(from: .standard)
        switch kind {
        case .clock:
            let formatter = DateFormatter()
            formatter.dateFormat = options.clock24h ? "HH:mm" : "h:mm"
            return .clock(time: formatter.string(from: now),
                          day: now.formatted(.dateTime.weekday(.abbreviated).day()).uppercased())
        case .weather:
            guard let w = widgets.weather else { return .placeholder(symbol: kind.symbolName) }
            return .weather(temperature: "\(options.temperature(w.temperature))°", symbol: WeatherCode.symbol(w.code))
        case .system:
            return .system(cpu: L("%ld%%", Int((widgets.system.cpu * 100).rounded())), fraction: widgets.system.cpu)
        case .market:
            guard let q = widgets.quotes.first else { return .placeholder(symbol: kind.symbolName) }
            let price = q.price >= 10_000 ? String(format: "%.1fK", q.price / 1000)
                : q.price.formatted(.number.precision(.fractionLength(q.price >= 100 ? 0 : 2)))
            return .market(label: q.label, price: price, up: (q.changePercent ?? 0) >= 0)
        case .agenda:
            guard let e = widgets.events.first else { return .agenda(title: L("No events"), time: "—") }
            return .agenda(title: e.title, time: e.isAllDay ? L("All day") : e.date?.formatted(date: .omitted, time: .shortened) ?? "")
        }
    }
}

/// Manages Dock items in the main app: a panel + hover per item, helper processes, live icons,
/// and the main icon's visibility. The Settings screen applies its changes through here.
@MainActor
final class DockCoordinator {
    static private(set) var shared: DockCoordinator?

    /// The provider's last successful usage data (for the Settings shelf).
    func usageSnapshot(for providerID: String) -> UsageSnapshot? { store.snapshots[providerID] }

    private let store: UsageStore
    let widgets: WidgetStore
    private let defaults: UserDefaults
    private let onShowSettings: () -> Void
    private var controllers: [UUID: (panel: PanelController, hover: HoverController, url: URL, mode: PanelMode)] = [:]
    private var mainController: (panel: PanelController, hover: HoverController)?
    private var statusItem: NSStatusItem?
    private var liveTimer: Timer?
    private var rotationTimer: Timer?
    /// Index of the widget last drawn on a stack icon; redrawn when it changes.
    private var lastStackIndex: [UUID: Int] = [:]
    /// The minute the clock icon was last drawn (redrawn when the minute changes).
    private var lastClockMinute: [UUID: Int] = [:]
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    /// Per-item delayed .icns/name refresh: one item's change doesn't cancel another's.
    private var iconRegenTasks: [UUID: Task<Void, Never>] = [:]
    /// Items whose helper is being updated in the background (so the same item isn't updated twice).
    private var updatingHelpers: Set<UUID> = []

    init(store: UsageStore, widgets: WidgetStore, defaults: UserDefaults, onShowSettings: @escaping () -> Void) {
        self.store = store
        self.widgets = widgets
        self.defaults = defaults
        self.onShowSettings = onShowSettings
        Self.shared = self
    }

    var tiles: [DockTileItem] { TileStorage.load(from: defaults) }
    var groups: [DockGroup] { GroupStorage.load(from: defaults) }
    var mainPanel: PanelController? { mainController?.panel }

    func start() {
        let distributed = DistributedNotificationCenter.default()
        tokens.append((distributed, distributed.addObserver(forName: TileNotification.clicked, object: nil, queue: .main) { [weak self] note in
            let id = (note.object as? String).flatMap(UUID.init(uuidString:))
            MainActor.assumeIsolated { if let id { self?.controllers[id]?.hover.togglePin() } }
        }))
        tokens.append((distributed, distributed.addObserver(forName: TileNotification.dropped, object: nil, queue: .main) { [weak self] note in
            let id = (note.object as? String).flatMap(UUID.init(uuidString:))
            let paths = note.userInfo?["paths"] as? [String] ?? []
            MainActor.assumeIsolated {
                guard let id, let pair = self?.controllers[id] else { return }
                pair.hover.pin()
                pair.panel.dropApps(paths.map { URL(fileURLWithPath: $0) }, before: nil)
            }
        }))
        tokens.append((distributed, distributed.addObserver(forName: Notification.Name("com.local.aidock.showSettings"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onShowSettings() }
        }))
        migrateTiles()
        applyMainVisibility(editDock: false)
        syncHelpers()
        refreshLive(force: true)
        liveTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshLive() }
        }
        liveTimer?.tolerance = 5
        rotationTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.rotateStacks() }
        }
        rotationTimer?.tolerance = 0.3
        // For helpers that launched the main app and are waiting to forward a click.
        DistributedNotificationCenter.default().postNotificationName(
            TileNotification.mainReady, object: nil, userInfo: nil, deliverImmediately: true)
    }

    /// Converts old widget/stack items into groups (once; no changes afterwards).
    private func migrateTiles() {
        let result = TileMigration.migrate(tiles: tiles, groups: groups)
        guard result.changed else { return }
        GroupStorage.save(result.groups, to: defaults)
        TileStorage.save(result.tiles, to: defaults)
        DebugLog.write("converted old widget items into groups")
    }

    /// Groups with live icons: redraw the icon when the time-based rotation moves to the next widget.
    private func rotateStacks() {
        let now = Date()
        let tiles = self.tiles.filter { $0.icon.kind == .live }
        guard !tiles.isEmpty else { return }
        let groups = self.groups
        for tile in tiles {
            guard case .group(let id) = tile.target,
                  let live = tile.liveWidget(in: groups.first(where: { $0.id == id }), at: now) else { continue }
            let minute = Int(now.timeIntervalSince1970 / 60)
            let rotated = live.count > 1 && lastStackIndex[tile.id] != live.index
            let clockTick = live.kind == .clock && lastClockMinute[tile.id] != minute
            guard rotated || clockTick else { continue }
            lastStackIndex[tile.id] = live.index
            lastClockMinute[tile.id] = minute
            TileManager.writeLiveImage(tile, icon: TileIcons.view(for: tile, groups: groups, widgets: widgets))
        }
    }

    /// Widget kinds shown on live icons (for refreshing data).
    private func liveKinds(_ tiles: [DockTileItem]) -> Set<WidgetKind> {
        let groups = self.groups
        var kinds = Set<WidgetKind>()
        for tile in tiles where tile.icon.kind == .live {
            if case .group(let id) = tile.target, let group = groups.first(where: { $0.id == id }) {
                kinds.formUnion(group.widgets)
            }
            kinds.formUnion(tile.target.widgetKinds)
        }
        return kinds
    }

    /// The target (widget list) changed: save, rebuild the panel with the new content, refresh the icon.
    func updateTarget(_ tile: DockTileItem) {
        var tiles = self.tiles
        guard let index = tiles.firstIndex(where: { $0.id == tile.id }) else { return }
        tiles[index] = tile
        TileStorage.save(tiles, to: defaults)
        lastStackIndex[tile.id] = nil
        syncHelpers()
        refreshLive(force: true)
    }

    /// Debug: adds a widget such as `AIDOCK_DEBUG_ADD=clock` to the Dock at launch.
    func debugAddIfRequested() {
        guard let raw = ProcessInfo.processInfo.environment["AIDOCK_DEBUG_ADD"],
              let kind = WidgetKind(rawValue: raw) else { return }
        do { try add(.widget(kind)); DebugLog.write("debug: added \(raw) to the Dock") }
        catch { DebugLog.write("debug: could not add \(error)") }
    }

    func stop() {
        liveTimer?.invalidate()
        rotationTimer?.invalidate()
        controllers.values.forEach { $0.hover.stop() }
        mainController?.hover.stop()
        for (center, token) in tokens { center.removeObserver(token) }
    }

    // MARK: - Sync

    /// Builds/launches helpers for the saved items and sets up the panel and hover controllers.
    func syncHelpers() {
        let tiles = self.tiles
        if !TileStorage.isUnreadable(in: defaults) { TileManager.removeOrphans(keeping: tiles) }
        for tile in tiles where !updatingHelpers.contains(tile.id) {
            if TileManager.needsUpdate(tile) {
                updateHelperInBackground(tile)
            } else {
                TileManager.launch(tile)
            }
        }
        let ids = Set(tiles.map(\.id))
        for (id, pair) in controllers where !ids.contains(id) {
            pair.hover.stop()
            controllers[id] = nil
        }
        for tile in tiles {
            guard let url = TileManager.existingBundle(for: tile) else { continue }
            let mode: PanelMode = switch tile.target {
            case .group(let id): .group(id)
            case .widget(let kind): .widget(kind)
            case .stack(let kinds): .stack(kinds)
            }
            if let existing = controllers[tile.id] {
                // If the path (name change) and panel content are unchanged, leave it alone so an open/pinned panel doesn't close.
                if existing.url == url, existing.mode == mode { continue }
                existing.hover.stop()
                controllers[tile.id] = nil
            }
            let panel = PanelController(store: store, widgets: widgets, defaults: defaults, mode: mode,
                                        onShowSettings: onShowSettings)
            let hover = HoverController(panel: panel, defaults: defaults,
                                        observer: DockObserver(bundleURL: url, title: tile.fileSafeName),
                                        promptsForPermission: false)
            hover.start()
            controllers[tile.id] = (panel, hover, url, mode)
        }
    }

    /// Quits the outdated helper, waits for it to actually exit (at most 3 s), refreshes it and launches it.
    /// The wait doesn't block the main thread; there's no nested run loop (timers can't re-enter here).
    /// If launched before it exits, it would be skipped as "already running", leaving a static icon in the Dock once the helper quits.
    private func updateHelperInBackground(_ tile: DockTileItem) {
        updatingHelpers.insert(tile.id)
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: tile.helperBundleID)
        running.forEach { $0.terminate() }
        Task { [weak self] in
            let deadline = Date().addingTimeInterval(3)
            while running.contains(where: { !$0.isTerminated }), Date() < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let self else { return }
            defer { self.updatingHelpers.remove(tile.id) }
            // The item may have been removed or changed during the wait.
            guard let current = self.tiles.first(where: { $0.id == tile.id }) else { return }
            do {
                try TileManager.ensureHelper(current, icon: TileIcons.view(for: current, groups: self.groups, widgets: self.widgets))
            } catch {
                DebugLog.write("could not update helper (\(current.name)): \(error)")
            }
            TileManager.launch(current)
        }
    }

    /// Live widget data and icon images.
    func refreshLive(force: Bool = false) {
        let tiles = self.tiles
        let kinds = liveKinds(tiles)
        Task {
            if !kinds.isEmpty { await widgets.refresh(kinds, force: force) }
            writeImages(tiles)
        }
    }

    private func writeImages(_ tiles: [DockTileItem]) {
        let groups = self.groups
        for tile in tiles {
            TileManager.writeLiveImage(tile, icon: TileIcons.view(for: tile, groups: groups, widgets: widgets))
        }
    }

    // MARK: - Actions from Settings

    enum DockError: LocalizedError {
        case dockNotUpdated
        var errorDescription: String? {
            L("Could not update the Dock preferences. If the Dock was changed elsewhere in the meantime, try again.")
        }
    }

    /// `add` + an alert to the user on error (so it doesn't fail silently).
    func addShowingErrors(_ target: TileTarget) {
        do {
            try add(target)
        } catch {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = L("Could not add to the Dock")
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.runModal()
        }
    }

    func add(_ target: TileTarget) throws {
        var tiles = self.tiles
        guard TileStorage.tile(for: target, in: tiles) == nil else { return }
        let tile: DockTileItem
        switch target {
        case .group(let id):
            guard let group = groups.first(where: { $0.id == id }) else { return }
            // If the group has a theme, the icon takes its colors.
            tile = DockTileItem(target: target, name: group.name,
                                icon: IconStyle.defaultFor(group: group).matching(group.effectiveAppearance.theme))
        case .widget(let kind):
            tile = DockTileItem(target: target, name: kind.title, icon: .defaultFor(widget: kind))
        case .stack(let kinds):
            tile = DockTileItem(target: target, name: L("Smart Stack"),
                                icon: .defaultFor(widget: kinds.first ?? .clock), stackInterval: StackRotation.defaultInterval)
        }
        let (url, _) = try TileManager.ensureHelper(tile, icon: TileIcons.view(for: tile, groups: groups, widgets: widgets))
        var editor = TileManager.DockEditor()
        editor.add(url)
        // If the Dock couldn't be written, don't save either, so no item shows as "in the Dock" without being there.
        guard editor.commit() else {
            TileManager.removeHelper(tile)
            throw DockError.dockNotUpdated
        }
        tiles.append(tile)
        TileStorage.save(tiles, to: defaults)
        syncHelpers()
        refreshLive(force: true)
    }

    func remove(_ id: UUID) {
        var tiles = self.tiles
        guard let tile = tiles.first(where: { $0.id == id }) else { return }
        if let url = TileManager.existingBundle(for: tile) {
            var editor = TileManager.DockEditor()
            editor.remove(url)
            editor.commit()
        }
        controllers[id]?.hover.stop()
        controllers[id] = nil
        TileManager.removeHelper(tile)
        tiles.removeAll { $0.id == id }
        TileStorage.save(tiles, to: defaults)
    }

    /// Icon or name change: the live image immediately, the .icns and name (Dock entry) after a short delay.
    func update(_ tile: DockTileItem) {
        var tiles = self.tiles
        guard let index = tiles.firstIndex(where: { $0.id == tile.id }) else { return }
        tiles[index] = tile
        TileStorage.save(tiles, to: defaults)
        TileManager.writeLiveImage(tile, icon: TileIcons.view(for: tile, groups: groups, widgets: widgets))
        iconRegenTasks[tile.id]?.cancel()
        iconRegenTasks[tile.id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self else { return }
            self.iconRegenTasks[tile.id] = nil
            // The item may have changed again during the wait: use the latest saved version.
            guard let current = self.tiles.first(where: { $0.id == tile.id }) else { return }
            self.regenerate(current)
        }
    }

    private func regenerate(_ tile: DockTileItem) {
        let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: tile.helperBundleID).isEmpty
        guard let result = try? TileManager.ensureHelper(tile, icon: TileIcons.view(for: tile, groups: groups, widgets: widgets))
        else { return }
        if let previous = result.previous {
            // The name changed: relaunch the helper under the new name and replace the Dock entry.
            DistributedNotificationCenter.default().postNotificationName(
                TileNotification.quit, object: tile.id.uuidString, userInfo: nil, deliverImmediately: true)
            var editor = TileManager.DockEditor()
            editor.replace(previous, with: result.url)
            editor.commit()
            Task { [weak self] in
                // Wait for the old helper to actually exit (at most 3 s); otherwise the launch would be skipped.
                let deadline = Date().addingTimeInterval(3)
                while !NSRunningApplication.runningApplications(withBundleIdentifier: tile.helperBundleID).isEmpty,
                      Date() < deadline {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                TileManager.launch(tile)
                self?.syncHelpers()
            }
        } else if !wasRunning {
            TileManager.launch(tile)
        }
    }

    /// Moves the item one step left (-1) or right (+1) in the Dock.
    func move(_ id: UUID, by offset: Int) {
        var tiles = self.tiles
        guard let index = tiles.firstIndex(where: { $0.id == id }), tiles.indices.contains(index + offset) else { return }
        tiles.swapAt(index, index + offset)
        TileStorage.save(tiles, to: defaults)
        // Only group items are reordered; the main AIDock icon stays where the user put it.
        var editor = TileManager.DockEditor()
        editor.reorder(tiles.compactMap { TileManager.existingBundle(for: $0) })
        editor.commit()
    }

    func setMainIcon(_ style: IconStyle) {
        TileStorage.setMainIcon(style, in: defaults)
        NotificationCenter.default.post(name: TileNotification.tilesChanged, object: nil)
    }

    func setShowMain(_ show: Bool) {
        defaults.set(show, forKey: TileStorage.showMainKey)
        applyMainVisibility(editDock: true)
    }

    // MARK: - Main icon

    /// If the main icon isn't in the Dock, the app moves to the menu bar.
    private func applyMainVisibility(editDock: Bool) {
        let show = TileStorage.showMain(in: defaults)
        if editDock {
            var editor = TileManager.DockEditor()
            if show { editor.add(Bundle.main.bundleURL) } else { editor.remove(Bundle.main.bundleURL) }
            editor.commit()
        }
        if show {
            NSApp.setActivationPolicy(.regular)
            statusItem.map { NSStatusBar.system.removeStatusItem($0) }
            statusItem = nil
            if mainController == nil {
                let panel = PanelController(store: store, widgets: widgets, defaults: defaults, onShowSettings: onShowSettings)
                let hover = HoverController(panel: panel, defaults: defaults)
                hover.start()
                mainController = (panel, hover)
            }
        } else {
            mainController?.hover.stop()
            mainController = nil
            NSApp.setActivationPolicy(.accessory)
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                item.button?.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: "AIDock")
                let menu = NSMenu()
                let settings = NSMenuItem(title: L("AIDock Settings…"), action: #selector(StatusTarget.settings), keyEquivalent: ",")
                settings.target = StatusTarget.shared
                menu.addItem(settings)
                menu.addItem(.separator())
                menu.addItem(withTitle: L("Quit AIDock"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
                item.menu = menu
                statusItem = item
            }
        }
    }

    /// An app was dropped on the main AIDock icon: add it to the selected group and show the panel.
    func dropOnMain(_ urls: [URL]) {
        let apps = urls.filter { $0.pathExtension == "app" }
        guard !apps.isEmpty, let pair = mainController else { return }
        pair.hover.pin()
        pair.panel.dropApps(apps, before: nil)
    }

    /// Click on the main icon (if it's shown in the Dock).
    func toggleMainPin() {
        mainController?.hover.togglePin()
    }

    func showSettingsFromMenu() { onShowSettings() }
}

/// Target of the menu bar item (an NSObject for the selector).
@MainActor
final class StatusTarget: NSObject {
    static let shared = StatusTarget()
    @objc func settings() { DockCoordinator.shared?.showSettingsFromMenu() }
}
