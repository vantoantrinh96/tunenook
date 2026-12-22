import Testing
@testable import TuneNook

@MainActor
struct WindowNavigationTests {
    @Test func opensOnFocusWithProgressFolded() {
        let navigation = WindowNavigation(defaults: TestDefaults.make())
        #expect(navigation.screen == .focus)
        #expect(navigation.filter == .all)
        #expect(!navigation.progressOpen)
    }

    @Test func todayCardOpensProgressAndItStaysOpenNextTime() {
        let defaults = TestDefaults.make()
        let navigation = WindowNavigation(defaults: defaults)
        navigation.showProgress()
        #expect(navigation.screen == .tasks)
        #expect(navigation.progressOpen)
        #expect(navigation.scrollsToProgress)
        #expect(WindowNavigation(defaults: defaults).progressOpen)
    }
}
