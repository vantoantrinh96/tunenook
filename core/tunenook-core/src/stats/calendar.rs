//! Focus days and weeks. A day is named by its first instant, in milliseconds.

use crate::locale::Locale;

const HOUR_MS: i64 = 3_600_000;
const DAY_MS: i64 = 24 * HOUR_MS;

/// How long after midnight a focus day starts. It is time that passes, not a time on the clock: on
/// a day the clocks change, a day that starts at 4 starts at 3 or 5 by the clock.
pub(crate) fn day_start(day_start_hour: i64) -> i64 {
    day_start_hour.saturating_mul(HOUR_MS)
}

/// The focus day `ms` counts for. With a `day_start_hour` of 4, work done at 2 AM still belongs to
/// the day before.
pub(crate) fn focus_day(ms: i64, locale: &Locale, day_start_hour: i64) -> i64 {
    locale.start_of_day(ms.saturating_sub(day_start(day_start_hour)))
}

/// The same local time `days` later. That is the start of a day, unless `day` starts late or the
/// clocks skip the other one's midnight; see `Locale::add_days`.
pub(crate) fn add_days(day: i64, days: i64, locale: &Locale) -> i64 {
    locale.add_days(day, days)
}

/// The start of the day after the one `day` is in.
pub(crate) fn next_day(day: i64, locale: &Locale) -> i64 {
    locale.start_of_day(locale.add_days(day, 1))
}

/// How many whole days lead from the focus day of `start_ms` to that of `end_ms`, like
/// `Calendar.dateComponents([.day])`: from a day that starts at 01:00 to the next midnight is none.
#[cfg_attr(not(test), expect(dead_code, reason = "for the stats to come"))]
pub(crate) fn days_between(
    start_ms: i64,
    end_ms: i64,
    locale: &Locale,
    day_start_hour: i64,
) -> i64 {
    let start = focus_day(start_ms, locale, day_start_hour);
    let end = focus_day(end_ms, locale, day_start_hour);
    let days = locale.dates_between(start, end);
    let reached = add_days(start, days, locale);
    if (days > 0 && reached > end) || (days < 0 && reached < end) {
        days - days.signum()
    } else {
        days
    }
}

/// The start of the week `day` is in, by the locale's first weekday.
#[cfg_attr(not(test), expect(dead_code, reason = "for the weekly totals to come"))]
pub(crate) fn week_start(day: i64, locale: &Locale) -> i64 {
    let first = i64::from(locale.first_weekday());
    let into_week = (locale.weekday(day) - first).rem_euclid(7);
    locale.start_of_day(add_days(day, -into_week, locale))
}

/// The instants of `starts_ms..ends_ms` with the focus day they count for, in a form SQL can work
/// out: `day_ms`, or if `repeats` is set that and one day more for every 24 hours since.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct DayRange {
    pub(crate) starts_ms: i64,
    pub(crate) ends_ms: i64,
    pub(crate) day_ms: i64,
    pub(crate) repeats: bool,
}

/// The focus days of every instant from `first_ms` to `last_ms`, in order and without a gap. There
/// are two ranges for each change of the zone's clocks: the day it happens on by itself, as its
/// length or its start is unusual, and the days up to the next change. The first day is by itself
/// too if it is no 24 hours long, as the first there is.
pub(crate) fn day_ranges(
    first_ms: i64,
    last_ms: i64,
    locale: &Locale,
    day_start_hour: i64,
) -> Vec<DayRange> {
    let shift = day_start(day_start_hour);
    let last = last_ms.saturating_sub(shift);
    let mut day = focus_day(first_ms, locale, day_start_hour);
    // A change at the very start of the first day counts too.
    let mut after = day.saturating_sub(1);
    let changes = locale.clock_changes(after);
    let next = next_day(day, locale);
    // The start of each range, its day, and whether it repeats; without the shift.
    let mut starts = if next == day.saturating_add(DAY_MS) {
        vec![(day, day, true)]
    } else {
        after = next;
        vec![(day, day, false), (next, next, true)]
    };
    for change in changes {
        if change > last {
            break;
        }
        // Another change on a day that already has its own range.
        if change < after {
            continue;
        }
        day = locale.start_of_day(change);
        after = next_day(change, locale);
        // From the day's start, in place of what the range before says of it.
        starts.push((day, day, false));
        starts.push((after, after, true));
    }
    let ends = (starts.iter().skip(1))
        .map(|&(start, ..)| start)
        .chain([last.saturating_add(1).max(after)]);
    (starts.iter().zip(ends))
        .map(|(&(start, day_ms, repeats), end)| DayRange {
            starts_ms: start.saturating_add(shift),
            ends_ms: end.saturating_add(shift),
            day_ms,
            repeats,
        })
        .filter(|range| range.starts_ms < range.ends_ms)
        .collect()
}

