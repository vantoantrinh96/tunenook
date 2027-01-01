import func CoreBindings.iconRules
import Foundation
import Testing
@testable import TuneNook

@MainActor
struct RewardsTests {
    func makeStore() -> RewardStore {
        let defaults = TestDefaults.make()
        return RewardStore(defaults: defaults)
    }

    @Test func classicIconIsAlwaysUnlocked() {
        let store = makeStore()
        #expect(store.isUnlocked(.classic))
        #expect(store.selectedIcon == .classic)
    }

    @Test func firstSessionUnlocksStopwatch() {
        let store = makeStore()
        let unlocked = store.update(with: AchievementProgress(totalSessions: 1))
        #expect(unlocked.map(\.id) == ["timer"])
        // Reporting the same progress again unlocks nothing new.
        #expect(store.update(with: AchievementProgress(totalSessions: 1)).isEmpty)
    }

    @Test func unlocksSurviveLowerProgress() {
        let store = makeStore()
        store.update(with: AchievementProgress(totalSessions: 12, longestStreak: 3))
        store.update(with: .init())
        #expect(store.unlockedIDs.isSuperset(of: ["timer", "leaf", "flame"]))
    }

    @Test func lockedIconCannotBeSelected() {
        let store = makeStore()
        store.select(MenuBarIcon.with(id: "crown")!)
        #expect(store.selectedIcon == .classic)
    }

    @Test func theLevelDecidesWhatIsShown() {
        let toast = Celebration.sessionComplete(taskTitle: "Draft")
        #expect(!CelebrationLevel.milestones.allows(toast))
        #expect(CelebrationLevel.everySession.allows(toast))
        #expect(!CelebrationLevel.off.allows(.streakMilestone(days: 7)))
    }

    @Test func everyCoreIconHasALook() {
        #expect(MenuBarIcon.all.map(\.id) == iconRules().map(\.id))
    }
}
