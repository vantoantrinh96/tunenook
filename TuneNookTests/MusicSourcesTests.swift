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

    @Test func sessionLastsFromPlayToStop() {
        let sources = MusicSources(defaults: TestDefaults.make(), stopRadio: {}, pauseYouTube: {})
        #expect(!sources.hasSession)
        sources.willPlay(.radio)
        #expect(sources.hasSession)
        sources.endSession()
        #expect(!sources.hasSession)
    }

    @Test func signOutEndsOnlyAYouTubeSession() {
        let sources = MusicSources(defaults: TestDefaults.make(), stopRadio: {}, pauseYouTube: {})
        sources.willPlay(.youtube)
        sources.resetToRadio()
        #expect(!sources.hasSession)
        sources.willPlay(.radio)
        sources.resetToRadio()
        #expect(sources.hasSession)
    }

    @Test func volumeIsRememberedClampedAndReported() {
        let defaults = TestDefaults.make()
        let sources = MusicSources(defaults: defaults, stopRadio: {}, pauseYouTube: {})
        var reported: [Float] = []
        sources.onVolumeChange = { reported.append($0) }
        #expect(sources.volume == 1)
        sources.volume = 0.4
        #expect(reported == [0.4])
        #expect(MusicSources(defaults: defaults, stopRadio: {}, pauseYouTube: {}).volume == 0.4)
        sources.volume = 2
        #expect(sources.volume == 1)
        sources.volume = -1
        #expect(sources.volume == 0)
        #expect(MusicSources(defaults: defaults, stopRadio: {}, pauseYouTube: {}).volume == 0)
    }
}
