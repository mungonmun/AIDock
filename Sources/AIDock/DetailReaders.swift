import AIDockCore
import AppKit
import SQLite3
import os

/// Summary of the latest message.
struct MessagePreview: Sendable, Equatable {
    let sender: String
    let text: String
    let date: Date
    let isFromMe: Bool
}

/// Shortcut info shown below the tile.
enum TileDetail: Sendable, Equatable {
    case tab(BrowserTab)
    case message(MessagePreview)
    /// Info notice; if `settingsURL` is set, clicking opens that System Settings pane.
    case notice(String, settingsURL: String?)
}

enum DetailReaders {
    static let fullDiskAccessURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
    static let automationURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"

    static let chromiumBrowsers: Set<String> = [
        "com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "com.vivaldi.Vivaldi",
        "company.thebrowser.Browser", "com.operasoftware.Opera",
    ]

    /// Whether details can be read for this app (a browser or a supported messaging app).
    static func supportsDetail(_ bundleID: String) -> Bool {
        bundleID == "org.mozilla.firefox" || bundleID == "com.apple.Safari" || chromiumBrowsers.contains(bundleID)
            || messageApps.contains(bundleID)
    }

    static let messageApps: Set<String> = ["com.apple.MobileSMS", "net.whatsapp.WhatsApp", "desktop.WhatsApp"]

    static func isBrowser(_ bundleID: String) -> Bool {
        bundleID == "org.mozilla.firefox" || bundleID == "com.apple.Safari" || chromiumBrowsers.contains(bundleID)
    }

    /// Tile detail, based on the app's ID. Runs in the background; doesn't launch browsers that aren't running.
    static func detail(for bundleID: String, isRunning: Bool) async -> TileDetail? {
        switch bundleID {
        case "org.mozilla.firefox": return firefoxDetail()
        case "com.apple.MobileSMS": return iMessageDetail()
        case "net.whatsapp.WhatsApp", "desktop.WhatsApp": return whatsAppDetail()
        case "com.apple.Safari":
            return isRunning ? await scriptedTab(bundleID: bundleID, script: safariScript) : nil
        default:
            guard chromiumBrowsers.contains(bundleID), isRunning else { return nil }
            return await scriptedTab(bundleID: bundleID, script: chromiumScript(bundleID))
        }
    }

    // MARK: - Browsers

    private static let safariScript = """
    tell application id "com.apple.Safari"
        if (count of windows) = 0 then return ""
        set n to 0
        repeat with w in windows
            try
                set n to n + (count of tabs of w)
            end try
        end repeat
        set t to current tab of front window
        return (name of t) & linefeed & (URL of t) & linefeed & n
    end tell
    """

    private static func chromiumScript(_ bundleID: String) -> String {
        """
        tell application id "\(bundleID)"
            if (count of windows) = 0 then return ""
            set n to 0
            repeat with w in windows
                set n to n + (count of tabs of w)
            end repeat
            set t to active tab of front window
            return (title of t) & linefeed & (URL of t) & linefeed & n
        end tell
        """
    }

    private static func scriptedTab(bundleID: String, script: String) async -> TileDetail? {
        switch await runAppleScript(script, timeout: 3) {
        case .success(let output):
            let lines = output.components(separatedBy: "\n")
            guard lines.count >= 2, !lines[1].isEmpty else { return nil }
            return .tab(BrowserTab(title: lines[0].isEmpty ? lines[1] : lines[0], url: lines[1],
                                   tabCount: lines.count > 2 ? Int(lines[2]) : nil))
        case .failure(let error):
            // -1743: the user didn't grant Automation permission.
            if error.message.contains("-1743") {
                return .notice(L("Automation permission required"), settingsURL: automationURL)
            }
            return nil
        }
    }

    struct ScriptError: Error { let message: String }

