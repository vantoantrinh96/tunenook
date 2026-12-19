import SwiftUI

/// Now-playing controls for YouTube Music in the menu bar popover.
struct YouTubeMusicPanel: View {
    @Environment(YouTubeMusicPlayer.self) private var player
    @Environment(YouTubeAccount.self) private var account
    @Environment(MusicSearchModel.self) private var search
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
                    quickPicks
                    searchField
                }
            } else {
                nowPlaying
                if case .failed(let message) = player.status {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
                switchRow
            }
        }
    }

    // MARK: - Nothing playing

    @ViewBuilder
    private var quickPicks: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Quick picks for focus")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            if search.suggestionsLoad != .loading {
                Button("Refresh") { Task { await search.loadSuggestions() } }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
        }
        let picks = QuickPicks.picks(from: search.suggestions, excluding: nil)
        if picks.isEmpty {
            Group {
                switch search.suggestionsLoad {
                case .failed:
                    Button("Couldn't load suggestions. Try again") { Task { await search.loadSuggestions() } }
                        .buttonStyle(.borderless)
                case .loaded:
                    Text("No suggestions right now.").foregroundStyle(.secondary)
                case .idle, .loading:
                    ProgressView().controlSize(.small)
                }
            }
            .font(.caption)
            .frame(maxWidth: .infinity, minHeight: 60)
        } else {
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(picks.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Spacer(minLength: 8) }
                    Button { player.play(item) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Cover(url: item.thumbnailURL, size: Self.pickSize, playBadge: true)
                            Text(item.title).font(.caption).lineLimit(1)
                            Text(kindLabel(item)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(width: Self.pickSize, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Play \(item.title)")
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// Three covers across the 268pt the popover leaves for content.
    private static let pickSize: CGFloat = 80
    private static let switchSize: CGFloat = 40

    private var searchField: some View {
        SearchFieldButton(action: openChooseMusic)
            .padding(.top, 4)
    }

    // MARK: - Playing

    /// The playing cover, ringed, then other suggestions that play at once, then search.
    private var switchRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Switch to")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 7) {
                Cover(url: player.state.artworkURL ?? player.current?.thumbnailURL, size: Self.switchSize, playBadge: false)
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.orange, lineWidth: 2).padding(-3))
                    .padding(3)
                    .help("Playing now")
                ForEach(QuickPicks.picks(from: search.suggestions, excluding: player.current)) { item in
                    Button { player.play(item) } label: { Cover(url: item.thumbnailURL, size: Self.switchSize, playBadge: true) }
                        .buttonStyle(.plain)
                        .help("Play \(item.title)")
                }
                Button(action: openChooseMusic) {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(.quaternary.opacity(0.5))
                        .overlay(Image(systemName: "magnifyingglass").foregroundStyle(.secondary))
                        .frame(width: Self.switchSize, height: Self.switchSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Search or browse")
                Spacer(minLength: 0)
            }
        }
        .padding(.top, 4)
    }

    /// The menu opens at the pointer, which is on the button that was clicked.
    private func showAirPlay() {
        let point = NSEvent.mouseLocation
        player.showAirPlayPicker(at: NSRect(x: point.x - 12, y: point.y - 12, width: 24, height: 24))
    }

    private func openChooseMusic() {
        openWindow(id: WindowID.chooseMusic)
        activateApp()
    }

    private func kindLabel(_ item: YTMItem) -> String {
        switch item.kind {
        case .playlist: String(localized: "Playlist")
        case .song: item.durationText ?? String(localized: "Song")
        case .video: item.durationText ?? String(localized: "Video")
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
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.medium)).lineLimit(1)
                Text(artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }

        let duration = player.state.duration
        if duration > 0 {
            // The page reports about every 2 s while hidden; tick every second in between.
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let now = PlaybackClock.time(of: player.state, reportedAt: player.stateReportedAt, now: context.date)
                VStack(alignment: .leading, spacing: 8) {
                    Slider(
                        value: Binding(get: { scrubbing ?? min(now, duration) }, set: { scrubbing = $0 }),
                        in: 0...duration
                    ) { editing in
                        if !editing, let target = scrubbing {
                            player.seek(to: target)
                            scrubbing = nil
                        }
                    }
                    .controlSize(.small)
                    HStack {
                        Text(PlaybackClock.text(scrubbing ?? now))
                        Spacer()
                        Text(PlaybackClock.text(duration))
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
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
        .overlay(alignment: .trailing) {
            // Only when there is a device to pick, or one is playing.
            if player.isAirPlayAvailable || player.state.isAirPlaying {
                Button(action: showAirPlay) {
                    Image(systemName: "airplayaudio")
                        .foregroundStyle(player.state.isAirPlaying ? Color.accentColor : Color.secondary)
                }
                .help("AirPlay")
            }
        }
        .buttonStyle(.borderless)
    }

}

/// A square cover; `playBadge` marks it as something a click plays.
private struct Cover: View {
    let url: URL?
    let size: CGFloat
    let playBadge: Bool

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Color.secondary.opacity(0.2)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(alignment: .bottomTrailing) {
            if playBadge {
                Image(systemName: "play.fill")
                    .font(.system(size: 7))
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .background(.black.opacity(0.55), in: Circle())
                    .padding(3)
            }
        }
    }
}

/// Which suggestions the menu bar offers: the first few, without the one playing.
enum QuickPicks {
    static let count = 3

    static func picks(from suggestions: [YTMItem], excluding playing: YTMItem?) -> [YTMItem] {
        Array(suggestions.filter { $0.id != playing?.id }.prefix(count))
    }
}

/// Looks like a search field; opens the Choose music window, where typing happens.
private struct SearchFieldButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                Text("Search songs, artists…")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.forward.app")
                    .foregroundStyle(.tertiary)
                    .opacity(hovering ? 1 : 0)
            }
            .font(.callout)
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(Color(nsColor: .textBackgroundColor).opacity(hovering ? 1 : 0.7),
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color(nsColor: .separatorColor)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Search YouTube Music")
    }
}
