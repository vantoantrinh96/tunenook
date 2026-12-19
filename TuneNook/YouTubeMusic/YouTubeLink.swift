import Foundation

/// A song, video or playlist taken from a pasted YouTube or YouTube Music link.
struct YouTubeLink: Equatable, Sendable {
    let videoID: String?
    let playlistID: String?

    private static let hosts: Set<String> = ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com"]
    private static let shortHosts: Set<String> = ["youtu.be", "www.youtu.be"]
    /// Path prefixes that put the video ID in the next path component.
    private static let idPaths: Set<String> = ["shorts", "live", "embed"]
    private static let idCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")

    /// Reads a link the user pasted. Returns nil for anything that isn't a YouTube link to
    /// a video or playlist, such as other sites, channels or a bare search term.
    static func parse(_ text: String) -> YouTubeLink? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        if !trimmed.contains("://") { trimmed = "https://" + trimmed }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host?.lowercased()
        else { return nil }

        let query = components.queryItems ?? []
        let list = query.first { $0.name == "list" }?.value.flatMap(validPlaylistID)
        let path = components.path.split(separator: "/").map(String.init)

        var video: String?
        if shortHosts.contains(host) {
            video = path.first.flatMap(validVideoID)
            guard video != nil else { return nil }
        } else if hosts.contains(host) {
            switch path.first {
            case "watch":
                video = query.first { $0.name == "v" }?.value.flatMap(validVideoID)
                if video == nil && query.contains(where: { $0.name == "v" }) { return nil }
            case "playlist":
                break
            case let first? where idPaths.contains(first) && path.count >= 2:
                video = validVideoID(path[1])
                guard video != nil else { return nil }
            default:
                return nil
            }
        } else {
            return nil
        }
        guard video != nil || list != nil else { return nil }
        return YouTubeLink(videoID: video, playlistID: list)
    }

    private static func validVideoID(_ id: String) -> String? {
        id.count == 11 && id.unicodeScalars.allSatisfy(idCharacters.contains) ? id : nil
    }

    private static func validPlaylistID(_ id: String) -> String? {
        id.count >= 2 && id.unicodeScalars.allSatisfy(idCharacters.contains) ? id : nil
    }

    /// A playable item; a link with a video plays that video, inside its playlist if it has one.
    func item(title: String, subtitle: String, thumbnailURL: URL?) -> YTMItem {
        YTMItem(
            kind: videoID == nil ? .playlist : .video, title: title, subtitle: subtitle, durationText: nil,
            thumbnailURL: thumbnailURL, videoID: videoID, playlistID: playlistID)
    }

    /// YouTube's oEmbed endpoint for this link, which gives the title, channel and thumbnail
    /// without signing in. A link with a video asks about the video.
    var oEmbedURL: URL {
        let page = videoID.map { "https://www.youtube.com/watch?v=\($0)" }
            ?? "https://www.youtube.com/playlist?list=\(playlistID ?? "")"
        // The nested URL is one query value, so its "?", "=" and "&" must be encoded.
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "?=&+")
        let encoded = page.addingPercentEncoding(withAllowedCharacters: allowed) ?? page
        return URL(string: "https://www.youtube.com/oembed?url=\(encoded)&format=json")!
    }
}
