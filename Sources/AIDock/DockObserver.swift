import AIDockCore
import AppKit
import ApplicationServices

/// Reads the frame of our own icon from the Dock process via the Accessibility API.
/// Never touches the Dock; only observes.
///
/// AX calls are synchronous IPC to the Dock: if the Dock is busy, each call waits up to 0.25 s. So
/// none of them run on the main thread; reads happen on a shared serial queue and the main thread
/// only uses the latest cached result.
@MainActor
final class DockObserver {
    /// The icon's frame in AppKit coordinates. `nil` without permission, when the Dock is hidden, or if the item isn't found.
    private(set) var iconFrame: CGRect?
    /// Called when a background read finishes (on the main thread), even if the frame didn't change.
    var onFrameRead: ((CGRect?) -> Void)?

    private let bundleURL: URL
    private let appName: String

    private var readInFlight = false
    private var readPending = false
    private var ownItem: OwnItem?

    /// Default: this app's own icon. For helper Dock items, that bundle's path is passed.
    init(bundleURL: URL = Bundle.main.bundleURL, title: String? = nil) {
        self.bundleURL = bundleURL.standardizedFileURL
        self.appName = title
            ?? (Bundle(url: bundleURL)?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? bundleURL.deletingPathExtension().lastPathComponent
    }

    var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system permission prompt (if no decision was made before).
    func promptForPermission() {
        // The value of kAXTrustedCheckOptionPrompt; the constant isn't considered concurrency-safe in Swift 6.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// Dock orientation. Called on every mouse move; cached for 1 s across all observers.
    var orientation: DockOrientation {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = Self.orientationCache, now - cached.time < 1 { return cached.value }
        let value = DockOrientation(defaultsValue: Self.dockDefaults?.string(forKey: "orientation"))
        Self.orientationCache = (now, value)
        return value
    }

    private static let dockDefaults = UserDefaults(suiteName: "com.apple.dock")
    private static var orientationCache: (time: TimeInterval, value: DockOrientation)?

    /// Re-reads the frame in the background; non-blocking. The result arrives via `iconFrame` and `onFrameRead`.
    /// Requests arriving while a read is in flight coalesce into a single extra read.
    func refresh() {
        guard isTrusted, let primaryHeight = NSScreen.screens.first?.frame.height else {
            finish(frame: nil, item: nil)
            return
        }
        if readInFlight {
            readPending = true
            return
        }
        readInFlight = true
        let target = bundleURL.path.precomposedStringWithCanonicalMapping
        let title = appName
        let known = ownItem
        AXReader.queue.async { [weak self] in
            let result = AXReader.readOwnFrame(target: target, title: title, known: known)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let frame = result.map {
                        PanelGeometry.appKitRect(fromAccessibility: $0.frame, primaryScreenHeight: primaryHeight)
                    }
                    // With auto-hide the item may be reported off screen: hover can't be used then.
                    let visible = frame.flatMap { f in NSScreen.screens.contains { $0.frame.intersects(f) } ? f : nil }
                    self.finish(frame: visible, item: result?.item)
                }
            }
        }
    }

    private func finish(frame: CGRect?, item: OwnItem?) {
        ownItem = item
        iconFrame = frame
        readInFlight = false
        onFrameRead?(frame)
        if readPending {
            readPending = false
            refresh()
        }
    }

    /// Badges of all Dock items (unread count etc.): [bundle ID: badge text].
    /// Read in the background; returns empty without permission.
    func readBadges(_ completion: @escaping @MainActor ([String: String]) -> Void) {
        guard isTrusted else {
            completion([:])
            return
        }
        AXReader.queue.async {
            let badges = AXReader.readBadges()
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(badges) } }
        }
    }
}

/// AX reference to our own Dock item; later reads verify it instead of scanning the whole list.
struct OwnItem: @unchecked Sendable {
    let pid: pid_t
    let element: AXUIElement
}

/// All AX reads run on this serial queue (its state is only used here).
private enum AXReader {
    static let queue = DispatchQueue(label: "com.local.aidock.ax", qos: .utility)

