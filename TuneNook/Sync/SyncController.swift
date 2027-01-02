import AppKit
import Foundation
import Observation
import SystemConfiguration

/// What the other Macs are told of this one.
struct SyncIdentity: Equatable, Sendable {
    var deviceName: String
    var appVersion: String

    static var current: SyncIdentity {
        SyncIdentity(
            deviceName: SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac",
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
    }
}

/// Runs sync passes between this Mac and the shared folder: read the other
/// Macs' files, have the core merge them with the store, then publish this Mac's file.
@MainActor
@Observable
final class SyncController {
    enum Status: Equatable {
        case off, syncing, synced(Date), needsFolder, awaitingChoice([SettingDifference]), failed(String)
        /// No baseline yet and another Mac's file is still coming down from iCloud.
        case waitingForDownload
        /// The store was in use the whole time. The next pass tries again, so nobody is called for.
        case storeInUse

        /// Sync has stopped until the user acts.
        var needsAttention: Bool {
            switch self {
            case .needsFolder, .awaitingChoice, .failed: true
            default: false
            }
        }
    }

    private(set) var status: Status = .off {
        didSet {
            if let notice = attention.update(for: status) { app.notifyAttention(notice) }
        }
    }
    private(set) var folderDisplayPath: String?
    private(set) var devices: [RemoteDevice] = []
    private(set) var notes: [String] = []

    /// This Mac's name as other Macs see it.
    var deviceName: String { identity.deviceName }

    /// Stored so views observe it; persisted under `enabledKey`.
    private(set) var isEnabled: Bool

    static let enabledKey = "sync.enabled"
    /// What is in this Mac's file, so not the timer.
    private static let syncedAreas: Set<Area> = [.topics, .tasks, .sessions, .goals, .settings, .rewards]
    private static let timerInterval: TimeInterval = 120

    /// What a pass needs of the rest of the app.
    struct Host {
        var radioIsStopped: () -> Bool
        /// Called with a station chosen on another Mac, only while the radio is stopped.
        var setRadioStation: (String) -> Void
        /// Called with the title of the timer's task when it was deleted on another Mac.
        var notifyTaskDeleted: (String) -> Void = { _ in }
        /// Called when sync stops until the user acts.
        var notifyAttention: (SyncAttentionNotice) -> Void = { _ in }
    }

    @ObservationIgnored private let store: CoreStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let app: Host
    @ObservationIgnored private let identity: SyncIdentity
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var attention = SyncAttentionTracker()
    @ObservationIgnored private let schedules: Bool
    @ObservationIgnored private let debounceDelay: Duration

    @ObservationIgnored private var folderURL: URL?
    @ObservationIgnored private var passTask: Task<Void, Never>?
    @ObservationIgnored private var rerunRequested = false
    /// Set while the user chooses whose settings to keep. Nothing is kept from
    /// that pass: the choice is applied to what the store then has, so records
    /// made while the dialog is open survive.
    @ObservationIgnored private var awaitingFirstSyncChoice = false
    /// A station from another Mac that the store has and the radio has not, as it came on during the pass.
    @ObservationIgnored private var skippedStation: String?
    /// What only the core could tell of the files of the last pass, by their names.
    @ObservationIgnored private var coreNotes: [String: String] = [:]
    @ObservationIgnored private var changes: CoreStore.Observation?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var debounceTask: Task<Void, Never>?

    convenience init(
        store: CoreStore, defaults: UserDefaults, radio: RadioPlayer, notifications: NotificationService
    ) {
        self.init(
            store: store, defaults: defaults,
            app: Host(
                radioIsStopped: { radio.state == .stopped },
                setRadioStation: { radio.selectedStationID = $0 },
                notifyTaskDeleted: { [weak notifications] in
                    notifications?.notifyTaskDeletedElsewhere(taskTitle: $0)
                },
                notifyAttention: { [weak notifications] in
                    notifications?.notifySyncAttention(title: $0.title, body: $0.body)
                }))
    }

    /// - Parameter schedules: false keeps passes to explicit `syncNow()` calls (tests).
    /// - Parameter debounce: how long after a change a pass follows.
    init(
        store: CoreStore, defaults: UserDefaults, app: Host, identity: SyncIdentity = .current,
        now: @escaping () -> Date = Date.init, schedules: Bool = true, debounce: Duration = .seconds(3)
    ) {
        self.store = store
        self.defaults = defaults
        self.app = app
        self.identity = identity
        self.now = now
        self.schedules = schedules
        debounceDelay = debounce
        isEnabled = defaults.bool(forKey: Self.enabledKey)
    }

    // MARK: - Turning sync on and off

    func start() {
        // If the state can't be read now, each pass asks again.
        guard isEnabled, (try? store.importState()) != .pending else {
            status = .off
            return
        }
        do {
            setFolder(try SyncBookmark.resolve(from: defaults))
        } catch {
            status = .needsFolder
            return
        }
        startScheduling()
        Task { await syncNow() }
    }

