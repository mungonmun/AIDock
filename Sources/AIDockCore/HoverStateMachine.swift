import Foundation

/// State machine of the hover panel. The clock is passed in (`now`), so it can be tested with a fake clock.
///
/// Closed → (pointer on icon) → Waiting → (open delay) → Open → (pointer outside) → Closing
/// → (close delay) → Closed. A click pins the panel; while pinned, pointer movement is ignored.
public struct HoverStateMachine: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case closed
        /// Pointer is on the icon; opens at `deadline`.
        case waiting(deadline: TimeInterval)
        case open
        /// Pointer is outside; closes at `deadline`.
        case closing(deadline: TimeInterval)
        /// Pinned by a click (F8), or hover is unavailable (no permission).
        case pinned
    }

    /// Current pointer location.
    public struct Pointer: Sendable, Equatable {
        /// Within the Dock icon's frame.
        public var inIcon: Bool
        /// In the bridge area or over the panel (only meaningful while the panel is visible).
        public var inBridgeOrPanel: Bool

        public init(inIcon: Bool, inBridgeOrPanel: Bool) {
            self.inIcon = inIcon
            self.inBridgeOrPanel = inBridgeOrPanel
        }

        public static let outside = Pointer(inIcon: false, inBridgeOrPanel: false)
    }

    public private(set) var state: State = .closed
    /// Delays in seconds.
    public var openDelay: TimeInterval
    public var closeDelay: TimeInterval

    public init(openDelay: TimeInterval = 0.2, closeDelay: TimeInterval = 0.3) {
        self.openDelay = openDelay
        self.closeDelay = closeDelay
    }

    public var isPanelVisible: Bool {
        switch state {
        case .open, .closing, .pinned: true
        case .closed, .waiting: false
        }
    }

    /// Time of the next scheduled transition; `nil` if none.
    public var deadline: TimeInterval? {
        switch state {
        case .waiting(let deadline), .closing(let deadline): deadline
        case .closed, .open, .pinned: nil
        }
    }

    /// Processes the pointer location and elapsed time. Must also be called when a deadline passes, even if the pointer did not move.
    public mutating func update(pointer: Pointer, now: TimeInterval) {
        switch state {
        case .closed:
            if pointer.inIcon {
                state = openDelay <= 0 ? .open : .waiting(deadline: now + openDelay)
            }
        case .waiting(let deadline):
            if !pointer.inIcon {
                state = .closed
            } else if now >= deadline {
                state = .open
            }
        case .open:
            if !pointer.inIcon && !pointer.inBridgeOrPanel {
                state = closeDelay <= 0 ? .closed : .closing(deadline: now + closeDelay)
            }
        case .closing(let deadline):
            if pointer.inIcon || pointer.inBridgeOrPanel {
                state = .open
            } else if now >= deadline {
                state = .closed
            }
        case .pinned:
            break
        }
    }

    /// Click on the Dock icon: pins the panel; closes it if already pinned.
    public mutating func togglePin() {
        state = state == .pinned ? .closed : .pinned
    }

    /// Editing started in the panel (menu, rename, drag): it stays open even if the pointer leaves.
    public mutating func pin() {
        state = .pinned
    }

    /// Esc, app selection or a click outside: closes the panel immediately.
    public mutating func dismiss() {
        state = .closed
    }
}
