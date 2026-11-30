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

    /// Unfiltered searches wrap each result in its own `itemSectionRenderer`, after a top-result card.
    @Test func parsesItemSectionLayout() throws {
        func row(_ title: String, _ subtitle: [String], videoID: String? = nil, browseID: String? = nil, type: String? = nil) -> String {
            let columns = """
            "flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"\(title)"}]}}},
            {"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[\(subtitle.map { "{\"text\":\"\($0)\"}" }.joined(separator: ","))]}}}]
            """
            var fields = [columns]
            if let videoID { fields.append(#""playlistItemData":{"videoId":"\#(videoID)"}"#) }
            if let browseID { fields.append(#""navigationEndpoint":{"browseEndpoint":{"browseId":"\#(browseID)"}}"#) }
            if let type, let videoID {
                fields.append(#""overlay":{"musicItemThumbnailOverlayRenderer":{"content":{"musicPlayButtonRenderer":{"playNavigationEndpoint":{"watchEndpoint":{"videoId":"\#(videoID)","watchEndpointMusicSupportedConfigs":{"watchEndpointMusicConfig":{"musicVideoType":"\#(type)"}}}}}}}}"#)
            }
            return #"{"itemSectionRenderer":{"contents":[{"musicResponsiveListItemRenderer":{\#(fields.joined(separator: ","))}}]}}"#
        }
        let sections = [
            #"{"musicCardShelfRenderer":{"title":{"runs":[{"text":"Top result"}]}}}"#,
            row("Song A", ["Song", " • ", "Artist A", " • ", "3:45"], videoID: "songA", type: "MUSIC_VIDEO_TYPE_ATV"),
            row("Video B", ["Video", " • ", "Channel B", " • ", "1M views"], videoID: "videoB", type: "MUSIC_VIDEO_TYPE_OMV"),
            row("Artist C", ["Artist", " • ", "2M monthly audience"], browseID: "UCartist"),
            row("Mix D", ["Playlist", " • ", "YouTube Music"], browseID: "VLmixD"),
        ]
        let json = #"{"contents":{"tabbedSearchResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[\#(sections.joined(separator: ","))]}}}}]}}}"#
        let items = SearchResultsParser.parse(Data(json.utf8))
        try #require(items.map(\.title) == ["Song A", "Video B", "Mix D"])
        #expect(items[0].kind == .song && items[0].videoID == "songA" && items[0].durationText == "3:45" && items[0].subtitle == "Artist A")
        #expect(items[1].kind == .video && items[1].videoID == "videoB")
        #expect(items[2].kind == .playlist && items[2].playlistID == "mixD")
    }

    @Test func parsesUnknownShapeAsEmpty() {
        #expect(SearchResultsParser.parse(Data("{}".utf8)).isEmpty)
        #expect(SearchResultsParser.parse(Data("not json".utf8)).isEmpty)
    }
}
