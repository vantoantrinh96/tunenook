import CoreBindings
import Foundation
import Observation

/// Lifetime numbers that unlock rewards.
struct AchievementProgress: Equatable, Sendable {
    var totalSessions = 0
    var longestStreak = 0
    var goalDays = 0
}

/// A menu bar icon the user can earn and pick.
struct MenuBarIcon: Identifiable, Hashable, Sendable {
    enum Requirement: Hashable, Sendable {
        case free
        case sessions(Int)
        case streak(Int)
        case goalDays(Int)
    }

    let id: String
    let symbol: String
    let name: String
    let requirement: Requirement

    func isEarned(by progress: AchievementProgress) -> Bool {
        CoreBindings.isEarned(requirement: requirement.core, progress: progress.core)
    }

    /// How far along the requirement is, from 0 to 1.
    func completion(for progress: AchievementProgress) -> Double {
        CoreBindings.completion(requirement: requirement.core, progress: progress.core)
    }

    var requirementText: String {
        switch requirement {
        case .free: "Always yours"
        case .sessions(1): "Finish your first focus session"
        case .sessions(let n): "Finish \(n) focus sessions"
        case .streak(let n): "Reach a \(n)-day streak"
        case .goalDays(let n): "Meet your daily goal on \(n) days"
        }
    }

    func progressText(for progress: AchievementProgress) -> String {
        switch requirement {
        case .free: ""
        case .sessions(let n): "\(min(progress.totalSessions, n)) / \(n) sessions"
        case .streak(let n): "Best \(min(progress.longestStreak, n)) / \(n) days"
        case .goalDays(let n): "\(min(progress.goalDays, n)) / \(n) goal days"
        }
    }

    static let classic = MenuBarIcon(id: "note", symbol: "music.note", name: "Classic", requirement: .free)

    /// The core's catalogue, in its order. An ID without a symbol and name here is skipped.
    static let all: [MenuBarIcon] = iconRules().compactMap { rule in
        looks[rule.id].map { look in
            MenuBarIcon(id: rule.id, symbol: look.symbol, name: look.name, requirement: Requirement(rule.requirement))
        }
    }

    private static let looks: [String: (symbol: String, name: String)] = [
        "note": (classic.symbol, classic.name),
        "timer": ("timer", "Stopwatch"),
        "flame": ("flame.fill", "Warm Up"),
        "leaf": ("leaf.fill", "Sprout"),
        "star": ("star.fill", "Star Week"),
        "headphones": ("headphones", "Deep Listener"),
        "sparkles": ("sparkles", "Fortnight"),
        "mountain": ("mountain.2.fill", "Summit"),
        "trophy": ("trophy.fill", "Centurion"),
        "crown": ("crown.fill", "Monthly Crown"),
    ]

    static func with(id: String) -> MenuBarIcon? {
        all.first { $0.id == id }
    }
}

/// Remembers which icons are unlocked and which one is in the menu bar.
/// Unlocks are kept even if the history that earned them is later deleted.
@MainActor
@Observable
final class RewardStore {
    private(set) var unlockedIDs: Set<String>
    private(set) var achievements = AchievementProgress()
    var selectedIconID: String {
        didSet { defaults.set(selectedIconID, forKey: Self.selectedKey) }
    }

    @ObservationIgnored private let defaults: UserDefaults
    private static let unlockedKey = "rewards.unlockedIcons"
    private static let selectedKey = "rewards.menuBarIcon"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = Set(defaults.stringArray(forKey: Self.unlockedKey) ?? [])
        self.unlockedIDs = saved.union([MenuBarIcon.classic.id])
        let selected = defaults.string(forKey: Self.selectedKey) ?? MenuBarIcon.classic.id
        self.selectedIconID = saved.contains(selected) ? selected : MenuBarIcon.classic.id
    }

    var selectedIcon: MenuBarIcon {
        MenuBarIcon.with(id: selectedIconID) ?? .classic
    }

    func isUnlocked(_ icon: MenuBarIcon) -> Bool {
        unlockedIDs.contains(icon.id)
    }

    func select(_ icon: MenuBarIcon) {
        guard isUnlocked(icon) else { return }
        selectedIconID = icon.id
    }

    /// Adds icons unlocked elsewhere (e.g. on another Mac). Unknown IDs are kept
    /// so a newer app version's icons survive a round trip.
    func mergeUnlocked(_ ids: Set<String>) {
        guard !ids.isSubset(of: unlockedIDs) else { return }
        unlockedIDs.formUnion(ids)
        defaults.set(unlockedIDs.sorted(), forKey: Self.unlockedKey)
    }

    /// Records the latest progress and returns icons unlocked by it, in catalogue order.
    @discardableResult
    func update(with progress: AchievementProgress) -> [MenuBarIcon] {
        achievements = progress
        let newlyUnlocked = CoreBindings.newlyUnlocked(progress: progress.core, unlockedIds: Array(unlockedIDs))
            .compactMap(MenuBarIcon.with(id:))
        guard !newlyUnlocked.isEmpty else { return [] }
        unlockedIDs.formUnion(newlyUnlocked.map(\.id))
        defaults.set(unlockedIDs.sorted(), forKey: Self.unlockedKey)
        return newlyUnlocked
    }
}

private extension AchievementProgress {
    var core: CoreBindings.AchievementProgress {
        CoreBindings.AchievementProgress(
            totalSessions: UInt32(clamping: totalSessions),
            longestStreak: UInt32(clamping: longestStreak),
            goalDays: UInt32(clamping: goalDays))
    }
}

private extension MenuBarIcon.Requirement {
    init(_ requirement: CoreBindings.Requirement) {
        self = switch requirement {
        case .free: .free
        case .sessions(let count): .sessions(Int(count))
        case .streak(let days): .streak(Int(days))
        case .goalDays(let days): .goalDays(Int(days))
        }
    }

    var core: CoreBindings.Requirement {
        switch self {
        case .free: .free
        case .sessions(let n): .sessions(count: UInt32(clamping: n))
        case .streak(let n): .streak(days: UInt32(clamping: n))
        case .goalDays(let n): .goalDays(days: UInt32(clamping: n))
        }
    }
}
