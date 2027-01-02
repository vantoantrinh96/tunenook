import CoreBindings
import Foundation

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
            noTopicColorHex: TopicPalette.colors.last ?? "#8A8F98",
            nowMs: now.snapshotMilliseconds)
    }
}

private extension LegacyTopic {
    init(_ topic: LegacyStore.Topic) {
        self.init(
            id: topic.syncID.uuidString, name: topic.name, colorHex: topic.colorHex,
            createdAtMs: topic.createdAt.snapshotMilliseconds)
    }
}

private extension LegacyTask {
    init(_ task: LegacyStore.TodoTask) {
        self.init(
            id: task.syncID.uuidString, title: task.title, estimatedSessions: Int64(task.estimatedSessions),
            isDone: task.isDone, createdAtMs: task.createdAt.snapshotMilliseconds,
            completedAtMs: task.completedAt?.snapshotMilliseconds, deadlineMs: task.deadline?.snapshotMilliseconds,
            topicId: task.topic?.syncID.uuidString)
    }
}

private extension LegacySession {
    init(_ session: LegacyStore.FocusSession) {
        self.init(
            id: session.syncID.uuidString, kind: session.kindRaw,
            startedAtMs: session.startedAt.snapshotMilliseconds, endedAtMs: session.endedAt.snapshotMilliseconds,
            activeSeconds: session.activeSeconds, completed: session.completed,
            taskId: session.task?.syncID.uuidString)
    }
}

extension Date {
    /// Cut down to a whole millisecond as in a snapshot, where `milliseconds` rounds to the nearest.
    /// Otherwise most records would differ from the baseline and count as changed.
    var snapshotMilliseconds: Int64 { syncMillis.milliseconds }
}
