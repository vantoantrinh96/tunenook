import Testing
@testable import TuneNook

struct QuickPicksTests {
    private func item(_ id: String) -> YTMItem {
        YTMItem(kind: .playlist, title: id, subtitle: "", durationText: nil, thumbnailURL: nil, videoID: nil, playlistID: id)
    }

    @Test func showsUpToFiveSuggestions() {
        let picks = QuickPicks.picks(from: ["a", "b", "c", "d", "e", "f"].map(item), excluding: nil)
        #expect(picks.map(\.id) == ["a", "b", "c", "d", "e"])
    }

    /// The playing cover takes the first of the five places.
    @Test func leavesRoomForThePlayingCover() {
        let picks = QuickPicks.picks(from: ["a", "b", "c", "d", "e", "f"].map(item), excluding: item("b"))
        #expect(picks.map(\.id) == ["a", "c", "d", "e"])
    }

    @Test func fewerSuggestionsShowFewerPicks() {
        #expect(QuickPicks.picks(from: [item("a")], excluding: nil).map(\.id) == ["a"])
        #expect(QuickPicks.picks(from: [], excluding: nil).isEmpty)
    }
}
