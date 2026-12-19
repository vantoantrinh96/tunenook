import Foundation
import Testing
@testable import TuneNook

struct YouTubeLinkTests {
    private let id = "dQw4w9WgXcQ"

    @Test(arguments: [
        "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
        "https://youtube.com/watch?v=dQw4w9WgXcQ&t=42s",
        "https://www.youtube.com/watch?feature=share&v=dQw4w9WgXcQ&si=abc",
        "https://m.youtube.com/watch?v=dQw4w9WgXcQ",
        "https://music.youtube.com/watch?v=dQw4w9WgXcQ&feature=share",
        "https://youtu.be/dQw4w9WgXcQ",
        "https://youtu.be/dQw4w9WgXcQ?si=xyz&t=10",
        "https://www.youtube.com/shorts/dQw4w9WgXcQ",
        "https://www.youtube.com/live/dQw4w9WgXcQ?feature=share",
        "https://www.youtube.com/embed/dQw4w9WgXcQ",
        "http://www.youtube.com/watch?v=dQw4w9WgXcQ",
        "www.youtube.com/watch?v=dQw4w9WgXcQ",
        "youtu.be/dQw4w9WgXcQ",
        "  https://youtu.be/dQw4w9WgXcQ \n",
        "HTTPS://WWW.YOUTUBE.COM/watch?v=dQw4w9WgXcQ",
    ])
    func videoLinks(_ text: String) {
        #expect(YouTubeLink.parse(text) == YouTubeLink(videoID: id, playlistID: nil))
    }

    @Test(arguments: [
        "https://www.youtube.com/playlist?list=PLx0sYbCqOb8TBPRdmBHs5Iftvv9TPboYG",
        "https://music.youtube.com/playlist?list=PLx0sYbCqOb8TBPRdmBHs5Iftvv9TPboYG",
        "https://m.youtube.com/playlist?list=PLx0sYbCqOb8TBPRdmBHs5Iftvv9TPboYG&si=abc",
        "https://www.youtube.com/watch?list=PLx0sYbCqOb8TBPRdmBHs5Iftvv9TPboYG",
    ])
    func playlistLinks(_ text: String) {
        #expect(YouTubeLink.parse(text) == YouTubeLink(videoID: nil, playlistID: "PLx0sYbCqOb8TBPRdmBHs5Iftvv9TPboYG"))
    }

    @Test func videoInsidePlaylistKeepsBoth() {
        let link = YouTubeLink.parse("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=RDdQw4w9WgXcQ&index=2")
        #expect(link == YouTubeLink(videoID: id, playlistID: "RDdQw4w9WgXcQ"))
        let short = YouTubeLink.parse("https://youtu.be/dQw4w9WgXcQ?list=OLAK5uy_abc-DEF")
        #expect(short == YouTubeLink(videoID: id, playlistID: "OLAK5uy_abc-DEF"))
    }

    @Test(arguments: [
        "",
        "   ",
        "lofi hip hop",
        "dQw4w9WgXcQ",
        "https://vimeo.com/123456",
        "https://notyoutube.com/watch?v=dQw4w9WgXcQ",
        "https://youtube.com.evil.example/watch?v=dQw4w9WgXcQ",
        "https://www.youtube.com/watch?v=short",
        "https://www.youtube.com/watch?v=dQw4w9WgXcQextra",
        "https://www.youtube.com/watch?v=dQw4w9WgX!Q",
        "https://www.youtube.com/@somechannel",
        "https://www.youtube.com/channel/UC1234567890",
        "https://www.youtube.com/",
        "https://youtu.be/",
        "https://www.youtube.com/playlist?list=",
        "ftp://www.youtube.com/watch?v=dQw4w9WgXcQ",
    ])
    func rejected(_ text: String) {
        #expect(YouTubeLink.parse(text) == nil)
    }

    @Test func badPlaylistIsDroppedButVideoStillPlays() {
        let link = YouTubeLink.parse("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=bad!id")
        #expect(link == YouTubeLink(videoID: id, playlistID: nil))
    }

    @Test func itemCarriesIDsAndKind() {
        let video = YouTubeLink(videoID: id, playlistID: nil).item(title: "T", subtitle: "A", thumbnailURL: nil)
        #expect(video.kind == .video)
        #expect(video.videoID == id)
        #expect(video.watchURL.absoluteString == "https://music.youtube.com/watch?v=\(id)")

        let both = YouTubeLink(videoID: id, playlistID: "PL1").item(title: "T", subtitle: "", thumbnailURL: nil)
        #expect(both.kind == .video)
        #expect(both.watchURL.absoluteString == "https://music.youtube.com/watch?v=\(id)&list=PL1")

        let list = YouTubeLink(videoID: nil, playlistID: "PL1").item(title: "T", subtitle: "", thumbnailURL: nil)
        #expect(list.kind == .playlist)
        #expect(list.watchURL.absoluteString == "https://music.youtube.com/watch?list=PL1")
    }

    @Test func oEmbedURLPointsAtYouTube() {
        func query(_ url: URL) -> [String: String] {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        }
        let video = YouTubeLink(videoID: id, playlistID: "PL1").oEmbedURL
        #expect(video.host == "www.youtube.com")
        #expect(video.path == "/oembed")
        #expect(query(video) == ["url": "https://www.youtube.com/watch?v=\(id)", "format": "json"])
        let list = YouTubeLink(videoID: nil, playlistID: "PL1").oEmbedURL
        #expect(query(list) == ["url": "https://www.youtube.com/playlist?list=PL1", "format": "json"])
    }
}
