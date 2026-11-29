import AppKit
import SwiftUI

/// Opens Settings in front of other apps.
///
/// `SettingsLink` with a `simultaneousGesture` to activate the app didn't work: the link takes the
/// click, so the tap gesture often never fires and Settings opened behind the frontmost app. This
/// runs everything from one button action instead, like "Open TuneNook" does.
struct OpenSettingsButton<Label: View>: View {
    /// Runs before Settings opens, e.g. to pick the tab to show.
    var beforeOpening: () -> Void = {}
    @ViewBuilder let label: () -> Label

    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button {
            beforeOpening()
            activateApp()
            openSettings()
            // The window exists only after this run-loop turn; then put it above other apps.
            Task { @MainActor in bringSettingsWindowForward() }
        } label: {
            label()
        }
    }
}

/// SwiftUI's Settings window, ordered above other apps' windows and made key.
@MainActor
private func bringSettingsWindowForward() {
    guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "com_apple_SwiftUI_Settings_window" })
    else { return }
    window.orderFrontRegardless()
    window.makeKey()
}
