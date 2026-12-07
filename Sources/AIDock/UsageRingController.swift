import AIDockCore
import AppKit
import Observation
import SwiftUI

/// Ring status shown in Settings.
@MainActor
@Observable
final class UsageRingStatus {
    static let shared = UsageRingStatus()
    var text = L("Off")
    var isError = false
}

/// Draws a usage ring over Claude's own Dock icon (the switch in Settings → General).
///
/// Method (2026-11-19 experiment, NOTES.md): the frame of Claude's Dock item is read via Accessibility,
/// and a click-through transparent window is placed over it. Neither the Dock nor Claude is touched.
/// Data: the claude.ai session the user signed in to inside AIDock (`ClaudeUsageProvider`).
/// While the switch is off, no requests are sent to claude.ai.
@MainActor
final class UsageRingController {
    static let claudeBundleID = "com.anthropic.claudefordesktop"

    private let defaults: UserDefaults
    private let session: ClaudeWebSession
    private let status = UsageRingStatus.shared
    private let model = UsageRingModel()
    private let window: NSPanel

    private var observer: DockObserver?
    private var store: UsageStore?
    private var fetchTask: Task<Void, Never>?
    private var frameTimer: Timer?
    private var mouseMonitor: Any?
    private var defaultsToken: NSObjectProtocol?
    private var isEnabled = false

    private var lastKnownFrame: CGRect?
    private var lastRead: TimeInterval = 0
    private var orientation: DockOrientation = .bottom
    private var orientationRead: TimeInterval = 0

    init(session: ClaudeWebSession, defaults: UserDefaults) {
        self.session = session
        self.defaults = defaults
        window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: true)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true // Hover, clicks and drags pass through to the Dock.
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: UsageRingView(model: model))
    }

    func start() {
        defaultsToken = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applySetting() }
        }
        applySetting()
    }

    func stop() {
        if let defaultsToken { NotificationCenter.default.removeObserver(defaultsToken) }
        disable()
    }

    /// "Refresh now" in Settings.
    func refreshNow() {
        guard isEnabled else { return }
        Task { await fetchOnce() }
    }

    private func applySetting() {
        let wanted = defaults.bool(forKey: AppSettings.Key.claudeUsageRing)
        guard wanted != isEnabled else { return }
        wanted ? enable() : disable()
    }

    // MARK: - Enable / disable

    private func enable() {
        isEnabled = true
        guard let claudeURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.claudeBundleID) else {
            setStatus(L("Claude is not installed"), error: true)
            return
        }
        let observer = DockObserver(bundleURL: claudeURL, title: "Claude") // l10n-ignore: brand/unit/AX title, same in every language
        observer.onFrameRead = { [weak self] frame in self?.applyFrame(frame) }
        self.observer = observer
        store = UsageStore(providers: [ClaudeUsageProvider(session: session, defaults: defaults)])
        setStatus(L("Fetching data…"))
        DebugLog.write("usage ring enabled")

        fetchTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.fetchOnce()
                let interval = max(UsageRing.minimumFetchInterval,
                                   self.defaults.double(forKey: AppSettings.Key.refreshInterval))
                try? await Task.sleep(for: .seconds(interval))
            }
        }
        scheduleTimer(near: false)
        // When the mouse nears the Dock, switch to fast mode without waiting for the 1 s timer.
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tick(force: true)
    }

    /// 20 Hz when near (magnification and slide animations), 1 Hz when far. It used to be a constant 20 Hz (1–3% CPU).
    private func scheduleTimer(near: Bool) {
        let interval = near ? 0.05 : UsageRing.farReadInterval
        guard frameTimer == nil || frameTimer?.timeInterval != interval else { return }
        frameTimer?.invalidate()
        frameTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        frameTimer?.tolerance = near ? 0.01 : 0.2
    }

    private func disable() {
        isEnabled = false
        fetchTask?.cancel()
        fetchTask = nil
        frameTimer?.invalidate()
        frameTimer = nil
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        window.orderOut(nil)
        observer = nil
        store = nil
        lastKnownFrame = nil
        setStatus(L("Off"))
    }

    // MARK: - Data

    private func fetchOnce() async {
        guard let store else { return }
        await store.refresh()
        let snapshot = store.snapshots["claude"]
        model.display = UsageRing.display(
            snapshot: snapshot, now: Date(),
            warningThreshold: defaults.double(forKey: AppSettings.Key.warningThreshold),
            criticalThreshold: defaults.double(forKey: AppSettings.Key.criticalThreshold)
        )
        if let error = store.errors["claude"] {
            setStatus(error, error: true)
        } else if let snapshot {
            let used = TileState.make(snapshots: [snapshot]).usedFraction ?? 0
            let time = snapshot.fetchedAt.formatted(date: .omitted, time: .shortened)
            setStatus(L("%ld%% used · updated %@", Int((used * 100).rounded()), time))
        }
        DebugLog.write("usage ring data: \(model.display) error=\(store.errors["claude"] ?? "-")")
    }

    private func setStatus(_ text: String, error: Bool = false) {
        status.text = text
        status.isError = error
    }

    // MARK: - Position

    private func tick(force: Bool = false) {
        guard let observer else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - orientationRead > 2 {
            orientation = observer.orientation
            orientationRead = now
        }
        let mouse = NSEvent.mouseLocation
        let near = lastKnownFrame.map { UsageRing.isNear(mouse: mouse, frame: $0, orientation: orientation) } ?? false
        scheduleTimer(near: near)
        // Mouse events can arrive at 120 Hz: even when near, reads are at least 0.03 s apart.
        guard force || (now - lastRead >= 0.03 && UsageRing.shouldReadFrame(
            mouse: mouse, lastKnownFrame: lastKnownFrame, orientation: orientation,
            secondsSinceLastRead: now - lastRead)) else { return }
        lastRead = now
        // While the Dock is hidden or Claude isn't in the Dock there's no frame: the ring is hidden,
        // and the last known frame is kept for the proximity check.
        observer.refresh() // Read in the background; the result arrives via `applyFrame`.
    }

    private func applyFrame(_ frame: CGRect?) {
        guard isEnabled else { return }
        guard let frame else {
            if window.isVisible { window.orderOut(nil) }
            return
        }
        lastKnownFrame = frame
        let rect = UsageRing.ringRect(in: frame)
        if window.frame != rect { window.setFrame(rect, display: true) }
        if !window.isVisible { window.orderFrontRegardless() }
    }
}