impl DayRange {
    /// What a day count is multiplied with.
    pub(crate) const DAY_MS: i64 = DAY_MS;
}

#[cfg(test)]
mod tests {
    use super::*;

    fn locale(zone: &str, first_weekday: u8) -> Locale {
        Locale::new(zone, 0, first_weekday)
    }

    /// The expected values are what `FocusCalendar.daysBetween` and, for the last two cases,
    /// `Calendar.dateComponents([.day])` gave on macOS 27.3.
    #[test]
    fn days_between_matches_foundation() {
        // (zone, time, other times with the days to them and back)
        let cases = [
            (
                "America/New_York",
                1_710_003_600_000,
                [
                    (1_709_744_400_000, -3, 3),
                    (1_710_086_400_000, 1, -1),
                    (1_712_592_000_000, 30, -30),
                    (1_744_560_000_000, 400, -400),
                ],
            ),
            (
                "America/New_York",
                1_730_563_200_000,
                [
                    (1_730_476_800_000, -1, 1),
                    (1_730_653_200_000, 1, -1),
                    (1_730_739_600_000, 2, -2),
                    (1_765_126_800_000, 400, -400),
                ],
            ),
            (
                "Australia/Lord_Howe",
                1_728_091_800_000,
                [
                    (1_727_919_000_000, -2, 2),
                    (1_728_176_400_000, 1, -1),
                    (1_728_262_800_000, 2, -2),
                    (1_762_650_000_000, 400, -400),
                ],
            ),
        ];
        for (zone, time, others) in cases {
            let locale = locale(zone, 1);
            for (other, there, back) in others {
                for hour in [0, 4] {
                    let between = |a, b| days_between(a, b, &locale, hour);
                    assert_eq!(between(time, other), there, "{zone} {other}");
                    assert_eq!(between(other, time), back, "{zone} {other}");
                    assert_eq!(between(time, time), 0);
                }
            }
        }
        // 31 March 2024 starts at 01:00 in Beirut, so the next midnight is not a whole day away.
        let locale = locale("Asia/Beirut", 1);
        let [before, late, next, after] = [
            1_711_749_600_000,
            1_711_836_000_000,
            1_711_918_800_000,
            1_712_005_200_000,
        ];
        for (start, end, days) in [
            (late, next, 0),
            (next, late, -1),
            (late, after, 1),
            (after, late, -2),
            (before, late, 1),
            (late, before, -1),
            (before, next, 2),
            (next, before, -2),
        ] {
            assert_eq!(
                days_between(start, end, &locale, 0),
                days,
                "{start} to {end}"
            );
        }
    }

