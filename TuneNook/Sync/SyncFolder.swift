import Foundation

struct RemoteDevice: Equatable, Sendable {
    var deviceID: String
    var deviceName: String
    var exportedAt: Date
    var isStale: Bool
}

/// The other Macs' files as they are on disk. What is in them is for the core to read.
struct FolderRead: Sendable {
    struct File: Equatable, Sendable {
        var name: String
        var data: Data
    }

    /// In the order of their names.
    var files: [File] = []
    /// User-facing notes about files that could not be used, by the file's name.
    var notes: [String: String] = [:]
    /// Another device's file is still downloading or could not be read yet, so
    /// `files` may be missing a Mac.
    var isIncomplete = false

    /// What the user is told of a file that can't be read, or not as a whole.
    static func unreadableNote(_ name: String) -> String { "Couldn't read \(name). It will be tried again." }

    /// What the user is told of a file that only a newer version reads.
    static func newerNote(_ name: String, deviceName: String?) -> String {
        "\(deviceName ?? name) uses a newer TuneNook. Update TuneNook on this Mac to sync with it."
    }
}

enum SyncFolderError: Error, Equatable { case needsFolder }

/// The user-chosen folder holding one `devices/<deviceID>.json` per Mac.
struct SyncFolder: Sendable {
    let url: URL
    var startDownload: @Sendable (URL) -> Void = { try? FileManager.default.startDownloadingUbiquitousItem(at: $0) }

    /// The newest format this version reads.
    private static let currentFormat = 1

    private var devicesURL: URL { url.appendingPathComponent("devices", isDirectory: true) }

    /// Just enough of a file to decide whether the rest can be read.
    private struct Header: Decodable {
        var formatVersion: Int
        var deviceName: String?
    }

    /// Leaves out this Mac's own file.
    func read(excluding deviceID: String) throws -> FolderRead {
        var result = FolderRead()

        let fm = FileManager.default
        guard fm.fileExists(atPath: devicesURL.path) else { return result }
        let names = try fm.contentsOfDirectory(atPath: devicesURL.path).sorted()

        for name in names {
            if name.hasPrefix("."), name.hasSuffix(".json.icloud") {
                // Placeholder: ask iCloud for the real file and pick it up next time.
                let real = String(name.dropFirst().dropLast(".icloud".count))
                startDownload(devicesURL.appendingPathComponent(real))
                if real != "\(deviceID).json" { result.isIncomplete = true }
                continue
            }
            guard name.hasSuffix(".json"), !name.hasPrefix("."), name != "\(deviceID).json" else { continue }

            let file = devicesURL.appendingPathComponent(name)
            guard let data = coordinatedRead(file), let header = try? Self.plainDecoder.decode(Header.self, from: data) else {
                result.notes[name] = FolderRead.unreadableNote(name)
                result.isIncomplete = true
                continue
            }
            if header.formatVersion > Self.currentFormat {
                result.notes[name] = FolderRead.newerNote(name, deviceName: header.deviceName)
                continue
            }
            result.files.append(FolderRead.File(name: name, data: data))
        }
        return result
    }

    /// Writes this Mac's file, unless it holds exactly these bytes already, and never recreates a folder
    /// removed since the pass began.
    func writeIfChanged(_ data: Data, deviceID: String) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw SyncFolderError.needsFolder }
        let file = devicesURL.appendingPathComponent("\(deviceID).json")
        if let existing = try? Data(contentsOf: file), existing == data { return }
        try write(data, deviceID: deviceID)
    }

    func write(_ data: Data, deviceID: String) throws {
        try FileManager.default.createDirectory(at: devicesURL, withIntermediateDirectories: true)
        let file = devicesURL.appendingPathComponent("\(deviceID).json")
        try coordinatedWrite(file) { target in
            // `.atomic` writes a temp file beside the target, then renames it into place.
            try data.write(to: target, options: .atomic)
        }
    }

    func remove(deviceID: String) throws {
        let file = devicesURL.appendingPathComponent("\(deviceID).json")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try coordinatedWrite(file, options: .forDeleting) { target in
            try FileManager.default.removeItem(at: target)
        }
    }

    // MARK: Coordination

    private static let plainDecoder = JSONDecoder()

    private func coordinatedRead(_ file: URL) -> Data? {
        var coordError: NSError?
        var data: Data?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: file, options: [], error: &coordError) { readURL in
            data = try? Data(contentsOf: readURL)
        }
        return coordError == nil ? data : nil
    }

    private func coordinatedWrite(_ file: URL, options: NSFileCoordinator.WritingOptions = [],
                                  _ body: (URL) throws -> Void) throws {
        var coordError: NSError?
        var bodyError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: file, options: options, error: &coordError) { target in
            do { try body(target) } catch { bodyError = error }
        }
        if let coordError { throw coordError }
        if let bodyError { throw bodyError }
    }
}

/// Persists the chosen folder as an app-scoped security-scoped bookmark.
enum SyncBookmark {
    static let key = "sync.folderBookmark"

    static func save(_ url: URL, in defaults: UserDefaults) throws {
        let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        defaults.set(data, forKey: key)
    }

    /// Resolves the bookmark and starts security-scoped access (kept open for the app's lifetime).
    static func resolve(from defaults: UserDefaults) throws -> URL {
        guard let data = defaults.data(forKey: key) else { throw SyncFolderError.needsFolder }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope,
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else {
            throw SyncFolderError.needsFolder
        }
        guard url.startAccessingSecurityScopedResource() else { throw SyncFolderError.needsFolder }
        if stale {
            if let fresh = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
                defaults.set(fresh, forKey: key)
            }
        }
        return url
    }

    static func clear(in defaults: UserDefaults) {
        defaults.removeObject(forKey: key)
    }
}
