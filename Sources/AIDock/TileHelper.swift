import AIDockCore
import AppKit

/// Helper process for a group/widget added to the Dock. Its only job is to show the icon in the Dock and forward
/// clicks to the main AIDock; the panel, hover and permissions live in the main app.
@MainActor
final class TileHelperDelegate: NSObject, NSApplicationDelegate {
    private let tileID: String
    private let imageView = NSImageView()
    private var tokens: [NSObjectProtocol] = []
    private static let mainBundleID = "com.local.aidock"

    init(tileID: String) {
        self.tileID = tileID
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.frame = NSRect(origin: .zero, size: NSApp.dockTile.size)
        NSApp.dockTile.contentView = imageView
        reloadImage()
        NSApp.mainMenu = makeMenu()

        let center = DistributedNotificationCenter.default()
        tokens.append(center.addObserver(forName: TileNotification.imageUpdated, object: nil, queue: .main) { [weak self] note in
            let target = note.object as? String
            MainActor.assumeIsolated {
                guard let self, target == nil || target == self.tileID else { return }
                self.reloadImage()
            }
        })
        tokens.append(center.addObserver(forName: TileNotification.quit, object: nil, queue: .main) { [weak self] note in
            let target = note.object as? String
            MainActor.assumeIsolated {
                if target == self?.tileID { NSApp.terminate(nil) }
            }
        })

        // If the user launched it by clicking the closed icon, that's a click; if the main app launched it, it isn't.
        if !CommandLine.arguments.contains("--background") {
            forwardClick()
        }
    }

    /// An app was dropped on the Dock icon: forward it to the main app (it gets added to that group's panel).
    func application(_ application: NSApplication, open urls: [URL]) {
        let paths = urls.map(\.path)
        DistributedNotificationCenter.default().postNotificationName(
            TileNotification.dropped, object: tileID, userInfo: ["paths": paths], deliverImmediately: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        forwardClick()
        return false
    }

    private func reloadImage() {
        let url = TileManager.imageURL(forTileID: tileID)
        if let image = NSImage(contentsOf: url) {
            imageView.image = image
            NSApp.dockTile.display()
        }
    }

    /// If the main app isn't running, launches it first, then forwards the click.
    private func forwardClick() {
        let post: @Sendable () -> Void = { [tileID] in
            DistributedNotificationCenter.default().postNotificationName(
                TileNotification.clicked, object: tileID, userInfo: nil, deliverImmediately: true)
        }
        if NSRunningApplication.runningApplications(withBundleIdentifier: Self.mainBundleID).isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.mainBundleID) {
            // Once the main app starts listening it announces "ready"; the click is forwarded then (waits at most 5 s).
            pendingClick = post
            readyToken = DistributedNotificationCenter.default().addObserver(
                forName: TileNotification.mainReady, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.flushPendingClick() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                MainActor.assumeIsolated { self?.flushPendingClick() }
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: config)
        } else {
            post()
        }
    }

    private var pendingClick: (@Sendable () -> Void)?
    private var readyToken: NSObjectProtocol?

    private func flushPendingClick() {
        if let readyToken { DistributedNotificationCenter.default().removeObserver(readyToken) }
        readyToken = nil
        let click = pendingClick
        pendingClick = nil
        click?()
    }

    @objc private func openSettings() {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("com.local.aidock.showSettings"), object: nil, userInfo: nil, deliverImmediately: true)
        if NSRunningApplication.runningApplications(withBundleIdentifier: Self.mainBundleID).isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.mainBundleID) {
            let config = NSWorkspace.OpenConfiguration()
            config.arguments = ["--settings"]
            NSWorkspace.shared.openApplication(at: url, configuration: config)
        }
    }

    private func makeMenu() -> NSMenu {
        let main = NSMenu()
        let item = NSMenuItem()
        main.addItem(item)
        let menu = NSMenu()
        menu.addItem(withTitle: L("AIDock Settings…"), action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = menu
        return main
    }
}
