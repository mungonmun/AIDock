import AIDockCore
import AppKit

/// Distributed notifications between the main app and the Dock helpers (object: item ID).
enum TileNotification {
    /// Helper → main: the Dock icon was clicked.
    static let clicked = Notification.Name("com.local.aidock.tile.clicked")
    /// Main → helper: the live icon image was updated (all of them if the object is nil).
    static let imageUpdated = Notification.Name("com.local.aidock.tile.imageUpdated")
    /// Main → helper: the item was removed, quit.
    static let quit = Notification.Name("com.local.aidock.tile.quit")
    /// Helper → main: an app was dropped on the Dock icon (userInfo["paths"]).
    static let dropped = Notification.Name("com.local.aidock.tile.dropped")
    /// Main → helper: the main app is running and listening for click notifications.
    static let mainReady = Notification.Name("com.local.aidock.ready")
    /// Settings → main, in-process: items or icons changed.
    static let tilesChanged = Notification.Name("com.local.aidock.tilesChanged")
}

/// Builds, signs and launches helper bundles for Dock items; adds them to, removes them from and orders them in the Dock.
/// The helper only shows the icon; the panel and hover run in the main app.
@MainActor
enum TileManager {
    static let baseURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/AIDock/Tiles")
    static let imagesURL = baseURL.appendingPathComponent("images")

    static func imageURL(for id: UUID) -> URL { imagesURL.appendingPathComponent("\(id.uuidString).png") }
    static func imageURL(forTileID id: String) -> URL { imagesURL.appendingPathComponent("\(id).png") }

    static func folderURL(for tile: DockTileItem) -> URL {
        baseURL.appendingPathComponent(String(tile.id.uuidString.prefix(8)).lowercased())
    }

    static func bundleURL(for tile: DockTileItem) -> URL {
        folderURL(for: tile).appendingPathComponent("\(tile.fileSafeName).app")
    }

