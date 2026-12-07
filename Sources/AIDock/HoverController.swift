import AIDockCore
import AppKit

/// Feeds the mouse position into the state machine and opens/closes the panel.
///
/// - Global mouse monitoring catches entry into the icon while the panel is closed.
/// - While the panel is visible or a delay is counting, a 30 Hz timer polls the mouse; when idle the timer stops.
/// - The icon frame is re-read every 2 seconds, and more often while the mouse is near the icon
///   (the cache goes stale if the Dock restarts, apps launch or quit, or magnification moves the icon).
@MainActor
final class HoverController {
    private let observer: DockObserver
    private let promptsForPermission: Bool
    private let panel: PanelController
    private let defaults: UserDefaults
    private var machine = HoverStateMachine()

    private var globalMouseMonitor: Any?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var tickTimer: Timer?
    private var frameTimer: Timer?
    private var notificationTokens: [(NotificationCenter, NSObjectProtocol)] = []

    private var lastFrameRefresh: TimeInterval = 0
    private var screenLocked = false
    private var loggedFirstMouseEvent = false
    private var lastLoggedTrust: Bool?
    private var lastLoggedFrame: CGRect?

    /// Geometry in effect while the panel is visible (AppKit coordinates).
    private var shownHitRect: CGRect = .null
    private var shownBridge: CGRect = .null
    /// Icon frame used when the panel opened (derived from the mouse position without permission).
    private var lastIconFrame: CGRect?
    /// Drag pasteboard counter: recorded on mouse up; if it changes while pressed, a real drag is in progress.
    private var dragBaseline = NSPasteboard(name: .drag).changeCount
    private var lastButtons = 0

    init(panel: PanelController, defaults: UserDefaults, observer: DockObserver = DockObserver(),
         promptsForPermission: Bool = true) {
        self.panel = panel
        self.observer = observer
        self.promptsForPermission = promptsForPermission
        self.defaults = defaults
        panel.onDismiss = { [weak self] in self?.dismiss() }
        panel.onNeedsRelayout = { [weak self] in self?.relayout() }
        panel.onRequestPin = { [weak self] in self?.pin() }
        observer.onFrameRead = { [weak self] frame in self?.frameRead(frame) }
        reloadDelays()
    }

    var isAccessibilityTrusted: Bool { observer.isTrusted }

