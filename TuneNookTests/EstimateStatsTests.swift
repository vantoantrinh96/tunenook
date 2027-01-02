import Testing
@testable import TuneNook

struct EstimateStatsTests {
    @Test func verdictDescribesTheRatio() {
        #expect(EstimateStats.verdict(for: 1.4) == "Tasks take 40% more sessions than you estimate")
        #expect(EstimateStats.verdict(for: 0.75) == "Tasks take 25% fewer sessions than you estimate")
        #expect(EstimateStats.verdict(for: 1.03) == "Your estimates are close to spot on")
    }
}
