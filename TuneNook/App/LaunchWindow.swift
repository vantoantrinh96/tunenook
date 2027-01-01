import AppKit
import SwiftUI

/// What there is to see until the app has its data: that it is being updated, or why it can't be.
struct LaunchView<App, Updater: LaunchUpdater>: View {
    let launch: AppLaunch<App, Updater>

    var body: some View {
        if let failure = launch.failure {
            ImportFailedView(
                failure: failure, canCheckForUpdates: launch.updater?.canCheckForUpdates == true,
                onCheckForUpdates: { launch.updater?.checkForUpdates() },
                onRetry: launch.retry, onQuit: { NSApp.terminate(nil) })
        } else if launch.isUpdating {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Updating your data…")
            }
            .padding(24)
            .frame(width: 420)
        }
    }
}

/// Shows `LaunchView` in a window of its own while the launch is not done. The app starts without any window
/// and SwiftUI can only open one from a view, so this one is AppKit's.
@MainActor
final class LaunchWindow<App, Updater: LaunchUpdater> {
    private let launch: AppLaunch<App, Updater>
    private var window: NSWindow?
    /// An update shorter than this shows nothing.
    private static var patience: Duration { .milliseconds(300) }

    init(launch: AppLaunch<App, Updater>) {
        self.launch = launch
        follow()
        Task { [weak self] in
            try? await Task.sleep(for: Self.patience)
            self?.update(showsUpdate: true)
        }
    }

    /// Opens the window, or brings it back in front.
    func show() {
        let window = window ?? makeWindow()
        self.window = window
        activateApp()
        window.orderFrontRegardless()
        window.makeKey()
    }

    private func follow() {
        withObservationTracking {
            _ = launch.isUpdating
        } onChange: { [weak self] in
            // The change is made only after this returns.
            Task { @MainActor in
                self?.follow()
                self?.update()
            }
        }
    }

    private func update(showsUpdate: Bool = false) {
        if launch.failure != nil || (showsUpdate && launch.isUpdating) {
            show()
        } else if launch.app != nil {
            window?.close()
            window = nil
        }
    }

    private func makeWindow() -> NSWindow {
        let content = NSHostingController(rootView: LaunchView(launch: launch))
        // The failure is taller than the update.
        content.sizingOptions = .preferredContentSize
        let window = NSWindow(contentViewController: content)
        window.title = "TuneNook"
        // Without it there would be no way back but the menu bar.
        window.styleMask = [.titled]
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }
}
