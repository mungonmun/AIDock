import AIDockCore
import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Data for one app tile in the panel.
struct AppTile: Identifiable, Equatable {
    let id: UUID
    let bundleID: String
    let name: String
    let icon: NSImage
    let appURL: URL?
    let providerID: String?
    var isRunning: Bool

    var isInstalled: Bool { appURL != nil }
}

@MainActor
@Observable
final class PanelModel {
    var tiles: [AppTile] = []
    /// Drives the show/hide animation.
    var isShown = false
    /// The moment reset times are computed from; updated each time the panel opens.
    var now = Date()
    /// The tile under the mouse (for highlighting).
    var hoveredTileID: UUID?
    /// The user's groups (edited in Settings) and the selected tab.
    var groups: [DockGroup] = []
    var selectedGroupID: UUID?
    /// Tabs on the main icon; a title on a group/widget panel added to the Dock.
    var showsTabs = true
    /// The page of the selected group being shown.
    var page = 0
    var isRenaming = false
    /// A file from outside is over the panel.
    var isDropTarget = false
    /// The tile that is the current drop target.
    var dropTargetID: UUID?
    /// The appearance inspector is open.
    var isInspecting = false
    /// The selected group's Dock item (if any).
    var groupTile: DockTileItem?
    var renameDraft = ""
    /// [bundle ID: detail] — active tab for browsers, last message for messaging apps.
    var details: [String: TileDetail] = [:]
    /// [bundle ID: Dock badge]
    var badges: [String: String] = [:]

    var selectedGroup: DockGroup? {
        groups.first { $0.id == selectedGroupID } ?? groups.first
    }
}

/// What the panel shows: all groups (main icon) or a single group/widget added to the Dock.
enum PanelMode: Equatable {
    case tabs
    case group(UUID)
    case widget(WidgetKind)
    case stack([WidgetKind])
}

/// Panel window that does not steal focus. Can become key when pinned so it receives Esc.
private final class AIPanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Manages the panel (NSPanel + SwiftUI): content, placement, showing and hiding, launching apps.
@MainActor
final class PanelController {
    static let animationDuration: TimeInterval = 0.12

    var onDismiss: (() -> Void)?
    /// Content size changed (tab switch): the position must be recomputed.
    var onNeedsRelayout: (() -> Void)?

    private let store: UsageStore
    private let widgets: WidgetStore
    private let defaults: UserDefaults
    private let model = PanelModel()
    private let window: AIPanelWindow
    private let hostingView: NSHostingView<RootPanelView>
    private let effectView = NSVisualEffectView()
    private let tintView = NSView()
    private let tintLayer = CAGradientLayer()
    private var appliedAppearance: GroupAppearance?
    private var inspector: InspectorWindow?
    private let maskLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private var insetConstraints: [NSLayoutConstraint] = []
    private var placement = ArrowPlacement(edge: .bottom, offset: 40)
    /// Request to the hover controller: the panel is pinned once editing starts.
    var onRequestPin: (() -> Void)?
    private var hideWorkItem: DispatchWorkItem?
    private var workspaceTokens: [NSObjectProtocol] = []
    private var liveTimer: Timer?
    private var scrollMonitor: Any?
    private var scrollAccumulator: CGFloat = 0
    private var onShowSettings: () -> Void = {}
    private var detailTask: Task<Void, Never>?
    /// Reads Dock badges (requires Accessibility permission).
    let dockObserver = DockObserver()

    private let mode: PanelMode

