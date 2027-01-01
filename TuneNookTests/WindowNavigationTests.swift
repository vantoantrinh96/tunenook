import Foundation
import Testing
@testable import TuneNook

@MainActor
struct WindowNavigationTests {
    @Test func opensOnFocusWithProgressFolded() {
        let navigation = WindowNavigation(defaults: TestDefaults.make())
        #expect(navigation.screen == .focus)
        #expect(!navigation.progressOpen)
    }

    /// The filter is the facade's, which lives as long as the navigation does.
    @Test func opensOnAllTopics() throws {
        let temporary = try TemporaryStore(now: .now)
        #expect(TaskStore(store: temporary.store).filter == .all)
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

struct WindowIdentifierTests {
    @Test(arguments: [
        ("main", true), ("main-AppWindow-1", true),
        ("main-other", false), ("youtube-sign-in", false), (nil, false),
    ] as [(String?, Bool)])
    func matchesTheMainWindow(identifier: String?, expected: Bool) {
        #expect(isWindow(identifier, for: WindowID.main) == expected)
    }
}
