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

    /// How long a logout, restart or shutdown waits for an answer. Then TuneNook stays open, which calls it
    /// off: the session is only ever lost if the user says so.
    static let systemQuitLimit: TimeInterval = 30

    /// Nil as long as there is no timer.
    var engine: () -> TimerEngine? = { nil }
    private var isAsking = false

    /// Every way to quit ends up here: the menu, ⌘Q, the Dock, a logout and Sparkle's relaunch.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A second quit while the question is open.
        guard !isAsking else { return .terminateCancel }
        isAsking = true
        defer { isAsking = false }
        return Self.mayQuit(engine(), ask: ask) ? .terminateNow : .terminateCancel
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

    /// What ends the question without the user, looked at every second.
    static func answer(for engine: TimerEngine, waited: TimeInterval, isSystemQuit: Bool) -> Answer? {
        // The engine's own ticks may not come through while the question is open.
        engine.tick()
        if !engine.isHoldingSession { return .quit }
        return isSystemQuit && waited >= systemQuitLimit ? .stay : nil
    }

    private func ask(_ engine: TimerEngine) -> Answer {
        let isSystemQuit = Self.isSystemQuit
        let alert = NSAlert()
        alert.messageText = "Your last session hasn't been saved yet. Quit anyway and lose it?"
        alert.informativeText = """
        \(engine.failure?.error.localizedDescription ?? "") TuneNook keeps trying as long as it is open.
        """
        alert.addButton(withTitle: "Keep TuneNook Open")
        let quit = alert.addButton(withTitle: "Quit")
        quit.hasDestructiveAction = true
        activateApp()

        var answer: Answer?
        let start = ContinuousClock.now
        let timer = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard answer == nil else { return }
                let waited = (ContinuousClock.now - start) / .seconds(1)
                answer = Self.answer(for: engine, waited: waited, isSystemQuit: isSystemQuit)
                if answer != nil { NSApp.abortModal() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        let response = alert.runModal()
        alert.window.orderOut(nil)
        return answer ?? (response == .alertSecondButtonReturn ? .quit : .stay)
    }

    /// Whether macOS is logging out, restarting or shutting down: only then does the quit give a reason.
    private static var isSystemQuit: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
    }
}
