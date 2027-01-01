import Foundation
import Observation

/// The numbers the Progress section shows, kept up to date with the store.
@MainActor
@Observable
final class ProgressStore {
    /// How many weeks `weeklyTotals` covers.
    static let weeks = 12
    /// How many weeks `heatmap` covers: as many as its widest view shows. Narrower ones take the end of it.
    static let heatmapWeeks = 52

    private(set) var progress: ProgressSummary
    /// Focus in each of the last `weeks` weeks, the oldest first.
    private(set) var weeklyTotals: [WeekTotal] = []
    /// The focus days of the last `heatmapWeeks` weeks up to today, the first being the first day of its week.
    private(set) var heatmap: [HeatmapDay] = []
    /// How the estimates of the tasks done in the range on screen held up. Nil until they are read. Once
    /// they have left the screen they stay as they were.
    private(set) var estimates: EstimateAccuracy?

    @ObservationIgnored private var estimateRange: EstimateRange?
    /// How many views show the estimates. While one gives way to another it may be two.
    @ObservationIgnored private var estimateViews = 0

    @ObservationIgnored private let store: CoreStore
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var dayStartHour = 0
    @ObservationIgnored private var observations: [CoreStore.Observation] = []
    @ObservationIgnored private var dayWatch: DayWatch?

    init(
        store: CoreStore,
        clock: @escaping () -> Date = Date.init,
        pause: @escaping DayWatch.Pause = DayWatch.sleep
    ) {
        self.store = store
        self.clock = clock
        progress = ProgressSummary(today: store.locale.calendar.startOfDay(for: clock()))
        // Before the first read, so a change that comes during it is not missed.
        observations = [
            store.observe([.sessions, .goals, .settings]) { [weak self] in self?.refreshProgress() },
            store.observe([.tasks, .sessions, .topics]) { [weak self] in self?.refreshEstimates() },
            store.observeLocale { [weak self] in self?.refresh() },
        ]
        refresh()
        dayWatch = DayWatch(pause: pause) { [weak self] in self?.checkDay() }
    }

    /// Reads everything again. What can't be read stays as it is.
    func refresh() {
        refreshProgress()
        refreshEstimates()
    }

    /// The days and weeks the numbers are counted in.
    var calendar: FocusCalendar {
        FocusCalendar(calendar: store.locale.calendar, dayStartHour: dayStartHour)
    }

    /// For a view of the heatmap that came on screen: tries again if it could not be read before.
    func heatmapAppeared() {
        if heatmap.isEmpty { refreshHeatmap() }
    }

    // MARK: Estimates

    /// For a view of the estimates that came on screen. They are only read while there is one, as they take
    /// longer than all the rest. What could not be read before is tried again.
    func estimatesAppeared(_ range: EstimateRange) {
        estimateViews += 1
        showEstimates(range)
    }

    func estimatesDisappeared() {
        estimateViews = max(0, estimateViews - 1)
    }

    func showEstimates(_ range: EstimateRange) {
        let report = readReport(range)
        // Never those of another range.
        if report != nil || range != estimateRange, estimates != report { estimates = report }
        estimateRange = range
    }

    // MARK: Private

    private func refreshProgress() {
        let now = clock()
        let settings = store.read("settings") { store throws(CoreStoreError) in try store.settings() }
        if let settings { dayStartHour = settings.dayStartHour }

        let progress = store.read("progress") { store throws(CoreStoreError) in try store.progress(now: now) }
        // `today` stays behind if this failed, so the next look at the clock tries again.
        guard let progress else { return }
        let isNewDay = self.progress.today != progress.today
        if self.progress != progress { self.progress = progress }

        let weeks = store.read("weekly totals") { store throws(CoreStoreError) in
            try store.weeklyTotals(weeks: Self.weeks, now: now)
        }
        if let weeks, weeklyTotals != weeks { weeklyTotals = weeks }

        refreshHeatmap()
        // The ranges of the estimates end today.
        if isNewDay { refreshEstimates() }
    }

    private func refreshHeatmap() {
        let (calendar, today, now) = (calendar, progress.today, clock())
        let weekday = calendar.calendar.component(.weekday, from: today)
        let daysIntoWeek = (weekday - calendar.calendar.firstWeekday + 7) % 7
        let first = calendar.adding(days: -daysIntoWeek - 7 * (Self.heatmapWeeks - 1), to: today)
        let days = store.read("the heatmap") { store throws(CoreStoreError) in
            try store.heatmap(from: first, to: today, now: now)
        }
        if let days, heatmap != days { heatmap = days }
    }

    private func refreshEstimates() {
        guard estimateViews > 0, let estimateRange else { return }
        showEstimates(estimateRange)
    }

    private func readReport(_ range: EstimateRange) -> EstimateAccuracy? {
        let since = range.start(today: progress.today, calendar: calendar)
        return store.read("the estimate report") { store throws(CoreStoreError) in
            try store.estimateReport(since: since)
        }
    }

    /// Reads the numbers again on a new focus day, and returns the seconds until the next one.
    private func checkDay() -> TimeInterval {
        let now = clock()
        let calendar = calendar
        let day = calendar.day(for: now)
        if day != progress.today { refreshProgress() }
        let next = calendar.calendar.startOfDay(for: calendar.adding(days: 1, to: day))
        return next.addingTimeInterval(TimeInterval(dayStartHour) * 3600).timeIntervalSince(now)
    }
}
