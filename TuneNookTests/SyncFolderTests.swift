import Testing
import Foundation
@testable import TuneNook

@Suite struct SyncFolderTests {
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var _urls: [URL] = []
        func add(_ u: URL) { lock.lock(); _urls.append(u); lock.unlock() }
        var urls: [URL] { lock.lock(); defer { lock.unlock() }; return _urls }
    }

    private func makeDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SyncFolderTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func snap(_ id: String, name: String? = nil, exportedAt: Date = Date()) -> DeviceSnapshot {
        var s = DeviceSnapshot.empty(deviceID: id, deviceName: name ?? "Mac \(id)")
        s.exportedAt = exportedAt
        return s
    }

    private func write(_ snapshot: DeviceSnapshot, to folder: SyncFolder) throws {
        try folder.write(snapshot.encoded(), deviceID: snapshot.deviceID)
    }

    private func devicesDir(_ root: URL) -> URL { root.appendingPathComponent("devices") }

    @Test func writesAndReadsBack() throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let folder = SyncFolder(url: dir)
        try write(snap("A"), to: folder); try write(snap("B"), to: folder)
        let result = try folder.read(excluding: "A")
        #expect(result.files.map(\.name) == ["B.json"])
        #expect(try result.files.map { try DeviceSnapshot.decode($0.data).deviceID } == ["B"])
        #expect(result.notes.isEmpty)
    }

    /// Whether a Mac is heard of no more is up to the core.
    @Test func staleDeviceIsListedButNotMerged() async throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let folder = SyncFolder(url: dir)
        var old = snap("B", exportedAt: now.addingTimeInterval(-91 * 86_400))
        old.unlockedIcons = ["crown"]
        try write(old, to: folder)
        let store = try TemporaryStore(now: now)
        let input = SyncInput(
            remoteFiles: try folder.read(excluding: "A").files.map(\.data), radioIsStopped: true, deviceName: "A",
            appVersion: "1")
        guard case .done(_, _, let report) = try await store.store.syncPass(input, now: now) else {
            Issue.record("the pass did not finish")
            return
        }
        #expect(report.devices.map(\.isStale) == [true])
        #expect(try !store.store.rewardState().unlockedIDs.contains("crown"))
    }

    /// Names that are not those of a Mac's file, and files with nothing in them yet.
    @Test func otherFilesAreLeftAlone() throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let folder = SyncFolder(url: dir)
        try write(snap("B"), to: folder)
        for name in [".DS_Store", ".C.json", "notes.txt", "B.json.tmp", "B 2.JSON"] {
            try Data("x".utf8).write(to: devicesDir(dir).appendingPathComponent(name))
        }
        var result = try folder.read(excluding: "A")
        #expect(result.files.map(\.name) == ["B.json"])
        #expect(result.notes.isEmpty && !result.isIncomplete)

        try Data().write(to: devicesDir(dir).appendingPathComponent("C.json"))
        try FileManager.default.createDirectory(
            at: devicesDir(dir).appendingPathComponent("D.json"), withIntermediateDirectories: true)
        result = try folder.read(excluding: "A")
        #expect(result.files.map(\.name) == ["B.json"])
        #expect(result.notes.keys.sorted() == ["C.json", "D.json"])
        #expect(result.isIncomplete)
    }

    @Test func theOwnFileIsLeftOut() throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let folder = SyncFolder(url: dir)
        try write(snap("A"), to: folder); try write(snap("B"), to: folder)
        try Data("{".utf8).write(to: devicesDir(dir).appendingPathComponent("A.json"))
        let result = try folder.read(excluding: "A")
        #expect(result.files.map(\.name) == ["B.json"])
        #expect(result.notes.isEmpty && !result.isIncomplete)
    }

    @Test func truncatedFileIsSkipped() throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let folder = SyncFolder(url: dir)
        try write(snap("B"), to: folder)
        let file = devicesDir(dir).appendingPathComponent("B.json")
        let data = try Data(contentsOf: file)
        try data.prefix(data.count / 2).write(to: file)
        let result = try folder.read(excluding: "A")
        #expect(result.files.isEmpty)
        #expect(result.notes == ["B.json": "Couldn't read B.json. It will be tried again."])
        #expect(result.isIncomplete)
    }

    @Test func newerFormatIsSkippedWithNote() throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let folder = SyncFolder(url: dir)
        var s = snap("B", name: "Studio Mac"); s.formatVersion = 2
        try write(s, to: folder)
        let result = try folder.read(excluding: "A")
        #expect(result.files.isEmpty)
        #expect(result.notes == ["B.json": "Studio Mac uses a newer TuneNook. Update TuneNook on this Mac to sync with it."])
    }

    @Test func placeholderRequestsDownload() throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: devicesDir(dir), withIntermediateDirectories: true)
        try Data().write(to: devicesDir(dir).appendingPathComponent(".B.json.icloud"))
        let calls = Calls()
        var folder = SyncFolder(url: dir)
        folder.startDownload = { calls.add($0) }
        let result = try folder.read(excluding: "A")
        #expect(result.files.isEmpty)
        #expect(result.notes.isEmpty)
        #expect(result.isIncomplete)
        #expect(calls.urls.map(\.lastPathComponent) == ["B.json"])
    }

    @Test func ownPlaceholderIsNotIncomplete() throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: devicesDir(dir), withIntermediateDirectories: true)
        try Data().write(to: devicesDir(dir).appendingPathComponent(".A.json.icloud"))
        var folder = SyncFolder(url: dir)
        folder.startDownload = { _ in }
        #expect(!(try folder.read(excluding: "A")).isIncomplete)
    }

    @Test func readableFolderIsComplete() throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let folder = SyncFolder(url: dir)
        try write(snap("B"), to: folder)
        #expect(!(try folder.read(excluding: "A")).isIncomplete)
    }

    @Test func iCloudPathGetsNoAccountNote() throws {
        let dir = try makeDir().appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/TuneNook")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(try SyncFolder(url: dir).read(excluding: "A").notes.isEmpty)
    }

    @Test func removeDeletesOnlyThatFile() throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let folder = SyncFolder(url: dir)
        try write(snap("A"), to: folder); try write(snap("B"), to: folder)
        try folder.remove(deviceID: "A")
        let names = try FileManager.default.contentsOfDirectory(atPath: devicesDir(dir).path)
        #expect(names == ["B.json"])
    }

    @Test func missingDevicesFolderReadsEmpty() throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let result = try SyncFolder(url: dir).read(excluding: "A")
        #expect(result.files.isEmpty)
        #expect(result.notes.isEmpty)
    }

    @Test func writeIsAtomic() throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let folder = SyncFolder(url: dir)
        try write(snap("A"), to: folder); try write(snap("A"), to: folder)
        let names = try FileManager.default.contentsOfDirectory(atPath: devicesDir(dir).path)
        #expect(names == ["A.json"])
    }

    @Test func bookmarkRoundTripsAndClears() throws {
        let dir = try makeDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let defaults = TestDefaults.make()
        #expect(throws: SyncFolderError.needsFolder) { try SyncBookmark.resolve(from: defaults) }
        try SyncBookmark.save(dir, in: defaults)
        let url = try SyncBookmark.resolve(from: defaults)
        #expect(url.resolvingSymlinksInPath().path == dir.resolvingSymlinksInPath().path)
        SyncBookmark.clear(in: defaults)
        #expect(throws: SyncFolderError.needsFolder) { try SyncBookmark.resolve(from: defaults) }
    }
}
