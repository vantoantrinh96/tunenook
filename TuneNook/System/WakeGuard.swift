import AppKit
import Foundation

/// Tells system media commands (the Now Playing card, media keys, headphones) that would start
/// music apart from the user's own. macOS, or headphones reconnecting, can send "play" as the
/// Mac wakes, which would start music the user had paused before closing the lid.
@MainActor
final class WakeGuard {
    /// How long after the Mac or its screens wake a system "play" is ignored. One was seen
    /// 0.75 s after waking; headphones can take a few seconds to reconnect.
    nonisolated static let grace: TimeInterval = 10

    private(set) var asleep = false
    private(set) var lastWake: Date?
    private let now: () -> Date
    private var observers: [NSObjectProtocol] = []

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.willSleep() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.didWake() }
            },
            center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.didWake() }
            },
        ]
    }

    func willSleep() {
        asleep = true
    }

    func didWake() {
        asleep = false
        lastWake = now()
    }

    /// Why a system command that would start playback is ignored now, or nil to obey it.
    var playBlockReason: String? {
        Self.playBlockReason(asleep: asleep, lastWake: lastWake, now: now())
    }

    nonisolated static func playBlockReason(
        asleep: Bool, lastWake: Date?, now: Date, grace: TimeInterval = WakeGuard.grace
    ) -> String? {
        if asleep { return "the Mac is going to sleep" }
        if let lastWake {
            let elapsed = now.timeIntervalSince(lastWake)
            if elapsed >= 0, elapsed < grace {
                return String(format: "the Mac woke %.1fs ago", elapsed)
            }
        }
        return nil
    }
}
