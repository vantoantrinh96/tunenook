//! Where the user is: the time zone that decides when days start, and the first day of the week.

use jiff::tz::{Offset, TimeZone, TimeZoneDatabase};
use jiff::{Span, Timestamp, ZonedDateTime};

/// Times beyond the years jiff covers (-9999 to 9999) count as its first or last instant.
#[derive(Clone, Debug)]
pub(crate) struct Locale {
    time_zone: TimeZone,
    first_weekday: u8,
}

impl Locale {
    /// The first and the last time there are. Any beyond them count as these.
    pub(crate) fn bounds_ms() -> (i64, i64) {
        (
            Timestamp::MIN.as_millisecond(),
            Timestamp::MAX.as_millisecond(),
        )
    }

    /// `time_zone` is an IANA name. When it is unknown, days are those of the fixed offset.
    /// `first_weekday` runs from 1 (Sunday) to 7 (Saturday); anything else counts as 1.
    pub(crate) fn new(time_zone: &str, utc_offset_seconds: i32, first_weekday: u8) -> Self {
        let time_zone = TimeZoneDatabase::bundled()
            .get(time_zone)
            .ok()
            // "Etc/Unknown" is found, but stands for not knowing.
            .filter(|zone| !zone.is_unknown())
            .unwrap_or_else(|| {
                let seconds =
                    utc_offset_seconds.clamp(Offset::MIN.seconds(), Offset::MAX.seconds());
                TimeZone::fixed(Offset::from_seconds(seconds).unwrap_or(Offset::UTC))
            });
        Self {
            time_zone,
            first_weekday: if (1..=7).contains(&first_weekday) {
                first_weekday
            } else {
                1
            },
        }
    }

    pub(crate) fn time_zone(&self) -> &TimeZone {
        &self.time_zone
    }

    /// 1 is Sunday and 7 is Saturday.
    pub(crate) fn first_weekday(&self) -> u8 {
        self.first_weekday
    }

    /// The first instant of the local day containing `ms`. That is midnight, or later on a day
    /// whose midnight the clocks skip.
    pub(crate) fn start_of_day(&self, ms: i64) -> i64 {
        let time = self.zoned(ms);
        time.start_of_day()
            .unwrap_or(time)
            .timestamp()
            .as_millisecond()
    }

    /// The same local time `days` calendar days later, or earlier if negative; a local time the
    /// clocks skip moves past the gap. Like `Calendar.date(byAdding: .day)`, so after a day that
    /// starts at 01:00 the result is 01:00 too: pass it to `start_of_day` if a day start is needed.
    /// A day the zone skipped altogether (Pacific/Apia, 30 December 2011) still counts as one and
    /// gives the start of the day after it, where `Calendar` leaves it out of the count.
    pub(crate) fn add_days(&self, day_start_ms: i64, days: i64) -> i64 {
        Span::new()
            .try_days(days)
            .and_then(|span| self.zoned(day_start_ms).checked_add(span))
            .map(|time| time.timestamp())
            .unwrap_or(if days < 0 {
                Timestamp::MIN
            } else {
                Timestamp::MAX
            })
            .as_millisecond()
    }

    /// How many dates lie between two instants, negative if `end_ms` is the earlier one.
    #[cfg_attr(not(test), expect(dead_code, reason = "for the stats to come"))]
    pub(crate) fn dates_between(&self, start_ms: i64, end_ms: i64) -> i64 {
        let days = self.zoned(start_ms).date().until(self.zoned(end_ms).date());
        // A span of two dates is in days.
        days.map_or(0, |span| i64::from(span.get_days()))
    }

    /// The day of the week, from 1 (Sunday) to 7 (Saturday).
    #[cfg_attr(not(test), expect(dead_code, reason = "for the weekly totals to come"))]
    pub(crate) fn weekday(&self, ms: i64) -> i64 {
        i64::from(self.zoned(ms).weekday().to_sunday_one_offset())
    }

    /// The instants after `after_ms` at which the zone changes its offset or its name for it.
    pub(crate) fn clock_changes(&self, after_ms: i64) -> impl Iterator<Item = i64> {
        self.time_zone
            .following(self.zoned(after_ms).timestamp())
            .map(|change| change.timestamp().as_millisecond())
    }

