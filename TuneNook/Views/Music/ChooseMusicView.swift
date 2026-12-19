import SwiftUI

/// One field for search or a pasted YouTube link, plus suggestions; picking a row plays it.
struct ChooseMusicView: View {
    @Environment(MusicSearchModel.self) private var search
    @Environment(YouTubeMusicPlayer.self) private var player
    @Environment(MusicSources.self) private var sources
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var linkModel = YouTubeLinkModel()
    /// Changed to get a fresh text field; see `playLink`.
    @State private var fieldID = 0

    var body: some View {
        @Bindable var search = search
        VStack(alignment: .leading, spacing: 12) {
            TextField("Search or paste a YouTube link", text: $search.query)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if let item = linkModel.item { playLink(item) } }
                .id(fieldID)

            if search.isLink, let item = linkModel.item {
                LinkCard(item: item, lookup: linkModel.lookup, play: playLink)
                Spacer(minLength: 0)
            } else if search.showsSuggestions {
                Text("Suggestions for focus")
                    .font(.headline)
                section(items: search.suggestions, load: search.suggestionsLoad)
            } else {
                section(items: search.results, load: search.resultsLoad)
            }
        }
        .padding(16)
        .frame(minWidth: 360, minHeight: 360)
        .onAppear { linkModel.text = search.query }
        .onChange(of: search.query) { _, query in linkModel.text = query }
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

    /// A link is done with once it plays, so the field goes back to suggestions next time.
    /// The window is reused, and a text field emptied by code keeps the scroll offset of the
    /// long link, which cuts off the start of the placeholder; a new field starts unscrolled.
    private func playLink(_ item: YTMItem) {
        search.query = ""
        fieldID += 1
        choose(item)
    }

    private func choose(_ item: YTMItem) {
        player.play(item)
        sources.shown = .youtube
        // The menu bar shows what's playing; closing confirms the pick.
        dismissWindow(id: WindowID.chooseMusic)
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
