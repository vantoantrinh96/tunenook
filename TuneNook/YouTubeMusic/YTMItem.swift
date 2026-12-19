import Foundation

/// One playable search result from YouTube Music.
struct YTMItem: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case song, video, playlist }

    let kind: Kind
    let title: String
    let subtitle: String
    let durationText: String?
    let thumbnailURL: URL?
    let videoID: String?
    let playlistID: String?

    var id: String { playlistID ?? videoID ?? title }

    var watchURL: URL {
        switch (videoID, playlistID) {
        case let (video?, list?):
            return URL(string: "https://music.youtube.com/watch?v=\(video)&list=\(list)")!
        case let (nil, list?):
            return URL(string: "https://music.youtube.com/watch?list=\(list)")!
        default:
            return URL(string: "https://music.youtube.com/watch?v=\(videoID ?? "")")!
        }
    }
}