    func enable(folder: URL) async {
        do {
            try SyncBookmark.save(folder, in: defaults)
        } catch {
            status = .failed(error.localizedDescription)
            return
        }
        setFolder(folder)
        awaitingFirstSyncChoice = false
        setEnabled(true)
        startScheduling()
        await syncNow()
    }

    func resolveFirstSync(useThisMac: Bool) async {
        guard awaitingFirstSyncChoice else { return }
        awaitingFirstSyncChoice = false
        await runPass(firstSyncChoice: useThisMac)
    }

    func cancelFirstSync() {
        awaitingFirstSyncChoice = false
        SyncBookmark.clear(in: defaults)
        setEnabled(false)
        stopScheduling()
        folderURL = nil
        folderDisplayPath = nil
        status = .off
    }

    func disable() {
        awaitingFirstSyncChoice = false
        setEnabled(false)
        stopScheduling()
        status = .off
    }

    private func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
    }

    func removeDevice(_ id: String) throws {
        guard let folder = try existingFolder() else { throw SyncFolderError.needsFolder }
        try folder.remove(deviceID: id)
        devices.removeAll { $0.deviceID == id }
    }

    // MARK: - Passes

    private var canRun: Bool { isEnabled && !awaitingFirstSyncChoice }

    /// Runs a pass now; one requested while another runs makes that one go again.
    func syncNow() async {
        guard canRun else { return }
        if let running = passTask {
            rerunRequested = true
            await running.value
            return
        }
        await runPass(firstSyncChoice: nil)
    }

    private func runPass(firstSyncChoice: Bool?) async {
        while let running = passTask { await running.value }
        let task = Task { [weak self] in
            guard let self else { return }
            var choice = firstSyncChoice
            repeat {
                rerunRequested = false
                await pass(firstSyncChoice: choice)
                choice = nil
            } while rerunRequested && canRun
            passTask = nil
        }
        passTask = task
        await task.value
    }

    /// `firstSyncChoice`: whose differing settings and goals to keep (true: this Mac's).
    private func pass(firstSyncChoice: Bool?) async {
        guard isEnabled else { return }
        status = .syncing
        let startURL = folderURL
        do {
            // While the data of the earlier version is still to be taken over, the store does not know what the
            // other Macs have of this one. The launch sees to it that nobody gets here before.
            let importState = try await Task.detached { [store] in
                try store.waiting { store throws(CoreStoreError) in try store.importState() }
            }.value
            guard isEnabled else { return }
            guard importState != .pending else {
                status = .off
                return
            }

            guard let folder = try existingFolder() else { throw SyncFolderError.needsFolder }
            let deviceID = store.deviceID
            let read = try await Task.detached { try folder.read(excluding: deviceID) }.value
            guard isCurrent(folder) else { return }
            // Now, as the store may fail. What the core said last of these files still holds until it is asked.
            let names = Set(read.files.map(\.name))
            show(read, coreNotes: coreNotes.filter { names.contains($0.key) })

            // Whole milliseconds, as every record keeps.
            let passNow = now().syncMillis
            let input = SyncInput(
                remoteFiles: read.files.map(\.data), isIncomplete: read.isIncomplete, keepsThisMac: firstSyncChoice,
                radioIsStopped: app.radioIsStopped(), deviceName: identity.deviceName,
                appVersion: identity.appVersion)
            let outcome = try await store.syncPass(input, now: passNow)
            // The store has taken all of a pass that is done, and tells these once. So they are followed even if
            // sync was turned off or got another folder meanwhile. The file is then not written, nor is anything
            // of the folder shown: the next pass has the file again, as a whole, and writes it where it belongs.
            if case .done(_, let effects, _) = outcome {
                if let station = skippedStation { tune(to: station) }
                effects.forEach(follow)
            }
            guard isCurrent(folder) else { return }
            switch outcome {
            case .waitingForDownload(let report):
                // Deciding the first sync without the other Mac's file would quietly pick
                // a side later; wait for iCloud and try again on the next pass.
                show(report, of: read)
                status = .waitingForDownload
            case .awaitingChoice(let differences, let report):
                show(report, of: read)
                awaitingFirstSyncChoice = true
                status = .awaitingChoice(differences.map(SettingDifference.init))
            case .done(let file, _, let report):
                show(report, of: read)
                // If it can't be written the next pass has it again.
                try await Task.detached { try folder.writeIfChanged(file, deviceID: deviceID) }.value
                guard isCurrent(folder) else { return }
                status = .synced(passNow)
            }
        } catch {
            // An error of a pass that was given up is nobody's concern.
            guard isEnabled, folderURL == startURL else { return }
            if case SyncFolderError.needsFolder = error {
                status = .needsFolder
            } else if case CoreStoreError.busy = error {
                status = .storeInUse
            } else {
                status = .failed(error.localizedDescription)
            }
        }
    }

    /// Whether a pass over `folder` still counts. If the user chose another one meanwhile, `enable` has asked
    /// for the pass over that, which follows.
    private func isCurrent(_ folder: SyncFolder) -> Bool { isEnabled && folderURL == folder.url }

