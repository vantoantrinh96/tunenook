import Foundation
import os
import Testing
@testable import TuneNook

/// An open core store in a folder of its own, which is removed with it. Its days are those of UTC.
final class TemporaryStore {
    let store: CoreStore
    private let folder: URL

    init(now: Date) throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunenook-tests-\(UUID().uuidString)", isDirectory: true)
        store = try CoreStore(
            path: folder.appendingPathComponent("tunenook.sqlite"), deviceID: "this-mac", locale: .utc, now: now)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }
}

extension CoreLocale {
    static let utc = CoreLocale(timeZone: .gmt, firstWeekday: 2)
}

/// Waits for what comes with a later turn of the main actor.
@MainActor
func eventually(_ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(1))
    }
    return true
}

/// A `DayWatch.Pause` that ends when the test says so.
final class ManualPause: Sendable {
    private let turns: AsyncStream<Void>
    private let turn: AsyncStream<Void>.Continuation
    private let seconds = OSAllocatedUnfairLock(initialState: [TimeInterval]())

    init() { (turns, turn) = AsyncStream.makeStream() }

    /// How long each pause so far was meant to be.
    var asked: [TimeInterval] { seconds.withLock { $0 } }

    var pause: DayWatch.Pause {
        { [turns, seconds] rest in
            seconds.withLock { $0.append(rest) }
            for await _ in turns { return }
            throw CancellationError()
        }
    }

    func end() { turn.yield() }
}
