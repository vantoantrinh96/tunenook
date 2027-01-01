//! Dates as text, the way `ISO8601DateFormatter` writes and reads them with internet date, time and
//! fractional seconds.
//!
//! The formatter uses the Julian calendar before 15 October 1582, and leaves out the era: both 1 BC
//! and AD 1 are year `0001`. So a date BC does not survive being written and read.

const SECOND_MS: i64 = 1000;
const MINUTE_MS: i64 = 60 * SECOND_MS;
const HOUR_MS: i64 = 60 * MINUTE_MS;
const DAY_MS: i64 = 24 * HOUR_MS;

/// Days from 1970 to 15 October 1582, the first of the Gregorian calendar.
const GREGORIAN_START: i64 = -141_427;
/// Days from 1 March of the year 0 to 1970, in the Gregorian and the Julian calendar.
const GREGORIAN_EPOCH: i64 = 719_468;
const JULIAN_EPOCH: i64 = 719_470;

/// The first and last moment the formatter knows; it writes those beyond them as these.
const FIRST_MS: i64 = -184_303_902_528_000_000;
const LAST_MS: i64 = 183_882_168_921_600_000;
/// The years it reads. 5838270 is how it writes that of `FIRST_MS`, which it then reads as a year AD
/// after `LAST_MS`. Further out its numbers overflow.
const YEARS: std::ops::RangeInclusive<i64> = -5_838_269..=5_838_270;

/// Writes `yyyy-MM-ddTHH:mm:ss.SSSZ`, in UTC. The year has more digits if it needs them.
pub(super) fn write(ms: i64, out: &mut String) {
    let ms = ms.clamp(FIRST_MS, LAST_MS);
    let (year, month, day) = civil(ms.div_euclid(DAY_MS));
    // The year before 1 is 0 here, and 1 BC in the text.
    let year = if year > 0 { year } else { 1 - year };
    let time = ms.rem_euclid(DAY_MS);
    if year > 9999 {
        out.push_str(&(year / 10_000).to_string());
    }
    for (number, divisor, after) in [
        (year % 10_000, 1000, '-'),
        (month, 10, '-'),
        (day, 10, 'T'),
        (time / HOUR_MS, 10, ':'),
        (time / MINUTE_MS % 60, 10, ':'),
        (time / SECOND_MS % 60, 10, '.'),
        (time % SECOND_MS, 100, 'Z'),
    ] {
        let mut divisor = divisor;
        while divisor > 0 {
            let digit = u8::try_from(number / divisor % 10).unwrap_or_default();
            out.push(char::from(b'0' + digit));
            divisor /= 10;
        }
        out.push(after);
    }
}

/// The year, month and day that is `days` after 1970. The year 0 is 1 BC.
fn civil(days: i64) -> (i64, i64, i64) {
    // Years start in March, so that a leap day is the last of its year.
    let (year, day_of_year) = if days >= GREGORIAN_START {
        let days = days + GREGORIAN_EPOCH;
        let (era, day) = (days.div_euclid(146_097), days.rem_euclid(146_097));
        let year = (day - day / 1460 + day / 36_524 - day / 146_096) / 365;
        (era * 400 + year, day - (365 * year + year / 4 - year / 100))
    } else {
        let days = days + JULIAN_EPOCH;
        let (era, day) = (days.div_euclid(1461), days.rem_euclid(1461));
        let year = (day - day / 1460) / 365;
        (era * 4 + year, day - 365 * year)
    };
    let month = (5 * day_of_year + 2) / 153;
    let day = day_of_year - (153 * month + 2) / 5 + 1;
    if month < 10 {
        (year, month + 3, day)
    } else {
        (year + 1, month - 9, day)
    }
}

/// The days from 1970 to a date. A day its month does not have counts into the next one.
fn days(year: i64, month: i64, day: i64) -> i64 {
    let year = if month <= 2 { year - 1 } else { year };
    let day_of_year = (153 * (month + if month > 2 { -3 } else { 9 }) + 2) / 5 + day - 1;
    let julian = year * 365 + year.div_euclid(4) + day_of_year;
    let gregorian = julian - year.div_euclid(100) + year.div_euclid(400) - GREGORIAN_EPOCH;
    if gregorian >= GREGORIAN_START {
        gregorian
    } else {
        julian - JULIAN_EPOCH
    }
}

