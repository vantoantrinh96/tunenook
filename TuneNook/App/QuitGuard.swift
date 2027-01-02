import AppKit
import Carbon

/// Keeps a quit from losing a session that could not be saved without the user knowing.
@MainActor
final class QuitGuard: NSObject, NSApplicationDelegate {
    enum Answer {
        /// Saved after all, or the user would rather lose it.
        case quit
        case stay
    }

    /// How long a logout, restart or shutdown is held up for a session that can't be saved. Then it goes on,
    /// and the session is lost: there may be nobody at the Mac to ask.
    static let systemQuitLimit: Duration = .seconds(5)

    /// Nil as long as there is no timer.
    var engine: () -> TimerEngine? = { nil }
    private var isAsking = false

    /// Every way to quit ends up here: the menu, ⌘Q, the Dock, a logout and Sparkle's relaunch.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Also while the question is open: nothing here calls a logout off.
        if Self.isSystemQuit {
            Self.saveBeforeSystemQuit(engine())
            return .terminateNow
        }
        // A second quit while the question is open.
        guard !isAsking else { return .terminateCancel }
        isAsking = true
        defer { isAsking = false }
        return Self.mayQuit(engine(), ask: ask) ? .terminateNow : .terminateCancel
    }

    /// Tries to save the session held until `limit` has passed. Blocks the main actor meanwhile.
    static func saveBeforeSystemQuit(_ engine: TimerEngine?, limit: Duration = systemQuitLimit) {
        guard let engine else { return }
        let start = ContinuousClock.now
        while !engine.retrySaving() {
            guard ContinuousClock.now - start < limit else {
                DiagnosticLog.write(.system, "timer: the Mac logged out with a session that could not be saved")
                DiagnosticLog.shared.flush()
                return
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
    }

    /// Tries once more to save the session held, and asks only if that fails.
    static func mayQuit(_ engine: TimerEngine?, ask: (TimerEngine) -> Answer) -> Bool {
        guard let engine, !engine.retrySaving() else { return true }
        let answer = ask(engine)
        if answer == .quit, engine.isHoldingSession {
            DiagnosticLog.write(.system, "timer: the user quit with a session that could not be saved")
            DiagnosticLog.shared.flush()
        }
        return answer == .quit
    }

    /// Whether the question has settled itself, looked at every second.
    static func isSaved(_ engine: TimerEngine) -> Bool {
        // The engine's own ticks may not come through while the question is open.
        engine.tick()
        return !engine.isHoldingSession
    }

    private func ask(_ engine: TimerEngine) -> Answer {
        let alert = NSAlert()
        alert.messageText = "Your last session hasn't been saved yet. Quit anyway and lose it?"
        alert.informativeText = """
        \(engine.failure?.error.localizedDescription ?? "") TuneNook keeps trying as long as it is open.
        """
        alert.addButton(withTitle: "Keep TuneNook Open")
        let quit = alert.addButton(withTitle: "Quit")
        quit.hasDestructiveAction = true
        activateApp()

        var isSaved = false
        let timer = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard !isSaved else { return }
                isSaved = Self.isSaved(engine)
                if isSaved { NSApp.abortModal() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        let response = alert.runModal()
        alert.window.orderOut(nil)
        return isSaved || response == .alertSecondButtonReturn ? .quit : .stay
    }

    /// Whether macOS is logging out, restarting or shutting down: only then does the quit give a reason.
    private static var isSystemQuit: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
    }
}
