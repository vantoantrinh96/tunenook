import SwiftUI

/// The timer first, music below it, and the player along the bottom while there is music.
struct FocusView: View {
    @Environment(MusicSources.self) private var sources
    @FocusState private var searching: Bool

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    TimerHero(
                        toggleShortcut: searching ? nil : KeyboardShortcut(.space, modifiers: []),
                        ringSize: min(340, max(220, proxy.size.width * 0.42)))
                        .padding(.vertical, 8)
                    Divider()
                    MusicBrowser(searching: $searching)
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    // A click outside the search field leaves it, so Space is the timer's again.
                    Color.clear.contentShape(Rectangle()).onTapGesture { searching = false }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if sources.hasSession {
                    PlayerBar()
                        .padding(.horizontal, 16)
                        .padding(.bottom, 14)
                }
            }
        }
        .navigationTitle("Focus")
        .onAppear {
            // AppKit focuses the first text field of a window that opens.
            Task { searching = false }
        }
    }
}
