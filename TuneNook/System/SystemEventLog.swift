import AppKit
import Foundation
import WebKit

/// Writes what happens around the music to the diagnostic log: launch details, sleep and wake,
/// screen lock, other apps coming forward and quitting. Playback logs read against these.
@MainActor
final class SystemEventLog {
    /// The version that last launched, so a launch after an update shows what it came from and
    /// whether settings survived the update.
    static let lastLaunchedVersionKey = "diagnostics.lastLaunchedVersion"

    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func start() {
        logLaunch()
        Task { await Self.logWebsiteData(when: "launch") }

        let workspace = NSWorkspace.shared.notificationCenter
        let names: [(Notification.Name, String)] = [
            (NSWorkspace.willSleepNotification, "Mac will sleep"),
            (NSWorkspace.didWakeNotification, "Mac woke"),
            (NSWorkspace.screensDidSleepNotification, "screens slept"),
            (NSWorkspace.screensDidWakeNotification, "screens woke"),
            (NSWorkspace.sessionDidResignActiveNotification, "user session inactive"),
            (NSWorkspace.sessionDidBecomeActiveNotification, "user session active"),
        ]
        for (name, text) in names {
            observe(workspace, name) { _ in DiagnosticLog.write(.system, text) }
        }
        observe(workspace, NSWorkspace.didActivateApplicationNotification) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            DiagnosticLog.write(.system, "app activated: \(app?.localizedName ?? "?") (\(app?.bundleIdentifier ?? "?"))")
        }
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { _ in
            DiagnosticLog.write(.system, "screen locked")
        }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { _ in
            DiagnosticLog.write(.system, "screen unlocked")
        }
        observe(NotificationCenter.default, NSApplication.willTerminateNotification) { _ in
            DiagnosticLog.write(.system, "TuneNook quitting")
            DiagnosticLog.shared.flush()
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ handler: @escaping @Sendable (Notification) -> Void) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main, using: handler)))
    }

    private func logLaunch() {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
        let previous = defaults.string(forKey: Self.lastLaunchedVersionKey)
        defaults.set(version, forKey: Self.lastLaunchedVersionKey)
        DiagnosticLog.write(.system, "---- TuneNook \(version) launched, macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        DiagnosticLog.write(.system, "previous launch: \(previous ?? "none recorded (first launch, or settings were lost)")")
        DiagnosticLog.write(.system, "app at \(Bundle.main.bundleURL.path), signed with \(Self.signature())")
        let library = URL.libraryDirectory
        let folders = ["WebKit", "Cookies", "HTTPStorages", "Caches/io.github.vantoantrinh96.tunenook/WebKit"]
            .map { "\($0): \(Self.folderSummary(library.appendingPathComponent($0)))" }
        DiagnosticLog.write(.system, "Library \(library.path): \(folders.joined(separator: "; "))")
    }

    /// Google/YouTube entries in WebKit's default store, with their data types.
    static func logWebsiteData(when: String) async {
        let store = WKWebsiteDataStore.default()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        let ours = records
            .filter { $0.displayName.lowercased().contains("google") || $0.displayName.lowercased().contains("youtube") }
            .sorted { $0.displayName < $1.displayName }
            .map { record in
                let types = record.dataTypes.map { $0.replacingOccurrences(of: "WKWebsiteDataType", with: "") }.sorted()
                return "\(record.displayName) [\(types.joined(separator: ","))]"
            }
        DiagnosticLog.write(.account, "website data at \(when): \(records.count) sites; Google/YouTube: \(ours.isEmpty ? "none" : ours.joined(separator: "; "))")
    }

    private static func folderSummary(_ url: URL) -> String {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return "missing" }
        var bytes = 0
        var files = 0
        if let items = manager.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
            for case let item as URL in items {
                let values = try? item.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard values?.isRegularFile == true else { continue }
                files += 1
                bytes += values?.fileSize ?? 0
            }
        }
        return "\(files) files, \(bytes / 1024) KB"
    }

    /// The code signature's identifier and cdhash prefix: an ad-hoc build gets a new one each
    /// time, which can matter for keychain and WebKit storage.
    private static func signature() -> String {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess, let code else {
            return "unknown"
        }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any]
        else { return "unknown" }
        let team = dict[kSecCodeInfoTeamIdentifier as String] as? String ?? "no team (ad-hoc)"
        let hash = (dict[kSecCodeInfoUnique as String] as? Data)?.prefix(6).map { String(format: "%02x", $0) }.joined() ?? "?"
        return "\(team), cdhash \(hash)…"
    }
}
