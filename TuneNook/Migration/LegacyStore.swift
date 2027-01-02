import CoreBindings
import Foundation
import SwiftData

/// The SwiftData store of the versions before the core.
///
/// Only ever read from a copy. Opening the original would change it: SQLite writes to its `-shm` file even
/// for a reader, and a store from before 0.10 opens only if SwiftData may bring it up to date.
enum LegacyStore {
    /// What SwiftData finds in the store, each `syncID` once.
    struct Rows {
        var topics: [Topic] = []
        var tasks: [TodoTask] = []
        var sessions: [FocusSession] = []
    }

    /// The store's file and the two SQLite keeps beside it. What was saved last may be only in `-wal`.
    private static let suffixes = ["", "-wal", "-shm"]

    /// Throws if it can't tell, so that a file out of reach is never taken for none.
    static func exists(at url: URL) throws -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
            return true
        } catch CocoaError.fileReadNoSuchFile {
            return false
        }
    }

    /// Whether there is a log with something in it where the store would be. Without the file nothing can
    /// read it, but then the store was lost and not never there.
    static func hasLog(at url: URL) throws -> Bool {
        let log = URL(filePath: url.path(percentEncoded: false) + "-wal").resolvingSymlinksInPath()
        guard try exists(at: log) else { return false }
        let attributes = try FileManager.default.attributesOfItem(atPath: log.path(percentEncoded: false))
        return attributes[.size] as? Int != 0
    }

    private static let copyPrefix = "tunenook-import-"

    /// Removes the copies left by an app that was quit during its import. Only for when no other one is at it.
    static func removeLeftovers(in temporaryURL: URL) {
        let files = FileManager.default
        let folder = temporaryURL.path(percentEncoded: false)
        for name in (try? files.contentsOfDirectory(atPath: folder)) ?? [] where name.hasPrefix(copyPrefix) {
            let path = temporaryURL.appendingPathComponent(name).path(percentEncoded: false)
            // Of the entry itself: a link is none of ours, wherever it leads.
            guard let type = try? files.attributesOfItem(atPath: path)[.type] as? FileAttributeType,
                  type == .typeDirectory else { continue }
            do {
                try files.removeItem(atPath: path)
                DiagnosticLog.write(.system, "import: removed the copy of one that did not finish")
            } catch {
                DiagnosticLog.write(.system, "import: could not remove an old copy: \(error.localizedDescription)")
            }
        }
    }

    /// Calls `body` with the rows of the store at `url`, which are gone once it returns. With nil if the
    /// file is an empty database: no version ever made its tables in it.
    static func read<T>(
        at url: URL, baseline: Data?, temporaryURL: URL, _ body: (Rows?) throws -> T
    ) throws -> T {
        let folder = temporaryURL
            .appendingPathComponent("\(copyPrefix)\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = try copyStore(at: url, to: folder)
        // SwiftData itself would make a new store of an empty file, drop columns it doesn't know, and may
        // leave out what it can't read, all without a word.
        let expected: LegacyRows
        switch try CoreStore.inspectLegacyStore(copy: copy, baseline: baseline) {
        case .store(let rows): expected = rows
        case .empty: return try body(nil)
        case .damaged: throw ImportProblem.damaged
        case .unknown: throw ImportProblem.unknownContents
        case .newer: throw ImportProblem.newerVersion
        }
        // SwiftData lets go of the files when the pool ends, before the folder is removed.
        return try autoreleasepool {
            let container = try ModelContainer(
                for: Topic.self, TodoTask.self, FocusSession.self,
                configurations: ModelConfiguration(url: copy, cloudKitDatabase: .none))
            let context = ModelContext(container)
            context.autosaveEnabled = false
            // As the earlier version does when it starts.
            _ = try separateTwins(in: context)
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

    /// Rows saved before v0.9 get their `syncID` from the property default, which SwiftData may
    /// apply identically to every migrated row. Gives every duplicate a fresh ID, keeping the oldest.
    /// Returns how many rows received a new ID.
    static func separateTwins(in context: ModelContext) throws -> Int {
        var changed = 0
        changed += dedupe(try context.fetch(FetchDescriptor<Topic>(sortBy: [SortDescriptor(\.createdAt)])),
                          id: \.syncID) { $0.syncID = UUID() }
        changed += dedupe(try context.fetch(FetchDescriptor<TodoTask>(sortBy: [SortDescriptor(\.createdAt)])),
                          id: \.syncID) { $0.syncID = UUID() }
        changed += dedupe(try context.fetch(FetchDescriptor<FocusSession>(sortBy: [SortDescriptor(\.startedAt)])),
                          id: \.syncID) { $0.syncID = UUID() }
        if changed > 0 { try context.save() }
        return changed
    }

    private static func dedupe<T>(_ rows: [T], id: KeyPath<T, UUID>, reassign: (T) -> Void) -> Int {
        var seen = Set<UUID>()
        var changed = 0
        for row in rows where !seen.insert(row[keyPath: id]).inserted {
            reassign(row)
            changed += 1
        }
        return changed
    }

    private static func copyStore(at url: URL, to folder: URL) throws -> URL {
        // A copied link would lead to the original. SQLite keeps the other two beside the file itself.
        let original = url.resolvingSymlinksInPath().path(percentEncoded: false)
        let copy = folder.appendingPathComponent("default.store")
        for suffix in suffixes {
            let source = URL(filePath: original + suffix).resolvingSymlinksInPath()
            // Only the other two may be missing.
            guard try suffix.isEmpty || exists(at: source) else { continue }
            let path = source.path(percentEncoded: false), target = copy.path(percentEncoded: false) + suffix
            try FileManager.default.copyItem(atPath: path, toPath: target)
            let (type, isSame) = try compare(target, with: path)
            // A link that could not be followed, perhaps to a disk that is not there.
            guard type != .typeSymbolicLink else { throw CocoaError(.fileReadNoSuchFile) }
            guard type == .typeRegular, !isSame else { throw ImportProblem.unknownContents }
            // A store that may only be read has to be imported too.
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target)
        }
        return copy
    }

    /// What a copy is, and whether it is still its source.
    private static func compare(_ path: String, with source: String) throws -> (FileAttributeType?, isSame: Bool) {
        let copy = try FileManager.default.attributesOfItem(atPath: path)
        let original = try FileManager.default.attributesOfItem(atPath: source)
        let isSame = copy[.systemFileNumber] as? Int == original[.systemFileNumber] as? Int
            && copy[.systemNumber] as? Int == original[.systemNumber] as? Int
        return (copy[.type] as? FileAttributeType, isSame)
    }
}
