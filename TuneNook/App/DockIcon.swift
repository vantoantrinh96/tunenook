import AppKit
import SwiftUI

/// Shows TuneNook in the Dock and Cmd-Tab only while the main window is open, minimized included.
/// The app is an `LSUIElement`, so it starts without a Dock icon.
struct DockIconWhileOpen: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            show(true)
            // SwiftUI may keep a closed window and its views, so opening it again is noticed here.
            observers = [
                NotificationCenter.default.addObserver(
                    forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
                ) { [weak self] _ in MainActor.assumeIsolated { self?.show(true) } },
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
