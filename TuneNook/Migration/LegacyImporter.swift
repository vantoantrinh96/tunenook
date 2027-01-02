import CoreBindings
import Foundation

/// What the earlier version keeps in the defaults, as it reads them itself. Read at once on the main actor,
/// so that the import can run off it.
struct LegacyDefaults: Sendable {
    /// The ID the other Macs know this one by. Nil if it has none yet.
    let deviceID: String?
    /// Whether the defaults hold anything that is imported. The app writes each of these only once it is
    /// changed.
    let hasData: Bool
    fileprivate let goals: [LegacyGoal]
    fileprivate let settings: [LegacySetting]
    fileprivate let unlockedIcons: [String]
    fileprivate let selectedIcon: String
    fileprivate let mergedTopics: [LegacyMerge]

    @MainActor
    init(_ defaults: UserDefaults) {
        deviceID = defaults.string(forKey: SyncController.deviceIDKey).flatMap { $0.isEmpty ? nil : $0 }
        let keys = SyncedSetting.all.map(\.key) + [GoalStore.historyKey, RewardStore.unlockedKey]
        hasData = keys.contains { defaults.object(forKey: $0) != nil }

        let goalStore = GoalStore(defaults: defaults)
        let rewards = RewardStore(defaults: defaults)
        goals = Self.goals(goalStore.history)
        settings = SyncedSetting.all.compactMap { setting in
            switch setting.key {
            case "rewards.menuBarIcon": nil
            case "goals.dayStartHour":
                LegacySetting(key: setting.key, value: SyncValue.int(goalStore.dayStartHour).core)
            default: LegacySetting(key: setting.key, value: setting.read(from: defaults).core)
            }
        }
        unlockedIcons = rewards.unlockedIDs.sorted()
        selectedIcon = rewards.selectedIconID
        mergedTopics = TopicMerger.pending(in: defaults).map {
            LegacyMerge(sourceId: $0.key.uuidString, targetId: $0.value.uuidString)
        }
    }

    /// The first of those that start at the same millisecond, as in a snapshot.
    private static func goals(_ history: GoalHistory) -> [LegacyGoal] {
        var days = Set<Int64>()
        return history.entries.compactMap { entry in
            let day = entry.effectiveFrom.snapshotMilliseconds
            guard days.insert(day).inserted else { return nil }
            return LegacyGoal(dayMs: day, kind: entry.goal.kind.rawValue, target: Int64(entry.goal.target))
        }
    }
}

/// Hands everything the earlier version keeps to the core: its store, its defaults and the file of its
/// last sync pass. None of them is changed.
///
/// Each value is read as that version's `SnapshotCapture` reads it; what becomes of it is up to the core.
enum LegacyImporter {
    /// The topic of tasks that have none, named as the task list shows them.
    static let noTopicName = "No topic"

    /// - Parameter oldStoreURL: nil if there is no such file. Then, and if it is empty, the baseline is left
    ///   out: compared with it, everything would count as deleted, on the other Macs too.
    static func run(
        into store: CoreStore, defaults: LegacyDefaults, oldStoreURL: URL?, baselineURL: URL, temporaryURL: URL,
        now: Date, isAnotherRunning: () -> Bool
    ) throws -> ImportReport {
        let data: LegacyData
        if let oldStoreURL {
            let baseline = try baseline(at: baselineURL)
            data = try LegacyStore.read(at: oldStoreURL, baseline: baseline, temporaryURL: temporaryURL) { rows in
                legacyData(
                    rows ?? LegacyStore.Rows(), defaults: defaults, baseline: rows == nil ? nil : baseline, now: now)
            }
        } else {
            data = legacyData(LegacyStore.Rows(), defaults: defaults, baseline: nil, now: now)
        }
        // Reading takes a while, and an earlier version started meanwhile may have changed what was read.
        guard !isAnotherRunning() else { throw ImportProblem.otherInstance }
        return try store.waiting { store throws(CoreStoreError) in try store.importLegacy(data) }
    }

    /// Nil only if there is no such file. One that can't be read now may be readable later, while an import
    /// without it is for good. What the core can't make sense of counts as none, as in the earlier version.
    private static func baseline(at url: URL) throws -> Data? {
        try LegacyStore.exists(at: url) ? Data(contentsOf: url) : nil
    }

    private static func legacyData(
        _ rows: LegacyStore.Rows, defaults: LegacyDefaults, baseline: Data?, now: Date
    ) -> LegacyData {
        LegacyData(
            topics: rows.topics.map(LegacyTopic.init),
            tasks: rows.tasks.map(LegacyTask.init),
            sessions: rows.sessions.map(LegacySession.init),
            goals: defaults.goals,
            settings: defaults.settings,
            unlockedIcons: defaults.unlockedIcons,
            selectedIcon: defaults.selectedIcon,
            mergedTopics: defaults.mergedTopics,
            baseline: baseline,
            noTopicName: noTopicName,
            noTopicColorHex: Topic.palette.last ?? "#8A8F98",
            nowMs: now.snapshotMilliseconds)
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
