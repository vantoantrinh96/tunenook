import Foundation

/// Has a facade look at the clock when the day should turn, and at least once a minute, so a clock
/// that was set, a Mac that slept or another time zone are noticed too. Stops when released.
final class DayWatch: Sendable {
    /// Waits for some seconds. Throws when cancelled.
    typealias Pause = @Sendable (TimeInterval) async throws -> Void

    static let sleep: Pause = { try await Task.sleep(for: .seconds($0)) }

    private let task: Task<Void, Never>

    /// - Parameter check: refreshes what a new day changes, and returns the seconds left until the
    ///   next one, or nil to stop. It must not keep the facade alive.
    init(pause: @escaping Pause, check: @escaping @MainActor () -> TimeInterval?) {
        task = Task { @MainActor in
            while !Task.isCancelled, let rest = check() {
                do { try await pause(min(max(rest, 0.1), 60)) } catch { return }
            }
        }
    }

    deinit { task.cancel() }
}
