//! JSON as Foundation reads and writes it. The bytes written are those of `JSONEncoder` with sorted
//! keys. What is read is what `JSONDecoder` takes, which is not quite JSON:
//! - a comma may follow the last item of a list or object;
//! - of two equal keys the first counts;
//! - a string or number is checked when something asks for it, so one that nobody reads may be
//!   malformed; a key is checked when its object is read;
//! - the text may also be UTF-16 or UTF-32.

use std::borrow::Cow;
use std::fmt::Write;

/// What is wrong, for logs: never a value of the file.
pub(super) type Problem = &'static str;

const TRUNCATED: Problem = "the file ends too early";
const SYNTAX: Problem = "the file is not JSON";
const BAD_TEXT: Problem = "is not valid text";
const BAD_NUMBER: Problem = "is not a valid number";

/// The most lists and objects inside each other.
const MAX_DEPTH: u32 = 512;
/// From here on a double no longer holds every integer.
const TWO_POW_53: f64 = 9_007_199_254_740_992.0;
const TWO_POW_63: f64 = 9_223_372_036_854_775_808.0;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Kind {
    Null,
    True,
    False,
    Number,
    /// Without escapes or control characters, so it can be used as it is.
    PlainString,
    String,
    List,
    Object,
}

/// A value of the text. The items of a list follow it, as do the keys and values of an object.
#[derive(Clone, Copy)]
struct Node {
    kind: Kind,
    /// Where a string or number starts, without quotes.
    start: u32,
    /// Where it ends; for a list or object, the index of the node after its last item.
    end: u32,
}

/// A JSON text whose structure is known to be right.
pub(super) struct Document<'a> {
    text: Cow<'a, [u8]>,
    nodes: Vec<Node>,
}

impl<'a> Document<'a> {
    pub(super) fn read(data: &'a [u8]) -> Result<Self, Problem> {
        let text = utf8(data)?;
        if u32::try_from(text.len()).is_err() {
            return Err("the file is too large");
        }
        let mut scanner = Scanner {
            text: &text,
            at: 0,
            // A little more than a snapshot has.
            nodes: Vec::with_capacity(text.len() / 12),
        };
        scanner.value(0)?;
        scanner.skip_space();
        if scanner.at < text.len() {
            return Err("the file has something after its end");
        }
        let nodes = scanner.nodes;
        Ok(Document { text, nodes })
    }

    pub(super) fn root(&self) -> Value<'_> {
        Value {
            document: self,
            index: 0,
        }
    }
}

/// The text as UTF-8, which is checked only where it is used. Without a byte order mark the encoding
/// shows in where the zeros are, as the first character is always ASCII.
fn utf8(data: &[u8]) -> Result<Cow<'_, [u8]>, Problem> {
    let (is_wide, is_big_endian, rest) = match data {
        [0xEF, 0xBB, 0xBF, rest @ ..] => return Ok(Cow::Borrowed(rest)),
        [0, 0, 0xFE, 0xFF, rest @ ..] => (true, true, rest),
        [0xFE, 0xFF, rest @ ..] => (false, true, rest),
        [0xFF, 0xFE, rest @ ..] => (false, false, rest),
        [0, 0, 0, _, ..] => (true, true, data),
        [_, 0, 0, 0, ..] => (true, false, data),
        [0, _, 0, _, ..] | [0, _] => (false, true, data),
        [_, 0, _, 0, ..] | [_, 0] => (false, false, data),
        _ => return Ok(Cow::Borrowed(data)),
    };
    let text: Option<String> = if is_wide {
        let (units, _) = rest.as_chunks::<4>();
        units
            .iter()
            .map(|unit| match is_big_endian {
                true => char::from_u32(u32::from_be_bytes(*unit)),
                false => char::from_u32(u32::from_le_bytes(*unit)),
            })
            .collect()
    } else {
        let (units, _) = rest.as_chunks::<2>();
        let units = units.iter().map(|unit| match is_big_endian {
            true => u16::from_be_bytes(*unit),
            false => u16::from_le_bytes(*unit),
        });
        char::decode_utf16(units).collect::<Result<_, _>>().ok()
    };
    Ok(Cow::Owned(text.ok_or(SYNTAX)?.into_bytes()))
}

struct Scanner<'a> {
    text: &'a [u8],
    at: usize,
    nodes: Vec<Node>,
}

