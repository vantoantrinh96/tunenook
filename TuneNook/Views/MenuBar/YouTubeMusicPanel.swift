import SwiftUI

/// Now-playing controls for YouTube Music in the menu bar popover.
struct YouTubeMusicPanel: View {
    @Environment(YouTubeMusicPlayer.self) private var player
    @Environment(YouTubeAccount.self) private var account
    @Environment(\.openWindow) private var openWindow
    @State private var scrubbing: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // An expiry mid-song keeps the controls, so the song can still be paused or skipped.
            if account.state == .expired {
                Text("Your session expired.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                OpenSettingsButton { Text("Sign in again in Settings") }
            }
            if player.current == nil {
                if account.state != .expired {
                    Text("Pick something to play")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else {
                nowPlaying
                if case .failed(let message) = player.status {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }
            Button("Choose music") {
                openWindow(id: WindowID.chooseMusic)
                activateApp()
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
    }

    private var title: String { player.state.title.isEmpty ? (player.current?.title ?? "") : player.state.title }
    private var artist: String { player.state.artist.isEmpty ? (player.current?.subtitle ?? "") : player.state.artist }

    @ViewBuilder
    private var nowPlaying: some View {
        HStack(spacing: 10) {
            AsyncImage(url: player.state.artworkURL ?? player.current?.thumbnailURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.secondary.opacity(0.2)
            }
            .frame(width: 36, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 4))

            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout).lineLimit(1)
                Text(artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }

        let duration = player.state.duration
        if duration > 0 {
            Slider(
                value: Binding(get: { scrubbing ?? min(player.state.currentTime, duration) }, set: { scrubbing = $0 }),
                in: 0...duration
            ) { editing in
                if !editing, let target = scrubbing {
                    player.seek(to: target)
                    scrubbing = nil
                }
            }
            .controlSize(.small)
            HStack {
                Text(Self.clock(scrubbing ?? player.state.currentTime))
                Spacer()
                Text(Self.clock(duration))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }

        HStack(spacing: 18) {
            Spacer()
            Button(action: player.previous) { Image(systemName: "backward.fill") }
                .help("Previous")
            if player.status == .loading {
                ProgressView().controlSize(.small)
                    .frame(width: 24, height: 24)
            } else {
                Button(action: player.togglePlayPause) {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.title)
                }
                .help(player.isPlaying ? "Pause" : "Play")
            }
            Button(action: player.next) { Image(systemName: "forward.fill") }
                .help("Next")
            Spacer()
        }
        .buttonStyle(.borderless)
    }

    static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
