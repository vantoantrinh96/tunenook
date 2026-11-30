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

    @Test func resetToRadioMakesRadioActiveAndShown() {
        let defaults = TestDefaults.make()
        var radioStops = 0
        var youtubePauses = 0
        let sources = MusicSources(defaults: defaults, stopRadio: { radioStops += 1 }, pauseYouTube: { youtubePauses += 1 })
        sources.willPlay(.youtube)
        sources.shown = .youtube
        sources.resetToRadio()
        #expect(sources.active == .radio)
        #expect(sources.shown == .radio)
        // Resetting doesn't start or stop anything by itself.
        #expect(radioStops == 1)
        #expect(youtubePauses == 0)
        #expect(MusicSources(defaults: defaults, stopRadio: {}, pauseYouTube: {}).shown == .radio)
    }
}
