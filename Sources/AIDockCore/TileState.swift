import Foundation

public enum UsageLevel: Sendable, Equatable {
    case normal, warning, critical
}

/// Summary shown on the Dock icon: the most critical (fullest) limit window.
public struct TileState: Sendable, Equatable {
    public let providerID: String?
    /// Used fraction of the fullest window, 0...1. `nil` if there is no data.
    public let usedFraction: Double?
    public let level: UsageLevel

    public static let empty = TileState(providerID: nil, usedFraction: nil, level: .normal)

    public init(providerID: String?, usedFraction: Double?, level: UsageLevel) {
        self.providerID = providerID
        self.usedFraction = usedFraction
        self.level = level
    }

    public var remainingFraction: Double? {
        usedFraction.map { 1 - $0 }
    }

    /// Remaining allowance as a whole percentage, e.g. "38".
    public var remainingPercentText: String? {
        remainingFraction.map { String(Int(($0 * 100).rounded())) }
    }

    /// Picks the fullest window across all windows of all providers.
    /// On a tie, the alphabetically first provider ID wins (stable result).
    public static func make(
        snapshots: [UsageSnapshot],
        warningThreshold: Double = AppSettings.Defaults.warningThreshold,
        criticalThreshold: Double = AppSettings.Defaults.criticalThreshold
    ) -> TileState {
        var best: (providerID: String, used: Double)?
        for snapshot in snapshots.sorted(by: { $0.providerID < $1.providerID }) {
            for window in snapshot.windows {
                let used = min(1, max(0, window.usedFraction))
                if best == nil || used > best!.used {
                    best = (snapshot.providerID, used)
                }
            }
        }
        guard let best else { return .empty }
        let level: UsageLevel =
            best.used >= criticalThreshold ? .critical :
            best.used >= warningThreshold ? .warning : .normal
        return TileState(providerID: best.providerID, usedFraction: best.used, level: level)
    }
}
