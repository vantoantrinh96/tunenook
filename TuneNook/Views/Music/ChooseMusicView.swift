import SwiftUI

/// Suggestions and search for YouTube Music; picking a row plays it.
struct ChooseMusicView: View {
    @Environment(MusicSearchModel.self) private var search
    @Environment(YouTubeMusicPlayer.self) private var player
    @Environment(MusicSources.self) private var sources
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        @Bindable var search = search
        VStack(alignment: .leading, spacing: 12) {
            TextField("Search songs, artists…", text: $search.query)
                .textFieldStyle(.roundedBorder)

            if search.showsSuggestions {
                Text("Suggestions for focus")
                    .font(.headline)
                section(items: search.suggestions, load: search.suggestionsLoad)
            } else {
                section(items: search.results, load: search.resultsLoad)
            }
        }
        .padding(16)
        .frame(minWidth: 360, minHeight: 360)
    }

    @ViewBuilder
    private func section(items: [YTMItem], load: MusicSearchModel.Load) -> some View {
        if load == .failed && search.showsSuggestions {
            Button("Try again") { Task { await search.loadSuggestions() } }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if load == .loading && items.isEmpty {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { item in
                        Button { choose(item) } label: { ItemRow(item: item) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func choose(_ item: YTMItem) {
        player.play(item)
        sources.shown = .youtube
        // The menu bar shows what's playing; closing confirms the pick.
        dismissWindow(id: WindowID.chooseMusic)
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
