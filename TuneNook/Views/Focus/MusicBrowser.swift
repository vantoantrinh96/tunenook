import SwiftUI

/// Picks what to play. Browsing a source doesn't change what is playing.
struct MusicBrowser: View {
    var searching: FocusState<Bool>.Binding
    @Environment(MusicSources.self) private var sources

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            FlowLayout {
                ForEach(MusicSource.allCases, id: \.self) { source in
                    ChipButton(selected: sources.shown == source) { sources.shown = source } label: {
                        Image(systemName: source.symbol).foregroundStyle(source.tint)
                        Text(source.title)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Source")
            switch sources.shown {
            case .radio: StationGrid()
            case .youtube: YouTubeMusicBrowser(searching: searching)
            }
        }
    }
}

private extension MusicSource {
    var symbol: String {
        switch self {
        case .radio: "dot.radiowaves.left.and.right"
        case .youtube: "play.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .radio: .blue
        case .youtube: .red
        }
    }
}

// MARK: - Radio

private struct StationGrid: View {
    @Environment(RadioPlayer.self) private var radio
    @Environment(MusicSources.self) private var sources

    var body: some View {
        if radio.stations.isEmpty {
            Text("No stations").foregroundStyle(.secondary)
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 8)], spacing: 8) {
                ForEach(radio.stations) { station in
                    tile(station)
                }
            }
        }
    }

    private func tile(_ station: RadioStation) -> some View {
        let current = sources.hasSession && sources.active == .radio && radio.currentStation?.id == station.id
        return Button { radio.pick(station.id) } label: {
            HStack(spacing: 10) {
                StationIcon(station: station, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(station.name).fontWeight(.medium).lineLimit(1)
                    Text(station.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if current, radio.isOn {
                    Image(systemName: "waveform").foregroundStyle(.orange).accessibilityLabel("Playing")
                }
            }
            .padding(9)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                if current { RoundedRectangle(cornerRadius: 10).strokeBorder(.orange) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Play \(station.name): \(station.subtitle)")
    }
}

/// The station's symbol on a color of its own, taken from the topic palette.
struct StationIcon: View {
    let station: RadioStation
    let size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.2)
            .fill(color.gradient)
            .overlay(Image(systemName: station.symbol).font(.system(size: size * 0.42)).foregroundStyle(.white))
            .frame(width: size, height: size)
    }

    private var color: Color {
        // Not hashValue, which changes on every launch.
        let sum = station.id.unicodeScalars.reduce(0) { $0 &* 31 &+ Int($1.value) }
        return Color(hex: TopicPalette.colors[abs(sum % TopicPalette.colors.count)])
    }
}

// MARK: - YouTube Music

private struct YouTubeMusicBrowser: View {
    var searching: FocusState<Bool>.Binding
    @Environment(YouTubeAccount.self) private var account
    @Environment(MusicSearchModel.self) private var search
    @Environment(YouTubeMusicPlayer.self) private var player
    @Environment(MusicSources.self) private var sources
    @Environment(\.openWindow) private var openWindow
    @State private var linkModel = YouTubeLinkModel()
    /// Changed to get a fresh text field; see `play`.
    @State private var fieldID = 0

    var body: some View {
        switch account.state {
        case .signedOut:
            VStack(alignment: .leading, spacing: 8) {
                Text("Sign in to play music from YouTube Music.").foregroundStyle(.secondary)
                Button("Sign in to YouTube Music") {
                    openWindow(id: WindowID.youtubeSignIn)
                    activateApp()
                }
            }
        case .checking:
            ProgressView().controlSize(.small)
        case .expired:
            VStack(alignment: .leading, spacing: 8) {
                Text("Your session expired.").foregroundStyle(.secondary)
                OpenSettingsButton { Text("Sign in again in Settings") }
            }
        case .signedIn:
            browser
        }
    }

    private var browser: some View {
        @Bindable var search = search
        return VStack(alignment: .leading, spacing: 14) {
            TextField("Search songs, artists… or paste a YouTube link", text: $search.query)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused(searching)
                .onSubmit { if let item = linkModel.item { play(item) } }
                .onExitCommand {
                    search.query = ""
                    searching.wrappedValue = false
                }
                .id(fieldID)
            if search.isLink, let item = linkModel.item {
                LinkCard(item: item, lookup: linkModel.lookup, play: play)
            } else if search.showsSuggestions {
                covers
            } else {
                results
            }
        }
        .onAppear { linkModel.text = search.query }
        .onChange(of: search.query) { _, query in linkModel.text = query }
    }

    /// The field is done with once something plays, so it goes back to suggestions. A text field
    /// emptied by code keeps the scroll offset of a long link, which cuts off the start of the
    /// placeholder; a new field starts unscrolled.
    private func play(_ item: YTMItem) {
        search.query = ""
        fieldID += 1
        searching.wrappedValue = false
        player.play(item)
    }

    // MARK: Covers

    @ViewBuilder
    private var covers: some View {
        let picks = QuickPicks.picks(from: search.suggestions, excluding: player.current)
        HStack(alignment: .firstTextBaseline) {
            Text(player.current == nil ? "Quick picks for focus" : "Switch to")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            if search.suggestionsLoad == .loading {
                ProgressView().controlSize(.small)
            } else {
                Button(search.suggestionsLoad == .failed ? "Couldn't load suggestions. Try again" : "Refresh") {
                    Task { await search.loadSuggestions() }
                }
                .buttonStyle(.borderless)
            }
        }
        if picks.isEmpty, player.current == nil {
            if search.suggestionsLoad == .loaded {
                Text("No suggestions right now.").foregroundStyle(.secondary)
            }
        } else {
            HStack(alignment: .top, spacing: 16) {
                if let current = player.current {
                    currentCover(current)
                }
                ForEach(picks) { item in
                    Button { play(item) } label: {
                        CoverTile(url: item.thumbnailURL, title: item.title, subtitle: item.kindLabel, playing: false)
                    }
                    .buttonStyle(.plain)
                    .help("Play \(item.title)")
                }
                // Keeps covers the same size when there are fewer than a full row.
                ForEach(0..<max(0, QuickPicks.count - picks.count - (player.current == nil ? 0 : 1)), id: \.self) { _ in
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                }
            }
        }
    }

    /// The song in the player. Once the radio has taken over, or it failed to load, a click
    /// brings it back: the player bar can't then.
    @ViewBuilder
    private func currentCover(_ current: YTMItem) -> some View {
        let failed = if case .failed = player.status { true } else { false }
        let active = sources.hasSession && sources.active == .youtube && !failed
        let tile = CoverTile(
            url: player.state.artworkURL ?? current.thumbnailURL,
            title: player.state.title.isEmpty ? current.title : player.state.title,
            subtitle: player.state.artist.isEmpty ? current.subtitle : player.state.artist,
            playing: active)
        if active {
            tile.help("Playing now")
        } else {
            Button { failed ? player.play(current) : player.resume() } label: { tile }
                .buttonStyle(.plain)
                .help(failed ? "Try again" : "Resume \(current.title)")
        }
    }

    // MARK: Results

    @ViewBuilder
    private var results: some View {
        if search.results.isEmpty {
            switch search.resultsLoad {
            case .idle, .loading: ProgressView().controlSize(.small)
            case .loaded: Text("No results.").foregroundStyle(.secondary)
            case .failed: Text("Couldn't search YouTube Music.").foregroundStyle(.secondary)
            }
        } else {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(search.results) { item in
                    Button { play(item) } label: { ItemRow(item: item) }
                        .buttonStyle(.plain)
                }
            }
        }
    }
}

