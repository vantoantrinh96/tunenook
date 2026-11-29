import AppKit
import SwiftUI

/// macOS 27.2.1 opens the `.window` MenuBarExtra taller than its content (429pt for 386pt)
/// and centres the content, leaving a gap above and below it. This pins the window's height
/// to the content's, keeping the top edge under the menu bar. Where the system already sizes
/// it right, nothing changes.
enum MenuBarWindowFit {
    /// The frame that makes the content area `fittingHeight` tall with the top edge kept, or nil
    /// when it already fits (within half a point) or the content hasn't been measured yet.
    static func frame(for frame: NSRect, contentHeight: CGFloat, fittingHeight: CGFloat) -> NSRect? {
        guard fittingHeight > 0, abs(contentHeight - fittingHeight) > 0.5 else { return nil }
        let delta = contentHeight - fittingHeight
        return NSRect(x: frame.minX, y: frame.minY + delta, width: frame.width, height: frame.height - delta)
    }
}

extension View {
    /// Keeps the hosting MenuBarExtra window exactly as tall as this view.
    func fitsMenuBarWindow() -> some View {
        modifier(FitMenuBarWindow())
    }
}

private struct FitMenuBarWindow: ViewModifier {
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .background(WindowFitter(height: height))
    }
}

private struct WindowFitter: NSViewRepresentable {
    let height: CGFloat

    func makeNSView(context: Context) -> FitterView { FitterView() }

    func updateNSView(_ view: FitterView, context: Context) {
        view.height = height
        view.fit()
    }
}

private final class FitterView: NSView {
    var height: CGFloat = 0

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: window)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        // The system may resize the window again when it is shown; fit it back.
        // Selector observers are dropped automatically when this view goes away.
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidResize), name: NSWindow.didResizeNotification, object: window)
        fit()
    }

    @objc private func windowDidResize(_ notification: Notification) {
        fit()
    }

    func fit() {
        guard let window else { return }
        let content = window.contentRect(forFrameRect: window.frame)
        guard let target = MenuBarWindowFit.frame(for: window.frame, contentHeight: content.height, fittingHeight: height)
        else { return }
        window.setFrame(target, display: true)
    }
}