    func start() {
        if promptsForPermission, !observer.isTrusted {
            observer.promptForPermission()
        }
        refreshFrame()

        // Mouse events arrive on the main thread.
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
        // Pinned panel: closes on a click outside the panel and icon (for helper icons the main app
        // isn't active, so no "app resigned active" event arrives).
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.clickedOutside() }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.handleKey(event) ?? false }
            return handled ? nil : event
        }
        frameTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshFrame() }
        }
        frameTimer?.tolerance = 0.5

        observe(NotificationCenter.default, UserDefaults.didChangeNotification) { $0.reloadDelays() }
        observe(NotificationCenter.default, NSApplication.didResignActiveNotification) { $0.appResignedActive() }
        observe(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification) { $0.refreshFrame() }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.didLaunchApplicationNotification) { $0.refreshFrame() }
        observe(workspace, NSWorkspace.didTerminateApplicationNotification) { $0.refreshFrame() }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.refreshFrame() }
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.setScreenLocked(true) }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.setScreenLocked(false) }
    }

    func stop() {
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        globalMouseMonitor = nil
        globalClickMonitor = nil
        // `stop` is only called when the controller is discarded: the panel's resources are released too.
        panel.tearDown()
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        localKeyMonitor = nil
        tickTimer?.invalidate()
        tickTimer = nil
        frameTimer?.invalidate()
        frameTimer = nil
        observer.onFrameRead = nil
        for (center, token) in notificationTokens { center.removeObserver(token) }
        notificationTokens.removeAll()
    }

    /// Click on the Dock icon: pins the panel, or closes it if pinned (F8). This is how to open the panel without permission.
    func togglePin() {
        machine.togglePin()
        applyState(reason: "click")
    }

    /// Editing started in the panel: stays open even if the mouse leaves.
    func pin() {
        guard machine.state != .pinned else { return }
        machine.pin()
        applyState(reason: "editing")
    }

    func dismiss() {
        guard machine.state != .closed else { return }
        machine.dismiss()
        applyState(reason: "dismiss")
    }

    // MARK: - Events

    private func pointerMoved() {
        if !loggedFirstMouseEvent {
            loggedFirstMouseEvent = true
            DebugLog.write("global mouse event received (accessibility permission: \(observer.isTrusted))")
        }
        evaluate()
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        // 53 = Esc
        guard event.keyCode == 53, machine.isPanelVisible else { return false }
        dismiss()
        return true
    }

    private func clickedOutside() {
        guard machine.state == .pinned else { return }
        let mouse = NSEvent.mouseLocation
        if panel.contains(mouse) || shownHitRect.contains(mouse) { return }
        dismiss()
    }

    private func appResignedActive() {
        // A pinned panel closes when clicking elsewhere.
        if machine.state == .pinned { dismiss() }
    }

    private func setScreenLocked(_ locked: Bool) {
        screenLocked = locked
        if locked { dismiss() }
    }

    private func reloadDelays() {
        machine.openDelay = max(0, defaults.double(forKey: AppSettings.Key.openDelay)) / 1000
        machine.closeDelay = max(0, defaults.double(forKey: AppSettings.Key.closeDelay)) / 1000
    }

    // MARK: - State

    private func evaluate() {
        let now = ProcessInfo.processInfo.systemUptime
        let mouse = NSEvent.mouseLocation

        // Refresh the frame often while the mouse is near the icon: with magnification on, the icon moves with the mouse.
        if let frame = observer.iconFrame, now - lastFrameRefresh > 0.2,
           frame.insetBy(dx: -120, dy: -120).contains(mouse) {
            refreshFrame()
        }

        let hitRect = machine.isPanelVisible ? shownHitRect : currentHitRect()
        var inIcon = hitRect.contains(mouse)

        // Hovering over the icon while dragging a file/app opens the panel (like Dock folders).
        let buttons = NSEvent.pressedMouseButtons
        if buttons == 0, lastButtons != 0 { dragBaseline = NSPasteboard(name: .drag).changeCount }
        lastButtons = buttons
        let isDragging = buttons != 0 && NSPasteboard(name: .drag).changeCount != dragBaseline

        // Suppression: the panel doesn't open on a plain press-and-hold (Dock menu, moving the icon) or on a locked screen.
        if !machine.isPanelVisible, (buttons != 0 && !isDragging) || screenLocked {
            inIcon = false
        }
        // If "Only on click" is selected, hovering doesn't open it (opening while dragging still works).
        if !machine.isPanelVisible, !isDragging, !defaults.bool(forKey: AppSettings.Key.openOnHover) {
            inIcon = false
        }
        let inBridgeOrPanel = machine.isPanelVisible
            && (panel.contains(mouse) || shownBridge.contains(mouse))

        let before = machine.state
        machine.update(pointer: .init(inIcon: inIcon, inBridgeOrPanel: inBridgeOrPanel), now: now)
        // A panel opened by dragging shouldn't close until the drop.
        if isDragging, machine.state == .open { machine.pin() }
        if machine.state != before {
            applyState(reason: isDragging ? "drag" : "mouse")
        }
    }

    private func currentHitRect() -> CGRect {
        guard let frame = observer.iconFrame else { return .null }
        let screen = screen(containing: frame)
        return PanelGeometry.iconHitRect(iconFrame: frame, orientation: observer.orientation, screenFrame: screen.frame)
    }

    private func applyState(reason: String) {
        DebugLog.write("state: \(machine.state) (\(reason))")

        if machine.isPanelVisible, !panel.isVisible {
            showPanel()
        } else if !machine.isPanelVisible, panel.isVisible {
            panel.hide()
        }
        if machine.state == .pinned {
            panel.becomeKey()
        }

        // The timer only runs while mouse tracking is needed; it stops when idle or pinned.
        let needsTicks: Bool
        switch machine.state {
        case .waiting, .open, .closing: needsTicks = true
        case .closed, .pinned: needsTicks = false
        }
        if needsTicks, tickTimer == nil {
            tickTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.evaluate() }
            }
        } else if !needsTicks, tickTimer != nil {
            tickTimer?.invalidate()
            tickTimer = nil
        }
    }

    /// The panel size changes when the tab changes: reposition relative to the same icon.
    private func relayout() {
        guard panel.isVisible else { return }
        let l = layout()
        panel.move(to: l.panelFrame, placement: l.placement)
    }

    private func layout() -> (panelFrame: CGRect, placement: ArrowPlacement, hitRect: CGRect, bridge: CGRect) {
        let orientation = observer.orientation
        let mouse = NSEvent.mouseLocation
        let iconFrame = observer.iconFrame ?? lastIconFrame ?? CGRect(x: mouse.x - 24, y: mouse.y - 24, width: 48, height: 48)
        lastIconFrame = iconFrame
        let screen = screen(containing: iconFrame)
        let panelFrame = PanelGeometry.panelFrame(
            iconFrame: iconFrame,
            panelSize: panel.preferredSize(orientation: orientation),
            orientation: orientation,
            visibleFrame: screen.visibleFrame,
            gap: 3
        )
        let placement = CalloutGeometry.arrowPlacement(iconFrame: iconFrame, panelFrame: panelFrame, orientation: orientation)
        let hit = PanelGeometry.iconHitRect(iconFrame: iconFrame, orientation: orientation, screenFrame: screen.frame)
        let bridge = PanelGeometry.bridgeRect(iconFrame: hit, panelFrame: panelFrame, orientation: orientation)
        shownHitRect = hit
        shownBridge = bridge
        return (panelFrame, placement, hit, bridge)
    }

    private func showPanel() {
        // If the frame is unknown (no permission or the Dock is hidden), the panel was opened by a click:
        // the mouse is over the icon at that moment, so its position is used instead of the frame.
        lastIconFrame = nil
        let l = layout()
        DebugLog.write("panel: icon=\(lastIconFrame.map { "\($0)" } ?? "?") panel=\(l.panelFrame) arrow=\(l.placement) frameKnown=\(observer.iconFrame != nil)")
        panel.show(at: l.panelFrame, placement: l.placement)
    }

    /// Triggers a background re-read of the frame (doesn't block the main thread); the result arrives via `frameRead`.
    private func refreshFrame() {
        lastFrameRefresh = ProcessInfo.processInfo.systemUptime
        observer.refresh()
    }

    private func frameRead(_ after: CGRect?) {
        let trusted = observer.isTrusted
        if trusted != lastLoggedTrust {
            lastLoggedTrust = trusted
            DebugLog.write("accessibility permission: \(trusted)")
        }
        if after != lastLoggedFrame {
            lastLoggedFrame = after
            DebugLog.write("icon frame: \(after.map { "\($0)" } ?? "unknown")")
        }
    }

    private func screen(containing rect: CGRect) -> NSScreen {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return NSScreen.screens.first { $0.frame.contains(center) }
            ?? NSScreen.screens.first { $0.frame.intersects(rect) }
            ?? NSScreen.main
            ?? NSScreen.screens[0]
    }

    private func observe(
        _ center: NotificationCenter,
        _ name: Notification.Name,
        _ action: @escaping @MainActor (HoverController) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { action(self) }
            }
        }
        notificationTokens.append((center, token))
    }
}
