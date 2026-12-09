import Foundation
import Observation

/// A source of music the timer rules can pause and turn down. The YouTube Music player conforms.
@MainActor
protocol YouTubePlayback: AnyObject {
    var isPlaying: Bool { get }
    func resume()
    func pause()
    /// 0…1, on top of the page's own volume. Lasts until changed, across songs and page loads.
    func setVolume(_ volume: Float)
}

enum MusicSource: String, Sendable {
    case radio
    case youtube
}

/// Keeps one source sounding at a time and remembers which one the music panel shows.
@MainActor
@Observable
final class MusicSources {
    static let shownKey = "music.shownSource"

    /// The source the music panel shows. Remembered between launches.
    var shown: MusicSource {
        didSet { defaults.set(shown.rawValue, forKey: Self.shownKey) }
    }
    /// The source that played last.
    private(set) var active: MusicSource = .radio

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
    }

    /// Call right before a source starts playing: the other one goes quiet.
    func willPlay(_ source: MusicSource) {
        DiagnosticLog.write(.music, "\(source.rawValue) will play (active was \(active.rawValue))")
        active = source
        onWillPlay(source)
        switch source {
        case .youtube: stopRadio()
        case .radio: pauseYouTube()
        }
    }

    /// After sign-out: the radio is the source again, so the media keys and Control Center follow it.
    func resetToRadio() {
        active = .radio
        shown = .radio
    }
}
