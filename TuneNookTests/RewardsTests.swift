import func CoreBindings.iconRules
import Foundation
import Testing
@testable import TuneNook

@MainActor
struct RewardsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func focus(_ store: CoreStore, at start: Date) throws -> SessionFollowUp? {
        _ = try store.timerStart(now: start)
        let outcome = try store.timerTick(now: start.addingTimeInterval(1_500))
        _ = try store.timerAbandon(now: start.addingTimeInterval(1_500))
        for case .sessionEnded(_, let followUp) in outcome.events { return followUp }
        return nil
    }

    @Test func classicIconIsAlwaysUnlocked() throws {
        let state = try TemporaryStore(now: now).store.rewardState()
        #expect(state.isUnlocked(.classic))
        #expect(state.selectedIcon == .classic)
    }

    @Test func firstSessionUnlocksStopwatch() throws {
        let temporary = try TemporaryStore(now: now)
        #expect(try focus(temporary.store, at: now)?.unlockedIDs == ["timer"])
        // The next one unlocks nothing new.
        #expect(try focus(temporary.store, at: now.addingTimeInterval(1_800))?.unlockedIDs == [])
        #expect(try temporary.store.rewardState().unlockedIDs == ["note", "timer"])
    }

    @Test func lockedIconCannotBeSelected() throws {
        let temporary = try TemporaryStore(now: now)
        #expect(throws: CoreStoreError.self) { try temporary.store.selectIcon("crown", now: now) }
        #expect(try temporary.store.rewardState().selectedIcon == .classic)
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
