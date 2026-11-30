import Foundation

// Response paths follow ytmusicapi's search parser; the approach is adapted from
// Kaset (https://github.com/sozercan/kaset), MIT License, Copyright (c) Sertac Ozercan.

/// Turns an InnerTube `search` response into playable items. Never throws:
/// anything unexpected yields fewer (or zero) items.
enum SearchResultsParser {
    static func parse(_ data: Data) -> [YTMItem] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let sections = dig(root, "contents", "tabbedSearchResultsRenderer", "tabs")
            .flatMap { ($0 as? [Any])?.first }
            .flatMap { dig($0, "tabRenderer", "content", "sectionListRenderer", "contents") as? [Any] } ?? []
        var items: [YTMItem] = []
        for section in sections {
            // Filtered searches group results in one shelf; unfiltered ones put each result in its own item section.
            guard let entries = (dig(section, "musicShelfRenderer", "contents") ?? dig(section, "itemSectionRenderer", "contents")) as? [Any]
            else { continue }
            for entry in entries {
                if let renderer = dig(entry, "musicResponsiveListItemRenderer"), let item = item(from: renderer) {
                    items.append(item)
                }
            }
        }
        return items
    }

    private static let leadingLabels: Set<String> = ["Song", "Video", "Playlist"]

    private static func item(from renderer: Any) -> YTMItem? {
        let columns = dig(renderer, "flexColumns") as? [Any] ?? []
        func runs(_ index: Int) -> [String] {
            guard columns.indices.contains(index),
                  let runs = dig(columns[index], "musicResponsiveListItemFlexColumnRenderer", "text", "runs") as? [Any]
            else { return [] }
            return runs.compactMap { dig($0, "text") as? String }
        }
        guard let title = runs(0).first, !title.isEmpty else { return nil }

        var subtitleRuns = runs(1)
        var durationText: String?
        if let last = subtitleRuns.last, last.range(of: #"^\d+(:\d+)+$"#, options: .regularExpression) != nil {
            durationText = last
            subtitleRuns.removeLast()
        }
        if let first = subtitleRuns.first, leadingLabels.contains(first) { subtitleRuns.removeFirst() }
        let subtitle = subtitleRuns
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "•" }
            .joined(separator: " · ")

        let thumbnails = dig(renderer, "thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails") as? [Any]
        let thumbnailURL = (thumbnails?.last).flatMap { dig($0, "url") as? String }.flatMap(URL.init(string:))

        func make(_ kind: YTMItem.Kind, videoID: String?, playlistID: String?) -> YTMItem {
            YTMItem(kind: kind, title: title, subtitle: subtitle, durationText: durationText,
                    thumbnailURL: thumbnailURL, videoID: videoID, playlistID: playlistID)
        }

        if let browseID = dig(renderer, "navigationEndpoint", "browseEndpoint", "browseId") as? String,
           browseID.hasPrefix("VL") {
            return make(.playlist, videoID: nil, playlistID: String(browseID.dropFirst(2)))
        }
        let videoID = (dig(renderer, "playlistItemData", "videoId") as? String)
            ?? (dig(renderer, "overlay", "musicItemThumbnailOverlayRenderer", "content",
                    "musicPlayButtonRenderer", "playNavigationEndpoint", "watchEndpoint", "videoId") as? String)
        guard let videoID else { return nil }
        let videoType = dig(renderer, "overlay", "musicItemThumbnailOverlayRenderer", "content",
                            "musicPlayButtonRenderer", "playNavigationEndpoint", "watchEndpoint",
                            "watchEndpointMusicSupportedConfigs", "watchEndpointMusicConfig",
                            "musicVideoType") as? String
        return make(videoType == "MUSIC_VIDEO_TYPE_ATV" ? .song : .video, videoID: videoID, playlistID: nil)
    }

    /// Walks nested dictionaries by key; nil as soon as the path breaks.
    private static func dig(_ value: Any, _ path: String...) -> Any? {
        var current: Any = value
        for key in path {
            guard let next = (current as? [String: Any])?[key] else { return nil }
            current = next
        }
        return current
    }
}
