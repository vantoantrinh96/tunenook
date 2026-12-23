import Foundation
import MediaPlayer
import Observation

/// Shows the playing source (radio or YouTube Music) in Control Center and lets the media keys
/// (and AirPods) play, pause, skip and scrub it.
@MainActor
final class NowPlayingController {
    private let radio: RadioPlayer
    private let youtube: YouTubeMusicPlayer
    private let sources: MusicSources
    /// Why a command that would start playback is ignored now, or nil to obey it.
    private let playBlockReason: () -> String?
    /// Whether TuneNook is in Now Playing. It stays out until a source is played, so it doesn't
    /// take the media keys from other apps at launch, and leaves when the music session ends.
    private var claimed = false

    init(
        radio: RadioPlayer, youtube: YouTubeMusicPlayer, sources: MusicSources,
        playBlockReason: @escaping () -> String? = { nil }
    ) {
        self.radio = radio
        self.youtube = youtube
        self.sources = sources
        self.playBlockReason = playBlockReason
    }

    /// Whether `command` would start music that isn't playing.
    private func starts(_ command: String) -> Bool {
        switch command {
        case "play": return true
        case "togglePlayPause":
            return sources.active == .youtube ? !youtube.isPlaying : !radio.isOn
        // Skipping starts YouTube Music even from paused; the radio only changes station.
        case "nextTrack", "previousTrack": return sources.active == .youtube
        default: return false
        }
    }

    func start() {
        // Handlers are @Sendable so they never assume the main actor, whichever thread calls them.
        let commands = MPRemoteCommandCenter.shared()
        commands.togglePlayPauseCommand.addTarget { @Sendable [weak self] _ in
            self?.perform("togglePlayPause") { me in
                switch me.sources.active {
                case .radio: me.radio.toggle()
                case .youtube: me.youtube.togglePlayPause()
                }
            } ?? .commandFailed
        }
        commands.playCommand.addTarget { @Sendable [weak self] _ in
            self?.perform("play") { me in
                switch me.sources.active {
                case .radio: if !me.radio.isOn { me.radio.play() }
                case .youtube: me.youtube.resume()
                }
            } ?? .commandFailed
        }
        commands.pauseCommand.addTarget { @Sendable [weak self] _ in
            self?.perform("pause") { me in
                switch me.sources.active {
                case .radio: me.radio.stop()
                case .youtube: me.youtube.pause()
                }
            } ?? .commandFailed
        }
        commands.nextTrackCommand.addTarget { @Sendable [weak self] _ in
            self?.perform("nextTrack") { me in
                switch me.sources.active {
                case .radio: me.radio.selectStation(offset: 1)
                case .youtube: me.youtube.next()
                }
            } ?? .commandFailed
        }
        commands.previousTrackCommand.addTarget { @Sendable [weak self] _ in
            self?.perform("previousTrack") { me in
                switch me.sources.active {
                case .radio: me.radio.selectStation(offset: -1)
                case .youtube: me.youtube.previous()
                }
            } ?? .commandFailed
        }
        commands.changePlaybackPositionCommand.addTarget { @Sendable [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            return self?.perform("seek to \(Int(position))s") { me in
                if NowPlayingInfo.seekEnabled(active: me.sources.active) { me.youtube.seek(to: position) }
            } ?? .commandFailed
        }
        track()
    }

    private nonisolated func perform(
        _ command: String, _ action: @escaping @MainActor (NowPlayingController) -> Void
    ) -> MPRemoteCommandHandlerStatus {
        Task { @MainActor [weak self] in
            guard let self else { return }
            DiagnosticLog.write(.music, "media key / Control Center: \(command) (active=\(self.sources.active.rawValue))")
            // After Stop a late media key must not bring the music back.
            guard self.sources.hasSession else {
                DiagnosticLog.write(.music, "ignored \(command): no music session")
                return
            }
            if self.starts(command), let reason = self.playBlockReason() {
                DiagnosticLog.write(.music, "ignored \(command): \(reason)")
                return
            }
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
        guard sources.hasSession else {
            if claimed {
                DiagnosticLog.write(.music, "Now Playing released: the music was stopped")
                claimed = false
                center.nowPlayingInfo = nil
                center.playbackState = .stopped
            }
            return
        }
        if !claimed, radioOn || state.isPlaying {
            DiagnosticLog.write(.music, "Now Playing claimed: TuneNook now gets the media keys")
        }
        if radioOn || state.isPlaying { claimed = true }
        guard claimed else { return }
        MPRemoteCommandCenter.shared().changePlaybackPositionCommand.isEnabled = NowPlayingInfo.seekEnabled(active: active)
        switch active {
        case .youtube:
            guard NowPlayingInfo.youtubeHasContent(current: youtube.current, state: state) else {
                // Nothing loaded (signed out, or switched with no song yet): don't keep old info.
                center.nowPlayingInfo = nil
                center.playbackState = .stopped
                return
            }
            // WebKit's card for the hidden page is the YouTube entry: it shows the song, and its
            // buttons and the media keys reach the player through PlayerBridgeScript. Any entry
            // here, even state only, would sit next to it or hide it.
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
        case .radio:
            guard let station else { return }
            center.nowPlayingInfo = NowPlayingInfo.radio(station)
            center.playbackState = radioOn ? .playing : .paused
        }
    }
}