    /// Used only on `queue`. Each Dock icon has its own observer; a short-lived
    /// shared cache does one AX scan instead of N for N items.
    nonisolated(unsafe) private static var itemCache: (pid: pid_t, time: TimeInterval, items: [AXUIElement])?

    static func dockElement() -> (element: AXUIElement, pid: pid_t)? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return nil }
        let element = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.25)
        return (element, dock.processIdentifier)
    }

    static func readOwnFrame(target: String, title: String, known: OwnItem?) -> (frame: CGRect, item: OwnItem)? {
        guard let (dock, pid) = dockElement() else { return nil }

        // Fast path: if the previous item is still ours, 3 AX calls suffice (no full-list scan).
        if let known, known.pid == pid {
            AXUIElementSetMessagingTimeout(known.element, 0.25)
            if matches(known.element, target: target, title: title), let frame = frame(of: known.element) {
                return (frame, known)
            }
        }
        guard let item = findOwnItem(in: dock, pid: pid, target: target, title: title),
              let frame = frame(of: item)
        else { return nil }
        return (frame, OwnItem(pid: pid, element: item))
    }

    static func readBadges() -> [String: String] {
        guard let (dock, pid) = dockElement() else { return [:] }
        var result: [String: String] = [:]
        for item in dockItems(in: dock, pid: pid, maxAge: 0) {
            guard let label = stringValue(item, "AXStatusLabel"), !label.isEmpty,
                  let url = urlValue(item, "AXURL"),
                  let id = Bundle(url: url)?.bundleIdentifier
            else { continue }
            result[id] = label
        }
        return result
    }

    private static func frame(of item: AXUIElement) -> CGRect? {
        guard let position = pointValue(item, "AXPosition"),
              let size = sizeValue(item, "AXSize"),
              size.width > 0, size.height > 0
        else { return nil }
        return CGRect(origin: position, size: size)
    }

    private static func matches(_ item: AXUIElement, target: String, title: String) -> Bool {
        if let url = urlValue(item, "AXURL") {
            return url.standardizedFileURL.path.precomposedStringWithCanonicalMapping == target
        }
        return stringValue(item, "AXTitle") == title
    }

    private static func dockItems(in dock: AXUIElement, pid: pid_t, maxAge: TimeInterval = 0.1) -> [AXUIElement] {
        let now = ProcessInfo.processInfo.systemUptime
        if let cache = itemCache, cache.pid == pid, now - cache.time < maxAge { return cache.items }
        let lists = children(of: dock).filter { stringValue($0, "AXRole") == "AXList" }
        let items = lists.flatMap { children(of: $0) }
        itemCache = (pid, now, items)
        return items
    }

    /// The item belonging to this app among the Dock's AXList children: AXURL first, otherwise a title match.
    private static func findOwnItem(in dock: AXUIElement, pid: pid_t, target: String, title: String) -> AXUIElement? {
        let items = dockItems(in: dock, pid: pid)
        if let byURL = items.first(where: {
            urlValue($0, "AXURL")?.standardizedFileURL.path.precomposedStringWithCanonicalMapping == target
        }) {
            return byURL
        }
        return items.first { stringValue($0, "AXTitle") == title }
    }

    // MARK: - Accessibility helpers

    private static func rawValue(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        rawValue(element, "AXChildren") as? [AXUIElement] ?? []
    }

    private static func stringValue(_ element: AXUIElement, _ attribute: String) -> String? {
        rawValue(element, attribute) as? String
    }

    private static func urlValue(_ element: AXUIElement, _ attribute: String) -> URL? {
        rawValue(element, attribute) as? URL
    }

    private static func axValue(_ element: AXUIElement, _ attribute: String) -> AXValue? {
        guard let value = rawValue(element, attribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return (value as! AXValue)
    }

    private static func pointValue(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        var point = CGPoint.zero
        guard let value = axValue(element, attribute), AXValueGetValue(value, .cgPoint, &point) else { return nil }
        return point
    }

    private static func sizeValue(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        var size = CGSize.zero
        guard let value = axValue(element, attribute), AXValueGetValue(value, .cgSize, &size) else { return nil }
        return size
    }
}
