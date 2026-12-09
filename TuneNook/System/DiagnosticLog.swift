import Foundation
import os

/// What a diagnostic line is about.
enum LogCategory: String, Sendable {
    /// Which source plays, timer rules, media keys.
    case music
    /// The YouTube Music player and its hidden page.
    case youtube
    /// The radio.
    case radio
    /// YouTube Music sign-in and website data.
    case account
    /// Launch, sleep and wake, app switches, updates.
    case system
}

/// Writes playback and sign-in events to a text file the user can find and send, and to the
/// unified log. Never write cookie values or other secrets here.
///
/// The file is `~/Library/Containers/io.github.vantoantrinh96.tunenook/Data/Library/Logs/TuneNook/tunenook.log`.
/// It rolls over to `tunenook.1.log` past `maxFileSize`, so at most two files are kept.
final class DiagnosticLog: @unchecked Sendable {
    static let shared = DiagnosticLog(
        directory: URL.libraryDirectory.appendingPathComponent("Logs/TuneNook", isDirectory: true),
        // Tests run inside the app and share its container: keep them out of the user's log.
        writesFile: !TestHosting.isActive)

    static let fileName = "tunenook.log"
    static let previousFileName = "tunenook.1.log"
    static let maxFileSize = 2_000_000

    let directory: URL
    var fileURL: URL { directory.appendingPathComponent(Self.fileName) }

    private let writesFile: Bool
    private let maxFileSize: Int
    // Everything below is only touched on `queue`.
    private let queue = DispatchQueue(label: "io.github.vantoantrinh96.tunenook.diagnostic-log")
    private var handle: FileHandle?
    private var size = 0
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS Z"
        return formatter
    }()
    private var loggers: [LogCategory: Logger] = [:]

    init(directory: URL, writesFile: Bool = true, maxFileSize: Int = DiagnosticLog.maxFileSize) {
        self.directory = directory
        self.writesFile = writesFile
        self.maxFileSize = maxFileSize
    }

    /// Records one line. Returns at once; the write happens in the background.
    static func write(_ category: LogCategory, _ message: String) {
        shared.write(category, message)
    }

    func write(_ category: LogCategory, _ message: String, at date: Date = .now) {
        queue.async { [self] in
            logger(for: category).notice("\(message, privacy: .public)")
            guard writesFile else { return }
            append("\(formatter.string(from: date)) [\(category.rawValue)] \(message)\n")
        }
    }

    /// Waits for pending lines to reach the file, e.g. before the app quits.
    func flush() {
        queue.sync { try? handle?.synchronize() }
    }

    private func logger(for category: LogCategory) -> Logger {
        if let logger = loggers[category] { return logger }
        let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TuneNook", category: category.rawValue)
        loggers[category] = logger
        return logger
    }

    private func append(_ line: String) {
        let data = Data(line.utf8)
        if handle == nil { open() }
        if size + data.count > maxFileSize {
            rollOver()
        }
        guard let handle else { return }
        do {
            try handle.write(contentsOf: data)
            size += data.count
        } catch {
            try? handle.close()
            self.handle = nil
        }
    }

    private func open() {
        let manager = FileManager.default
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        if !manager.fileExists(atPath: fileURL.path) {
            manager.createFile(atPath: fileURL.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: fileURL)
        size = Int((try? handle?.seekToEnd()) ?? 0)
    }

    private func rollOver() {
        try? handle?.close()
        handle = nil
        let manager = FileManager.default
        let previous = directory.appendingPathComponent(Self.previousFileName)
        try? manager.removeItem(at: previous)
        try? manager.moveItem(at: fileURL, to: previous)
        open()
    }
}

extension PlayerState {
    /// A short, single-line description for the diagnostic log.
    var logDescription: String {
        var parts = [
            isPlaying ? "playing" : "paused",
            "t=\(Self.seconds(currentTime))/\(Self.seconds(duration))",
            "video=\(videoID ?? "-")",
        ]
        if !title.isEmpty { parts.append("title=\"\(title)\"") }
        if isAirPlaying { parts.append("airplay") }
        return parts.joined(separator: " ")
    }

    private static func seconds(_ value: Double) -> String {
        value.isFinite ? String(Int(value.rounded())) : "?"
    }
}

extension YTMItem {
    var logDescription: String {
        "video=\(videoID ?? "-") playlist=\(playlistID ?? "-") title=\"\(title)\""
    }
}
