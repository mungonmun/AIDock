import Foundation

/// Pure editing of the `persistent-apps` array in the `com.apple.dock` preferences (no files/processes, testable).
/// Paths are compared in NFC: the Dock may store paths with Turkish characters in NFD.
public struct DockAppList {
    public private(set) var entries: [[String: Any]]
    public private(set) var changed = false

    public init(entries: [[String: Any]]) {
        self.entries = entries
    }

    /// File path of the entry (NFC, no trailing "/"). nil if it is not a file entry.
    public static func path(of entry: [String: Any]) -> String? {
        guard let tile = entry["tile-data"] as? [String: Any],
              let file = tile["file-data"] as? [String: Any],
              let string = file["_CFURLString"] as? String
        else { return nil }
        let path = URL(string: string)?.path ?? string
        return normalize(path)
    }

    public static func normalize(_ path: String) -> String {
        (path.hasSuffix("/") ? String(path.dropLast()) : path).precomposedStringWithCanonicalMapping
    }

    public static func entry(for url: URL) -> [String: Any] {
        [
            "tile-data": ["file-data": ["_CFURLString": url.absoluteString, "_CFURLStringType": 15]],
            "tile-type": "file-tile",
        ]
    }

    /// App paths in the Dock, in order.
    public var paths: [String] { entries.compactMap { Self.path(of: $0) } }

    public func contains(_ url: URL) -> Bool {
        let target = Self.normalize(url.path)
        return entries.contains { Self.path(of: $0) == target }
    }

    public mutating func add(_ url: URL) {
        guard !contains(url) else { return }
        entries.append(Self.entry(for: url))
        changed = true
    }

    public mutating func remove(_ url: URL) {
        let target = Self.normalize(url.path)
        let before = entries.count
        entries.removeAll { Self.path(of: $0) == target }
        if entries.count != before { changed = true }
    }

    /// Replaces the old path's entry in place with the new one; appends at the end if the old one is missing.
    public mutating func replace(_ old: URL, with new: URL) {
        let target = Self.normalize(old.path)
        guard let index = entries.firstIndex(where: { Self.path(of: $0) == target }) else { add(new); return }
        entries[index] = Self.entry(for: new)
        changed = true
    }

    /// Arranges the entries for the given paths in the given order, at the position of the first one. Leaves other entries untouched.
    public mutating func reorder(_ urls: [URL]) {
        let targets = urls.map { Self.normalize($0.path) }
        let ours = entries.enumerated().filter { targets.contains(Self.path(of: $0.element) ?? "") }
        guard let first = ours.first?.offset, ours.count > 1 else { return }
        let byPath = Dictionary(ours.map { (Self.path(of: $0.element) ?? "", $0.element) }, uniquingKeysWith: { a, _ in a })
        let ordered = targets.compactMap { byPath[$0] }
        let current = ours.map(\.element).compactMap { Self.path(of: $0) }
        guard current != targets.filter({ byPath[$0] != nil }) else { return }
        entries.removeAll { targets.contains(Self.path(of: $0) ?? "") }
        entries.insert(contentsOf: ordered, at: min(first, entries.count))
        changed = true
    }
}
