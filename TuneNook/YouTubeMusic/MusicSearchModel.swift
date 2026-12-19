import Foundation
import Observation

/// Suggestions and typed search for the "Choose music" window. A pasted YouTube link isn't searched.
@MainActor
@Observable
final class MusicSearchModel {
    enum Load: Equatable { case idle, loading, loaded, failed }

    typealias Search = (String, SearchFilter?) async throws(InnerTubeError) -> [YTMItem]

    private(set) var suggestions: [YTMItem] = []
    private(set) var suggestionsLoad: Load = .idle
    private(set) var results: [YTMItem] = []
    private(set) var resultsLoad: Load = .idle

    var query: String = "" {
        didSet { if query != oldValue { queryChanged() } }
    }

    /// True while nothing is typed, so the window shows suggestions instead of results.
    var showsSuggestions: Bool { trimmedQuery.isEmpty }

    /// True when the field holds a YouTube link: the window offers to play it instead of searching.
    var isLink: Bool { YouTubeLink.parse(query) != nil }

    @ObservationIgnored private let search: Search
    @ObservationIgnored private let onError: (InnerTubeError) -> Void
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    /// Bumped by `clear()` so a suggestions load still in flight can't repopulate a cleared model.
    @ObservationIgnored private var generation = 0

    init(search: @escaping Search, onError: @escaping (InnerTubeError) -> Void, debounce: Duration = .milliseconds(400)) {
        self.search = search
        self.onError = onError
        self.debounce = debounce
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    func loadSuggestions() async {
        let started = generation
        suggestionsLoad = .loading
        do throws(InnerTubeError) {
            var items = try await search("lofi", .featuredPlaylists)
            if items.isEmpty {
                let any = try await search("lofi", nil)
                let playlists = any.filter { $0.kind == .playlist }
                items = playlists + any.filter { $0.kind != .playlist }
            }
            guard started == generation else { return }
            suggestions = Array(items.prefix(5))
            suggestionsLoad = .loaded
        } catch {
            guard started == generation else { return }
            suggestionsLoad = .failed
            onError(error)
        }
    }

    func clear() {
        generation += 1
        searchTask?.cancel()
        searchTask = nil
        suggestions = []
        suggestionsLoad = .idle
        results = []
        resultsLoad = .idle
        query = ""
    }

    private func queryChanged() {
        searchTask?.cancel()
        let text = trimmedQuery
        guard !text.isEmpty, YouTubeLink.parse(text) == nil else {
            searchTask = nil
            results = []
            resultsLoad = .idle
            return
        }
        resultsLoad = .loading
        let wanted = query
        searchTask = Task { [weak self] in
            guard let self else { return }
            if debounce > .zero {
                try? await Task.sleep(for: debounce)
            }
            guard !Task.isCancelled else { return }
            do throws(InnerTubeError) {
                let found = try await search(wanted, nil)
                guard !Task.isCancelled else { return }
                results = Array(found.prefix(20))
                resultsLoad = .loaded
            } catch {
                guard !Task.isCancelled else { return }
                results = []
                resultsLoad = .failed
                onError(error)
            }
        }
    }
}
