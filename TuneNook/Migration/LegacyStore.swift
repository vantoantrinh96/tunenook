import Foundation
import SwiftData

/// The SwiftData store of the versions before the core.
///
/// Only ever read from a copy. Opening the original would change it: SQLite writes to its `-shm` file even
/// for a reader, and a store from before 0.10 opens only if SwiftData may bring it up to date.
@MainActor
enum LegacyStore {
    /// What SwiftData finds in the store, each `syncID` once.
    struct Rows {
        let topics: [Topic]
        let tasks: [TodoTask]
        let sessions: [FocusSession]
    }

    /// The store's file and the two SQLite keeps beside it. What was saved last may be only in `-wal`.
    private static let suffixes = ["", "-wal", "-shm"]

    /// Throws if it can't tell, so that a store out of reach is never taken for none.
    static func exists(at url: URL) throws -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
            return true
        } catch CocoaError.fileReadNoSuchFile {
            return false
        }
    }

    /// Calls `body` with the rows of the store at `url`. They are gone once it returns.
    static func read<T>(at url: URL, _ body: (Rows) throws -> T) throws -> T {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunenook-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = try copyStore(at: url, to: folder)
        let expected = try CoreStore.inspectLegacyStore(copy: copy)
        // SwiftData lets go of the files when the pool ends, before the folder is removed.
        return try autoreleasepool {
            let container = try ModelContainer(
                for: Topic.self, TodoTask.self, FocusSession.self,
                configurations: ModelConfiguration(url: copy, cloudKitDatabase: .none))
            let context = ModelContext(container)
            context.autosaveEnabled = false
            // As the earlier version does when it starts.
            _ = try SyncIDBackfill.run(in: context)
            var sessions = FetchDescriptor<FocusSession>(sortBy: [SortDescriptor(\.startedAt)])
            sessions.relationshipKeyPathsForPrefetching = [\.task]
            let rows = Rows(
                topics: try context.fetch(FetchDescriptor(sortBy: [SortDescriptor(\.createdAt)])),
                tasks: try context.fetch(FetchDescriptor(sortBy: [SortDescriptor(\.createdAt)])),
                sessions: try context.fetch(sessions))
            let counts = (rows.topics.count, rows.tasks.count, rows.sessions.count)
            guard counts == (Int(expected.topics), Int(expected.tasks), Int(expected.sessions)) else {
                throw ImportProblem.rowsMissing(
                    expected: "\(expected.topics) topics, \(expected.tasks) tasks and \(expected.sessions) sessions",
                    found: "\(counts.0), \(counts.1) and \(counts.2)")
            }
            return try body(rows)
        }
    }

    private static func copyStore(at url: URL, to folder: URL) throws -> URL {
        let copy = folder.appendingPathComponent("default.store")
        for suffix in suffixes {
            let source = URL(filePath: url.path(percentEncoded: false) + suffix)
            guard try exists(at: source) else { continue }
            let target = copy.path(percentEncoded: false) + suffix
            try FileManager.default.copyItem(atPath: source.path(percentEncoded: false), toPath: target)
            // A store that may only be read has to be imported too.
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target)
        }
        return copy
    }
}

/// Why the old data can't be taken over, beside what the core reports.
enum ImportProblem: LocalizedError, Equatable {
    case rowsMissing(expected: String, found: String)
    /// The new store stamps its changes with another ID than the other Macs know this one by.
    case otherDevice

    var errorDescription: String? {
        switch self {
        case .rowsMissing(let expected, let found):
            "The file has \(expected), but only \(found) could be read."
        case .otherDevice:
            "The new data file was made for another Mac."
        }
    }
}