/// Reads what `write` writes, and the other shapes the formatter takes.
pub(super) fn parse(text: &str) -> Option<i64> {
    parse_usual(text).or_else(|| Parser { rest: text }.date())
}

/// Reads exactly `yyyy-MM-ddTHH:mm:ss.SSSZ`, from 1600 on. This is every date of most files.
fn parse_usual(text: &str) -> Option<i64> {
    let text: &[u8; 24] = text.as_bytes().try_into().ok()?;
    let &[
        y1,
        y2,
        y3,
        y4,
        b'-',
        mo1,
        mo2,
        b'-',
        d1,
        d2,
        b'T',
        h1,
        h2,
        b':',
        mi1,
        mi2,
        b':',
        s1,
        s2,
        b'.',
        f1,
        f2,
        f3,
        b'Z',
    ] = text
    else {
        return None;
    };
    let digits = [
        y1, y2, y3, y4, mo1, mo2, d1, d2, h1, h2, mi1, mi2, s1, s2, f1, f2, f3,
    ];
    if !digits.iter().all(u8::is_ascii_digit) {
        return None;
    }
    let digit = |byte: u8| i64::from(byte & 0x0F);
    let pair = |tens, ones| digit(tens) * 10 + digit(ones);
    let date = Fields {
        year: pair(y1, y2) * 100 + pair(y3, y4),
        month: pair(mo1, mo2),
        day: pair(d1, d2),
        hour: pair(h1, h2),
        minute: pair(mi1, mi2),
        second: pair(s1, s2),
        ms: digit(f1) * 100 + pair(f2, f3),
        offset_ms: 0,
    };
    if date.year < 1600 {
        return None;
    }
    date.to_ms()
}

struct Fields {
    year: i64,
    month: i64,
    day: i64,
    hour: i64,
    minute: i64,
    second: i64,
    ms: i64,
    offset_ms: i64,
}

impl Fields {
    fn to_ms(&self) -> Option<i64> {
        let is_valid = YEARS.contains(&self.year)
            && (1..=12).contains(&self.month)
            && (1..=31).contains(&self.day)
            && (0..=24).contains(&self.hour)
            && (0..=59).contains(&self.minute)
            && (0..=59).contains(&self.second);
        is_valid.then(|| {
            days(self.year, self.month, self.day) * DAY_MS
                + self.hour * HOUR_MS
                + self.minute * MINUTE_MS
                + self.second * SECOND_MS
                + self.ms
                - self.offset_ms
        })
    }
}

/// Reads dates as leniently as the formatter: see `date`.
struct Parser<'a> {
    rest: &'a str,
}

