import CoreBindings
import Foundation

/// What the earlier version keeps in the defaults, as it reads them itself. Read at once on the main actor,
/// so that the import can run off it. Never written to.
struct LegacyDefaults: Sendable {
    static let deviceIDKey = "sync.deviceID"
    static let unlockedIconsKey = "rewards.unlockedIcons"
    private static let goalHistoryKey = "goals.history"
    private static let mergedTopicsKey = "sync.mergedTopics"

    /// The ID the other Macs know this one by. Nil if it has none yet.
    let deviceID: String?
    /// Whether the defaults hold anything that is imported. The app writes each of these only once it is
    /// changed.
    let hasData: Bool
    let goals: [LegacyGoal]
    let settings: [LegacySetting]
    let unlockedIcons: [String]
    let selectedIcon: String
    let mergedTopics: [LegacyMerge]

    @MainActor
    init(_ defaults: UserDefaults) {
        deviceID = defaults.string(forKey: Self.deviceIDKey).flatMap { $0.isEmpty ? nil : $0 }
        let keys = LegacySettingKey.all.map(\.key) + [Self.goalHistoryKey, Self.unlockedIconsKey]
        hasData = keys.contains { defaults.object(forKey: $0) != nil }

        goals = Self.goals(defaults)
        settings = LegacySettingKey.all.compactMap { setting in
            switch setting.key {
            // Imported with the unlocked ones.
            case "rewards.menuBarIcon": nil
            case "goals.dayStartHour":
                LegacySetting(key: setting.key, value: SyncValue.int(defaults.integer(forKey: setting.key)).core)
            default: LegacySetting(key: setting.key, value: setting.read(from: defaults).core)
            }
        }
        let classic = MenuBarIcon.classic.id
        let unlocked = Set(defaults.stringArray(forKey: Self.unlockedIconsKey) ?? [])
        let selected = defaults.string(forKey: "rewards.menuBarIcon") ?? classic
        unlockedIcons = unlocked.union([classic]).sorted()
        selectedIcon = unlocked.contains(selected) ? selected : classic
        mergedTopics = Self.mergedTopics(defaults)
    }

    /// Every goal the user has set, each in force from a day on.
    private struct GoalHistory: Decodable {
        struct Entry: Decodable {
            var effectiveFrom: Date
            var goal: DailyGoal
        }

        var entries: [Entry]
    }

    /// The first of those that start at the same millisecond, as in a snapshot.
    private static func goals(_ defaults: UserDefaults) -> [LegacyGoal] {
        guard let data = defaults.data(forKey: goalHistoryKey),
              let history = try? JSONDecoder().decode(GoalHistory.self, from: data) else { return [] }
        var days = Set<Int64>()
        return history.entries.compactMap { entry in
            let day = entry.effectiveFrom.snapshotMilliseconds
            guard days.insert(day).inserted else { return nil }
            return LegacyGoal(dayMs: day, kind: entry.goal.kind.rawValue, target: Int64(entry.goal.target))
        }
    }

    /// Topics merged into others that the other Macs may not have heard of yet.
    private static func mergedTopics(_ defaults: UserDefaults) -> [LegacyMerge] {
        guard let merges = defaults.dictionary(forKey: mergedTopicsKey) as? [String: String] else { return [] }
        return merges.compactMap { source, target in
            guard let source = UUID(uuidString: source), let target = UUID(uuidString: target) else { return nil }
            return LegacyMerge(sourceId: source.uuidString, targetId: target.uuidString)
        }
    }
}

/// A synced setting of the earlier version: its key, and its value while the defaults have none.
struct LegacySettingKey: Sendable {
    let key: String
    let defaultValue: SyncValue

    static let all: [LegacySettingKey] = [
        .init(key: "timer.focusMinutes", defaultValue: .int(25)),
        .init(key: "timer.shortBreakMinutes", defaultValue: .int(5)),
        .init(key: "timer.longBreakMinutes", defaultValue: .int(15)),
        .init(key: "timer.longBreakInterval", defaultValue: .int(4)),
        .init(key: "timer.autoStartBreaks", defaultValue: .bool(true)),
        .init(key: "timer.autoStartFocus", defaultValue: .bool(false)),
        .init(key: "away.pauseOnLock", defaultValue: .bool(true)),
        .init(key: "away.idleMinutes", defaultValue: .int(0)),
        .init(key: "music.breakAction", defaultValue: .string("lowerVolume")),
        .init(key: "music.breakStationID", defaultValue: .null),
        .init(key: "radio.selectedStationID", defaultValue: .null),
        .init(key: "celebrations.level", defaultValue: .string("milestones")),
        .init(key: "goals.dayStartHour", defaultValue: .int(0)),
        .init(key: "rewards.menuBarIcon", defaultValue: .string("note")),
    ]

    func read(from defaults: UserDefaults) -> SyncValue {
        guard let object = defaults.object(forKey: key) else { return defaultValue }
        switch defaultValue {
        case .int: return (object as? NSNumber).map { .int($0.intValue) } ?? defaultValue
        case .bool: return (object as? NSNumber).map { .bool($0.boolValue) } ?? defaultValue
        case .string, .null: return (object as? String).map { .string($0) } ?? defaultValue
        }
    }
}
