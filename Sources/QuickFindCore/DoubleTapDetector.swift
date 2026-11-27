import Foundation

public enum DoubleTapModifier: Sendable {
    case command
    case option
}

/// Pure, deterministic state machine detecting a clean double-tap of Command or Option
/// without false positives during shortcuts (Cmd+C, Cmd+Tab, Cmd+Click, etc.).
public final class DoubleTapDetector: @unchecked Sendable {
    public var target: DoubleTapModifier
    public var maxTapDuration: TimeInterval
    public var maxInterTapGap: TimeInterval

    private enum Phase {
        case idle
        case firstDown(downAt: TimeInterval)
        case awaitingSecondDown(firstUpAt: TimeInterval)
        case secondDown(downAt: TimeInterval)
    }

    private var phase: Phase = .idle

    public init(
        target: DoubleTapModifier = .command,
        maxTapDuration: TimeInterval = 0.32,
        maxInterTapGap: TimeInterval = 0.38
    ) {
        self.target = target
        self.maxTapDuration = maxTapDuration
        self.maxInterTapGap = maxInterTapGap
    }

    public func reset() {
        phase = .idle
    }

    /// Call whenever any regular key is pressed or any mouse button is clicked/dragged.
    public func cancelDueToOtherInput() {
        phase = .idle
    }

    /// Processes a modifier-flags state update.
    /// Returns `true` exactly when a valid double-tap completes (on the second release).
    public func handleFlagsChanged(
        targetPressed: Bool,
        otherModifiersPressed: Bool,
        timestamp: TimeInterval
    ) -> Bool {
        if otherModifiersPressed {
            phase = .idle
            return false
        }

        switch phase {
        case .idle:
            if targetPressed {
                phase = .firstDown(downAt: timestamp)
            }
            return false

        case .firstDown(let downAt):
            if !targetPressed {
                let held = timestamp - downAt
                if held >= 0 && held <= maxTapDuration {
                    phase = .awaitingSecondDown(firstUpAt: timestamp)
                } else {
                    phase = .idle
                }
            }
            return false

        case .awaitingSecondDown(let firstUpAt):
            if targetPressed {
                let gap = timestamp - firstUpAt
                if gap >= 0 && gap <= maxInterTapGap {
                    phase = .secondDown(downAt: timestamp)
                } else {
                    // Too late for double-tap; treat this press as a fresh first tap.
                    phase = .firstDown(downAt: timestamp)
                }
            }
            return false

        case .secondDown(let downAt):
            if !targetPressed {
                let held = timestamp - downAt
                phase = .idle
                if held >= 0 && held <= maxTapDuration {
                    return true
                }
            }
            return false
        }
    }
}
