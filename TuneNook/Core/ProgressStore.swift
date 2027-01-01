import Foundation
import Observation

/// The numbers the Progress section shows, kept up to date with the store.
@MainActor
@Observable
final class ProgressStore {
    /// How many weeks `weeklyTotals` covers.
    static let weeks = 12
    /// The most weeks one heatmap can have: the store gives 400 days at a time.
    static let maxHeatmapWeeks = 57

    private(set) var progress: ProgressSummary
    /// Focus in each of the last `weeks` weeks, the oldest first.
    private(set) var weeklyTotals: [WeekTotal] = []

    /// Go up when a kept heatmap or report changes. Views depend on these, as the results themselves are
    /// filled in while a view is being drawn, which must not count as a change.
    private var heatmapVersion = 0
    private var reportVersion = 0
    @ObservationIgnored private var heatmaps: [Int: [HeatmapDay]] = [:]
    @ObservationIgnored private var reports: [EstimateRange: EstimateAccuracy] = [:]
    /// What a view asked for and could not be read. The next notice tries again, and so does the next view.
    @ObservationIgnored private var failedHeatmaps: Set<Int> = []
    @ObservationIgnored private var failedReports: Set<EstimateRange> = []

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
            store.observe([.tasks, .sessions, .topics]) { [weak self] in self?.refreshReports() },
            store.observeLocale { [weak self] in self?.refresh() },
        ]
        refresh()
        dayWatch = DayWatch(pause: pause) { [weak self] in self?.checkDay() }
    }

    /// Reads everything again. What can't be read stays as it is.
    func refresh() {
        refreshProgress()
        refreshReports()
    }

    /// The days and weeks the numbers are counted in.
    var calendar: FocusCalendar {
        FocusCalendar(calendar: store.locale.calendar, dayStartHour: dayStartHour)
    }

    /// The focus days of the last `weeks` weeks up to today, the first being the first day of its week.
    func heatmap(weeks: Int) -> [HeatmapDay] {
        _ = heatmapVersion
        let weeks = min(max(weeks, 1), Self.maxHeatmapWeeks)
        if let days = heatmaps[weeks] { return days }
        guard let days = readHeatmap(weeks: weeks) else {
            failedHeatmaps.insert(weeks)
            return []
        }
        failedHeatmaps.remove(weeks)
        heatmaps[weeks] = days
        return days
    }

    /// How the estimates of the tasks done in `range` held up.
    func estimateReport(_ range: EstimateRange) -> EstimateAccuracy {
        _ = reportVersion
        if let report = reports[range] { return report }
        guard let report = readReport(range) else {
            failedReports.insert(range)
            return EstimateAccuracy()
        }
        failedReports.remove(range)
        reports[range] = report
        return report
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

        var heatmaps = heatmaps
        for weeks in failedHeatmaps.union(heatmaps.keys) {
            guard let days = readHeatmap(weeks: weeks) else { continue }
            heatmaps[weeks] = days
            failedHeatmaps.remove(weeks)
        }
        if self.heatmaps != heatmaps {
            self.heatmaps = heatmaps
            heatmapVersion += 1
        }
        // The ranges of the reports end today.
        if isNewDay { refreshReports() }
    }

    private func refreshReports() {
        var reports = reports
        for range in failedReports.union(reports.keys) {
            guard let report = readReport(range) else { continue }
            reports[range] = report
            failedReports.remove(range)
        }
        if self.reports != reports {
            self.reports = reports
            reportVersion += 1
        }
    }

    private func readHeatmap(weeks: Int) -> [HeatmapDay]? {
        let (calendar, today, now) = (calendar, progress.today, clock())
        let weekday = calendar.calendar.component(.weekday, from: today)
        let daysIntoWeek = (weekday - calendar.calendar.firstWeekday + 7) % 7
        let first = calendar.adding(days: -daysIntoWeek - 7 * (weeks - 1), to: today)
        return store.read("the heatmap") { store throws(CoreStoreError) in
            try store.heatmap(from: first, to: today, now: now)
        }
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
