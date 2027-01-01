import CoreBindings
import Foundation

/// A moment worth marking on screen.
enum Celebration: Equatable, Sendable {
    case sessionComplete(taskTitle: String?)
    case goalReached(streak: Int)
    case streakMilestone(days: Int)
    case iconUnlocked(MenuBarIcon)

    /// Milestones get confetti; a finished session gets a quiet toast.
    var isMilestone: Bool {
        if case .sessionComplete = self { false } else { true }
    }

    var symbol: String {
        switch self {
        case .sessionComplete: "music.note"
        case .goalReached: "checkmark.seal.fill"
        case .streakMilestone: "flame.fill"
        case .iconUnlocked(let icon): icon.symbol
        }
    }

    var title: String {
        switch self {
        case .sessionComplete: "Session complete"
        case .goalReached: "Daily goal reached"
        case .streakMilestone(let days): "\(days)-day streak!"
        case .iconUnlocked(let icon): "New icon: \(icon.name)"
        }
    }

    var subtitle: String {
        switch self {
        case .sessionComplete(let title):
            title.map { "+1 ♪ on “\($0)”" } ?? "+1 ♪ Time for a break."
        case .goalReached(let streak):
            streak > 1 ? "\(streak) days in a row. Keep it going!" : "Great start. Come back tomorrow."
        case .streakMilestone(let days):
            "You've met your goal \(days) days running."
        case .iconUnlocked:
            "Pick it in Settings → Rewards."
        }
    }
}

/// How much celebrating the user wants.
enum CelebrationLevel: String, CaseIterable, Sendable {
    case off
    case milestones
    case everySession

    /// Where the version before the core keeps it. Only the MCP tools still do, until Task 14.
    static let key = "celebrations.level"

    func allows(_ celebration: Celebration) -> Bool {
        levelAllows(level: core, celebration: celebration.core)
    }

    var title: String {
        switch self {
        case .off: "Off"
        case .milestones: "Milestones only"
        case .everySession: "Every session"
        }
    }
}

private extension Celebration {
    /// The task title stays on this side: no rule depends on it.
    var core: CoreBindings.Celebration {
        switch self {
        case .sessionComplete: .sessionComplete
        case .goalReached(let streak): .goalReached(streak: UInt32(clamping: streak))
        case .streakMilestone(let days): .streakMilestone(days: UInt32(clamping: days))
        case .iconUnlocked(let icon): .iconUnlocked(iconId: icon.id)
        }
    }
}

private extension CelebrationLevel {
    var core: CoreBindings.CelebrationLevel {
        switch self {
        case .off: .off
        case .milestones: .milestones
        case .everySession: .everySession
        }
    }
}