@MainActor
@Observable
final class UsageRingModel {
    var display: UsageRingDisplay = .unavailable
}

/// A thin ring along the icon's edge with a percentage at the bottom; without data, a gray ring with no percentage.
struct UsageRingView: View {
    let model: UsageRingModel

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let line = max(2, side * 0.07)
            ZStack {
                IconOutline().stroke(Color.black.opacity(0.35), lineWidth: line)
                switch model.display {
                case .usage(let fraction, let level):
                    IconOutline()
                        .trim(from: 0, to: max(0.02, fraction))
                        .stroke(color(level), style: StrokeStyle(lineWidth: line, lineCap: .round))
                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(.system(size: max(7, side * 0.22), weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, side * 0.06)
                        .background(Capsule().fill(Color.black.opacity(0.7)))
                        .frame(maxHeight: .infinity, alignment: .bottom)
                case .unavailable:
                    IconOutline().stroke(Color.gray.opacity(0.8), style: StrokeStyle(lineWidth: line, dash: [line, line]))
                }
            }
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The visible edge of a macOS app icon: an 824 rounded square on a 1024 grid
    /// (~80% of the tile), corner radius ~22.5% of the side. The path starts at top center and runs clockwise,
    /// so `trim` draws the fill clockwise from top center.
    private struct IconOutline: Shape {
        func path(in rect: CGRect) -> Path {
            let side = min(rect.width, rect.height)
            let inset = side * (1 - 824.0 / 1024.0) / 2
            let box = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
                .insetBy(dx: inset, dy: inset)
            let r = box.width * 0.225
            var p = Path()
            p.move(to: CGPoint(x: box.midX, y: box.minY))
            p.addArc(tangent1End: CGPoint(x: box.maxX, y: box.minY), tangent2End: CGPoint(x: box.maxX, y: box.maxY), radius: r)
            p.addArc(tangent1End: CGPoint(x: box.maxX, y: box.maxY), tangent2End: CGPoint(x: box.minX, y: box.maxY), radius: r)
            p.addArc(tangent1End: CGPoint(x: box.minX, y: box.maxY), tangent2End: CGPoint(x: box.minX, y: box.minY), radius: r)
            p.addArc(tangent1End: CGPoint(x: box.minX, y: box.minY), tangent2End: CGPoint(x: box.midX, y: box.minY), radius: r)
            p.closeSubpath()
            return p
        }
    }

    private func color(_ level: UsageLevel) -> Color {
        switch level {
        case .normal: .green
        case .warning: .yellow
        case .critical: .red
        }
    }
}