    /// The existing bundle in the folder (its name may have changed).
    static func existingBundle(for tile: DockTileItem) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: folderURL(for: tile), includingPropertiesForKeys: nil)) ?? []
        return items.first { $0.pathExtension == "app" }
    }

    // MARK: - Helper bundle

    /// Creates the bundle if missing, renames it if the name changed. The icon (.icns) is refreshed on every call.
    /// Returns: (bundle path, previous path — for updating the Dock entry if the name changed).
    @discardableResult
    static func ensureHelper(_ tile: DockTileItem, icon: IconView) throws -> (url: URL, previous: URL?) {
        let fm = FileManager.default
        let target = bundleURL(for: tile)
        var previous: URL?
        if let existing = existingBundle(for: tile), existing.standardizedFileURL != target.standardizedFileURL {
            previous = existing
            try fm.moveItem(at: existing, to: target)
        }
        let binaryTarget = target.appendingPathComponent("Contents/MacOS/AIDock")
        let needsBinary = !fm.fileExists(atPath: binaryTarget.path) || isOutdated(binaryTarget)

        try fm.createDirectory(at: target.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: target.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        if needsBinary, let source = Bundle.main.executableURL {
            try? fm.removeItem(at: binaryTarget)
            try fm.copyItem(at: source, to: binaryTarget)
        }

        var info = (NSDictionary(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Contents/Info.plist"))
            as? [String: Any]) ?? [:]
        info["CFBundleIdentifier"] = tile.helperBundleID
        info["CFBundleName"] = tile.fileSafeName
        info["CFBundleDisplayName"] = tile.name
        info["CFBundleExecutable"] = "AIDock"
        info["CFBundleIconFile"] = "AppIcon"
        info["AIDockTileID"] = tile.id.uuidString
        for key in ["NSAppleEventsUsageDescription", "NSCalendarsFullAccessUsageDescription",
                    "NSRemindersFullAccessUsageDescription"] { info[key] = nil }
        (info as NSDictionary).write(to: target.appendingPathComponent("Contents/Info.plist"), atomically: true)

        // Translations (the helper's own menu): same .lproj folders as the main app.
        let resources = target.appendingPathComponent("Contents/Resources")
        if let mainResources = Bundle.main.resourceURL,
           let items = try? fm.contentsOfDirectory(at: mainResources, includingPropertiesForKeys: nil) {
            for lproj in items where lproj.pathExtension == "lproj" {
                let destination = resources.appendingPathComponent(lproj.lastPathComponent)
                try? fm.removeItem(at: destination)
                try? fm.copyItem(at: lproj, to: destination)
            }
        }
        try IconRenderer.writeICNS(icon, to: target.appendingPathComponent("Contents/Resources/AppIcon.icns"))
        try sign(target)
        return (target, previous)
    }

    /// Whether the helper bundle exists but its binary is older than the main app's.
    static func needsUpdate(_ tile: DockTileItem) -> Bool {
        guard let url = existingBundle(for: tile) else { return true }
        return isOutdated(url.appendingPathComponent("Contents/MacOS/AIDock"))
    }

    /// If the main app was rebuilt, the helper's binary is refreshed too.
    private static func isOutdated(_ helperBinary: URL) -> Bool {
        guard let source = Bundle.main.executableURL,
              let a = try? FileManager.default.attributesOfItem(atPath: source.path)[.modificationDate] as? Date,
              let b = try? FileManager.default.attributesOfItem(atPath: helperBinary.path)[.modificationDate] as? Date
        else { return true }
        return a > b
    }

    private static func sign(_ app: URL) throws {
        let result = run("/usr/bin/codesign", ["--force", "--options", "runtime", "--sign", "-", app.path])
        if result.status != 0 { throw NSError(domain: "AIDock", code: Int(result.status),
                                               userInfo: [NSLocalizedDescriptionKey: "codesign: \(result.output)"]) }
    }

    static func removeHelper(_ tile: DockTileItem) {
        DistributedNotificationCenter.default().postNotificationName(
            TileNotification.quit, object: tile.id.uuidString, userInfo: nil, deliverImmediately: true)
        try? FileManager.default.removeItem(at: folderURL(for: tile))
        try? FileManager.default.removeItem(at: imageURL(for: tile.id))
    }

    /// Launches the helper in the background (doesn't count as a click).
    static func launch(_ tile: DockTileItem) {
        guard let url = existingBundle(for: tile),
              NSRunningApplication.runningApplications(withBundleIdentifier: tile.helperBundleID).isEmpty
        else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        config.arguments = ["--background"]
        NSWorkspace.shared.openApplication(at: url, configuration: config)
    }

    /// Removes helper folders that aren't among the saved items.
    static func removeOrphans(keeping tiles: [DockTileItem]) {
        let keep = Set(tiles.map { folderURL(for: $0).lastPathComponent })
        let items = (try? FileManager.default.contentsOfDirectory(at: baseURL, includingPropertiesForKeys: nil)) ?? []
        for item in items where item.lastPathComponent != "images" && !keep.contains(item.lastPathComponent) {
            try? FileManager.default.removeItem(at: item)
        }
    }

    // MARK: - Live image

    /// PNG encoding and disk writes run on a serial background queue; only drawing stays on the main thread.
    private static let imageQueue = DispatchQueue(label: "com.local.aidock.images", qos: .utility)

    static func writeLiveImage(_ tile: DockTileItem, icon: IconView) {
        guard let cg = IconRenderer.cgImage(icon, pixels: 256) else { return }
        let url = imageURL(for: tile.id)
        let dir = imagesURL
        let id = tile.id.uuidString
        let image = SendableImage(cg)
        imageQueue.async {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard let png = NSBitmapImageRep(cgImage: image.cg).representation(using: .png, properties: [:]) else { return }
            // Don't wake the helper needlessly if the image didn't change.
            if let existing = try? Data(contentsOf: url), existing == png { return }
            guard (try? png.write(to: url, options: .atomic)) != nil else { return }
            DistributedNotificationCenter.default().postNotificationName(
                TileNotification.imageUpdated, object: id, userInfo: nil, deliverImmediately: true)
        }
    }

    private struct SendableImage: @unchecked Sendable {
        let cg: CGImage
        init(_ cg: CGImage) { self.cg = cg }
    }

    // MARK: - Dock preferences

    /// Batch editing of `com.apple.dock`; if anything changed, the Dock is restarted.
    /// The list logic lives in the core (`DockAppList`, tested); only reading/writing happens here.
    @MainActor
    struct DockEditor {
        private var list: DockAppList
        /// Paths at read time: checked before writing to see whether the Dock changed elsewhere.
        private let originalPaths: [String]
        /// Whether the Dock preferences could be read. If not, writing would wipe the whole Dock layout.
        private let isValid: Bool

        init() {
            let prefs = Self.readPrefs()
            isValid = prefs != nil
            list = DockAppList(entries: prefs?["persistent-apps"] as? [[String: Any]] ?? [])
            originalPaths = list.paths
        }

        var changed: Bool { list.changed }
        var paths: [String] { list.paths }
        func contains(_ url: URL) -> Bool { list.contains(url) }
        mutating func add(_ url: URL) { list.add(url) }
        mutating func remove(_ url: URL) { list.remove(url) }
        mutating func replace(_ old: URL, with new: URL) { list.replace(old, with: new) }
        mutating func reorder(_ urls: [URL]) { list.reorder(urls) }

        /// Preferences containing a `persistent-apps` array; nil if unreadable.
        private static func readPrefs() -> [String: Any]? {
            let result = TileManager.run("/usr/bin/defaults", ["export", "com.apple.dock", "-"])
            guard result.status == 0,
                  let prefs = try? PropertyListSerialization.propertyList(from: result.data, format: nil) as? [String: Any],
                  prefs["persistent-apps"] is [[String: Any]]
            else { return nil }
            return prefs
        }

        /// Writes the change. Right before writing, the preferences are re-read and only `persistent-apps`
        /// is replaced, so changes made meanwhile to the Dock's other settings are kept. If the app list
        /// changed meanwhile (the user edited the Dock), nothing is written. A backup is taken before writing.
        /// Returns whether the Dock was written (true if there was no change).
        @discardableResult
        func commit() -> Bool {
            guard list.changed else { return true }
            guard isValid, var fresh = Self.readPrefs() else {
                Self.log("Could not read Dock preferences; edit cancelled")
                return false
            }
            let freshPaths = DockAppList(entries: fresh["persistent-apps"] as? [[String: Any]] ?? []).paths
            guard freshPaths == originalPaths else {
                Self.log("Dock changed in the meantime; edit cancelled")
                return false
            }
            Self.backup(fresh)
            fresh["persistent-apps"] = list.entries
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("aidock-dock-\(UUID().uuidString).plist")
            defer { try? FileManager.default.removeItem(at: file) }
            guard let data = try? PropertyListSerialization.data(fromPropertyList: fresh, format: .binary, options: 0),
                  (try? data.write(to: file)) != nil else {
                Self.log("Could not write Dock preferences")
                return false
            }
            let imported = TileManager.run("/usr/bin/defaults", ["import", "com.apple.dock", file.path])
            guard imported.status == 0 else {
                Self.log("defaults import failed (\(imported.status)): \(imported.output)")
                return false
            }
            _ = TileManager.run("/usr/bin/killall", ["Dock"])
            return true
        }

        /// The last two Dock backups: `dock-backup.plist` (newest) and `dock-backup.1.plist`.
        /// To restore: `defaults import com.apple.dock <file> && killall Dock`.
        private static func backup(_ prefs: [String: Any]) {
            let fm = FileManager.default
            let dir = baseURL.deletingLastPathComponent()
            let latest = dir.appendingPathComponent("dock-backup.plist")
            let previous = dir.appendingPathComponent("dock-backup.1.plist")
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if fm.fileExists(atPath: latest.path) {
                try? fm.removeItem(at: previous)
                try? fm.moveItem(at: latest, to: previous)
            }
            if let data = try? PropertyListSerialization.data(fromPropertyList: prefs, format: .binary, options: 0) {
                try? data.write(to: latest)
            }
        }

        private static func log(_ message: String) {
            FileHandle.standardError.write(Data("\(message)\n".utf8))
            DebugLog.write(message)
        }
    }

    // MARK: - Process

    @discardableResult
    nonisolated static func run(_ tool: String, _ arguments: [String]) -> (status: Int32, data: Data, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, Data(), "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, data, String(data: data, encoding: .utf8) ?? "")
    }
}
