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
            bringWindowForward(id: WindowID.settings)
        } label: {
            label()
        }
    }
}
