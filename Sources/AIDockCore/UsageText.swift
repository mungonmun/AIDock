import Foundation

/// Texts shown in the tiles and read by VoiceOver.
public enum UsageText {
    public static func percent(_ fraction: Double) -> Int {
        Int((min(1, max(0, fraction)) * 100).rounded())
    }

    /// Time left until reset: "3d 4h", "2h 5m", "12m"; "now" if already past.
    public static func timeUntilReset(_ resetsAt: Date, now: Date) -> String {
        let minutes = Int((resetsAt.timeIntervalSince(now) / 60).rounded(.up))
        guard minutes > 0 else { return L("now") }
        let days = minutes / 1440, hours = (minutes % 1440) / 60, mins = minutes % 60
        if days > 0 { return hours > 0 ? L("%ldd %ldh", days, hours) : L("%ldd", days) }
        if hours > 0 { return mins > 0 ? L("%ldh %ldm", hours, mins) : L("%ldh", hours) }
        return L("%ldm", mins)
    }

    /// Age of the last successful data: "xm ago" if older than 1 minute, otherwise `nil`.
    public static func staleness(fetchedAt: Date, now: Date) -> String? {
        let minutes = Int(now.timeIntervalSince(fetchedAt) / 60)
        return minutes >= 1 ? L("%ldm ago", minutes) : nil
    }

    /// VoiceOver label: "Claude, session (5 hours) 62 percent, weekly 40 percent".
    public static func accessibilityLabel(
        appName: String,
        windows: [UsageWindow],
        isRunning: Bool,
        isInstalled: Bool = true
    ) -> String {
        var parts = [appName]
        if !isInstalled { parts.append(L("not installed")) }
        parts += windows.map { L("%@ %ld percent", $0.label.lowercased(with: Locale.current), percent($0.usedFraction)) }
        if isRunning { parts.append(L("running")) }
        return parts.joined(separator: ", ")
    }
}
