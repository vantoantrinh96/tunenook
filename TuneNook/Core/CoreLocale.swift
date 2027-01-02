import Combine
import Foundation

/// Where the user is, for the core: the time zone that decides when days start, and the first day of
/// the week.
struct CoreLocale: Equatable, Sendable {
    var timeZone: TimeZone
    /// 1 is Sunday and 7 is Saturday.
    var firstWeekday: Int

    static var current: CoreLocale {
        CoreLocale(timeZone: .current, firstWeekday: Calendar.current.firstWeekday)
    }

    /// The offset now. The core counts days by it if it doesn't know the time zone's name.
    var utcOffsetSeconds: Int { timeZone.secondsFromGMT() }

    /// A calendar with the days and weeks the core counts in.
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = firstWeekday
        return calendar
    }
}

/// Tells the store when the system's time zone or region changes, for as long as it is kept.
///
/// The store is told on the thread that posts the notification, which is usually the main one. It
/// waits there for a write in progress; such a change is rare enough for that.
final class CoreLocaleObserver {
    private var subscription: AnyCancellable?

    init(
        store: CoreStore,
        center: NotificationCenter = .default,
        current: @escaping () -> CoreLocale = { .current }
    ) {
        subscription = center.publisher(for: .NSSystemTimeZoneDidChange)
            .merge(with: center.publisher(for: NSLocale.currentLocaleDidChangeNotification))
            .sink { _ in
                // `TimeZone.current` keeps the old zone until it is reset.
                NSTimeZone.resetSystemTimeZone()
                store.setLocale(current())
            }
    }
}
