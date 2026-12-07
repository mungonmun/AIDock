import Foundation

/// Firefox's `recovery.jsonlz4` file: "mozLz40\0" header + 4-byte decompressed size + LZ4 block.
public enum MozLz4 {
    public enum DecodeError: Error, Equatable { case badHeader, corrupt }

    public static func decompress(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        let magic = Array("mozLz40\0".utf8)
        guard bytes.count >= 12, Array(bytes[0..<8]) == magic else { throw DecodeError.badHeader }
        let size = Int(bytes[8]) | Int(bytes[9]) << 8 | Int(bytes[10]) << 16 | Int(bytes[11]) << 24
        return Data(try lz4Block(Array(bytes[12...]), expectedSize: size))
    }

    /// Standard LZ4 block decoder.
    public static func lz4Block(_ input: [UInt8], expectedSize: Int) throws -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(expectedSize)
        var i = 0
        while i < input.count {
            let token = input[i]; i += 1
            var literalLength = Int(token >> 4)
            if literalLength == 15 {
                while true {
                    guard i < input.count else { throw DecodeError.corrupt }
                    let b = input[i]; i += 1
                    literalLength += Int(b)
                    if b != 255 { break }
                }
            }
            guard i + literalLength <= input.count else { throw DecodeError.corrupt }
            out.append(contentsOf: input[i..<(i + literalLength)])
            i += literalLength
            if i >= input.count { break } // the last sequence contains only literals

            guard i + 1 < input.count else { throw DecodeError.corrupt }
            let offset = Int(input[i]) | Int(input[i + 1]) << 8
            i += 2
            guard offset > 0, offset <= out.count else { throw DecodeError.corrupt }
            var matchLength = Int(token & 0x0F)
            if matchLength == 15 {
                while true {
                    guard i < input.count else { throw DecodeError.corrupt }
                    let b = input[i]; i += 1
                    matchLength += Int(b)
                    if b != 255 { break }
                }
            }
            matchLength += 4
            let start = out.count - offset
            for k in 0..<matchLength { out.append(out[start + k]) }
        }
        return out
    }
}

/// The active tab in the browser.
public struct BrowserTab: Sendable, Equatable {
    public let title: String
    public let url: String
    /// Total number of tabs across all windows (if known).
    public let tabCount: Int?

    public init(title: String, url: String, tabCount: Int?) {
        self.title = title
        self.url = url
        self.tabCount = tabCount
    }

    /// Host name for short display (without "www.").
    public var host: String? {
        guard let host = URL(string: url)?.host else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

public enum FirefoxSession {
    /// The selected tab of the selected window from the session JSON. Firefox indices are 1-based.
    public static func activeTab(fromJSON data: Data) -> BrowserTab? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let windows = root["windows"] as? [[String: Any]], !windows.isEmpty
        else { return nil }
        let windowIndex = clamp((root["selectedWindow"] as? Int ?? 1) - 1, windows.count)
        let window = windows[windowIndex]
        guard let tabs = window["tabs"] as? [[String: Any]], !tabs.isEmpty else { return nil }
        let tab = tabs[clamp((window["selected"] as? Int ?? 1) - 1, tabs.count)]
        guard let entries = tab["entries"] as? [[String: Any]], !entries.isEmpty else { return nil }
        let entry = entries[clamp((tab["index"] as? Int ?? entries.count) - 1, entries.count)]
        let total = windows.reduce(0) { $0 + (($1["tabs"] as? [Any])?.count ?? 0) }
        let url = entry["url"] as? String ?? ""
        return BrowserTab(title: entry["title"] as? String ?? url, url: url, tabCount: total)
    }

    private static func clamp(_ index: Int, _ count: Int) -> Int { min(max(0, index), count - 1) }
}
