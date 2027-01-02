import AppKit
import SwiftData
import SwiftUI

struct TuneNookApp: App {
    @NSApplicationDelegateAdaptor private var quitGuard: QuitGuard
    private let systemEventLog: SystemEventLog
    private let launchWindow: LaunchWindow<AppServices, UpdaterController>
    @State private var launch: AppLaunch<AppServices, UpdaterController>

    init() {
        let systemEventLog = SystemEventLog()
        systemEventLog.start()
        DiagnosticLog.write(.system, "core \(CoreInfo.version)")
        let place = AppPlace.live()
        let notifications = NotificationService()
        let launch = AppLaunch(
            place: place,
            openOldStore: { try ModelContainer(for: Topic.self, TodoTask.self, FocusSession.self) },
            makeUpdater: { UpdaterController(notifications: notifications) },
            build: { store, container, updater in
                AppServices(
                    store: store, container: container, defaults: place.defaults, baselineURL: place.baselineURL,
                    notifications: notifications, updater: updater)
            })
        launch.start()
        self.systemEventLog = systemEventLog
        launchWindow = LaunchWindow(launch: launch)
        _launch = State(initialValue: launch)
        quitGuard.engine = { launch.app?.engine }
    }

    var body: some Scene {
        MenuBarExtra {
            if let app = launch.app, let updater = launch.updater {
                MenuBarMenu()
                    .environment(app.engine)
                    .environment(updater)
                    .environment(app.syncController)
            } else {
                // Without the data there is little to do here.
                Button("Show TuneNook", action: launchWindow.show)
                if let updater = launch.updater {
                    Button("Check for Updates…") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                }
                Divider()
                Button("Quit TuneNook") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        } label: {
            if let app = launch.app {
                MenuBarLabel(engine: app.engine, settings: app.settings)
            } else {
                Image(systemName: MenuBarIcon.classic.symbol)
            }
        }
        .menuBarExtraStyle(.menu)

        Window("TuneNook", id: WindowID.main) {
            if let app = launch.app {
                MainView(navigation: app.navigation)
                    .background(DockIconWhileOpen())
                    .environment(app.navigation)
                    .environment(app.engine)
                    .environment(app.radio)
                    .environment(app.musicSources)
                    .environment(app.youTubeAccount)
                    .environment(app.youTubePlayer)
                    .environment(app.musicSearch)
                    .environment(app.tasks)
                    .environment(app.progress)
                    .environment(\.stopMusic, app.stopMusic)
            } else {
                // macOS may open the windows of the last time again.
                LaunchView(launch: launch)
            }
        }
        .defaultSize(width: 1000, height: 820)

        Settings {
            if let app = launch.app, let updater = launch.updater {
                SettingsView()
                    .environment(app.radio)
                    .environment(app.musicSources)
                    .environment(app.settings)
                    .environment(app.launchAtLogin)
                    .environment(app.hotKeys)
                    .environment(updater)
                    .environment(app.mcpServer)
                    .environment(app.syncController)
                    .environment(app.youTubeAccount)
            } else {
                LaunchView(launch: launch)
            }
        }

        Window("Sign in to YouTube Music", id: WindowID.youtubeSignIn) {
            if let app = launch.app {
                YouTubeSignInView()
                    .environment(app.youTubeAccount)
            } else {
                LaunchView(launch: launch)
            }
        }
        .windowResizability(.contentSize)
    }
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