impl Scanner<'_> {
    fn peek(&self) -> Option<u8> {
        self.text.get(self.at).copied()
    }

    fn skip_space(&mut self) {
        while let Some(b' ' | b'\n' | b'\r' | b'\t') = self.peek() {
            self.at += 1;
        }
    }

    /// The next byte that is not space, which stays unread.
    fn next(&mut self) -> Result<u8, Problem> {
        self.skip_space();
        self.peek().ok_or(TRUNCATED)
    }

    fn push(&mut self, kind: Kind, start: usize, end: usize) -> usize {
        self.nodes.push(Node {
            kind,
            start: position(start),
            end: position(end),
        });
        self.nodes.len() - 1
    }

    /// `depth` is the number of lists and objects around the value.
    fn value(&mut self, depth: u32) -> Result<(), Problem> {
        match self.next()? {
            b'"' => self.string(),
            b'{' => self.items(Kind::Object, b'}', depth),
            b'[' => self.items(Kind::List, b']', depth),
            b'-' | b'0'..=b'9' => {
                let start = self.at;
                while let Some(b'0'..=b'9' | b'-' | b'+' | b'.' | b'e' | b'E') = self.peek() {
                    self.at += 1;
                }
                self.push(Kind::Number, start, self.at);
                Ok(())
            }
            b't' => self.word(b"true", Kind::True),
            b'f' => self.word(b"false", Kind::False),
            b'n' => self.word(b"null", Kind::Null),
            _ => Err(SYNTAX),
        }
    }

    fn word(&mut self, word: &[u8], kind: Kind) -> Result<(), Problem> {
        let rest = self.text.get(self.at..).unwrap_or_default();
        if !rest.starts_with(word) {
            return Err(SYNTAX);
        }
        self.at += word.len();
        self.push(kind, 0, 0);
        Ok(())
    }

    fn string(&mut self) -> Result<(), Problem> {
        self.at += 1;
        let start = self.at;
        let mut kind = Kind::PlainString;
        loop {
            match self.peek().ok_or(TRUNCATED)? {
                b'"' => break,
                b'\\' => {
                    kind = Kind::String;
                    let rest = self.text.get(self.at + 1..).unwrap_or_default();
                    // Whether they are hex digits is checked when the string is read.
                    self.at += match rest {
                        [b'u', digits @ ..] => match digits.first_chunk::<4>() {
                            Some(digits) if !digits.contains(&b'"') => 6,
                            _ => return Err(SYNTAX),
                        },
                        _ => 2,
                    };
                }
                byte => {
                    if byte < b' ' {
                        kind = Kind::String;
                    }
                    self.at += 1;
                }
            }
        }
        self.push(kind, start, self.at);
        self.at += 1;
        Ok(())
    }

    fn items(&mut self, kind: Kind, close: u8, depth: u32) -> Result<(), Problem> {
        if depth >= MAX_DEPTH {
            return Err("the file is nested too deeply");
        }
        self.at += 1;
        let node = self.push(kind, 0, 0);
        let mut next = self.next()?;
        while next != close {
            if kind == Kind::Object {
                if next != b'"' {
                    return Err(SYNTAX);
                }
                self.string()?;
                if self.next()? != b':' {
                    return Err(SYNTAX);
                }
                self.at += 1;
            }
            self.value(depth + 1)?;
            next = self.next()?;
            if next == b',' {
                self.at += 1;
                next = self.next()?;
            } else if next != close {
                return Err(SYNTAX);
            }
        }
        self.at += 1;
        let end = position(self.nodes.len());
        if let Some(node) = self.nodes.get_mut(node) {
            node.end = end;
        }
        Ok(())
    }
}

/// A position in the text or among its nodes, of which there are fewer than bytes: `read` has checked
/// that these fit.
fn position(n: usize) -> u32 {
    u32::try_from(n).unwrap_or(u32::MAX)
}

/// A value of a document. Reading it as something it is not is an error, which for null too.
#[derive(Clone, Copy)]
pub(super) struct Value<'a> {
    document: &'a Document<'a>,
    index: usize,
}

impl<'a> Value<'a> {
    fn node(self) -> Node {
        // Every index comes from the document itself.
        let missing = Node {
            kind: Kind::Null,
            start: 0,
            end: 0,
        };
        *self.document.nodes.get(self.index).unwrap_or(&missing)
    }