    /// The expected values are the start of `Calendar.dateInterval(of: .weekOfYear)` on macOS 27.3.
    #[test]
    fn week_start_matches_foundation() {
        // (zone, first weekday, days with the start of their week)
        let cases = [
            (
                "Asia/Beirut",
                1,
                [
                    (1_711_749_600_000, 1_711_231_200_000),
                    (1_711_836_000_000, 1_711_836_000_000),
                    (1_711_918_800_000, 1_711_836_000_000),
                ],
            ),
            (
                "Asia/Beirut",
                2,
                [
                    (1_711_749_600_000, 1_711_317_600_000),
                    (1_711_836_000_000, 1_711_317_600_000),
                    (1_711_918_800_000, 1_711_918_800_000),
                ],
            ),
            (
                "America/New_York",
                1,
                [
                    (1_730_520_000_000, 1_730_001_600_000),
                    (1_730_606_400_000, 1_730_606_400_000),
                    (1_730_696_400_000, 1_730_606_400_000),
                ],
            ),
            (
                "Australia/Lord_Howe",
                2,
                [
                    (1_728_048_600_000, 1_727_616_600_000),
                    (1_728_135_000_000, 1_727_616_600_000),
                    (1_728_219_600_000, 1_728_219_600_000),
                ],
            ),
        ];
        for (zone, first_weekday, days) in cases {
            let locale = locale(zone, first_weekday);
            for (day, start) in days {
                assert_eq!(week_start(day, &locale), start, "{zone} {first_weekday}");
            }
        }
        // Every first weekday starts a week on itself, 0 to 6 days back.
        for first in 1..=7 {
            let locale = locale("Asia/Ho_Chi_Minh", first);
            let day = locale.start_of_day(1_800_000_000_000);
            let start = week_start(day, &locale);
            assert_eq!(locale.weekday(start), i64::from(first));
            assert!((0..7).contains(&((day - start) / DAY_MS)));
        }
    }

    /// The focus day SQL works out from `ranges`.
    fn from_ranges(ranges: &[DayRange], ms: i64) -> i64 {
        let mut matching = ranges
            .iter()
            .filter(|range| (range.starts_ms..range.ends_ms).contains(&ms));
        let range = matching.next().unwrap();
        assert_eq!(matching.next(), None, "{ms} is in two ranges");
        range.day_ms + i64::from(range.repeats) * ((ms - range.starts_ms) / DAY_MS * DAY_MS)
    }

    /// Every zone there is, around every change of its clocks from 2012 on. Before that, two zones
    /// in Canada put their clocks back a minute after midnight, and so left a day and came back to
    /// it, which the ranges cannot tell.
    #[test]
    fn day_ranges_give_the_focus_day_of_every_instant() {
        let first = 1_325_376_000_000; // 2012-01-01
        let last = 2_208_988_800_000; // 2040-01-01
        let mut changes = 0;
        for zone in jiff::tz::TimeZoneDatabase::bundled().available() {
            let locale = locale(zone.as_str(), 1);
            for hour in [0, 4] {
                let ranges = day_ranges(first, last, &locale, hour);
                let around = (locale.clock_changes(first))
                    .take_while(|change| *change < last - 3 * DAY_MS)
                    .flat_map(|change| {
                        let midnight = locale.start_of_day(change);
                        let next = next_day(change, &locale);
                        [change, midnight, next, next_day(next, &locale)]
                    })
                    .chain([first + 1, last - 1]);
                for near in around {
                    changes += 1;
                    for ms in [-HOUR_MS, -1, 0, 1, HOUR_MS / 2, HOUR_MS] {
                        let ms = (near + hour * HOUR_MS + ms).clamp(first, last);
                        assert_eq!(
                            from_ranges(&ranges, ms),
                            focus_day(ms, &locale, hour),
                            "{ms} in {} from {hour}",
                            zone.as_str()
                        );
                    }
                }
            }
        }
        assert!(changes > 10_000, "{changes}");
    }

    #[test]
    fn day_ranges_cover_what_they_are_asked_for() {
        let locale = locale("America/New_York", 1);
        let noon = 1_710_003_600_000;
        for (first, last) in [(noon, noon), (noon, noon + 400 * DAY_MS), (i64::MIN, 0)] {
            let ranges = day_ranges(first, last, &locale, 4);
            assert!(ranges.last().unwrap().ends_ms > last);
            for pair in ranges.windows(2) {
                assert_eq!(pair[0].ends_ms, pair[1].starts_ms);
            }
            if first > 0 {
                assert!(ranges[0].starts_ms <= first);
            }
        }
        // One range while nothing changes, and two more for the change in March.
        assert_eq!(day_ranges(noon, noon, &locale, 0).len(), 1);
        assert_eq!(day_ranges(noon, noon + 99 * DAY_MS, &locale, 0).len(), 3);
    }
}
