import AIDockCore
import AppKit

/// Scans the apps installed on the computer. The result is cached for at most 60 seconds.
@MainActor
final class AppCatalog {
    static let shared = AppCatalog()

    private(set) var apps: [AppDescriptor] = []
    private var byID: [String: AppDescriptor] = [:]
    private var lastScan: Date = .distantPast
    private var isScanningInBackground = false

    private nonisolated static let searchRoots: [URL] = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/Applications/Utilities"),
            home.appendingPathComponent("Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            URL(fileURLWithPath: "/System/Applications/Utilities"),
        ]
    }()

    /// If the cache is stale, returns the old list immediately and rescans in the background (so opening the panel doesn't wait on disk).
    /// If no scan has ever run, scans synchronously once.
    func appsIfFresh() -> [AppDescriptor] {
        if lastScan == .distantPast {
            reload()
        } else if Date().timeIntervalSince(lastScan) > 60 {
            reloadInBackground()
        }
        return apps
    }

    func reload() {
        apply(Self.scan())
    }

    private func reloadInBackground() {
        guard !isScanningInBackground else { return }
        isScanningInBackground = true
        Task.detached(priority: .utility) {
            let scanned = AppCatalog.scan()
            await MainActor.run {
                AppCatalog.shared.isScanningInBackground = false
                AppCatalog.shared.apply(scanned)
            }
        }
    }

    private func apply(_ scanned: [AppDescriptor]) {
        apps = scanned
        byID = Dictionary(scanned.map { ($0.bundleID, $0) }, uniquingKeysWith: { a, _ in a })
        lastScan = Date()
    }

    func app(for bundleID: String) -> AppDescriptor? {
        _ = appsIfFresh()
        return byID[bundleID]
    }

    /// The selection list in Settings: hidden apps excluded, sorted by name.
    func selectableApps() -> [AppDescriptor] {
        appsIfFresh().filter { !Categorizer.isHidden($0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    nonisolated static func scan() -> [AppDescriptor] {
        let fm = FileManager.default
        var seen = Set<String>()
        var result: [AppDescriptor] = []

        func add(_ url: URL) {
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, !seen.contains(id) else { return }
            seen.insert(id)
            let name = fm.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            result.append(AppDescriptor(
                bundleID: id,
                name: name,
                path: url.path,
                lsCategory: bundle.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
            ))
        }

        for root in searchRoots {
            guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                          options: [.skipsHiddenFiles]) else { continue }
            for item in items {
                if item.pathExtension == "app" {
                    add(item)
                } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                          item.lastPathComponent != "Utilities" {
                    // One level of subfolder (e.g. /Applications/Setapp).
                    let nested = (try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil,
                                                              options: [.skipsHiddenFiles])) ?? []
                    nested.filter { $0.pathExtension == "app" }.forEach(add)
                }
            }
        }
        return result
    }
}
