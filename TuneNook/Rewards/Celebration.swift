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

    static let key = "celebrations.level"

    static var current: CelebrationLevel {
        UserDefaults.standard.string(forKey: key).flatMap(CelebrationLevel.init) ?? .milestones
    }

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

/// Progress right before and right after a session was saved.
struct RewardSnapshot: Equatable, Sendable {
    var todayMet = false
    var currentStreak = 0
}

enum Celebrations {
    static let streakMilestones: Set<Int> = Set(CoreBindings.streakMilestones().map { Int($0) })

    /// What to celebrate after a completed focus session, most important first.
    static func events(
        before: RewardSnapshot,
        after: RewardSnapshot,
        unlocked: [MenuBarIcon],
        taskTitle: String?
    ) -> [Celebration] {
        let events = celebrations(
            before: before.core, after: after.core, unlockedIconIds: unlocked.map(\.id))
        return events.compactMap { event in
            switch event {
            case .sessionComplete: .sessionComplete(taskTitle: taskTitle)
            case .goalReached(let streak): .goalReached(streak: Int(streak))
            case .streakMilestone(let days): .streakMilestone(days: Int(days))
            case .iconUnlocked(let iconID): unlocked.first { $0.id == iconID }.map(Celebration.iconUnlocked)
            }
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

private extension RewardSnapshot {
    var core: CoreBindings.RewardSnapshot {
        CoreBindings.RewardSnapshot(todayMet: todayMet, currentStreak: UInt32(clamping: currentStreak))
    }
}
