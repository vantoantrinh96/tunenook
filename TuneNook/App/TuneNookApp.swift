import AppKit
import SwiftData
import SwiftUI

struct TuneNookApp: App {
    private let systemEventLog: SystemEventLog
    private let launchWindow: LaunchWindow<AppServices>
    @State private var launch: AppLaunch<AppServices>

    init() {
        let systemEventLog = SystemEventLog()
        systemEventLog.start()
        DiagnosticLog.write(.system, "core \(CoreInfo.version)")
        let place = AppPlace.live()
        let launch = AppLaunch(
            place: place,
            openOldStore: { try ModelContainer(for: Topic.self, TodoTask.self, FocusSession.self) },
            build: { store, container in
                AppServices(
                    store: store, container: container, defaults: place.defaults, baselineURL: place.baselineURL)
            })
        launch.start()
        self.systemEventLog = systemEventLog
        launchWindow = LaunchWindow(launch: launch)
        _launch = State(initialValue: launch)
    }

    var body: some Scene {
        MenuBarExtra {
            if let app = launch.app {
                MenuBarMenu()
                    .environment(app.updater)
                    .environment(app.syncController)
            } else {
                // Without the data there is nothing to do here but to get back to the window.
                Button("Show TuneNook", action: launchWindow.show)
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
                    .environment(app.progress)
                    .environment(\.stopMusic, app.stopMusic)
                    .modelContainer(app.container)
            } else {
                // macOS may open the windows of the last time again.
                LaunchView(launch: launch)
            }
        }
        .defaultSize(width: 1000, height: 820)

        Settings {
            if let app = launch.app {
                SettingsView()
                    .environment(app.radio)
                    .environment(app.musicSources)
                    .environment(app.settings)
                    .environment(app.launchAtLogin)
                    .environment(app.hotKeys)
                    .environment(app.updater)
                    .environment(app.mcpServer)
                    .environment(app.syncController)
                    .environment(app.youTubeAccount)
                    .modelContainer(app.container)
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
