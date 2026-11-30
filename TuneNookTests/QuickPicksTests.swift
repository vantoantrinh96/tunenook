import Testing
@testable import TuneNook

struct QuickPicksTests {
    private func item(_ id: String) -> YTMItem {
        YTMItem(kind: .playlist, title: id, subtitle: "", durationText: nil, thumbnailURL: nil, videoID: nil, playlistID: id)
    }

    @Test func showsTheFirstThreeSuggestions() {
        let picks = QuickPicks.picks(from: ["a", "b", "c", "d", "e"].map(item), excluding: nil)
        #expect(picks.map(\.id) == ["a", "b", "c"])
    }

    /// While a suggestion plays, the row offers the others instead.
    @Test func skipsWhatIsPlaying() {
        let picks = QuickPicks.picks(from: ["a", "b", "c", "d"].map(item), excluding: item("b"))
        #expect(picks.map(\.id) == ["a", "c", "d"])
    }

    @Test func fewerSuggestionsShowFewerPicks() {
        #expect(QuickPicks.picks(from: [item("a")], excluding: nil).map(\.id) == ["a"])
        #expect(QuickPicks.picks(from: [], excluding: nil).isEmpty)
    }
}
