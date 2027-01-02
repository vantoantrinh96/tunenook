import CoreBindings
import Foundation

/// What the radio should do as the timer moves between phases.
struct MusicRules: Equatable, Sendable {
    enum BreakAction: String, CaseIterable, Sendable {
        case keepPlaying
        case lowerVolume
        case stop
        case switchStation

        var title: String {
            switch self {
            case .keepPlaying: "Keep playing"
            case .lowerVolume: "Lower the volume"
            case .stop: "Stop the music"
            case .switchStation: "Switch station"
            }
        }
    }

    var breakAction: BreakAction = .lowerVolume
    var breakStationID: String?

    static let breakVolume: Float = CoreBindings.breakVolume()

    /// Where the version before the core keeps them. Only the MCP tools still do, until Task 14.
    enum Key {
        static let breakAction = "music.breakAction"
        static let breakStationID = "music.breakStationID"
    }

    static func load(from defaults: UserDefaults) -> MusicRules {
        var rules = MusicRules()
        if let raw = defaults.string(forKey: Key.breakAction), let action = BreakAction(rawValue: raw) {
            rules.breakAction = action
        }
        rules.breakStationID = defaults.string(forKey: Key.breakStationID)
        return rules
    }
}

/// Where the timer is, as far as music is concerned.
enum MusicMoment: Equatable, Sendable {
    /// Focus started or resumed: restores the focus station and volume if music is on or was paused.
    case focus
    /// A focus session finished, or a break started or resumed.
    case breakTime
    /// A break was skipped; focus is next.
    case focusReady
    /// The timer was paused.
    case paused
    /// The timer was stopped before the session finished.
    case stopped
}

/// What the director should do to the radio.
enum MusicCommand: Equatable, Sendable {
    case leaveAlone
    /// Play a station at a volume. Doesn't restart a station that is already playing.
    case play(stationID: String, volume: Float)
    /// Turn the radio off until the timer resumes.
    case suspend
    /// Turn the radio off. It only comes back when the user plays it.
    case stop
}

extension MusicRules {
    /// - Parameters:
    ///   - playing: whether the radio is on.
    ///   - suspended: whether pausing the timer turned it off, so resuming should bring it back.
    ///   Rules never start music the user didn't have on.
    ///   - focusStationID: the station picked in the radio panel.
    func command(for moment: MusicMoment, playing: Bool, suspended: Bool, focusStationID: String) -> MusicCommand {
        let command = radioCommand(
            moment: moment.core, playing: playing, suspended: suspended, breakAction: breakAction.core,
            breakStationId: breakStationID, focusStationId: focusStationID)
        return switch command {
        case .leaveAlone: .leaveAlone
        case .play(let stationID, let volume): .play(stationID: stationID, volume: volume)
        case .suspend: .suspend
        case .stop: .stop
        }
    }
}

/// What the director should do to YouTube Music.
enum YouTubeMusicCommand: Equatable, Sendable {
    case leaveAlone
    /// Pause and go back to full volume, so the next play by hand isn't quiet.
    case pause
    /// Pause until the timer resumes.
    case suspend
    case resume(volume: Float)
    /// Keep playing at this volume.
    case setVolume(Float)
}

/// YouTube Music follows the break setting, except that it can't switch station: then it pauses.
/// It never starts on its own.
enum YouTubeMusicRules {
    /// - Parameters:
    ///   - playing: whether YouTube Music is playing.
    ///   - suspended: whether the timer paused it, so resuming should bring it back.
    static func command(
        for moment: MusicMoment, playing: Bool, suspended: Bool, breakAction: MusicRules.BreakAction
    ) -> YouTubeMusicCommand {
        let command = youtubeCommand(
            moment: moment.core, playing: playing, suspended: suspended, breakAction: breakAction.core)
        return switch command {
        case .leaveAlone: .leaveAlone
        case .pause: .pause
        case .suspend: .suspend
        case .resume(let volume): .resume(volume: volume)
        case .setVolume(let volume): .setVolume(volume)
        }
    }
}