    fn text(self, node: Node) -> &'a [u8] {
        let range = node.start as usize..node.end as usize;
        self.document.text.get(range).unwrap_or_default()
    }

    /// The values inside a list, or the keys and values of an object.
    fn inside(self, node: Node) -> impl Iterator<Item = Value<'a>> {
        let end = node.end as usize;
        let mut index = self.index + 1;
        std::iter::from_fn(move || {
            let value = Value { index, ..self };
            (index < end).then(|| {
                let node = value.node();
                index = match node.kind {
                    Kind::List | Kind::Object => node.end as usize,
                    _ => index + 1,
                };
                value
            })
        })
    }

    pub(super) fn is_null(self) -> bool {
        self.node().kind == Kind::Null
    }

    pub(super) fn list(self) -> Result<impl Iterator<Item = Value<'a>>, Problem> {
        let node = self.node();
        match node.kind {
            Kind::List => Ok(self.inside(node)),
            _ => Err("is not a list"),
        }
    }

    /// The keys and values, as they are in the file, equal keys included.
    pub(super) fn members(
        self,
    ) -> Result<impl Iterator<Item = Result<(Cow<'a, str>, Value<'a>), Problem>>, Problem> {
        let node = self.node();
        if node.kind != Kind::Object {
            return Err("is not an object");
        }
        let mut inside = self.inside(node);
        Ok(std::iter::from_fn(move || {
            let (key, value) = (inside.next()?, inside.next()?);
            Some(key.string().map(|key| (key, value)))
        }))
    }

    /// The values of an object's keys `names`. Others are left out.
    pub(super) fn fields<const N: usize>(
        self,
        names: [&'static str; N],
    ) -> Result<[Field<'a>; N], Problem> {
        let mut fields = names.map(|name| Field { name, value: None });
        for member in self.members()? {
            let (key, value) = member?;
            if let Some(field) = fields.iter_mut().find(|field| field.name == key) {
                field.value.get_or_insert(value);
            }
        }
        Ok(fields)
    }

    pub(super) fn string(self) -> Result<Cow<'a, str>, Problem> {
        let node = self.node();
        let text = self.text(node);
        match node.kind {
            Kind::PlainString => str::from_utf8(text).map(Cow::Borrowed).ok(),
            Kind::String => unescape(text).map(Cow::Owned),
            _ => return Err("is not a string"),
        }
        .ok_or(BAD_TEXT)
    }

    pub(super) fn bool(self) -> Result<bool, Problem> {
        match self.node().kind {
            Kind::True => Ok(true),
            Kind::False => Ok(false),
            _ => Err("is not true or false"),
        }
    }

    fn number(self) -> Result<Number<'a>, Problem> {
        let node = self.node();
        match node.kind {
            Kind::Number => Number::new(self.text(node)).ok_or(BAD_NUMBER),
            _ => Err("is not a number"),
        }
    }

    pub(super) fn int(self) -> Result<i64, Problem> {
        self.number()?.int().ok_or("is not an integer that fits")
    }

    pub(super) fn double(self) -> Result<f64, Problem> {
        self.number()?.double().ok_or("is not a number that fits")
    }
}

/// What an object has for a key, if anything.
#[derive(Clone, Copy)]
pub(super) struct Field<'a> {
    pub(super) name: &'static str,
    value: Option<Value<'a>>,
}