    init(store: UsageStore, widgets: WidgetStore, defaults: UserDefaults, mode: PanelMode = .tabs,
         onShowSettings: @escaping () -> Void) {
        self.mode = mode
        self.store = store
        self.widgets = widgets
        self.defaults = defaults

        window = AIPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        // Above the Dock, on all Spaces, and over full-screen apps.
        // Note: `isFloatingPanel` resets the level to .floating; set the level after it.
        window.isFloatingPanel = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.becomesKeyOnlyIfNeeded = true
        window.hidesOnDeactivate = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none

        // System material background; its shape (rounded body + arrow pointing at the icon) comes from a mask layer.
        let effect = effectView
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.mask = maskLayer
        borderLayer.fillColor = nil
        borderLayer.strokeColor = NSColor.white.withAlphaComponent(0.16).cgColor
        borderLayer.lineWidth = 1
        effect.layer?.addSublayer(borderLayer)

        hostingView = NSHostingView(rootView: RootPanelView(model: model, store: store, widgets: widgets, actions: PanelActions()))
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        // Theme tint: above the system material, below the content; the mask clips it to the shape too.
        tintView.wantsLayer = true
        tintView.layer = tintLayer
        tintView.translatesAutoresizingMaskIntoConstraints = false
        tintLayer.startPoint = CGPoint(x: 0.5, y: 1)
        tintLayer.endPoint = CGPoint(x: 0.5, y: 0)
        effect.addSubview(tintView)
        NSLayoutConstraint.activate([
            tintView.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            tintView.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            tintView.topAnchor.constraint(equalTo: effect.topAnchor),
            tintView.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        effect.addSubview(hostingView)
        insetConstraints = [
            hostingView.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: hostingView.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: effect.topAnchor),
            effect.bottomAnchor.constraint(equalTo: hostingView.bottomAnchor),
        ]
        NSLayoutConstraint.activate(insetConstraints)
        window.contentView = effect

        var actions = PanelActions()
        actions.open = { [weak self] tile in self?.open(tile) }
        actions.openDetail = { [weak self] tile, detail in self?.openDetail(tile, detail) }
        actions.removeFromGroup = { [weak self] tile in self?.removeFromSelectedGroup(tile) }
        actions.selectGroup = { [weak self] id in self?.selectGroup(id) }
        actions.reveal = { tile in
            if let url = tile.appURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        actions.quit = { tile in
            NSRunningApplication.runningApplications(withBundleIdentifier: tile.bundleID).first?.terminate()
        }
        actions.settings = { [weak self] in
            self?.onDismiss?()
            onShowSettings()
        }
        actions.showMenu = { [weak self] in self?.showGroupMenu() }
        actions.setLayout = { [weak self] layout in self?.setLayout(layout) }
        actions.addApps = { [weak self] in self?.addApps() }
        actions.newGroup = { [weak self] in self?.newGroup() }
        actions.commitRename = { [weak self] name in self?.commitRename(name) }
        actions.dropApps = { [weak self] urls, before in self?.dropApps(urls, before: before) }
        actions.openFiles = { [weak self] urls, tile in self?.openFiles(urls, with: tile) }
        actions.moveApp = { [weak self] id, target in self?.mutateGroup { $0.moveApp(id, to: target) } }
        actions.beginDrag = { [weak self] in self?.onRequestPin?() }
        self.onShowSettings = onShowSettings
        hostingView.rootView = RootPanelView(model: model, store: store, widgets: widgets, actions: actions)

        // Horizontal trackpad scroll changes the page (while the panel is visible and the pointer is over it).
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.handleScroll(event) ?? false }
            return handled ? nil : event
        }

        reloadTiles()
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceTokens.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateRunningState() }
            })
        }
    }

    var isVisible: Bool { model.isShown }
    var frame: CGRect { window.frame }

    /// Whether the point is in the panel or the inspector beside it (for hover and outside clicks).
    func contains(_ point: CGPoint) -> Bool {
        window.frame.contains(point) || (inspector?.isVisible == true && inspector!.frame.contains(point))
    }

    /// Window size: content plus the arrow margin on the Dock side.
    func preferredSize(orientation: DockOrientation) -> CGSize {
        reloadTiles()
        hostingView.layoutSubtreeIfNeeded()
        return CalloutGeometry.windowSize(content: hostingView.fittingSize, orientation: orientation)
    }

    /// Inset on the arrow edge and the mask shape.
    private func applyShape(_ placement: ArrowPlacement, size: CGSize) {
        self.placement = placement
        let d = CalloutGeometry.arrowDepth
        insetConstraints[0].constant = placement.edge == .left ? d : 0
        insetConstraints[1].constant = placement.edge == .right ? d : 0
        insetConstraints[2].constant = 0
        insetConstraints[3].constant = placement.edge == .bottom ? d : 0
        let bounds = CGRect(origin: .zero, size: size)
        let path = CalloutGeometry.path(in: bounds, placement: placement)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        maskLayer.frame = bounds
        maskLayer.path = path
        borderLayer.frame = bounds
        borderLayer.path = path
        CATransaction.commit()
    }

    func show(at frame: CGRect, placement: ArrowPlacement) {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        model.now = Date()
        applyShape(placement, size: frame.size)
        window.setFrame(frame, display: true)
        window.orderFrontRegardless()
        window.invalidateShadow()
        model.isShown = true
        refreshLiveData()
        // Live data while the panel is open: system every 2 s, tabs/messages every 6 s.
        liveTimer?.invalidate()
        var tick = 0
        liveTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                tick += 1
                if self.model.selectedGroup?.widgets.contains(.system) == true {
                    self.widgets.refreshSystem()
                }
                if tick % 3 == 0 { self.refreshLiveData() }
            }
        }
        if ProcessInfo.processInfo.environment["AIDOCK_DEBUG_INSPECT"] != nil { openInspector() }
        if DebugLog.isEnabled { writeDebugSnapshot() }
    }

    /// Badges (synchronous, cheap) and tile details (in the background).
    func refreshLiveData() {
        model.now = Date()
        let kinds = Set(model.selectedGroup?.widgets ?? [])
        if !kinds.isEmpty {
            Task { await widgets.refresh(kinds) }
        }
        guard !model.tiles.isEmpty else { return }
        dockObserver.readBadges { [weak self] badges in
            guard let self, badges != self.model.badges else { return }
            self.model.badges = badges
        }
        detailTask?.cancel()
        let tiles = model.tiles.filter { DetailReaders.supportsDetail($0.bundleID) }
        guard !tiles.isEmpty else { return }
        detailTask = Task { [weak self] in
            var details: [String: TileDetail] = [:]
            await withTaskGroup(of: (String, TileDetail?).self) { group in
                for tile in tiles {
                    group.addTask {
                        (tile.bundleID, await DetailReaders.detail(for: tile.bundleID, isRunning: tile.isRunning))
                    }
                }
                for await (id, detail) in group { details[id] = detail }
            }
            guard !Task.isCancelled, let self else { return }
            if details != self.model.details { self.model.details = details }
        }
    }

    /// Debugging: writes the real window's contents as a PNG next to the log file.
    private func writeDebugSnapshot() {
        guard let path = ProcessInfo.processInfo.environment["AIDOCK_DEBUG_LOG"] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let view = self.window.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + ".panel.png"))
                if let inspectorView = self.inspector?.window.contentView, self.inspector?.isVisible == true,
                   let irep = inspectorView.bitmapImageRepForCachingDisplay(in: inspectorView.bounds) {
                    inspectorView.cacheDisplay(in: inspectorView.bounds, to: irep)
                    try? irep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + ".inspector.png"))
                }
                DebugLog.write("panel window: \(self.window.frame) level=\(self.window.level.rawValue) visible=\(self.window.isVisible)")
            }
        }
    }

    func hide() {
        model.isRenaming = false
        closeInspector()
        liveTimer?.invalidate()
        liveTimer = nil
        model.isShown = false
        model.hoveredTileID = nil
        hideWorkItem?.cancel()
        // Remove the window once the hide animation ends; immediately if "Reduce motion" is on.
        let delay = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Self.animationDuration
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.model.isShown else { return }
                self.window.orderOut(nil)
            }
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// When the controller is discarded: monitors, observers, the timer, and windows are removed.
    /// Otherwise scroll monitors and observers would pile up with every rebuilt Dock item.
    func tearDown() {
        hide()
        hideWorkItem?.cancel()
        window.orderOut(nil)
        detailTask?.cancel()
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceTokens.forEach { workspace.removeObserver($0) }
        workspaceTokens.removeAll()
        inspector?.window.orderOut(nil)
        inspector = nil
    }

    /// Becomes the key window when pinned, for the keyboard (Esc, VoiceOver).
    func becomeKey() {
        window.makeKey()
    }

    // MARK: - Tiles

    /// Reloads the groups from settings and builds the selected group's tiles.
    private func reloadTiles() {
        var groups = GroupStorage.load(from: defaults)
        switch mode {
        case .tabs:
            model.showsTabs = true
        case .group(let id):
            groups = groups.filter { $0.id == id }
            model.showsTabs = false
            model.selectedGroupID = id
        case .widget(let kind):
            // Virtual single-widget group; the ID is derived from the kind.
            let id = UUID(uuidString: "00000000-0000-0000-0000-0000000000\(String(format: "%02d", WidgetKind.allCases.firstIndex(of: kind) ?? 0))")!
            groups = [DockGroup(id: id, name: kind.title, symbol: kind.symbolName, items: [.widget(kind)])]
            model.showsTabs = false
            model.selectedGroupID = id
        case .stack(let kinds):
            // All widgets in the stack in one panel.
            let id = UUID(uuidString: "00000000-0000-0000-0000-00000000ff00")!
            groups = [DockGroup(id: id, name: L("Smart Stack"), symbol: "square.stack.3d.up.fill", items: kinds.map { .widget($0) })]
            model.showsTabs = false
            model.selectedGroupID = id
        }
        if groups != model.groups { model.groups = groups }
        if mode == .tabs, model.selectedGroupID == nil || !groups.contains(where: { $0.id == model.selectedGroupID }) {
            model.selectedGroupID = defaults.string(forKey: GroupStorage.selectedKey).flatMap(UUID.init(uuidString:))
        }
        let tiles = Self.makeTiles(for: model.selectedGroup)
        if tiles != model.tiles { model.tiles = tiles }
        var appearance = model.selectedGroup?.effectiveAppearance ?? .default
        // Debugging: `AIDOCK_DEBUG_THEME=<id>` applies a theme without saving it.
        if let debugTheme = ProcessInfo.processInfo.environment["AIDOCK_DEBUG_THEME"] { appearance.themeID = debugTheme }
        applyAppearance(appearance)
        if let id = model.selectedGroup?.id {
            model.groupTile = TileStorage.tile(for: .group(id), in: TileStorage.load(from: defaults))
        } else {
            model.groupTile = nil
        }
    }

    static func makeTiles(for group: DockGroup?) -> [AppTile] {
        guard let group else { return [] }
        let workspace = NSWorkspace.shared
        let running = Set(workspace.runningApplications.compactMap(\.bundleIdentifier))
        return group.appBundleIDs.compactMap { bundleID -> AppTile? in
            // An uninstalled app is silently skipped; it stays saved in the group and reappears if reinstalled.
            guard let url = AppCatalog.shared.app(for: bundleID).map({ URL(fileURLWithPath: $0.path) })
                ?? workspace.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
            return AppTile(
                id: Self.stableID(bundleID),
                bundleID: bundleID,
                name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""),
                icon: workspace.icon(forFile: url.path),
                appURL: url,
                providerID: Self.providerID(for: bundleID),
                isRunning: running.contains(bundleID)
            )
        }
    }

    private func selectGroup(_ id: UUID) {
        guard id != model.selectedGroup?.id else { return }
        model.selectedGroupID = id
        defaults.set(id.uuidString, forKey: GroupStorage.selectedKey)
        model.details = [:]
        model.page = 0
        model.isRenaming = false
        reloadTiles()
        onNeedsRelayout?()
        refreshLiveData()
    }

    private func removeFromSelectedGroup(_ tile: AppTile) {
        guard let id = model.selectedGroup?.id else { return }
        var groups = GroupStorage.load(from: defaults)
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[index].remove(.app(bundleID: tile.bundleID))
        GroupStorage.save(groups, to: defaults)
        reloadTiles()
        onNeedsRelayout?()
    }

    /// Moves the visible panel to the given frame with its new size.
    func move(to frame: CGRect, placement: ArrowPlacement) {
        applyShape(placement, size: frame.size)
        window.setFrame(frame, display: true)
        window.invalidateShadow()
        positionInspector()
    }

    // MARK: - Theme

    /// System theme: material and system appearance only; colored theme: gradient layer and light/dark appearance.
    private func applyAppearance(_ appearance: GroupAppearance) {
        guard appearance != appliedAppearance else { return }
        appliedAppearance = appearance
        let theme = appearance.theme
        if theme.isSystem {
            window.appearance = nil
            tintLayer.opacity = 0
        } else {
            window.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
            let top = NSColor(hex: theme.topColor ?? "000000"), bottom = NSColor(hex: theme.bottomColor ?? "000000")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            tintLayer.colors = [top.cgColor, bottom.cgColor]
            tintLayer.opacity = Float(appearance.tintOpacity)
            CATransaction.commit()
        }
        inspector?.window.appearance = window.appearance
    }

    // MARK: - Appearance inspector

    private func openInspector() {
        onRequestPin?()
        if inspector == nil {
            var actions = InspectorActions()
            actions.setTheme = { [weak self] id in self?.setTheme(id) }
            actions.setGlass = { [weak self] value in self?.mutateGroup(relayout: false) { group in
                var appearance = group.effectiveAppearance
                appearance.glass = value
                group.appearance = appearance
            } }
            actions.setLayout = { [weak self] layout in self?.setLayout(layout) }
            actions.setIconKind = { [weak self] kind in self?.setTileIconKind(kind) }
            actions.addToDock = { [weak self] in
                guard let self, let id = self.model.selectedGroup?.id else { return }
                DockCoordinator.shared?.addShowingErrors(.group(id))
                self.reloadTiles()
                if let tile = self.model.groupTile, let theme = self.model.selectedGroup?.effectiveAppearance.theme {
                    var updated = tile
                    updated.icon = updated.icon.matching(theme)
                    DockCoordinator.shared?.update(updated)
                }
            }
            actions.close = { [weak self] in self?.closeInspector() }
            inspector = InspectorWindow(model: model, actions: actions)
        }
        inspector?.window.appearance = window.appearance
        positionInspector()
        inspector?.window.orderFrontRegardless()
        model.isInspecting = true
    }

    private func closeInspector() {
        inspector?.window.orderOut(nil)
        model.isInspecting = false
    }

    /// The inspector sits on the side of the panel away from the Dock, top-aligned, kept on screen.
    private func positionInspector() {
        guard let inspector, model.isInspecting || inspector.isVisible else { return }
        let size = inspector.preferredSize()
        let panel = window.frame
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? panel
        var x = placement.edge == .right ? panel.minX - 8 - size.width : panel.maxX + 8
        if x + size.width > screen.maxX { x = panel.minX - 8 - size.width }
        if x < screen.minX { x = screen.minX + 8 }
        var y = panel.maxY - size.height
        y = min(max(y, screen.minY + 8), screen.maxY - 8 - size.height)
        inspector.window.setFrame(CGRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }

    private func setTheme(_ id: String) {
        mutateGroup(relayout: false) { group in
            var appearance = group.effectiveAppearance
            appearance.themeID = id
            group.appearance = appearance
        }
        // The group's Dock icon follows the theme.
        if let tile = model.groupTile, let theme = model.selectedGroup?.effectiveAppearance.theme, !theme.isSystem {
            var updated = tile
            updated.icon = updated.icon.matching(theme)
            DockCoordinator.shared?.update(updated)
            model.groupTile = updated
        }
    }

    private func setTileIconKind(_ kind: IconKind) {
        guard var tile = model.groupTile else { return }
        tile.icon.kind = kind
        if kind == .text, tile.icon.text.isEmpty {
            tile.icon.text = String((model.selectedGroup?.name ?? "?").prefix(2))
        }
        DockCoordinator.shared?.update(tile)
        model.groupTile = tile
    }

    /// The tile ID is derived from the bundle ID, so the highlight survives a rescan.
    private static func stableID(_ bundleID: String) -> UUID {
        var bytes = [UInt8](repeating: 0, count: 16)
        for (i, b) in bundleID.utf8.enumerated() { bytes[i % 16] = bytes[i % 16] &* 31 &+ b }
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    static func providerID(for bundleID: String) -> String? {
        switch bundleID {
        case "com.anthropic.claudefordesktop": "claude"
        case "com.openai.chat": "chatgpt"
        default: nil
        }
    }

    private func updateRunningState() {
        guard model.isShown else { return }
        reloadTiles()
    }

    /// Click: brings the app forward if running, otherwise opens it; then closes the panel.
    private func open(_ tile: AppTile) {
        launch(tile)
        onDismiss?()
    }

    /// Brings the app forward if running, otherwise opens it.
    private func launch(_ tile: AppTile) {
        guard let url = tile.appURL else { return }
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: tile.bundleID).first {
            running.activate()
            DebugLog.write("activated: \(tile.bundleID)")
        } else {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            DebugLog.write("opened: \(tile.bundleID)")
        }
    }

    /// Detail click: a tab brings the browser forward, a permission notice opens System Settings.
    private func openDetail(_ tile: AppTile, _ detail: TileDetail) {
        switch detail {
        case .tab(let tab):
            if tile.isRunning {
                open(tile)
            } else if let url = URL(string: tab.url), let appURL = tile.appURL {
                // Browser not running (e.g. Firefox): open the last tab in that browser.
                NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
                onDismiss?()
            }
        case .notice(_, let settingsURL):
            if let settingsURL, let url = URL(string: settingsURL) { NSWorkspace.shared.open(url) }
            onDismiss?()
        case .message:
            open(tile)
        }
    }

    // MARK: - Group menu and editing

    private var selectedGroupID: UUID? { model.selectedGroup?.id }

    /// Changes the group in settings and refreshes the panel.
    private func mutateGroup(relayout: Bool = true, _ change: (inout DockGroup) -> Void) {
        guard let id = selectedGroupID else { return }
        var groups = GroupStorage.load(from: defaults)
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        change(&groups[index])
        GroupStorage.save(groups, to: defaults)
        reloadTiles()
        if relayout { onNeedsRelayout?() }
    }

    private func showGroupMenu() {
        onRequestPin?()
        let menu = NSMenu()
        let group = model.selectedGroup
        let inTabs = mode == .tabs
        let isWidgetPanel: Bool = switch mode {
        case .widget, .stack: true
        case .tabs, .group: false
        }

        if group != nil, !isWidgetPanel {
            menu.addItem(ClosureMenuItem(L("Add Apps…"), symbol: "plus") { [weak self] in self?.addApps() })
            if !model.tiles.isEmpty {
                menu.addItem(ClosureMenuItem(L("Open All"), symbol: "play") { [weak self] in self?.openAll() })
            }
            menu.addItem(ClosureMenuItem(L("Rename"), symbol: "pencil") { [weak self] in self?.startRename() })
            let layoutItem = NSMenuItem(title: L("Layout"), action: nil, keyEquivalent: "")
            layoutItem.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: nil)
            let layoutMenu = NSMenu()
            for layout in PanelLayout.allCases {
                let item = ClosureMenuItem(layout.title, symbol: layout.symbolName) { [weak self] in self?.setLayout(layout) }
                item.state = group?.effectiveLayout == layout ? .on : .off
                layoutMenu.addItem(item)
            }
            layoutItem.submenu = layoutMenu
            menu.addItem(layoutItem)
            menu.addItem(ClosureMenuItem(L("Edit Appearance…"), symbol: "paintpalette") { [weak self] in self?.openInspector() })
        }
        if inTabs {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(L("New Group"), symbol: "folder.badge.plus") { [weak self] in self?.newGroup() })
        }
        if let group, !isWidgetPanel {
            let inDock = TileStorage.tile(for: .group(group.id), in: TileStorage.load(from: defaults)) != nil
            menu.addItem(ClosureMenuItem(inDock ? L("Remove from Dock") : L("Add to Dock as Separate Icon"),
                                         symbol: inDock ? "dock.arrow.up.rectangle" : "dock.arrow.down.rectangle") { [weak self] in
                self?.toggleDock(group.id, inDock: inDock)
            })
            menu.addItem(.separator())
            let delete = ClosureMenuItem(L("Delete Group…"), symbol: "trash") { [weak self] in self?.deleteGroup() }
            menu.addItem(delete)
        }
        menu.addItem(.separator())
        let login = ClosureMenuItem(L("Launch at Login"), symbol: "power") { [weak self] in self?.toggleLaunchAtLogin() }
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(ClosureMenuItem(L("Settings…"), symbol: "gearshape") { [weak self] in self?.openSettings() })

        guard let view = window.contentView else { return }
        let location = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        menu.popUp(positioning: nil, at: location, in: view)
    }

    /// Adds dropped apps to the selected group; the panel stays open.
    func dropApps(_ urls: [URL], before: String?) {
        onRequestPin?()
        let ids = urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        guard !ids.isEmpty else { return }
        AppCatalog.shared.reload()
        mutateGroup { $0.insertApps(ids, before: before) }
    }

    /// Files dropped onto an app: open them with that app.
    private func openFiles(_ urls: [URL], with tile: AppTile) {
        guard let appURL = tile.appURL else { return }
        NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
        onDismiss?()
    }

    private func setLayout(_ layout: PanelLayout) {
        model.page = 0
        mutateGroup { $0.layout = layout }
    }

    private func openAll() {
        for tile in model.tiles { launch(tile) }
        onDismiss?()
    }

    private func startRename() {
        onRequestPin?()
        model.renameDraft = model.selectedGroup?.name ?? ""
        model.isRenaming = true
        window.makeKey()
        onNeedsRelayout?()
    }

    private func commitRename(_ name: String?) {
        model.isRenaming = false
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { mutateGroup { $0.name = trimmed } } else { onNeedsRelayout?() }
    }

    /// Picks one or more apps from the Applications folder and adds them to the group.
    private func addApps() {
        onRequestPin?()
        let panel = NSOpenPanel()
        panel.title = L("Add apps to group")
        panel.prompt = L("Add")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        NSApp.activate()
        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let self else { return }
                let ids = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
                self.mutateGroup { group in ids.forEach { group.add(.app(bundleID: $0)) } }
            }
        }
    }

    private func newGroup() {
        var groups = GroupStorage.load(from: defaults)
        let group = DockGroup(name: L("New Group"))
        groups.append(group)
        GroupStorage.save(groups, to: defaults)
        model.selectedGroupID = group.id
        defaults.set(group.id.uuidString, forKey: GroupStorage.selectedKey)
        model.page = 0
        reloadTiles()
        startRename()
    }

    /// Permanent deletion: asks for confirmation. If the group is a separate Dock icon, that is removed too.
    private func deleteGroup() {
        guard let group = model.selectedGroup else { return }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = L("Delete group \"%@\"?", group.name)
        alert.informativeText = L("The group's %ld items and its settings will be deleted; the apps themselves are not touched. This cannot be undone.", group.items.count)
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("Delete"))
        alert.addButton(withTitle: L("Cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let tile = TileStorage.tile(for: .group(group.id), in: TileStorage.load(from: defaults)) {
            DockCoordinator.shared?.remove(tile.id)
        }
        var groups = GroupStorage.load(from: defaults)
        groups.removeAll { $0.id == group.id }
        GroupStorage.save(groups, to: defaults)
        model.selectedGroupID = groups.first?.id
        if case .group = mode { onDismiss?(); return }
        reloadTiles()
        onNeedsRelayout?()
    }

    private func toggleDock(_ id: UUID, inDock: Bool) {
        onDismiss?()
        if inDock {
            if let tile = TileStorage.tile(for: .group(id), in: TileStorage.load(from: defaults)) {
                DockCoordinator.shared?.remove(tile.id)
            }
        } else {
            DockCoordinator.shared?.addShowingErrors(.group(id))
        }
    }

    private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = L("Couldn't set launch at login")
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    private func openSettings() {
        onDismiss?()
        onShowSettings()
    }

    /// The page changes once enough horizontal scroll accumulates.
    private func handleScroll(_ event: NSEvent) -> Bool {
        guard model.isShown, event.window === window,
              let group = model.selectedGroup else { return false }
        let pages = group.effectiveLayout.pageCount(for: model.tiles.count)
        guard pages > 1, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return false }
        if event.phase == .began { scrollAccumulator = 0 }
        scrollAccumulator += event.scrollingDeltaX
        if abs(scrollAccumulator) > 40 {
            let next = model.page + (scrollAccumulator < 0 ? 1 : -1)
            model.page = min(max(0, next), pages - 1)
            scrollAccumulator = 0
        }
        return true
    }
}

/// Closure-based menu item (no AppKit selector).
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, symbol: String? = nil, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}
