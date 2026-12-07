import Foundation

/// Debug log. Writes only when the `AIDOCK_DEBUG_LOG=<file>` environment variable is set.
/// Contains only state and geometry info; cookies, tokens and response bodies are never written.
@MainActor
enum DebugLog {
    private static let handle: FileHandle? = {
        guard let path = ProcessInfo.processInfo.environment["AIDOCK_DEBUG_LOG"] else { return nil }
        FileManager.default.createFile(atPath: path, contents: nil)
        return FileHandle(forWritingAtPath: path)
    }()

    static var isEnabled: Bool { handle != nil }

    static func write(_ message: @autoclosure () -> String) {
        guard let handle else { return }
        let stamp = String(format: "%.3f", ProcessInfo.processInfo.systemUptime)
        handle.seekToEndOfFile()
        handle.write(Data("\(stamp) \(message())\n".utf8))
    }
}
