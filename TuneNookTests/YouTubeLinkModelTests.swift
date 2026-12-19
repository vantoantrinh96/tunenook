import Foundation
import Testing
@testable import TuneNook

private final class Fetches: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL] = []
    func add(_ url: URL) { lock.lock(); stored.append(url); lock.unlock() }
    var all: [URL] { lock.lock(); defer { lock.unlock() }; return stored }
}

@MainActor
struct YouTubeLinkModelTests {
    private let link = "https://youtu.be/dQw4w9WgXcQ"
    private let details = LinkDetails(title: "Song", author: "Artist", thumbnailURL: URL(string: "https://i.ytimg.com/x.jpg"))

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func emptyFieldHasNoItem() {
        let model = YouTubeLinkModel(fetch: { _ throws(LinkLookupError) in self.details }, debounce: .zero)
        #expect(model.item == nil)
        model.text = "   "
        #expect(model.item == nil)
    }

    @Test func invalidTextHasNoItemAndNoLookup() async {
        let fetches = Fetches()
        let model = YouTubeLinkModel(fetch: { url throws(LinkLookupError) in fetches.add(url); return self.details }, debounce: .zero)
        model.text = "https://vimeo.com/1"
        #expect(model.item == nil)
        #expect(model.lookup == .idle)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(fetches.all.isEmpty)
    }

    @Test func validLinkCanPlayAtOnceThenGetsDetails() async {
        let model = YouTubeLinkModel(fetch: { _ throws(LinkLookupError) in self.details }, debounce: .zero)
        model.text = link
        #expect(model.item?.videoID == "dQw4w9WgXcQ")
        #expect(model.lookup == .loading)
        await waitUntil { model.lookup == .found }
        #expect(model.item?.title == "Song")
        #expect(model.item?.subtitle == "Artist")
        #expect(model.item?.thumbnailURL == details.thumbnailURL)
    }

    @Test func failedLookupStillAllowsPlay() async {
        let model = YouTubeLinkModel(fetch: { _ throws(LinkLookupError) in throw .failed }, debounce: .zero)
        model.text = link
        await waitUntil { model.lookup == .failed }
        #expect(model.item?.videoID == "dQw4w9WgXcQ")
    }

    @Test func notFoundIsReportedButPlayStays() async {
        let model = YouTubeLinkModel(fetch: { _ throws(LinkLookupError) in throw .notFound }, debounce: .zero)
        model.text = link
        await waitUntil { model.lookup == .notFound }
        #expect(model.item != nil)
    }

    @Test func missingPlaylistIsNotReportedAsNotFound() async {
        let model = YouTubeLinkModel(fetch: { _ throws(LinkLookupError) in throw .notFound }, debounce: .zero)
        model.text = "https://music.youtube.com/watch?list=RDCLAK5uy_abc"
        await waitUntil { model.lookup != .loading }
        #expect(model.lookup == .failed)
        #expect(model.item?.playlistID == "RDCLAK5uy_abc")
    }

    @Test func sameLinkInAnotherFormDoesNotLookUpAgain() async {
        let fetches = Fetches()
        let model = YouTubeLinkModel(fetch: { url throws(LinkLookupError) in fetches.add(url); return self.details }, debounce: .zero)
        model.text = link
        await waitUntil { model.lookup == .found }
        model.text = link + " "
        #expect(model.lookup == .found)
        #expect(fetches.all.count == 1)
    }

    @Test func changingTheLinkDropsOldDetails() async {
        let model = YouTubeLinkModel(fetch: { url throws(LinkLookupError) in
            if url.absoluteString.contains("dQw4w9WgXcQ") { return self.details }
            try? await Task.sleep(for: .seconds(5))
            throw .failed
        }, debounce: .zero)
        model.text = link
        await waitUntil { model.lookup == .found }
        model.text = "https://www.youtube.com/playlist?list=PL123"
        #expect(model.lookup == .loading)
        #expect(model.item?.kind == .playlist)
        #expect(model.item?.title != "Song")
        model.clear()
        #expect(model.item == nil)
        #expect(model.lookup == .idle)
    }
}