    /// Runs via `osascript`; time-limited so an unresponsive app can't freeze the panel.
    static func runAppleScript(_ source: String, timeout: TimeInterval) async -> Result<String, ScriptError> {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", source]
                let out = Pipe(), err = Pipe()
                process.standardOutput = out
                process.standardError = err
                do { try process.run() } catch {
                    continuation.resume(returning: .failure(ScriptError(message: "\(error)")))
                    return
                }
                let deadline = Date().addingTimeInterval(timeout)
                while process.isRunning, Date() < deadline { usleep(20_000) }
                if process.isRunning {
                    process.terminate()
                    continuation.resume(returning: .failure(ScriptError(message: "timed out"))) // l10n-ignore: internal error text, not shown
                    return
                }
                let output = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let errorText = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                if process.terminationStatus == 0 {
                    continuation.resume(returning: .success(output.trimmingCharacters(in: .whitespacesAndNewlines)))
                } else {
                    continuation.resume(returning: .failure(ScriptError(message: errorText)))
                }
            }
        }
    }

    private static func firefoxDetail() -> TileDetail? {
        let profiles = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Firefox/Profiles")
        guard let dirs = try? FileManager.default.contentsOfDirectory(at: profiles, includingPropertiesForKeys: nil) else {
            return .notice(L("Full Disk Access required"), settingsURL: fullDiskAccessURL)
        }
        let candidates = dirs.map { $0.appendingPathComponent("sessionstore-backups/recovery.jsonlz4") }
            .compactMap { url -> (URL, Date)? in
                guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                else { return nil }
                return (url, date)
            }
        guard let (newest, modified) = candidates.max(by: { $0.1 < $1.1 }) else { return nil }
        // Called every 6 s while the panel is open; if the file (a few MB) hasn't changed, returns the previous result.
        if let cached = firefoxCache.withLock({ $0 }), cached.url == newest, cached.modified == modified {
            return cached.tab.map { .tab($0) }
        }
        let tab = (try? Data(contentsOf: newest))
            .flatMap { try? MozLz4.decompress($0) }
            .flatMap { FirefoxSession.activeTab(fromJSON: $0) }
        firefoxCache.withLock { $0 = (newest, modified, tab) }
        return tab.map { .tab($0) }
    }

    private static let firefoxCache = OSAllocatedUnfairLock<(url: URL, modified: Date, tab: BrowserTab?)?>(initialState: nil)

    // MARK: - Messages

    private static func iMessageDetail() -> TileDetail? {
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db").path
        let sql = """
        SELECT m.text, m.attributedBody, m.is_from_me, m.date, h.id, c.display_name
        FROM message m
        LEFT JOIN handle h ON h.ROWID = m.handle_id
        LEFT JOIN chat_message_join cmj ON cmj.message_id = m.ROWID
        LEFT JOIN chat c ON c.ROWID = cmj.chat_id
        WHERE m.associated_message_type = 0 AND (m.text IS NOT NULL OR m.attributedBody IS NOT NULL)
        ORDER BY m.date DESC LIMIT 1
        """
        return querySingle(path: path, sql: sql) { row in
            let text = row.text(0) ?? row.blob(1).flatMap(TypedStreamText.extract) ?? ""
            var raw = row.double(3)
            if raw > 1e12 { raw /= 1e9 } // nanoseconds → seconds (2001-based)
            let chat = row.text(5).flatMap { $0.isEmpty ? nil : $0 }
            return MessagePreview(sender: chat ?? row.text(4) ?? "?", text: text,
                                  date: Date(timeIntervalSinceReferenceDate: raw), isFromMe: row.int(2) == 1)
        }
    }

    /// WhatsApp desktop (Catalyst) local database. The schema couldn't be verified on this Mac (no permission);
    /// commonly known columns are used; if they don't match, no detail is shown.
    private static func whatsAppDetail() -> TileDetail? {
        let path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Group Containers/group.net.whatsapp.WhatsApp.shared/ChatStorage.sqlite").path
        let sql = """
        SELECT s.ZPARTNERNAME, m.ZTEXT, m.ZISFROMME, m.ZMESSAGEDATE
        FROM ZWAMESSAGE m JOIN ZWACHATSESSION s ON s.Z_PK = m.ZCHATSESSION
        WHERE m.ZTEXT IS NOT NULL
        ORDER BY m.ZMESSAGEDATE DESC LIMIT 1
        """
        return querySingle(path: path, sql: sql) { row in
            MessagePreview(sender: row.text(0) ?? "?", text: row.text(1) ?? "",
                           date: Date(timeIntervalSinceReferenceDate: row.double(3)), isFromMe: row.int(2) == 1)
        }
    }

    struct Row {
        let statement: OpaquePointer
        func text(_ i: Int32) -> String? {
            guard let c = sqlite3_column_text(statement, i) else { return nil }
            return String(cString: c)
        }
        func blob(_ i: Int32) -> Data? {
            guard let p = sqlite3_column_blob(statement, i) else { return nil }
            return Data(bytes: p, count: Int(sqlite3_column_bytes(statement, i)))
        }
        func double(_ i: Int32) -> Double { sqlite3_column_double(statement, i) }
        func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(statement, i)) }
    }

    private static func querySingle(path: String, sql: String, map: (Row) -> MessagePreview) -> TileDetail? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else {
            // Without Full Disk Access the protected folder's contents are invisible; the file would look "missing".
            // If the folder exists but can't be listed, the problem is permission.
            let dir = (path as NSString).deletingLastPathComponent
            if fm.fileExists(atPath: dir), (try? fm.contentsOfDirectory(atPath: dir)) == nil {
                return .notice(L("Full Disk Access required"), settingsURL: fullDiskAccessURL)
            }
            return nil
        }
        var db: OpaquePointer?
        let opened = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        // Without permission, opening or the first read fails with "authorization denied".
        guard opened == SQLITE_OK, let db else {
            return .notice(L("Full Disk Access required"), settingsURL: fullDiskAccessURL)
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            let message = String(cString: sqlite3_errmsg(db))
            if message.contains("authorization") || message.contains("unable to open") {
                return .notice(L("Full Disk Access required"), settingsURL: fullDiskAccessURL)
            }
            FileHandle.standardError.write(Data("sqlite prepare error (\(path)): \(message)\n".utf8))
            return nil
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        let preview = map(Row(statement: statement))
        return preview.text.isEmpty ? nil : .message(preview)
    }
}
