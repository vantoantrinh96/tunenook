import CoreBindings
import Foundation

/// Hands everything the earlier version keeps to the core: its store, its defaults and the file of its
/// last sync pass. None of them is changed.
///
/// Each value is read as that version's `SnapshotCapture` reads it; what becomes of it is up to the core.
@MainActor
enum LegacyImporter {
    /// The topic of tasks that have none, named as the task list shows them.
    static let noTopicName = "No topic"

    /// Whether the defaults hold anything that is imported. The app writes each of these only once it is
    /// changed.
    static func hasData(in defaults: UserDefaults) -> Bool {
        let keys = SyncedSetting.all.map(\.key) + [GoalStore.historyKey, RewardStore.unlockedKey]
        return keys.contains { defaults.object(forKey: $0) != nil }
    }

    /// - Parameter oldStoreURL: nil if there is no such file. Then, and if it is empty, the baseline is left
    ///   out: compared with it, everything would count as deleted, on the other Macs too.
    static func run(
        into store: CoreStore, defaults: UserDefaults, oldStoreURL: URL?, baselineURL: URL, now: Date
    ) throws -> ImportReport {
        guard let oldStoreURL else {
            return try store.importLegacy(
                legacyData(LegacyStore.Rows(), defaults: defaults, baseline: nil, now: now))
        }
        let baseline = try baseline(at: baselineURL)
        return try store.importLegacy(LegacyStore.read(at: oldStoreURL, baseline: baseline) { rows in
            legacyData(
                rows ?? LegacyStore.Rows(), defaults: defaults, baseline: rows == nil ? nil : baseline, now: now)
        })
    }

    /// Nil only if there is no such file. One that can't be read now may be readable later, while an import
    /// without it is for good. What the core can't make sense of counts as none, as in the earlier version.
    private static func baseline(at url: URL) throws -> Data? {
        try LegacyStore.exists(at: url) ? Data(contentsOf: url) : nil
    }

    private static func legacyData(
        _ rows: LegacyStore.Rows, defaults: UserDefaults, baseline: Data?, now: Date
    ) -> LegacyData {
        let goals = GoalStore(defaults: defaults)
        let rewards = RewardStore(defaults: defaults)
        return LegacyData(
            topics: rows.topics.map(LegacyTopic.init),
            tasks: rows.tasks.map(LegacyTask.init),
            sessions: rows.sessions.map(LegacySession.init),
            goals: legacyGoals(goals.history),
            settings: SyncedSetting.all.compactMap { setting in
                switch setting.key {
                case "rewards.menuBarIcon": nil
                case "goals.dayStartHour":
                    LegacySetting(key: setting.key, value: SyncValue.int(goals.dayStartHour).core)
                default: LegacySetting(key: setting.key, value: setting.read(from: defaults).core)
                }
            },
            unlockedIcons: rewards.unlockedIDs.sorted(),
            selectedIcon: rewards.selectedIconID,
            mergedTopics: TopicMerger.pending(in: defaults).map {
                LegacyMerge(sourceId: $0.key.uuidString, targetId: $0.value.uuidString)
            },
            baseline: baseline,
            noTopicName: noTopicName,
            noTopicColorHex: Topic.palette.last ?? "#8A8F98",
            nowMs: now.snapshotMilliseconds)
    }

    /// The first of those that start at the same millisecond, as in a snapshot.
    private static func legacyGoals(_ history: GoalHistory) -> [LegacyGoal] {
        var days = Set<Int64>()
        return history.entries.compactMap { entry in
            let day = entry.effectiveFrom.snapshotMilliseconds
            guard days.insert(day).inserted else { return nil }
            return LegacyGoal(dayMs: day, kind: entry.goal.kind.rawValue, target: Int64(entry.goal.target))
        }
    }
}

private extension LegacyTopic {
    init(_ topic: Topic) {
        self.init(
            id: topic.syncID.uuidString, name: topic.name, colorHex: topic.colorHex,
            createdAtMs: topic.createdAt.snapshotMilliseconds)
    }
}

private extension LegacyTask {
    init(_ task: TodoTask) {
        self.init(
            id: task.syncID.uuidString, title: task.title, estimatedSessions: Int64(task.estimatedSessions),
            isDone: task.isDone, createdAtMs: task.createdAt.snapshotMilliseconds,
            completedAtMs: task.completedAt?.snapshotMilliseconds, deadlineMs: task.deadline?.snapshotMilliseconds,
            topicId: task.topic?.syncID.uuidString)
    }
}

private extension LegacySession {
    init(_ session: FocusSession) {
        self.init(
            id: session.syncID.uuidString, kind: session.kindRaw,
            startedAtMs: session.startedAt.snapshotMilliseconds, endedAtMs: session.endedAt.snapshotMilliseconds,
            activeSeconds: session.activeSeconds, completed: session.completed,
            taskId: session.task?.syncID.uuidString)
    }
}

private extension Date {
    /// Cut down to a whole millisecond as in a snapshot, where `milliseconds` rounds to the nearest.
    /// Otherwise most records would differ from the baseline and count as changed.
    var snapshotMilliseconds: Int64 { syncMillis.milliseconds }
}