impl Parser<'_> {
    /// Every number may have any number of digits and space before it. What follows the zone is
    /// ignored.
    fn date(mut self) -> Option<i64> {
        let year = self.number()?.0;
        self.separator('-', &['/', '.', ','])?;
        let month = self.number()?.0;
        self.separator('-', &['/', '.', ','])?;
        let day = self.number()?.0;
        self.take('T')?;
        let hour = self.number()?.0;
        self.separator(':', &['-', '.'])?;
        let minute = self.number()?.0;
        self.separator(':', &['-', '.'])?;
        let second = self.number()?.0;
        self.take('.')?;
        let (mut ms, digits) = self.number()?;
        for _ in digits..3 {
            ms *= 10;
        }
        for _ in 3..digits {
            ms /= 10;
        }
        let date = Fields {
            // Taken for a year of two digits after a 1 typed by mistake, even if the formatter wrote
            // it.
            year: match year {
                12_000..=12_049 => year - 10_000,
                12_050..=12_099 => year - 10_100,
                _ => year,
            },
            month,
            day,
            hour,
            minute,
            second,
            ms,
            offset_ms: self.zone()?,
        };
        let ms = date.to_ms()?;
        Some(as_swift_date(ms))
    }

    fn skip_space(&mut self) {
        self.rest = self.rest.trim_start();
    }

    fn take(&mut self, c: char) -> Option<()> {
        self.rest = self.rest.strip_prefix(c)?;
        Some(())
    }

    /// The separator as written, or any number of it, space and `others` if it is not the first.
    fn separator(&mut self, usual: char, others: &[char]) -> Option<()> {
        if self.take(usual).is_some() {
            return Some(());
        }
        let is_separator = |c: char| c == usual || c.is_whitespace() || others.contains(&c);
        let rest = self.rest.trim_start_matches(is_separator);
        if rest.len() == self.rest.len() {
            return None;
        }
        self.rest = rest;
        Some(())
    }

    /// A number and how many digits it has.
    fn number(&mut self) -> Option<(i64, usize)> {
        self.skip_space();
        let is_negative = self.take('-').is_some();
        let count = self.rest.bytes().take_while(u8::is_ascii_digit).count();
        let (digits, rest) = self.rest.split_at_checked(count)?;
        self.rest = rest;
        // The formatter's numbers have 32 bits, and wrap around.
        let number = i64::from(digits.parse::<i64>().ok()? as i32);
        Some((if is_negative { -number } else { number }, count))
    }

    /// The offset of `Z`, `+07:30` and the like, or of `GMT` or `UTC` with or without an offset.
    fn zone(&mut self) -> Option<i64> {
        self.skip_space();
        let bytes = self.rest.as_bytes();
        let sign = |byte: Option<&u8>| match byte {
            Some(b'+') => Some(1),
            Some(b'-') => Some(-1),
            _ => None,
        };
        if let Some(sign) = sign(bytes.first()) {
            return Some(sign * offset(bytes.get(1..)?)?);
        }
        if bytes.first().is_some_and(|b| b.eq_ignore_ascii_case(&b'Z')) {
            return Some(0);
        }
        let name = ["GMT", "UTC", "UT"].into_iter().find(|name| {
            bytes
                .get(..name.len())
                .is_some_and(|start| start.eq_ignore_ascii_case(name.as_bytes()))
        })?;
        let after = bytes.get(name.len()..)?;
        let (Some(sign), Some(text)) = (sign(after.first()), after.get(1..)) else {
            return Some(0);
        };
        Some(sign * named_offset(text, name == "GMT"))
    }
}

/// The digits `text` starts with, at most six.
fn leading_digits(text: &[u8]) -> Vec<i64> {
    let digits = text.iter().take(6).take_while(|b| b.is_ascii_digit());
    digits.map(|b| i64::from(b - b'0')).collect()
}

/// An offset after a sign: `7`, `07`, `07:30`, `07:30:15`, `730`, `0730`, `73015` or `073015`. What
/// cannot be one is cut off.
fn offset(text: &[u8]) -> Option<i64> {
    // The hour, minute and second, and how many digits each has: none at all until a colon or, for
    // the hour, from the start.
    let mut parts = [(0, Some(0)), (0, None), (0, None)];
    let mut index = 0;
    for &byte in text {
        let Some((value, digits)) = parts.get_mut(index) else {
            break;
        };
        match (byte, *digits) {
            (b':', Some(0)) => break,
            // A colon after an hour of one digit is skipped.
            (b':', Some(_)) if index == 0 => {}
            (b':', None) => *digits = Some(0),
            (b'0'..=b'9', Some(count)) => {
                *value = *value * 10 + i64::from(byte - b'0');
                *digits = Some(count + 1);
                if count == 1 {
                    index += 1;
                }
            }
            _ => break,
        }
    }
    let [(hour, hour_digits), minute, second] = parts;
    let hour_digits = hour_digits.filter(|count| *count > 0)?;
    if hour > 23 {
        return joined_offset(text).map_or(Some(hour / 10 * HOUR_MS), |(offset, _)| Some(offset));
    }
    let mut offset = hour * HOUR_MS;
    let is_given = |(value, digits)| digits == Some(2) && value <= 59;
    if is_given(minute) {
        offset += minute.0 * MINUTE_MS;
        if is_given(second) {
            offset += second.0 * SECOND_MS;
        }
        return Some(offset);
    }
    // Without colons more of it may make sense.
    Some(match joined_offset(text) {
        Some((joined, length)) if length > hour_digits => joined,
        _ => offset,
    })
}

