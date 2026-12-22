import AppKit
import SwiftUI

/// Controls for the source that played last, whichever one is being browsed.
struct PlayerBar: View {
    @Environment(MusicSources.self) private var sources
    @Environment(\.stopMusic) private var stopMusic

    var body: some View {
        HStack(spacing: 16) {
            switch sources.active {
            case .radio: RadioControls()
            case .youtube: YouTubeControls()
            }
            Button { stopMusic() } label: { Label("Stop", systemImage: "stop.fill") }
                .help("Stop the music and remove it from the macOS menu bar")
                .accessibilityLabel("Stop music")
        }
        .padding(.horizontal, 16)
        .frame(height: 68)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
    }
}

private struct TrackLabel: View {
    let title: String
    let subtitle: String
    var isError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).lineLimit(1)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(isError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .lineLimit(isError ? 2 : 1)
        }
        .frame(width: 160, alignment: .leading)
        .help(isError ? subtitle : title)
    }
}

/// Previous, play or pause, next, and the volume.
private struct Transport<Leading: View>: View {
    let isPlaying: Bool
    let isLoading: Bool
    let previous: () -> Void
    let toggle: () -> Void
    let next: () -> Void
    @ViewBuilder let leading: () -> Leading

    var body: some View {
        HStack(spacing: 20) {
            leading()
            Button(action: previous) { Image(systemName: "backward.fill") }
                .help("Previous")
                .accessibilityLabel("Previous")
            if isLoading {
                ProgressView().controlSize(.small).frame(width: 24, height: 24)
            } else {
                Button(action: toggle) {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .frame(width: 24, height: 24)
                }
                .help(isPlaying ? "Pause" : "Play")
                .accessibilityLabel(isPlaying ? "Pause" : "Play")
            }
            Button(action: next) { Image(systemName: "forward.fill") }
                .help("Next")
                .accessibilityLabel("Next")
            VolumeButton()
        }
        .buttonStyle(.borderless)
    }
}

private struct VolumeButton: View {
    @Environment(MusicSources.self) private var sources
    @State private var isOpen = false

    var body: some View {
        @Bindable var sources = sources
        Button { isOpen.toggle() } label: {
            Image(systemName: sources.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
        }
        .help("Volume")
        .accessibilityLabel("Volume")
        .popover(isPresented: $isOpen, arrowEdge: .top) {
            HStack(spacing: 8) {
                Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                Slider(value: $sources.volume, in: 0...1)
                    .frame(width: 140)
                    .accessibilityLabel("Volume")
                Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
            }
            .padding(12)
        }
    }
}

// MARK: - Radio

private struct RadioControls: View {
    @Environment(RadioPlayer.self) private var radio

    var body: some View {
        if let station = radio.currentStation {
            StationIcon(station: station, size: 42)
            TrackLabel(title: station.name, subtitle: statusText, isError: isError)
        }
        Transport(
            isPlaying: radio.isOn, isLoading: false,
            previous: { radio.selectStation(offset: -1) },
            toggle: radio.toggle,
            next: { radio.selectStation(offset: 1) },
            leading: { EmptyView() })
            .frame(maxWidth: .infinity)
    }

    private var isError: Bool {
        if case .failed = radio.state { true } else { false }
    }

    private var statusText: String {
        switch radio.state {
        case .stopped: "Paused"
        case .buffering: "Connecting…"
        case .playing: playingText
        case .failed(let message): message
        }
    }

    /// Says when a break rule is playing another station or a lower volume.
    private var playingText: String {
        guard let station = radio.currentStation else { return "Live" }
        if station.id != radio.selectedStationID { return "Live · break station" }
        // The rule's factor only: the user's own volume is separate.
        if radio.volume < 0.99 { return "Live · softer for the break" }
        return "Live · \(station.source)"
    }
}

// MARK: - YouTube Music

private struct YouTubeControls: View {
    @Environment(YouTubeMusicPlayer.self) private var player
    @State private var scrubbing: Double?

    var body: some View {
        Artwork(url: player.state.artworkURL ?? player.current?.thumbnailURL)
            .frame(width: 42, height: 42)
        TrackLabel(title: title, subtitle: failure ?? artist, isError: failure != nil)
        VStack(spacing: 2) {
            Transport(
                isPlaying: player.isPlaying, isLoading: player.status == .loading,
                previous: player.previous, toggle: player.togglePlayPause, next: player.next
            ) {
                // Only when there is a device to pick, or one is playing.
                if player.isAirPlayAvailable || player.state.isAirPlaying {
                    Button(action: showAirPlay) {
                        Image(systemName: "airplayaudio")
                            .foregroundStyle(player.state.isAirPlaying ? Color.accentColor : Color.primary)
                    }
                    .help("AirPlay")
                    .accessibilityLabel("AirPlay")
                }
            }
            scrubber
        }
        .frame(maxWidth: .infinity)
    }

    private var title: String { player.state.title.isEmpty ? (player.current?.title ?? "") : player.state.title }
    private var artist: String { player.state.artist.isEmpty ? (player.current?.subtitle ?? "") : player.state.artist }

    private var failure: String? {
        if case .failed(let message) = player.status { message } else { nil }
    }

    @ViewBuilder
    private var scrubber: some View {
        let duration = player.state.duration
        if duration > 0 {
            // The page reports about every 2 s while hidden; tick every second in between.
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let now = scrubbing ?? min(duration, PlaybackClock.time(
                    of: player.state, reportedAt: player.stateReportedAt, now: context.date))
                HStack(spacing: 8) {
                    Text(PlaybackClock.text(now))
                    Slider(value: Binding(get: { now }, set: { scrubbing = $0 }), in: 0...duration) { editing in
                        if !editing, let target = scrubbing {
                            player.seek(to: target)
                            scrubbing = nil
                        }
                    }
                    .controlSize(.mini)
                    .accessibilityLabel("Position")
                    Text("-" + PlaybackClock.text(max(0, duration - now)))
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }

    /// The menu opens at the pointer, which is on the button that was clicked.
    private func showAirPlay() {
        let point = NSEvent.mouseLocation
        player.showAirPlayPicker(at: NSRect(x: point.x - 12, y: point.y - 12, width: 24, height: 24))
    }
}
