import AppKit
import SwiftData
import SwiftUI

struct TuneNookApp: App {
    private let container: ModelContainer
    private let notifications: NotificationService
    private let coordinator: SessionCoordinator
    private let stopMusic: StopMusicAction
    private let awayMonitor: AwayMonitor
    private let nowPlaying: NowPlayingController
    private let systemEventLog: SystemEventLog
    private let wakeGuard: WakeGuard
    @State private var engine: TimerEngine
    @State private var radio: RadioPlayer
    @State private var goalStore: GoalStore
    @State private var rewards: RewardStore
    @State private var launchAtLogin = LaunchAtLogin()
    @State private var hotKeys: HotKeyCenter
    @State private var updater: UpdaterController
    @State private var mcpServer: MCPServerController
    @State private var syncController: SyncController
    @State private var youTubeAccount: YouTubeAccount
    @State private var musicSources: MusicSources
    @State private var youTubePlayer: YouTubeMusicPlayer
    @State private var musicSearch: MusicSearchModel
    @State private var navigation = WindowNavigation()

    init() {
        let container: ModelContainer
        do {
            container = try ModelContainer(for: Topic.self, TodoTask.self, FocusSession.self)
        } catch {
            fatalError("Could not open the TuneNook store: \(error)")
        }
        try? SyncIDBackfill.run(in: container.mainContext)
        let systemEventLog = SystemEventLog()
        systemEventLog.start()
        DiagnosticLog.write(.system, "core \(CoreInfo.version)")
        let wakeGuard = WakeGuard()
        wakeGuard.start()
        let engine = TimerEngine()
        let radio = RadioPlayer()
        let notifications = NotificationService()
        let goalStore = GoalStore()
        let rewards = RewardStore()
        let youTubePlayer = YouTubeMusicPlayer()
        youTubePlayer.systemPlayBlockReason = { [weak wakeGuard] in wakeGuard?.playBlockReason }
        // The director doesn't exist yet, so the closure reaches it through a box.
        let directorBox = DirectorBox()
        let musicSources = MusicSources(
            stopRadio: { [weak radio] in radio?.stop() },
            pauseYouTube: { [weak youTubePlayer] in youTubePlayer?.pause() },
            onWillPlay: { directorBox.director?.sourceWillPlay($0) })
        radio.onWillPlay = { [weak musicSources] in musicSources?.willPlay(.radio) }
        youTubePlayer.onWillPlay = { [weak musicSources] in musicSources?.willPlay(.youtube) }
        let director = MusicDirector(radio: radio, youtube: youTubePlayer)
        directorBox.director = director
        radio.userVolume = musicSources.volume
        youTubePlayer.userVolume = musicSources.volume
        musicSources.onVolumeChange = { [weak radio, weak youTubePlayer] in
            radio?.userVolume = $0
            youTubePlayer?.userVolume = $0
        }
        let coordinator = SessionCoordinator(
            context: container.mainContext,
            engine: engine,
            goalStore: goalStore,
            rewards: rewards,
            notifications: notifications,
            celebrations: CelebrationCenter(),
            music: director
        )
        coordinator.attach()

        let awayMonitor = AwayMonitor(engine: engine, notifications: notifications)
        awayMonitor.start()
        notifications.onResumeRequested = { [weak engine] in engine?.resume() }
        let nowPlaying = NowPlayingController(
            radio: radio, youtube: youTubePlayer, sources: musicSources,
            playBlockReason: { [weak wakeGuard] in wakeGuard?.playBlockReason })
        nowPlaying.start()
        let updater = UpdaterController(engine: engine, notifications: notifications)
        let hotKeys = HotKeyCenter { [weak engine] in engine?.toggle() }
        let mcpTools = TuneNookTools(
            context: container.mainContext,
            defaults: .standard,
            goalStore: goalStore,
            stations: RadioStation.bundled(),
            isBusy: { [weak engine] task in engine?.isTaskLocked == true && engine?.currentTask == task },
            deselect: { [weak engine] task in if engine?.currentTask == task { engine?.currentTask = nil } }
        )
        let mcpServer = MCPServerController(tools: mcpTools)
        Task { await mcpServer.startIfEnabled() }

        let baselineURL = URL.applicationSupportDirectory
            .appendingPathComponent("TuneNook", isDirectory: true)
            .appendingPathComponent("sync-baseline.json")
        let syncController = SyncController(
            context: container.mainContext, defaults: .standard, goalStore: goalStore, rewards: rewards,
            engine: engine, radio: radio, notifications: notifications, baselineURL: baselineURL)
        syncController.start()

        let youTubeAccount = YouTubeAccount(
            client: InnerTubeClient(cookies: InnerTubeClient.live),
            cookies: InnerTubeClient.live,
            clearWebsiteData: YouTubeAccount.clearLiveWebsiteData)
        let musicSearch = MusicSearchModel(
            search: { [client = youTubeAccount.client] query, filter throws(InnerTubeError) in
                try await client.search(query, filter: filter)
            },
            onError: { [weak youTubeAccount] in youTubeAccount?.report($0) })
        youTubeAccount.onSignedOut = { [weak youTubePlayer, weak musicSources, weak musicSearch] in
            youTubePlayer?.stop()
            musicSources?.resetToRadio()
            musicSearch?.clear()
        }
        youTubeAccount.onSignedIn = { [weak musicSearch] in
            Task { await musicSearch?.loadSuggestions() }
        }
        Task {
            await youTubeAccount.refresh()
            if youTubeAccount.isSignedIn { await musicSearch.loadSuggestions() }
        }

        notifications.requestAuthorization()
        engine.startTicking()

        self.container = container
        self.notifications = notifications
        self.coordinator = coordinator
        self.stopMusic = StopMusicAction { [weak director, weak musicSources] in
            director?.stopMusic()
            musicSources?.endSession()
        }
        self.awayMonitor = awayMonitor
        self.nowPlaying = nowPlaying
        self.systemEventLog = systemEventLog
        self.wakeGuard = wakeGuard
        _hotKeys = State(initialValue: hotKeys)
        _updater = State(initialValue: updater)
        _mcpServer = State(initialValue: mcpServer)
        _syncController = State(initialValue: syncController)
        _youTubeAccount = State(initialValue: youTubeAccount)
        _engine = State(initialValue: engine)
        _musicSources = State(initialValue: musicSources)
        _youTubePlayer = State(initialValue: youTubePlayer)
        _musicSearch = State(initialValue: musicSearch)
        _radio = State(initialValue: radio)
        _goalStore = State(initialValue: goalStore)
        _rewards = State(initialValue: rewards)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarMenu()
                .environment(updater)
                .environment(syncController)
        } label: {
            MenuBarLabel(engine: engine, rewards: rewards)
        }
        .menuBarExtraStyle(.menu)

