import AppKit
import SwiftUI

/// The menu bar item's menu. Everything else happens in the main window.
struct MenuBarMenu: View {
    @Environment(UpdaterController.self) private var updater
    @Environment(SyncController.self) private var sync
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open TuneNook") {
            activateApp()
            openWindow(id: WindowID.main)
            bringWindowForward(id: WindowID.main)
        }
        if sync.status.needsAttention {
            OpenSettingsButton(beforeOpening: {
                UserDefaults.standard.set(SettingsView.syncTab, forKey: SettingsView.tabKey)
            }) {
                Label("Sync needs attention…", systemImage: "exclamationmark.icloud")
            }
        }
        Divider()
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!updater.canCheckForUpdates)
        OpenSettingsButton { Text("Settings…") }
            .keyboardShortcut(",")
        Divider()
        Button("Quit TuneNook") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