impl<'a> Field<'a> {
    /// Reads the value with `read`. Errors name the key.
    pub(super) fn get<T>(
        self,
        read: impl FnOnce(Value<'a>) -> Result<T, Problem>,
    ) -> Result<T, String> {
        self.value
            .ok_or("is missing")
            .and_then(read)
            .map_err(|problem| format!("{} {problem}", self.name))
    }

    /// `None` if there is no value or it is null.
    pub(super) fn get_optional<T>(
        self,
        read: impl FnOnce(Value<'a>) -> Result<T, Problem>,
    ) -> Result<Option<T>, String> {
        match self.value {
            Some(value) if !value.is_null() => self.get(read).map(Some),
            _ => Ok(None),
        }
    }
}

/// `None` for control characters, unknown escapes, half a surrogate pair and what is not UTF-8.
fn unescape(text: &[u8]) -> Option<String> {
    let mut rest = str::from_utf8(text).ok()?;
    let mut result = String::with_capacity(rest.len());
    while let Some(at) = rest.find(|c| c == '\\' || c < ' ') {
        let (before, escape) = rest.split_at(at);
        result.push_str(before);
        let mut chars = escape.strip_prefix('\\')?.chars();
        let c = match chars.next()? {
            c @ ('"' | '\\' | '/') => c,
            'b' => '\u{8}',
            'f' => '\u{C}',
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            'u' => {
                let (first, after) = hex(chars.as_str())?;
                chars = after.chars();
                if (0xD800..0xDC00).contains(&first) {
                    let (second, after) = hex(after.strip_prefix("\\u")?)?;
                    chars = after.chars();
                    char::decode_utf16([first, second]).next()?.ok()?
                } else {
                    char::from_u32(first.into())?
                }
            }
            _ => return None,
        };
        result.push(c);
        rest = chars.as_str();
    }
    result.push_str(rest);
    Some(result)
}

/// The four hex digits `text` starts with, and what follows them.
fn hex(text: &str) -> Option<(u16, &str)> {
    let (digits, rest) = text.split_at_checked(4)?;
    if !digits.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    Some((u16::from_str_radix(digits, 16).ok()?, rest))
}

/// A number that is written as JSON wants it.
struct Number<'a> {
    text: &'a str,
    /// The digits before the point, without the sign.
    whole: &'a str,
    /// The digits after the point.
    fraction: &'a str,
    /// Without the `e`.
    exponent: Option<&'a str>,
}

impl<'a> Number<'a> {
    fn new(text: &'a [u8]) -> Option<Self> {
        let text = str::from_utf8(text).ok()?;
        let digits = |text: &str| !text.is_empty() && text.bytes().all(|b| b.is_ascii_digit());
        let rest = text.strip_prefix('-').unwrap_or(text);
        let (mantissa, exponent) = match rest.split_once(['e', 'E']) {
            Some((mantissa, exponent)) => (mantissa, Some(exponent)),
            None => (rest, None),
        };
        let (whole, fraction) = match mantissa.split_once('.') {
            Some((whole, fraction)) if digits(fraction) => (whole, fraction),
            Some(_) => return None,
            None => (mantissa, ""),
        };
        let has_leading_zero = whole.len() > 1 && whole.starts_with('0');
        let is_valid = digits(whole)
            && !has_leading_zero
            && exponent.is_none_or(|e| digits(e.strip_prefix(['+', '-']).unwrap_or(e)));
        is_valid.then_some(Number {
            text,
            whole,
            fraction,
            exponent,
        })
    }

    /// A number with a point or an exponent counts as the double nearest to it, if that is whole. So
    /// a fraction too small for a double to show is dropped. From 2^53 on, where the double may be
    /// another integer, `large_int` has the last word.
    fn int(&self) -> Option<i64> {
        if self.fraction.is_empty() && self.exponent.is_none() {
            return self.text.parse().ok();
        }
        let double: f64 = self.text.parse().ok()?;
        if double.abs() >= TWO_POW_53 {
            let fits = (-TWO_POW_63..TWO_POW_63).contains(&double);
            return if fits { self.large_int() } else { None };
        }
        // Exact, as it is whole and in range.
        (double.fract() == 0.0).then_some(double as i64)
    }

    /// The number cut at the point, which Foundation gets from a `Decimal`. That holds 128 bits of
    /// digits and ignores any after those, but only converts to an integer if the digits fit 64 bits.
    fn large_int(&self) -> Option<i64> {
        let mut exponent: i64 = self.exponent.map_or(Some(0), |e| e.parse().ok())?;
        let mut digits: u128 = 0;
        let mut is_full = false;
        let whole = self.whole.bytes().map(|b| (b, 0));
        for (byte, shift) in whole.chain(self.fraction.bytes().map(|b| (b, 1))) {
            let more = digits
                .checked_mul(10)
                .and_then(|n| n.checked_add(u128::from(byte - b'0')));
            match more.filter(|_| !is_full) {
                Some(more) => digits = more,
                None => is_full = true,
            }
            exponent = exponent.checked_add(i64::from(is_full) - shift)?;
        }
        while digits != 0 && digits.is_multiple_of(10) {
            digits /= 10;
            exponent = exponent.checked_add(1)?;
        }
        let digits = u64::try_from(digits).ok()?;
        let scale = 10_u64.checked_pow(u32::try_from(exponent.unsigned_abs()).ok()?)?;
        let size = if exponent < 0 {
            digits / scale
        } else {
            digits.checked_mul(scale)?
        };
        let size = i64::try_from(size).ok()?;
        Some(if self.text.starts_with('-') {
            -size
        } else {
            size
        })
    }

    /// The nearest double. Numbers too large for one are refused, and so are those too close to 0.
    fn double(&self) -> Option<f64> {
        let double: f64 = self.text.parse().ok()?;
        let is_zero = |digits: &str| digits.bytes().all(|b| b == b'0');
        let fits = double.is_finite()
            && (double != 0.0 || (is_zero(self.whole) && is_zero(self.fraction)));
        fits.then_some(double)
    }
}

/// Writes JSON without any space. The caller gives the keys of an object in order.
pub(super) struct Writer {
    out: String,
}

impl Writer {
    pub(super) fn with_capacity(bytes: usize) -> Self {
        Writer {
            out: String::with_capacity(bytes),
        }
    }

