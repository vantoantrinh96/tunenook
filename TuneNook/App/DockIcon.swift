import AppKit
import SwiftUI

/// Shows TuneNook in the Dock and Cmd-Tab only while the main window is open, minimized included.
/// The app is an `LSUIElement`, so it starts without a Dock icon.
struct DockIconWhileOpen: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        private var observers: [NSObjectProtocol] = []
        private var visibility: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            visibility = nil
            guard let window else { return }
            show(true)
            // SwiftUI may keep a closed window and its views, so opening it again is noticed here.
            // Minimizing also hides the window, so only `willClose` takes the icon away.
            visibility = window.observe(\.isVisible, options: [.new]) { [weak self] _, change in
                guard change.newValue == true else { return }
                MainActor.assumeIsolated { self?.show(true) }
            }
            observers = [
                NotificationCenter.default.addObserver(
                    forName: NSWindow.willCloseNotification, object: window, queue: .main
                ) { [weak self] _ in MainActor.assumeIsolated { self?.show(false) } },
            ]
        }

        private func show(_ visible: Bool) {
            let policy: NSApplication.ActivationPolicy = visible ? .regular : .accessory
            guard NSApp.activationPolicy() != policy else { return }
            NSApp.setActivationPolicy(policy)
            if visible { activateApp() }
        }
    }
}