private extension YTMItem {
    var kindLabel: String {
        switch kind {
        case .playlist: String(localized: "Playlist")
        case .song: durationText ?? String(localized: "Song")
        case .video: durationText ?? String(localized: "Video")
        }
    }
}

private struct CoverTile: View {
    let url: URL?
    let title: String
    let subtitle: String
    let playing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Artwork(url: url, cornerRadius: 8)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if playing { RoundedRectangle(cornerRadius: 10).strokeBorder(.orange, lineWidth: 2).padding(-3) }
                }
            Text(title).font(.callout.weight(.medium)).lineLimit(1)
            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// An image that fills whatever frame it is given.
struct Artwork: View {
    let url: URL?
    var cornerRadius: CGFloat = 6

    var body: some View {
        Color.secondary.opacity(0.2)
            .overlay {
                AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
    }
}

/// Which suggestions the cover row offers, without the one playing, which has its own place there.
enum QuickPicks {
    /// Covers in the row, the playing one included.
    static let count = 5

    static func picks(from suggestions: [YTMItem], excluding playing: YTMItem?) -> [YTMItem] {
        Array(suggestions.filter { $0.id != playing?.id }.prefix(playing == nil ? count : count - 1))
    }
}

/// The video or playlist a pasted link points at, with a Play button.
private struct LinkCard: View {
    let item: YTMItem
    let lookup: YouTubeLinkModel.Lookup
    let play: (YTMItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ItemRow(item: item)
                if lookup == .loading {
                    ProgressView().controlSize(.small)
                }
                Button("Play") { play(item) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            if lookup == .notFound {
                Text("YouTube couldn't find this. It may be private or deleted, but you can still try to play it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct ItemRow: View {
    let item: YTMItem

    var body: some View {
        HStack(spacing: 10) {
            AsyncImage(url: item.thumbnailURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.secondary.opacity(0.2)
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 4))

            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(1)
                Text(item.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let duration = item.durationText {
                Text(duration)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else if item.kind == .playlist {
                Text("Playlist")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }
}