private extension MusicMoment {
    var core: CoreBindings.MusicMoment {
        switch self {
        case .focus: .focus
        case .breakTime: .breakTime
        case .focusReady: .focusReady
        case .paused: .paused
        case .stopped: .stopped
        }
    }
}

private extension MusicRules.BreakAction {
    var core: CoreBindings.BreakAction {
        switch self {
        case .keepPlaying: .keepPlaying
        case .lowerVolume: .lowerVolume
        case .stop: .stop
        case .switchStation: .switchStation
        }
    }
}

/// Applies the music rules to the radio and YouTube Music as timer events come in.
@MainActor
final class MusicDirector {
    private let radio: RadioPlayer
    private let rules: () -> MusicRules
    /// True while the timer is paused and pausing turned the music off.
    private(set) var suspended = false
    private let youtube: YouTubePlayback?
    /// Like `suspended`, for YouTube Music.
    private(set) var youtubeSuspended = false

    init(radio: RadioPlayer, youtube: YouTubePlayback? = nil, rules: @escaping () -> MusicRules = { MusicRules() }) {
        self.radio = radio
        self.youtube = youtube
        self.rules = rules
    }

    /// A source is starting. The other one was replaced, so a timer pause no longer owes it a resume.
    func sourceWillPlay(_ source: MusicSource) {
        if suspended || youtubeSuspended {
            DiagnosticLog.write(.music, "\(source.rawValue) starts: clearing timer suspension (radio=\(suspended), youtube=\(youtubeSuspended))")
        }
        switch source {
        case .radio: youtubeSuspended = false
        case .youtube: suspended = false
        }
    }

    /// The user stopped the music: both sources go off and the timer owes neither a resume.
    func stopMusic() {
        suspended = false
        youtubeSuspended = false
        radio.stop()
        youtube?.stop()
        youtube?.setVolume(1)
    }

    func handle(_ moment: MusicMoment) {
        handleRadio(moment)
        handleYouTube(moment)
    }

    private func handleYouTube(_ moment: MusicMoment) {
        guard let youtube else { return }
        let command = YouTubeMusicRules.command(
            for: moment, playing: youtube.isPlaying, suspended: youtubeSuspended, breakAction: rules().breakAction)
        DiagnosticLog.write(.music, "timer \(moment) -> youtube \(command) (playing=\(youtube.isPlaying), suspended=\(youtubeSuspended))")
        switch command {
        case .leaveAlone:
            // Paused by hand in a quieter break: the break is over, so the next play isn't quiet.
            switch moment {
            case .focus, .focusReady, .stopped: youtube.setVolume(1)
            case .breakTime, .paused: break
            }
        case .pause:
            youtubeSuspended = false
            youtube.pause()
            youtube.setVolume(1)
        case .suspend:
            youtubeSuspended = true
            youtube.pause()
        case .resume(let volume):
            youtubeSuspended = false
            youtube.setVolume(volume)
            youtube.resume()
        case .setVolume(let volume):
            youtube.setVolume(volume)
        }
    }

    private func handleRadio(_ moment: MusicMoment) {
        var rules = rules()
        // Until a break station is picked, use the first one that isn't the focus station.
        if !radio.stations.contains(where: { $0.id == rules.breakStationID }) {
            rules.breakStationID = radio.stations.first { $0.id != radio.selectedStationID }?.id
        }
        let command = rules.command(
            for: moment,
            playing: radio.isOn,
            suspended: suspended,
            focusStationID: radio.selectedStationID
        )
        DiagnosticLog.write(.music, "timer \(moment) -> radio \(command) (on=\(radio.isOn), suspended=\(suspended))")
        switch command {
        case .leaveAlone:
            break
        case .play(let stationID, let volume):
            suspended = false
            radio.play(stationID: stationID, volume: volume)
        case .suspend:
            suspended = true
            radio.stop()
        case .stop:
            suspended = false
            radio.stop()
        }
    }
}
