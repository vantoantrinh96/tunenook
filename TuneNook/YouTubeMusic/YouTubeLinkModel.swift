import Foundation
import Observation

/// Title, channel and thumbnail of a linked video or playlist.
struct LinkDetails: Equatable, Sendable {
    let title: String
    let author: String
    let thumbnailURL: URL?
}

enum LinkLookupError: Error, Equatable {
    /// YouTube says there is no such public video or playlist (deleted, private or a mix it can't describe).
    case notFound
    /// The lookup didn't get an answer, for example no network.
    case failed
}

/// A YouTube link typed in the music field: checks it as it changes and, when it is valid,
/// gives an item to play. Looking up the title is only for show: Play works without it.
@MainActor
@Observable
final class YouTubeLinkModel {
    enum Lookup: Equatable { case idle, loading, found, notFound, failed }

    typealias Fetch = @Sendable (URL) async throws(LinkLookupError) -> LinkDetails

    var text: String = "" {
        didSet { if text != oldValue { textChanged() } }
    }

    private(set) var link: YouTubeLink?
    private(set) var details: LinkDetails?
    private(set) var lookup: Lookup = .idle

    /// What Play starts, or nil while the field holds no valid link.
    var item: YTMItem? {
        guard let link else { return nil }
        if let details {
            return link.item(title: details.title, subtitle: details.author, thumbnailURL: details.thumbnailURL)
        }
        return link.item(
            title: link.videoID == nil ? String(localized: "YouTube playlist") : String(localized: "YouTube video"),
            subtitle: String(localized: "From link"), thumbnailURL: nil)
    }

    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var lookupTask: Task<Void, Never>?

    init(fetch: @escaping Fetch = YouTubeLinkModel.oEmbed, debounce: Duration = .milliseconds(300)) {
        self.fetch = fetch
        self.debounce = debounce
    }

    func clear() { text = "" }

    private func textChanged() {
        let parsed = YouTubeLink.parse(text)
        guard parsed != link else { return }
        lookupTask?.cancel()
        link = parsed
        details = nil
        guard let parsed else {
            lookupTask = nil
            lookup = .idle
            return
        }
        lookup = .loading
        lookupTask = Task { [weak self, fetch, debounce] in
            if debounce > .zero { try? await Task.sleep(for: debounce) }
            guard !Task.isCancelled else { return }
            let result: Result<LinkDetails, LinkLookupError>
            do throws(LinkLookupError) {
                result = .success(try await fetch(parsed.oEmbedURL))
            } catch {
                result = .failure(error)
            }
            guard let self, !Task.isCancelled, self.link == parsed else { return }
            switch result {
            case .success(let found):
                self.details = found
                self.lookup = .found
            case .failure(let error):
                // oEmbed can't describe auto-made playlists such as mixes (RD…), so a missing
                // playlist only means "no details"; a missing video is worth a warning.
                self.lookup = error == .notFound && parsed.videoID != nil ? .notFound : .failed
            }
        }
    }

    /// Asks YouTube's public oEmbed endpoint; it needs no sign-in or API key.
    nonisolated static let oEmbed: Fetch = { url throws(LinkLookupError) in
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(from: url)
        } catch {
            throw .failed
        }
        guard let http = response as? HTTPURLResponse else { throw .failed }
        switch http.statusCode {
        case 200: break
        case 400, 404: throw .notFound
        default: throw .failed
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = json["title"] as? String, !title.isEmpty
        else { throw .failed }
        return LinkDetails(
            title: title,
            author: json["author_name"] as? String ?? "",
            thumbnailURL: (json["thumbnail_url"] as? String).flatMap(URL.init(string:)))
    }
}
