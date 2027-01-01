import Foundation
import os
import Testing
@testable import TuneNook

/// An open core store in a folder of its own, which is removed with it. Its days are those of UTC unless
/// told otherwise.
final class TemporaryStore {
    let store: CoreStore
    let url: URL
    private let folder: URL

    init(
        now: Date, deviceID: String = "this-mac", locale: CoreLocale = .utc, hooks: CoreStore.Hooks = .init()
    ) throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunenook-tests-\(UUID().uuidString)", isDirectory: true)
        url = folder.appendingPathComponent("tunenook.sqlite")
        store = try CoreStore(
            path: url, deviceID: deviceID, locale: locale, now: now,
            hooks: hooks)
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

/// Something that happens once, on the first call, on whatever thread that is.
final class FirstCall: Sendable {
    private let isDone = OSAllocatedUnfairLock(initialState: false)

    func callAsFunction<Failure: Error>(_ body: () throws(Failure) -> Void) throws(Failure) {
        let isFirst = isDone.withLock { isDone in
            defer { isDone = true }
            return !isDone
        }
        if isFirst { try body() }
    }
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
