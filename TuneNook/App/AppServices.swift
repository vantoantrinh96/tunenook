import Foundation

/// Everything that runs once the app has its data, wired together.
@MainActor
final class AppServices {
    let settings: SettingsStore
    let tasks: TaskStore
    let progress: ProgressStore
    let engine: TimerEngine
    let radio: RadioPlayer
    let launchAtLogin = LaunchAtLogin()
    let hotKeys: HotKeyCenter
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

    init(
        store: CoreStore, defaults: UserDefaults, notifications: NotificationService, updater: UpdaterController
    ) {
        let localeObserver = CoreLocaleObserver(store: store)
        let wakeGuard = WakeGuard()
        wakeGuard.start()
        let settings = SettingsStore(store: store)
        let tasks = TaskStore(store: store)
        let progress = ProgressStore(store: store)
        let engine = TimerEngine(store: store, settings: settings)
        let radio = RadioPlayer(selectedID: settings.selectedStationID, onSelect: { [weak settings] in
            settings?.saveStation($0) ?? false
        })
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
        updater.follow(engine)
        let hotKeys = HotKeyCenter { [weak engine] in engine?.toggle() }
        let mcpTools = TuneNookTools(store: store, stations: RadioStation.bundled())
        let mcpServer = MCPServerController(tools: mcpTools)
        Task { await mcpServer.startIfEnabled() }

        let syncController = SyncController(
            store: store, defaults: defaults, radio: radio, notifications: notifications)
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

        self.settings = settings
        self.tasks = tasks
        self.progress = progress
        self.engine = engine
        self.radio = radio
        self.hotKeys = hotKeys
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
