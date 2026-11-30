import Foundation
import Testing
@testable import TuneNook

private final class FixtureToken {}

struct SearchResultsParserTests {
    private func fixture(_ name: String) -> Data {
        let url = Bundle(for: FixtureToken.self).url(forResource: name, withExtension: "json")!
        return try! Data(contentsOf: url)
    }

    @Test func parsesPlaylists() {
        let items = SearchResultsParser.parse(fixture("ytm-search-lofi-playlists"))
        #expect(items.count >= 5)
        #expect(items.allSatisfy { $0.kind == .playlist && $0.playlistID?.hasPrefix("VL") == false && !$0.title.isEmpty })
        #expect(items[0].watchURL.absoluteString.hasPrefix("https://music.youtube.com/watch?list="))
    }

    @Test func parsesSongs() {
        let items = SearchResultsParser.parse(fixture("ytm-search-songs"))
        #expect(items.contains { $0.kind == .song && $0.videoID != nil && $0.durationText != nil })
        #expect(items.allSatisfy { !$0.subtitle.hasPrefix("Song") })
    }

    @Test func parsesUnknownShapeAsEmpty() {
        #expect(SearchResultsParser.parse(Data("{}".utf8)).isEmpty)
        #expect(SearchResultsParser.parse(Data("not json".utf8)).isEmpty)
    }
}
