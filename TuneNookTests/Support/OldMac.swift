import Foundation
import Testing
@testable import TuneNook

private final class FixtureToken {}

/// The files of an earlier version in a folder of their own, and a new core store to import them into.
@MainActor
final class OldMac {
    let folder: URL
    let defaults = TestDefaults.make()
    var storeURL: URL { folder.appendingPathComponent("default.store") }
    /// SQLite's log of the store.
    var logURL: URL { URL(filePath: storeURL.path + "-wal") }
    var baselineURL: URL { folder.appendingPathComponent("sync-baseline.json") }
    /// Where the core store goes.
    var newStoreURL: URL { root.appendingPathComponent("new/tunenook.sqlite") }
    /// Where an import keeps its copy.
    var temporaryURL: URL { root.appendingPathComponent("temporary", isDirectory: true) }
    private let root: URL

    /// With the files of a fixture, or none.
    init(_ fixture: String? = nil) throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunenook-tests-\(UUID().uuidString)", isDirectory: true)
        folder = root.appendingPathComponent("old", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryURL, withIntermediateDirectories: true)
        guard let fixture else {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return
        }
        try FileManager.default.copyItem(at: Self.fixture(fixture), to: folder)
        let plist = folder.appendingPathComponent("defaults.plist")
        if let data = try? Data(contentsOf: plist) {
            let values = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            for (key, value) in try #require(values) { defaults.set(value, forKey: key) }
        }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    static func fixture(_ name: String) throws -> URL {
        try #require(Bundle(for: FixtureToken.self).url(forResource: name, withExtension: nil))
    }

    func open(now: Date = importTime) throws -> CoreStore {
        try ImportGate.openStore(
            path: newStoreURL, defaults: LegacyDefaults(defaults), locale: .utc, now: now)
    }

    /// Why the import fails, which has to leave nothing behind.
    func failure(sourceLocation: SourceLocation = #_sourceLocation) throws -> ImportFailure? {
        let before = try files()
        let store = try open()
        guard case .failed(let failure) = run(store) else {
            Issue.record("it was imported", sourceLocation: sourceLocation)
            return nil
        }
        try store.expectNothing(sourceLocation: sourceLocation)
        #expect(try files() == before, sourceLocation: sourceLocation)
        #expect(!failure.detail.isEmpty && !failure.detail.contains(folder.path), sourceLocation: sourceLocation)
        return failure
    }

    func run(
        _ store: CoreStore, now: Date = importTime, isAnotherRunning: () -> Bool = { false }
    ) -> ImportGate.Result {
        ImportGate.run(
            store: store, defaults: LegacyDefaults(defaults), oldStoreURL: storeURL, baselineURL: baselineURL,
            temporaryURL: temporaryURL, now: now, isAnotherRunning: isAnotherRunning)
    }

    /// An open and already filled core store.
    func imported(now: Date = importTime) throws -> CoreStore {
        let store = try open(now: now)
        #expect(run(store, now: now) == .ready)
        #expect(try store.importState() == .done)
        return store
    }

    /// A database at the place of the store.
    func makeStore(_ sql: String) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/sqlite3")
        process.arguments = [storeURL.path, sql]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    /// Name, content and modification date of everything in the folder.
    func files() throws -> [String: [AnyHashable]] {
        var files: [String: [AnyHashable]] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            let path = folder.appendingPathComponent(name).path
            let date = try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date
            files[name] = [try Data(contentsOf: URL(filePath: path)), date]
        }
        return files
    }
}

/// Later than anything in the fixtures.
let importTime = Date(timeIntervalSince1970: 1_797_000_000.5)

extension CoreStore {
    func allTasks() throws -> [TaskItem] {
        let board = try taskBoard(topicID: nil, now: importTime)
        return try board.overdue + board.today + board.tomorrow + doneTasks(topicID: nil, limit: 500, now: importTime)
    }

    func allSessions() throws -> [SessionItem] {
        try sessions(SessionQuery(from: .distantPast, to: .distantFuture), limit: 500).sessions
    }

    /// The file of a pass with no other Mac, as the fixture's own pass had it.
    func firstPass(now: Date) async throws -> Data {
        let input = SyncInput(
            remoteFiles: [], radioIsStopped: true, deviceName: "Fixture Mac A", appVersion: "0.17.3")
        guard case .done(let file, _, _) = try await syncPass(input, now: now) else {
            Issue.record("the pass did not finish")
            return Data()
        }
        return file
    }

    func expectNothing(sourceLocation: SourceLocation = #_sourceLocation) throws {
        #expect(try importState() == .pending, sourceLocation: sourceLocation)
        #expect(try topics().isEmpty, sourceLocation: sourceLocation)
        #expect(try allSessions().isEmpty, sourceLocation: sourceLocation)
        #expect(try !syncHasBaseline(), sourceLocation: sourceLocation)
    }
}