/// An offset without colons, and how many digits it has. The hour has one digit if their count is
/// odd. Digits are dropped from the end until the rest is an offset.
fn joined_offset(text: &[u8]) -> Option<(i64, usize)> {
    let digits = leading_digits(text);
    (1..=digits.len()).rev().find_map(|length| {
        let number = digits
            .iter()
            .take(length)
            .fold(0, |n, digit| n * 10 + digit);
        let (hour, minute, second) = match length {
            1 | 2 => (number, 0, 0),
            3 | 4 => (number / 100, number % 100, 0),
            _ => (number / 10_000, number / 100 % 100, number % 100),
        };
        let offset = hour * HOUR_MS + minute * MINUTE_MS + second * SECOND_MS;
        (hour <= 23 && minute <= 59 && second <= 59).then_some((offset, length))
    })
}

/// An offset after `GMT`, which needs its colons, or after `UTC` or `UT`, which does not. There a
/// minute or second above 59 counts as -1, as in the formatter. Without a number it is 0.
fn named_offset(text: &[u8], needs_colons: bool) -> i64 {
    let pair = |at: usize| match leading_digits(text.get(at..).unwrap_or_default())[..] {
        [tens, ones, ..] => Some(tens * 10 + ones),
        _ => None,
    };
    let (hour, mut length) = match leading_digits(text)[..] {
        [] => return 0,
        [tens, ones, ..] if tens * 10 + ones <= 23 => (tens * 10 + ones, 2),
        [hour, ..] => (hour, 1),
    };
    let mut offset = hour * HOUR_MS;
    for unit in [MINUTE_MS, SECOND_MS] {
        if text.get(length) != Some(&b':') {
            break;
        }
        match pair(length + 1).filter(|value| *value <= 59) {
            Some(value) => offset += value * unit,
            None => {
                // At the very end the colon is not looked at.
                if !needs_colons && text.len() > length + 1 {
                    offset -= unit;
                }
                break;
            }
        }
        length += 3;
    }
    match joined_offset(text) {
        Some((joined, digits)) if !needs_colons && digits >= length => joined,
        _ => offset,
    }
}

/// The millisecond the formatter writes for a date it has read. A Swift date is a double of seconds,
/// which holds every millisecond for 280,000 years around 1970 and fewer beyond that.
fn as_swift_date(ms: i64) -> i64 {
    /// From 1970 to 2001, where Swift's dates count from.
    const REFERENCE_SECONDS: f64 = 978_307_200.0;
    if ms.unsigned_abs() < 1 << 52 {
        return ms;
    }
    let seconds = ms as f64 / 1000.0 - REFERENCE_SECONDS;
    // The formatter rounds to the nearest millisecond, and multiplies and adds in one step.
    (seconds + REFERENCE_SECONDS).mul_add(1000.0, 0.5).floor() as i64
}

#[cfg(test)]
mod tests {
    use super::*;

    fn text(ms: i64) -> String {
        let mut text = String::new();
        write(ms, &mut text);
        text
    }

    /// From `SyncSnapshotTests.swift`, with dates spread evenly instead of at random.
    #[test]
    fn fast_date_parse_matches_formatter() {
        let spread = (0..20_000).map(|n| -5_000_000_000_000 + n * 750_000_037);
        for ms in [
            -62_135_769_600_000,
            64_092_211_200_000,
            0,
            951_782_400_999,
            -1500,
        ]
        .into_iter()
        .chain(spread)
        {
            let text = text(ms);
            assert_eq!(parse(&text), Some(ms), "{text}");
            assert_eq!(Parser { rest: &text }.date(), Some(ms), "{text}");
        }
        // Left to the slow path, which counts a day too many into the next month.
        assert_eq!(parse_usual("2023-11-14T22:13:20Z"), None);
        assert_eq!(parse("2023-11-14T22:13:20Z"), None);
        assert_eq!(
            parse("2023-02-30T00:00:00.000Z"),
            parse("2023-03-02T00:00:00.000Z")
        );
    }

    #[test]
    fn every_day_has_one_text() {
        // From AD 1 to 2600, across the change of calendars.
        let mut last = text(-62_135_769_600_000);
        for day in -719_163..230_000 {
            let text = text(day * DAY_MS);
            assert!(text > last || day == -719_163, "{last} then {text}");
            assert_eq!(parse(&text), Some(day * DAY_MS), "{text}");
            last = text;
        }
    }
}
