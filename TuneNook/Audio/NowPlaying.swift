import AppKit
import MediaPlayer
import Observation

/// Shows the playing source (radio or YouTube Music) in Control Center and lets the media keys
/// (and AirPods) play, pause, skip and scrub it.
@MainActor
final class NowPlayingController {
    private let radio: RadioPlayer
    private let youtube: YouTubeMusicPlayer
    private let sources: MusicSources
    /// Stay out of Now Playing until a source is first played, so TuneNook doesn't take
    /// the media keys from other apps at launch.
    private var claimed = false
    /// Artwork is fetched once per URL and reused until the song changes.
    private var artworkURL: URL?
    private var artwork: MPMediaItemArtwork?

    init(radio: RadioPlayer, youtube: YouTubeMusicPlayer, sources: MusicSources) {
        self.radio = radio
        self.youtube = youtube
        self.sources = sources
    }

    func start() {
        // Handlers are @Sendable so they never assume the main actor, whichever thread calls them.
        let commands = MPRemoteCommandCenter.shared()
        commands.togglePlayPauseCommand.addTarget { @Sendable [weak self] _ in
            self?.perform { me in
                switch me.sources.active {
                case .radio: me.radio.toggle()
                case .youtube: me.youtube.togglePlayPause()
                }
            } ?? .commandFailed
        }
        commands.playCommand.addTarget { @Sendable [weak self] _ in
            self?.perform { me in
                switch me.sources.active {
                case .radio: if !me.radio.isOn { me.radio.play() }
                case .youtube: me.youtube.resume()
                }
            } ?? .commandFailed
        }
        commands.pauseCommand.addTarget { @Sendable [weak self] _ in
            self?.perform { me in
                switch me.sources.active {
                case .radio: me.radio.stop()
                case .youtube: me.youtube.pause()
                }
            } ?? .commandFailed
        }
        commands.nextTrackCommand.addTarget { @Sendable [weak self] _ in
            self?.perform { me in
                switch me.sources.active {
                case .radio: me.radio.selectStation(offset: 1)
                case .youtube: me.youtube.next()
                }
            } ?? .commandFailed
        }
        commands.previousTrackCommand.addTarget { @Sendable [weak self] _ in
            self?.perform { me in
                switch me.sources.active {
                case .radio: me.radio.selectStation(offset: -1)
                case .youtube: me.youtube.previous()
                }
            } ?? .commandFailed
        }
        commands.changePlaybackPositionCommand.addTarget { @Sendable [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            return self?.perform { me in
                if NowPlayingInfo.seekEnabled(active: me.sources.active) { me.youtube.seek(to: position) }
            } ?? .commandFailed
        }
        track()
    }

    private nonisolated func perform(_ action: @escaping @MainActor (NowPlayingController) -> Void) -> MPRemoteCommandHandlerStatus {
        Task { @MainActor [weak self] in
            guard let self else { return }
            action(self)
        }
        return .success
    }

    /// Re-runs whenever the radio, the YouTube player or the active source changes.
    private func track() {
        withObservationTracking {
            update()
        } onChange: {
            Task { @MainActor [weak self] in self?.track() }
        }
    }

    private func update() {
        let center = MPNowPlayingInfoCenter.default()
        let active = sources.active
        let radioOn = radio.isOn
        let station = radio.currentStation
        let state = youtube.state
        if radioOn || state.isPlaying { claimed = true }
        MPRemoteCommandCenter.shared().changePlaybackPositionCommand.isEnabled = NowPlayingInfo.seekEnabled(active: active)
        guard claimed else { return }
        switch active {
        case .youtube:
            guard NowPlayingInfo.youtubeHasContent(current: youtube.current, state: state) else {
                // Nothing loaded (signed out, or switched with no song yet): don't keep old info.
                center.nowPlayingInfo = nil
                center.playbackState = .stopped
                return
            }
            loadArtwork(for: state.artworkURL)
            center.nowPlayingInfo = NowPlayingInfo.youtube(state, artwork: artwork)
            center.playbackState = state.isPlaying ? .playing : .paused
        case .radio:
            guard let station else { return }
            center.nowPlayingInfo = NowPlayingInfo.radio(station)
            center.playbackState = radioOn ? .playing : .paused
        }
    }

    /// Fetches the cover once per URL, off the main actor, then refreshes the info.
    private func loadArtwork(for url: URL?) {
        guard url != artworkURL else { return }
        artworkURL = url
        artwork = nil
        guard let url else { return }
        Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let art = await Self.decodeArtwork(data) else { return }
            guard let self, self.artworkURL == url else { return }
            self.artwork = art.value
            self.refreshInfo()
        }
    }

    /// Decodes the cover off the main actor.
    @concurrent private nonisolated static func decodeArtwork(_ data: Data) async -> Unchecked<MPMediaItemArtwork>? {
        artwork(from: data).map(Unchecked.init)
    }

    /// Nonisolated so the image handler doesn't inherit the main actor: MPNowPlayingInfoCenter
    /// calls it on a background queue, and a main-actor closure would trap there.
    nonisolated static func artwork(from data: Data) -> MPMediaItemArtwork? {
        guard let image = NSImage(data: data) else { return nil }
        let box = Unchecked(image)
        return MPMediaItemArtwork(boundsSize: image.size) { _ in box.value }
    }

    private func refreshInfo() {
        guard sources.active == .youtube, claimed else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = NowPlayingInfo.youtube(youtube.state, artwork: artwork)
    }
}

/// Carries a value the system only reads (an image, an artwork) across isolation domains.
private struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