    /// Takes over what a pass found in the folder. The core may not be able to read a file that looked well.
    private func show(_ report: SyncReport, of read: FolderRead) {
        var notes: [String: String] = [:]
        for index in report.unreadable {
            let name = read.files[index].name
            notes[name] = FolderRead.unreadableNote(name)
        }
        for file in report.newer {
            let name = read.files[file.index].name
            notes[name] = FolderRead.newerNote(name, deviceName: file.deviceName)
        }
        coreNotes = notes
        show(read, coreNotes: notes)
        devices = report.devices
    }

    private func show(_ read: FolderRead, coreNotes: [String: String]) {
        let notes = read.notes.merging(coreNotes) { $1 }.sorted { $0.key < $1.key }.map(\.value)
        if notes != self.notes { self.notes = notes }
    }

    private func follow(_ effect: SyncEffect) {
        switch effect {
        case .setRadioStation(let id): tune(to: id)
        case .runningTaskDeleted(let title): app.notifyTaskDeleted(title)
        }
    }

    /// Gives the radio a station the store already has. If it came on during the pass, a later one does it.
    private func tune(to id: String) {
        skippedStation = id
        guard app.radioIsStopped(), let settings = try? store.settings() else { return }
        skippedStation = nil
        // Or another station was picked since, and this one would undo that.
        if settings.selectedStationID == id { app.setRadioStation(id) }
    }

    // MARK: - Folder

    private func setFolder(_ url: URL) {
        folderURL = url
        folderDisplayPath = Self.displayPath(for: url)
    }

    /// The chosen folder, or nil once it is gone from disk: writing would
    /// otherwise recreate a folder the user deleted.
    private func existingFolder() throws -> SyncFolder? {
        guard let folderURL else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folderURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return SyncFolder(url: folderURL)
    }

    static func displayPath(for url: URL) -> String {
        let path = url.standardizedFileURL.path
        let cloudDocs = "/Library/Mobile Documents/com~apple~CloudDocs"
        if let range = path.range(of: cloudDocs) {
            let rest = path[range.upperBound...].split(separator: "/").map(String.init)
            return (["iCloud Drive"] + rest).joined(separator: " › ")
        }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    // MARK: - Scheduling

    private func startScheduling() {
        guard schedules, changes == nil else { return }
        let center = NotificationCenter.default
        changes = store.observe(Self.syncedAreas, ignoresPasses: true) { [weak self] in
            self?.scheduleDebouncedPass()
        }
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
            Self.onMain { self?.requestPass() }
        })
        workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
            Self.onMain { self?.requestPass() }
        })
        timer = Timer.scheduledTimer(withTimeInterval: Self.timerInterval, repeats: true) { [weak self] _ in
            Self.onMain { self?.requestPass() }
        }
    }

    /// Runs `body` right away when already on the main thread, otherwise hops there.
    private nonisolated static func onMain(_ body: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(body)
        } else {
            Task { @MainActor in body() }
        }
    }

    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []

    private func stopScheduling() {
        changes?.cancel()
        changes = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        workspaceObservers.removeAll()
        timer?.invalidate()
        timer = nil
        debounceTask?.cancel()
        debounceTask = nil
    }

    private func scheduleDebouncedPass() {
        guard canRun else { return }
        debounceTask?.cancel()
        debounceTask = Task { [weak self, debounceDelay] in
            try? await Task.sleep(for: debounceDelay)
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    private func requestPass() {
        guard canRun else { return }
        Task { await syncNow() }
    }
}

/// A user notification telling the user sync has stopped until they act.
struct SyncAttentionNotice: Equatable, Sendable {
    var title: String
    var body: String
}

/// Decides when to post a `SyncAttentionNotice`: once on entering a state that
/// needs the user, not again on every pass that ends there. A pass shows
/// `.syncing` on the way, which neither posts nor resets. Nor does a store in use.
struct SyncAttentionTracker {
    private enum Kind { case needsFolder, awaitingChoice, failed }
    private var current: Kind?

    mutating func update(for status: SyncController.Status) -> SyncAttentionNotice? {
        let kind: Kind?
        let notice: SyncAttentionNotice?
        switch status {
        case .syncing, .storeInUse:
            return nil
        case .needsFolder:
            kind = .needsFolder
            notice = SyncAttentionNotice(
                title: "Sync paused",
                body: "TuneNook can't open the sync folder. Open Settings → Sync to choose it again.")
        case .awaitingChoice:
            kind = .awaitingChoice
            notice = SyncAttentionNotice(
                title: "Choose which settings to keep",
                body: "Your settings differ from another Mac. Open Settings → Sync to choose.")
        case .failed(let message):
            kind = .failed
            notice = SyncAttentionNotice(title: "Sync failed", body: message)
        case .off, .synced, .waitingForDownload:
            kind = nil
            notice = nil
        }
        defer { current = kind }
        return kind == current ? nil : notice
    }
}
