import Testing
@testable import TuneNook

@MainActor
struct MusicSourcesTests {
    @Test func playingOneStopsTheOther() {
        var radioStops = 0
        var youtubePauses = 0
        let sources = MusicSources(defaults: TestDefaults.make(), stopRadio: { radioStops += 1 }, pauseYouTube: { youtubePauses += 1 })
        #expect(sources.active == .radio)
        sources.willPlay(.youtube)
        #expect(radioStops == 1)
        #expect(youtubePauses == 0)
        #expect(sources.active == .youtube)
        sources.willPlay(.radio)
        #expect(youtubePauses == 1)
        #expect(radioStops == 1)
        #expect(sources.active == .radio)
    }

    @Test func shownSourceIsRemembered() {
        let defaults = TestDefaults.make()
        let first = MusicSources(defaults: defaults, stopRadio: {}, pauseYouTube: {})
        #expect(first.shown == .radio)
        first.shown = .youtube
        let second = MusicSources(defaults: defaults, stopRadio: {}, pauseYouTube: {})
        #expect(second.shown == .youtube)
    }
}
