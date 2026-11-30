import MediaPlayer

/// Pure builders for what Control Center shows, so the decisions can be tested without the system center.
enum NowPlayingInfo {
    static func radio(_ station: RadioStation) -> [String: Any] {
        [
            MPMediaItemPropertyTitle: station.name,
            MPMediaItemPropertyArtist: "\(station.source) · TuneNook",
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
    }

    /// Whether YouTube has anything to show: a requested item or a song the page reported.
    static func youtubeHasContent(current: YTMItem?, state: PlayerState) -> Bool {
        current != nil || !state.title.isEmpty
    }

    /// Scrubbing in Control Center only makes sense for a song, not a live station.
    static func seekEnabled(active: MusicSource) -> Bool { active == .youtube }
}