        Window("TuneNook", id: WindowID.main) {
            MainView(navigation: navigation)
                .background(DockIconWhileOpen())
                .environment(navigation)
                .environment(engine)
                .environment(radio)
                .environment(musicSources)
                .environment(youTubeAccount)
                .environment(youTubePlayer)
                .environment(musicSearch)
                .environment(goalStore)
                .environment(rewards)
                .environment(\.stopMusic, stopMusic)
                .modelContainer(container)
        }
        .defaultSize(width: 1000, height: 820)

        Settings {
            SettingsView()
                .environment(radio)
                .environment(musicSources)
                .environment(goalStore)
                .environment(rewards)
                .environment(launchAtLogin)
                .environment(hotKeys)
                .environment(updater)
                .environment(mcpServer)
                .environment(syncController)
                .environment(youTubeAccount)
                .modelContainer(container)
        }

        Window("Sign in to YouTube Music", id: WindowID.youtubeSignIn) {
            YouTubeSignInView()
                .environment(youTubeAccount)
        }
        .windowResizability(.contentSize)
    }
}

@MainActor
private final class DirectorBox {
    var director: MusicDirector?
}

enum WindowID {
    static let main = "main"
    /// The name SwiftUI gives its own Settings window.
    static let settings = "com_apple_SwiftUI_Settings_window"
    static let youtubeSignIn = "youtube-sign-in"
}

/// Asks macOS to make TuneNook the active app. It may refuse while another app is in use, so a window
/// opened from the menu bar also needs `bringWindowForward`.
@MainActor
func activateApp() {
    NSApp.activate()
}

/// Puts a window above other apps' windows and makes it key, once SwiftUI has opened it.
@MainActor
func bringWindowForward(id: String) {
    // The window exists only after this run-loop turn.
    Task { @MainActor in
        guard let window = NSApp.windows.first(where: { isWindow($0.identifier?.rawValue, for: id) }) else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderFrontRegardless()
        window.makeKey()
        activateApp()
    }
}

/// SwiftUI names a window after its scene's ID, on some versions with a suffix like `-AppWindow-1`.
func isWindow(_ identifier: String?, for id: String) -> Bool {
    guard let identifier else { return false }
    return identifier == id || identifier.hasPrefix(id + "-AppWindow")
}
