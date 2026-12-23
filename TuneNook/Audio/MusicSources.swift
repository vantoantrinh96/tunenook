import Foundation
import Observation

/// A source of music the timer rules can pause and turn down. The YouTube Music player conforms.
@MainActor
protocol YouTubePlayback: AnyObject {
    var isPlaying: Bool { get }
    func resume()
    func pause()
    /// Turns the music off and forgets the song, so nothing is left to resume.
    func stop()
    /// 0…1, on top of the page's own volume. Lasts until changed, across songs and page loads.
    func setVolume(_ volume: Float)
}

enum MusicSource: String, CaseIterable, Sendable {
    case radio
    case youtube

    var title: String {
        switch self {
        case .radio: "Radio"
        case .youtube: "YouTube Music"
        }
    }
}

/// Keeps one source sounding at a time and remembers which one the Focus screen shows.
@MainActor
@Observable
final class MusicSources {
    static let shownKey = "music.shownSource"
    static let volumeKey = "music.userVolume"

    /// The source the Focus screen browses. Remembered between launches.
    var shown: MusicSource {
        didSet { defaults.set(shown.rawValue, forKey: Self.shownKey) }
    }
    /// The source that played last.
    private(set) var active: MusicSource = .radio
    /// Whether there is music to control: from the first play until the user stops it. Pausing keeps it.
    private(set) var hasSession = false

    /// How loud the user wants every source, 0…1. The timer rules turn it down from there.
    var volume: Float {
        get { userVolume }
        set {
            let value = Self.clamped(newValue)
            guard value != userVolume else { return }
            userVolume = value
            defaults.set(value, forKey: Self.volumeKey)
            onVolumeChange?(value)
        }
    }
    private var userVolume: Float
    @ObservationIgnored var onVolumeChange: ((Float) -> Void)?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let stopRadio: () -> Void
    @ObservationIgnored private let pauseYouTube: () -> Void
    @ObservationIgnored private let onWillPlay: (MusicSource) -> Void

    init(
        defaults: UserDefaults = .standard,
        stopRadio: @escaping () -> Void,
        pauseYouTube: @escaping () -> Void,
        onWillPlay: @escaping (MusicSource) -> Void = { _ in }
    ) {
        self.onWillPlay = onWillPlay
        self.defaults = defaults
        self.stopRadio = stopRadio
        self.pauseYouTube = pauseYouTube
        self.shown = defaults.string(forKey: Self.shownKey).flatMap(MusicSource.init(rawValue:)) ?? .radio
        self.userVolume = Self.clamped((defaults.object(forKey: Self.volumeKey) as? NSNumber)?.floatValue ?? 1)
    }

    private static func clamped(_ volume: Float) -> Float {
        volume.isFinite ? min(1, max(0, volume)) : 1
    }

    /// Call right before a source starts playing: the other one goes quiet.
    func willPlay(_ source: MusicSource) {
        DiagnosticLog.write(.music, "\(source.rawValue) will play (active was \(active.rawValue))")
        active = source
        hasSession = true
        onWillPlay(source)
        switch source {
        case .youtube: stopRadio()
        case .radio: pauseYouTube()
        }
    }

    /// The user stopped the music: no player bar, no Now Playing card, and media keys do nothing.
    func endSession() {
        hasSession = false
    }

    /// After sign-out: the radio is the source again. A radio that was the source keeps its session.
    func resetToRadio() {
        if active == .youtube { endSession() }
        active = .radio
        shown = .radio
    }
}
