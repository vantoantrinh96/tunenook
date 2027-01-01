import Foundation
import SwiftData

/// Everything that runs once the app has its data, wired together.
@MainActor
final class AppServices {
    /// Still behind the task views, the MCP tools and sync, until Task 16.
    let container: ModelContainer
    let settings: SettingsStore
    let progress: ProgressStore
    let engine: TimerEngine
    let radio: RadioPlayer
    let launchAtLogin = LaunchAtLogin()
    let hotKeys: HotKeyCenter
    let updater: UpdaterController
    let mcpServer: MCPServerController
    let syncController: SyncController
    let youTubeAccount: YouTubeAccount
    let musicSources: MusicSources
    let youTubePlayer: YouTubeMusicPlayer
    let musicSearch: MusicSearchModel
    let stopMusic: StopMusicAction
    let navigation = WindowNavigation()

    private let localeObserver: CoreLocaleObserver
    private let notifications: NotificationService
    private let coordinator: SessionCoordinator
    private let awayMonitor: AwayMonitor
    private let nowPlaying: NowPlayingController
    private let wakeGuard: WakeGuard

    init(store: CoreStore, container: ModelContainer, defaults: UserDefaults, baselineURL: URL) {
        let localeObserver = CoreLocaleObserver(store: store)
        // For rows from before 0.9, which the task views and sync still show and read.
        _ = try? SyncIDBackfill.run(in: container.mainContext)
        let wakeGuard = WakeGuard()
        wakeGuard.start()
        let settings = SettingsStore(store: store)
        let progress = ProgressStore(store: store)
        let engine = TimerEngine(store: store, settings: settings)
        engine.latestTitle = { [context = container.mainContext] id in
            try? context.fetch(FetchDescriptor<TodoTask>(predicate: #Predicate { $0.syncID == id })).first?.title
        }
        let radio = RadioPlayer(selectedID: settings.selectedStationID, onSelect: { [weak settings] id in
            do {
                try settings?.set(.selectedStationID, to: id)
            } catch {
                DiagnosticLog.write(.system, "store: could not save the station: \(error)")
            }
        })
        let notifications = NotificationService()
        // Only for the MCP tools and sync, until Tasks 14 and 15: they still read and write the old defaults.
        let goalStore = GoalStore(defaults: defaults)
        let rewards = RewardStore(defaults: defaults)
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
        let director = MusicDirector(
            radio: radio, youtube: youTubePlayer, rules: { [weak settings] in settings?.musicRules ?? MusicRules() })
        directorBox.director = director
        radio.userVolume = musicSources.volume
        youTubePlayer.userVolume = musicSources.volume
        musicSources.onVolumeChange = { [weak radio, weak youTubePlayer] in
            radio?.userVolume = $0
            youTubePlayer?.userVolume = $0
        }
        let celebrations = CelebrationCenter()
        let coordinator = SessionCoordinator(
            engine: engine,
            notifications: notifications,
            celebrate: { [weak settings] in celebrations.celebrate($0, level: settings?.celebrationLevel ?? .off) },
            music: director
        )
        coordinator.attach()

        let awayMonitor = AwayMonitor(
            engine: engine, notifications: notifications,
            policy: { [weak settings] in settings?.awayPolicy ?? AwayPolicy() })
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
            defaults: defaults,
            goalStore: goalStore,
            stations: RadioStation.bundled(),
            isBusy: { [weak engine] task in engine?.isTaskLocked == true && engine?.currentTaskID == task.syncID },
            deselect: { [weak engine] task in if engine?.currentTaskID == task.syncID { engine?.setCurrentTask(nil) } }
        )
        let mcpServer = MCPServerController(tools: mcpTools)
        Task { await mcpServer.startIfEnabled() }

        // Without the radio: sync still reads the picked station from the old defaults, where the radio no
        // longer saves it. Given the radio, it would take the old station for a change made here. Task 15.
        let syncController = SyncController(
            context: container.mainContext, defaults: defaults, goalStore: goalStore, rewards: rewards,
            engine: engine, radio: nil, notifications: notifications, baselineURL: baselineURL)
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
        self.settings = settings
        self.progress = progress
        self.engine = engine
        self.radio = radio
        self.hotKeys = hotKeys
        self.updater = updater
        self.mcpServer = mcpServer
        self.syncController = syncController
        self.youTubeAccount = youTubeAccount
        self.musicSources = musicSources
        self.youTubePlayer = youTubePlayer
        self.musicSearch = musicSearch
        self.stopMusic = StopMusicAction { [weak director, weak musicSources] in
            director?.stopMusic()
            musicSources?.endSession()
        }
        self.localeObserver = localeObserver
        self.notifications = notifications
        self.coordinator = coordinator
        self.awayMonitor = awayMonitor
        self.nowPlaying = nowPlaying
        self.wakeGuard = wakeGuard
    }
}

@MainActor
private final class DirectorBox {
    var director: MusicDirector?
}