    pub(super) fn finish(self) -> Vec<u8> {
        self.out.into_bytes()
    }

    /// A comma, unless the list or object has just begun.
    fn separate(&mut self) {
        if !self.out.ends_with(['[', '{']) {
            self.out.push(',');
        }
    }

    pub(super) fn object(&mut self, members: impl FnOnce(&mut Self)) {
        self.out.push('{');
        members(self);
        self.out.push('}');
    }

    /// `name` needs no escapes.
    pub(super) fn field(&mut self, name: &'static str) -> &mut Self {
        self.separate();
        self.out.push('"');
        self.out.push_str(name);
        self.out.push_str("\":");
        self
    }

    /// Like `field`, for any text.
    pub(super) fn key(&mut self, key: &str) -> &mut Self {
        self.separate();
        self.string(key);
        self.out.push(':');
        self
    }

    pub(super) fn list<T>(
        &mut self,
        items: impl IntoIterator<Item = T>,
        mut write: impl FnMut(&mut Self, T),
    ) {
        self.out.push('[');
        for item in items {
            self.separate();
            write(self, item);
        }
        self.out.push(']');
    }

    pub(super) fn null(&mut self) {
        self.out.push_str("null");
    }

    pub(super) fn bool(&mut self, value: bool) {
        self.out.push_str(if value { "true" } else { "false" });
    }

    pub(super) fn int(&mut self, value: i64) {
        self.display(format_args!("{value}"));
    }

    fn display(&mut self, text: std::fmt::Arguments<'_>) {
        // Writing to a string cannot fail.
        let _ = self.out.write_fmt(text);
    }

    /// The shortest text that gives `value` again, as Swift describes a double, but without `.0`.
    /// `value` must be finite.
    pub(super) fn double(&mut self, value: f64) {
        // Where two shortest texts are as near, this takes the even digit, as Swift does and Rust
        // does not.
        let mut buffer = zmij::Buffer::new();
        let text = buffer.format_finite(value);
        if value == 0.0 || (1e-4..=TWO_POW_53).contains(&value.abs()) {
            // Never has an exponent in this range.
            self.out.push_str(text.strip_suffix(".0").unwrap_or(text));
            return;
        }
        // One digit, a point if there are more, and an exponent with a sign and two digits or more.
        let (sign, text) = match text.strip_prefix('-') {
            Some(text) => ("-", text),
            None => ("", text),
        };
        let (mantissa, exponent) = text.split_once('e').unwrap_or((text, "0"));
        let (whole, fraction) = mantissa.split_once('.').unwrap_or((mantissa, ""));
        let digits = format!("{whole}{fraction}");
        let digits = digits.trim_start_matches('0');
        let exponent =
            exponent.parse().unwrap_or(0) + digits.len() as i64 - fraction.len() as i64 - 1;
        let digits = digits.trim_end_matches('0');
        let (first, rest) = digits.split_at_checked(1).unwrap_or((digits, ""));
        let point = if rest.is_empty() { "" } else { "." };
        self.display(format_args!("{sign}{first}{point}{rest}e{exponent:+03}"));
    }

    /// A string that needs no escapes, written by `write`.
    pub(super) fn plain(&mut self, write: impl FnOnce(&mut String)) {
        self.out.push('"');
        write(&mut self.out);
        self.out.push('"');
    }

    /// Only quotes, slashes and the control characters before the space are escaped.
    pub(super) fn string(&mut self, text: &str) {
        self.out.push('"');
        let mut rest = text;
        while let Some(at) = rest
            .bytes()
            .position(|b| b < b' ' || matches!(b, b'"' | b'\\' | b'/'))
        {
            let (before, from) = rest.split_at(at);
            self.out.push_str(before);
            let mut chars = from.chars();
            match chars.next().unwrap_or_default() {
                c @ ('"' | '\\' | '/') => {
                    self.out.push('\\');
                    self.out.push(c);
                }
                '\u{8}' => self.out.push_str("\\b"),
                '\u{C}' => self.out.push_str("\\f"),
                '\n' => self.out.push_str("\\n"),
                '\r' => self.out.push_str("\\r"),
                '\t' => self.out.push_str("\\t"),
                c => self.display(format_args!("\\u{:04x}", u32::from(c))),
            }
            rest = chars.as_str();
        }
        self.out.push_str(rest);
        self.out.push('"');
    }
}