    /// Names the days' boundaries: two locales with the same name have the same ones.
    pub(crate) fn day_rules(&self) -> String {
        let zone = match self.time_zone.iana_name() {
            Some(name) => name.to_owned(),
            None => self.time_zone.to_offset(Timestamp::UNIX_EPOCH).to_string(),
        };
        format!("{zone} {}", jiff_tzdb::VERSION)
    }

    fn zoned(&self, ms: i64) -> ZonedDateTime {
        Timestamp::from_millisecond(ms)
            .unwrap_or(if ms < 0 {
                Timestamp::MIN
            } else {
                Timestamp::MAX
            })
            .to_zoned_datetime(self.time_zone.clone())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const HOUR_MS: i64 = 3_600_000;
    const DAY_MS: i64 = 24 * HOUR_MS;

    fn zone(name: &str) -> Locale {
        Locale::new(name, 0, 1)
    }

    fn ms(timestamp: &str) -> i64 {
        timestamp.parse::<Timestamp>().unwrap().as_millisecond()
    }

    /// The expected values are what Foundation's `Calendar` gave on macOS 27.3 for
    /// `startOfDay(for: time)` and for `date(byAdding: .day, value: n, to: thatStart)`.
    #[test]
    fn day_math_matches_foundation_around_clock_changes() {
        // (time zone, time, start of its day, 1, 2 and 3 days later)
        let cases = [
            // Midnight is skipped: the next day starts at 01:00.
            (
                "Asia/Beirut",
                1_711_792_800_000,
                1_711_749_600_000,
                [1_711_836_000_000, 1_711_918_800_000, 1_712_005_200_000],
            ),
            (
                "America/Havana",
                1_709_996_400_000,
                1_709_960_400_000,
                [1_710_046_800_000, 1_710_129_600_000, 1_710_216_000_000],
            ),
            (
                "America/Sao_Paulo",
                1_541_257_200_000,
                1_541_214_000_000,
                [1_541_300_400_000, 1_541_383_200_000, 1_541_469_600_000],
            ),
            // Midnight comes twice: the first one counts.
            (
                "America/Havana",
                1_730_559_600_000,
                1_730_520_000_000,
                [1_730_606_400_000, 1_730_696_400_000, 1_730_782_800_000],
            ),
            (
                "America/New_York",
                1_709_996_400_000,
                1_709_960_400_000,
                [1_710_046_800_000, 1_710_129_600_000, 1_710_216_000_000],
            ),
            (
                "America/New_York",
                1_730_559_600_000,
                1_730_520_000_000,
                [1_730_606_400_000, 1_730_696_400_000, 1_730_782_800_000],
            ),
            (
                "Asia/Ho_Chi_Minh",
                1_730_559_600_000,
                1_730_480_400_000,
                [1_730_566_800_000, 1_730_653_200_000, 1_730_739_600_000],
            ),
        ];
        for (name, time, start, later) in cases {
            let locale = zone(name);
            assert_eq!(locale.start_of_day(time), start, "{name}");
            assert_eq!(locale.start_of_day(start), start, "{name}");
            for (days, expected) in (1..).zip(later) {
                assert_eq!(locale.add_days(start, days), expected, "{name} +{days}");
            }
        }
    }

    #[test]
    fn add_days_keeps_the_local_time_of_a_day_that_starts_late() {
        // Foundation's values again, from the day Beirut's clocks skipped midnight.
        let locale = zone("Asia/Beirut");
        let start = 1_711_836_000_000;
        assert_eq!(locale.start_of_day(start), start);
        assert_eq!(locale.add_days(start, 1), 1_711_922_400_000);
        assert_eq!(locale.add_days(start, -1), 1_711_753_200_000);
    }

    #[test]
    fn a_day_the_zone_skipped_counts_as_a_day() {
        let locale = zone("Pacific/Apia");
        let december_29 = ms("2011-12-29T00:00:00-10:00");
        let december_31 = ms("2011-12-31T00:00:00+14:00");
        assert_eq!(locale.add_days(december_29, 1), december_31);
        assert_eq!(locale.add_days(december_29, 2), december_31);
    }

    /// `DeadlinePresetTests.swift`. The preset itself stays in Swift; these pin the day math it
    /// needs, with today as `start_of_day(now)` and tomorrow as one day after that.
    mod deadline_preset {
        use super::*;

        fn today(now: i64) -> i64 {
            zone("UTC").start_of_day(now)
        }

        fn tomorrow(now: i64) -> i64 {
            zone("UTC").add_days(today(now), 1)
        }

        fn same_day(a: i64, b: i64) -> bool {
            zone("UTC").start_of_day(a) == zone("UTC").start_of_day(b)
        }

        #[test]
        fn today_is_start_of_today() {
            assert_eq!(
                today(ms("2026-11-25T15:30:00Z")),
                ms("2026-11-25T00:00:00Z")
            );
        }

        #[test]
        fn tomorrow_is_start_of_next_day() {
            assert_eq!(
                tomorrow(ms("2026-11-25T15:30:00Z")),
                ms("2026-11-26T00:00:00Z")
            );
        }

        #[test]
        fn matching_finds_today_and_tomorrow_only() {
            let now = ms("2026-11-25T15:30:00Z");
            let matching = |deadline: &str| {
                let deadline = ms(deadline);
                (
                    same_day(deadline, today(now)),
                    same_day(deadline, tomorrow(now)),
                )
            };
            assert_eq!(matching("2026-11-25T00:00:00Z"), (true, false));
            assert_eq!(matching("2026-11-26T18:00:00Z"), (false, true));
            assert_eq!(matching("2026-11-24T00:00:00Z"), (false, false));
            assert_eq!(matching("2026-11-27T00:00:00Z"), (false, false));
        }

        #[test]
        fn edit_keeps_deadline_unless_another_day_is_picked() {
            let now = ms("2026-11-25T15:00:00Z");
            // A pick is written only when its day differs from the deadline's.
            assert!(!same_day(ms("2026-11-20T00:00:00Z"), today(now)));
            assert!(same_day(ms("2026-11-26T00:00:00Z"), tomorrow(now)));
            assert!(!same_day(ms("2026-11-25T00:00:00Z"), tomorrow(now)));
        }
    }

    #[test]
    fn unknown_names_use_the_fixed_offset() {
        for name in ["Mars/Olympus_Mons", "", "GMT+0530", "Etc/Unknown"] {
            let locale = Locale::new(name, 5 * 3600 + 1800, 1);
            assert_eq!(
                locale.start_of_day(10 * DAY_MS),
                10 * DAY_MS - 5 * HOUR_MS - HOUR_MS / 2,
                "{name}"
            );
        }
        // No offset is too large to take.
        for seconds in [i32::MIN, i32::MAX] {
            let start = Locale::new("", seconds, 1).start_of_day(0);
            assert!((-DAY_MS..=0).contains(&start), "{seconds}");
        }
    }

    #[test]
    fn a_first_weekday_outside_the_week_is_sunday() {
        let first = |day| Locale::new("UTC", 0, day).first_weekday();
        assert_eq!([0, 1, 2, 7, 8, 255].map(first), [1, 1, 2, 7, 1, 1]);
    }

    #[test]
    fn out_of_range_times_clamp() {
        for name in ["UTC", "Asia/Ho_Chi_Minh", "America/New_York"] {
            let locale = zone(name);
            let last = locale.start_of_day(i64::MAX);
            let first = locale.start_of_day(i64::MIN);
            assert!(last > ms("9999-12-28T00:00:00Z"), "{name}");
            assert!(first < ms("-009999-01-05T00:00:00Z"), "{name}");
            assert!(locale.add_days(0, i64::MAX) >= last, "{name}");
            assert!(locale.add_days(0, i64::MIN) <= first, "{name}");
            assert!(locale.add_days(i64::MAX, 1) >= last, "{name}");
            assert!(locale.add_days(i64::MIN, -1) <= first, "{name}");
        }
        assert_eq!(
            zone("UTC").start_of_day(crate::store::DISTANT_PAST_MS),
            crate::store::DISTANT_PAST_MS
        );
    }
}
