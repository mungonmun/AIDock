import AIDockCore
import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    // Phase 1-2: fake providers. To be replaced with real adapters in phase 3.
    // AI usage was removed (it was sample data); providers are added here once real data is wired up.
    private let store: UsageStore
    private let defaults = UserDefaults.standard
    private var tileRenderer: DockTileRenderer?
    private var refreshTask: Task<Void, Never>?
    private var settingsWindow: NSWindow?
    private var coordinator: DockCoordinator?
    private var tokens: [NSObjectProtocol] = []
    private let claudeSession: ClaudeWebSession
    private var claudeLoginWindow: ClaudeLoginWindowController?
    private var usageRing: UsageRingController?

    private let widgets = WidgetStore()
    private let groups = GroupsModel()
    private let settingsNavigation = SettingsNavigation()

    override init() {
        let session = ClaudeWebSession(defaults: .standard)
        claudeSession = session
        // AI usage removed: no providers, so no background requests are sent to claude.ai.
        // The ClaudeUsageProvider code is kept; add it here to turn it back on.
        store = UsageStore(providers: [])
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppSettings.registerDefaults(in: defaults)
        AppSettings.registerSharedDefaults(in: AppSettings.shared)
        NSApp.mainMenu = makeMainMenu()
        AppCatalog.shared.reload()
        tileRenderer = DockTileRenderer(dockTile: NSApp.dockTile)
        startRefreshLoop()

        let coordinator = DockCoordinator(store: store, widgets: widgets, defaults: defaults) { [weak self] in
            self?.showSettings()
        }
        coordinator.start()
        coordinator.debugAddIfRequested()
        self.coordinator = coordinator
        let ring = UsageRingController(session: claudeSession, defaults: defaults)
        ring.start()
        usageRing = ring
        tokens.append(NotificationCenter.default.addObserver(forName: TileNotification.tilesChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTile() }
        })
        if CommandLine.arguments.contains("--settings") { showSettings() }
        if CommandLine.arguments.contains("--claude-login") { showClaudeLogin() }

    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTask?.cancel()
        coordinator?.stop()
        usageRing?.stop()
    }

    /// An app was dropped on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        coordinator?.dropOnMain(urls)
    }

    /// Clicking the Dock icon pins the panel; clicking again closes it (F8).
    /// This is also the way to open the panel without Accessibility permission.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        coordinator?.toggleMainPin()
        return false
    }

    // MARK: - Refresh

    private func startRefreshLoop() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshOnce()
                let interval = max(5, self.defaults.double(forKey: AppSettings.Key.refreshInterval))
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    private func refreshOnce() async {
        await store.refresh()
        updateTile()
    }

    private func updateTile() {
        let state = store.tileState(
            warningThreshold: defaults.double(forKey: AppSettings.Key.warningThreshold),
            criticalThreshold: defaults.double(forKey: AppSettings.Key.criticalThreshold)
        )
        tileRenderer?.update(state, style: TileStorage.mainIcon(in: defaults))
    }

    // MARK: - Menus and windows

    @objc private func refreshNow() {
        Task { await refreshOnce() }
    }

    /// Claude sign-in window: the user signs in on the site themselves; the app observes the usage request.
    @objc private func showClaudeLogin() {
        if claudeLoginWindow == nil {
            claudeLoginWindow = ClaudeLoginWindowController(session: claudeSession)
        }
        claudeLoginWindow?.show()
    }

    @objc private func showSettings() {
        if settingsWindow == nil {
            let controller = NSHostingController(rootView: SettingsView(store: store, groups: groups, navigation: settingsNavigation, onSignIn: { [weak self] providerID in
                if providerID == "claude" { self?.showClaudeLogin() }
            }, onRefreshUsageRing: { [weak self] in self?.usageRing?.refreshNow() }))
            let window = NSWindow(contentViewController: controller)
            window.title = L("AIDock Settings")
            // The sidebar extends under the title bar (like System Settings).
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.toolbar = NSToolbar(identifier: "AIDockSettings")
            window.toolbarStyle = .unified
            window.setContentSize(NSSize(width: 1120, height: 720))
            window.setFrameAutosaveName("AIDockSettings")
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        groups.reload()
        // `--settings-page <name>`: opens Settings on a specific page (e.g. widgets).
        if let i = CommandLine.arguments.firstIndex(of: "--settings-page"), CommandLine.arguments.count > i + 1,
           let page = SettingsPage(rawValue: CommandLine.arguments[i + 1]) {
            settingsNavigation.page = page
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
        // Debug: a snapshot of the real Settings window next to the log.
        if let path = ProcessInfo.processInfo.environment["AIDOCK_DEBUG_LOG"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                MainActor.assumeIsolated {
                    guard let view = self?.settingsWindow?.contentView,
                          let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + ".settings.png"))
                }
            }
        }
    }

    private func makeMainMenu() -> NSMenu {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L("Settings…"), action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("Quit AIDock"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        return mainMenu
    }
}
