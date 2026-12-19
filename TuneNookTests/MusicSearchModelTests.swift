import Foundation
import Testing
@testable import TuneNook

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [(String, SearchFilter?)] = []
    func add(_ query: String, _ filter: SearchFilter?) { lock.lock(); stored.append((query, filter)); lock.unlock() }
    var all: [(String, SearchFilter?)] { lock.lock(); defer { lock.unlock() }; return stored }
}

@MainActor
struct MusicSearchModelTests {
    private func playlist(_ n: Int) -> YTMItem {
        YTMItem(kind: .playlist, title: "Playlist \(n)", subtitle: "", durationText: nil, thumbnailURL: nil, videoID: nil, playlistID: "PL\(n)")
    }

    private func song(_ n: Int) -> YTMItem {
        YTMItem(kind: .song, title: "Song \(n)", subtitle: "", durationText: "3:00", thumbnailURL: nil, videoID: "v\(n)", playlistID: nil)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func suggestionsAreFirstFiveLofiPlaylists() async {
        let calls = Calls()
        let model = MusicSearchModel(
            search: { q, f throws(InnerTubeError) in calls.add(q, f); return (1...8).map { self.playlist($0) } },
            onError: { _ in }, debounce: .zero)
        await model.loadSuggestions()
        #expect(model.suggestions.map(\.title) == (1...5).map { "Playlist \($0)" })
        #expect(model.suggestionsLoad == .loaded)
        #expect(calls.all.count == 1)
        #expect(calls.all[0].0 == "lofi")
        #expect(calls.all[0].1 == .featuredPlaylists)
    }

    @Test func suggestionsFallBackToUnfiltered() async {
        let calls = Calls()
        let mixed = [song(1), song(2), playlist(1), song(3), playlist(2)] + (3...6).map { playlist($0) }
        let model = MusicSearchModel(
            search: { q, f throws(InnerTubeError) in calls.add(q, f); return f == nil ? mixed : [] },
            onError: { _ in }, debounce: .zero)
        await model.loadSuggestions()
        #expect(calls.all.count == 2)
        #expect(calls.all[1].1 == nil)
        #expect(model.suggestions.count == 5)
        #expect(model.suggestions.allSatisfy { $0.kind == .playlist })
    }

    @Test func suggestionFailureReportsAndAllowsRetry() async {
        var fail = true
        var reported: [InnerTubeError] = []
        let model = MusicSearchModel(
            search: { _, _ throws(InnerTubeError) in
                if fail { throw .authExpired }
                return [self.playlist(1)]
            },
            onError: { reported.append($0) }, debounce: .zero)
        await model.loadSuggestions()
        #expect(model.suggestionsLoad == .failed)
        #expect(reported == [.authExpired])
        fail = false
        await model.loadSuggestions()
        #expect(model.suggestionsLoad == .loaded)
        #expect(model.suggestions.count == 1)
    }

    @Test func blankQueryShowsSuggestionsWithoutRequest() async {
        let calls = Calls()
        let model = MusicSearchModel(
            search: { q, f throws(InnerTubeError) in calls.add(q, f); return [] },
            onError: { _ in }, debounce: .zero)
        model.query = "   "
        try? await Task.sleep(for: .milliseconds(20))
        #expect(calls.all.isEmpty)
        #expect(model.showsSuggestions)
        #expect(model.results.isEmpty)
    }

    @Test func youTubeLinkIsNotSearched() async {
        let calls = Calls()
        let model = MusicSearchModel(
            search: { q, f throws(InnerTubeError) in calls.add(q, f); return [self.song(1)] },
            onError: { _ in }, debounce: .zero)
        model.query = "lofi"
        await waitUntil { model.resultsLoad == .loaded }
        model.query = "https://youtu.be/dQw4w9WgXcQ"
        #expect(model.isLink)
        #expect(!model.showsSuggestions)
        #expect(model.results.isEmpty)
        #expect(model.resultsLoad == .idle)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(calls.all.map(\.0) == ["lofi"])
    }

    @Test func unicodeQueryIsSentVerbatim() async {
        let calls = Calls()
        let model = MusicSearchModel(
            search: { q, f throws(InnerTubeError) in calls.add(q, f); return [self.song(1)] },
            onError: { _ in }, debounce: .zero)
        model.query = "nhạc lofi 🎧"
        await waitUntil { model.resultsLoad == .loaded }
        #expect(calls.all.map(\.0) == ["nhạc lofi 🎧"])
        #expect(!model.showsSuggestions)
        #expect(model.results.count == 1)
    }

    @Test func newerQueryWins() async {
        let model = MusicSearchModel(
            search: { q, _ throws(InnerTubeError) in
                if q == "slow" { try? await Task.sleep(for: .milliseconds(60)) }
                return [YTMItem(kind: .song, title: q, subtitle: "", durationText: nil, thumbnailURL: nil, videoID: q, playlistID: nil)]
            },
            onError: { _ in }, debounce: .zero)
        model.query = "slow"
        await Task.yield()
        model.query = "fast"
        await waitUntil { model.resultsLoad == .loaded }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(model.results.map(\.title) == ["fast"])
        #expect(model.resultsLoad == .loaded)
    }

    @Test func clearResetsEverything() async {
        let model = MusicSearchModel(
            search: { _, _ throws(InnerTubeError) in [self.playlist(1)] },
            onError: { _ in }, debounce: .zero)
        await model.loadSuggestions()
        model.query = "x"
        await waitUntil { model.resultsLoad == .loaded }
        model.clear()
        #expect(model.suggestions.isEmpty)
        #expect(model.results.isEmpty)
        #expect(model.query.isEmpty)
        #expect(model.suggestionsLoad == .idle)
        #expect(model.resultsLoad == .idle)
    }
}
