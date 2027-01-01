//! The core's snapshot files against those of the Swift code, byte for byte.
//!
//! Everything in `golden/snapshots` comes from the Swift implementation, `DeviceSnapshot.encoded()`
//! and `.decode(_:)` in `TuneNook/Sync/SyncSnapshot.swift`, at commit 4154eef, on macOS 27.3
//! (26C62) with Xcode 27.3 (27C47). A temporary test in `TuneNookTests`, not part of the repository,
//! drove it.
//!
//! - `01-empty.json` to `13-large.json`: files as Swift writes them.
//! - `decoding.json`: inputs, as text or as `inputHex` where they are not UTF-8, each with what Swift
//!   writes after reading it, as `output`, or with the `error` it refuses it with.
//! - `dates.json`: milliseconds since 1970 as Swift writes them; seconds that are not whole
//!   milliseconds, likewise; and texts as Swift writes them after reading them, null if it refuses.
//! - `doubles.json`: the bits of 200 doubles and how Swift writes each as `activeSeconds`.
//!
//! # Making them again
//!
//! The last three hold their own inputs: have Swift fill in the other fields, with `exportedAt` of a
//! snapshot for the dates. `JSONSerialization` with `prettyPrinted`, `sortedKeys` and
//! `withoutEscapingSlashes` writes them, with a newline at the end.
//!
//! Swift reads each of the numbered files and writes the same bytes again, which the test checked, so
//! their content is the recipe too. It does not show:
//! - 02, 05, 07, 11: the order of the records, goals and icons, which were not sorted;
//! - 09: `t` in seconds was distantPast, distantFuture, 0, -0.001, -1.5, 0.0004, 0.0005, 0.0006,
//!   0.0015, -0.0005, -0.0006, 1700000000.1234, .1235, .1236 and .9996, 951782400.999, -2203977600,
//!   -11676096000, -12219292800, -12219292800.001, -62135596800, 253402300799.999, 253402300800,
//!   4e12, 1e15, -62135769601 and -1e12, for a topic, task, session and goal each, but no goal before
//!   distantPast: read again, it would be sorted as a date AD;
//! - 13: the random numbers are those of `stats_golden.rs`, with seed 7, and `id()` is that of
//!   `estimates_golden.rs`. A time is between(1500000000000, 1800000000000) ms, and a stamp is a time,
//!   pick(MAC-A, MAC-B) and deleted = percent(5). 200 topics "Topic n": `id()`, stamp, pick of the
//!   two colors, created. 800 tasks "Task n": topic = percent(90) ? between(0, 199) : none, `id()`,
//!   stamp, estimate between(0, 8), done = percent(50), created, completed = percent(50) ? time :
//!   none, deadline = percent(30) ? time : none. 2,000 sessions: task = percent(70) ? between(0, 799)
//!   : none, `id()`, stamp, pick(focus, shortBreak, longBreak), start, end, active = between(0,
//!   3000000) ms, completed = percent(90).
//!
//! This test does all of that. Put it in `TuneNookTests`, run `xcodegen generate` and then only this
//! test with `xcodebuild test`. It checks the numbered files and writes the others to the folder it
//! prints. On another macOS, what differs there is what that version does differently.
//!
//! ```swift
//! import Foundation
//! import Testing
//! @testable import TuneNook
//!
//! @Test func snapshotGolden() throws {
//!     let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
//!     let golden = root.appendingPathComponent("core/tunenook-core/tests/golden/snapshots")
//!     let out = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-golden")
//!     try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
//!     print("GOLDEN", out.path, ProcessInfo.processInfo.operatingSystemVersionString)
//!
//!     func read<T>(_ name: String) throws -> T {
//!         let data = try Data(contentsOf: golden.appendingPathComponent(name))
//!         return try #require(try JSONSerialization.jsonObject(with: data) as? T)
//!     }
//!     func write(_ object: Any, _ name: String) throws {
//!         let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
//!         let data = try JSONSerialization.data(withJSONObject: object, options: options)
//!         try (data + Data("\n".utf8)).write(to: out.appendingPathComponent(name))
//!     }
//!     func text(_ snapshot: DeviceSnapshot) throws -> String {
//!         String(decoding: try snapshot.encoded(), as: UTF8.self)
//!     }
//!     func part(_ text: String, after key: String, upTo end: Character) -> String {
//!         String(text[text.range(of: key)!.upperBound...].prefix { $0 != end })
//!     }
//!     func exported(_ text: String) -> String { part(text, after: #""exportedAt":""#, upTo: "\"") }
//!
//!     let names = try FileManager.default.contentsOfDirectory(atPath: golden.path)
//!     for name in names.sorted() where name.first!.isNumber {
//!         let data = try Data(contentsOf: golden.appendingPathComponent(name))
//!         #expect(try DeviceSnapshot.decode(data).encoded() == data, "\(name)")
//!     }
//!
//!     var cases: [[String: Any]] = try read("decoding.json")
//!     for i in cases.indices {
//!         (cases[i]["output"], cases[i]["error"]) = (nil, nil)
//!         var data = Data((cases[i]["input"] as? String ?? "").utf8)
//!         if let hex = (cases[i]["inputHex"] as? String).map(Array.init) {
//!             data = Data(stride(from: 0, to: hex.count, by: 2).map { UInt8(String(hex[$0...$0 + 1]), radix: 16)! })
//!         }
//!         do { cases[i]["output"] = try text(DeviceSnapshot.decode(data)) } catch {
//!             let (kind, context) = switch error as! DecodingError {
//!             case .typeMismatch(_, let c): ("typeMismatch", c)
//!             case .valueNotFound(_, let c): ("valueNotFound", c)
//!             case .keyNotFound(_, let c): ("keyNotFound", c)
//!             case .dataCorrupted(let c): ("dataCorrupted", c)
//!             @unknown default: fatalError()
//!             }
//!             let cause = (context.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
//!             cases[i]["error"] = "\(kind): \(cause ?? context.debugDescription)"
//!         }
//!     }
//!     try write(cases, "decoding.json")
//!
//!     var empty = DeviceSnapshot.empty(deviceID: "d", deviceName: "n")
//!     var doubles: [[String: Any]] = try read("doubles.json")
//!     for i in doubles.indices {
//!         let value = Double(bitPattern: UInt64(doubles[i]["bits"] as! String, radix: 16)!)
//!         let meta = SyncMeta(modifiedAt: .distantPast, modifiedBy: "A", deleted: false)
//!         empty.sessions = [SyncSession(
//!             id: UUID(), meta: meta, kind: "focus", startedAt: .distantPast, endedAt: .distantPast,
//!             activeSeconds: value, completed: true, taskID: nil)]
//!         doubles[i]["text"] = part(try text(empty), after: #""activeSeconds":"#, upTo: ",")
//!     }
//!     try write(doubles, "doubles.json")
//!     empty.sessions = []
//!
//!     var dates: [String: [[String: Any]]] = try read("dates.json")
//!     for i in dates["written"]!.indices {
//!         let ms = (dates["written"]![i]["ms"] as! NSNumber).int64Value
//!         empty.exportedAt = Date(timeIntervalSince1970: Double(ms) / 1000)
//!         dates["written"]![i]["text"] = exported(try text(empty))
//!     }
//!     for i in dates["rounded"]!.indices {
//!         let seconds = (dates["rounded"]![i]["seconds"] as! NSNumber).doubleValue
//!         empty.exportedAt = Date(timeIntervalSince1970: seconds)
//!         dates["rounded"]![i]["text"] = exported(try text(empty))
//!     }
//!     empty.exportedAt = Date(timeIntervalSince1970: 0)
//!     let file = try text(empty)
//!     for i in dates["read"]!.indices {
//!         let input = dates["read"]![i]["input"] as! String
//!         let quoted = try JSONSerialization.data(withJSONObject: input, options: .fragmentsAllowed)
//!         let changed = file.replacingOccurrences(
//!             of: #""1970-01-01T00:00:00.000Z""#, with: String(decoding: quoted, as: UTF8.self))
//!         let snapshot = try? DeviceSnapshot.decode(Data(changed.utf8))
//!         dates["read"]![i]["text"] = try snapshot.map { exported(try text($0)) } ?? NSNull()
//!     }
//!     try write(dates, "dates.json")
//! }
//! ```

#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::indexing_slicing
)]

use std::path::PathBuf;

use serde::Deserialize;
use serde::de::DeserializeOwned;
use tunenook_core::error::CoreError;
use tunenook_core::sync::{DeviceSnapshot, SyncMeta, SyncSession};

/// Where the core knowingly differs. No version of the app writes any of these. Of the dates the
/// core refuses every one, so the file is reported as unreadable instead of being read wrongly.
const DATES_ONLY_SWIFT_READS: [&str; 12] = [
    // A number with an exponent.
    "2023-11-14T22:13:20.123e5Z",
    // Years that overflow.
    "2147483648-11-14T22:13:20.123Z",
    "-2147483648-11-14T22:13:20.123Z",
    "-5838270-11-14T22:13:20.123Z",
    // Digits of other scripts.
    "\u{662}\u{660}\u{662}\u{663}-11-14T22:13:20.123Z",
    "\u{968}\u{966}\u{968}\u{969}-11-14T22:13:20.123Z",
    "\u{FF12}\u{FF10}\u{FF12}\u{FF13}-11-14T22:13:20.123Z",
    "1\u{662}-11-14T22:13:20.123Z",
    "2023-\u{660}\u{661}-14T22:13:20.123Z",
    "2023-\u{967}-14T22:13:20.123Z",
    "2023-11-14T22:13:20.\u{665}Z",
    // The name of a month.
    "2023-Nov-14T22:13:20.123Z",
];
/// Swift refuses some zeros with an exponent, such as `0e5`, but not others, such as `0.0e5`.
const ZERO_ONLY_THE_CORE_READS: &str = "active 0e5";
/// Swift's `<` finds no order between `\u{212B}` and `\u{C5}1`, though the first is equal to `\u{C5}`.
const ORDER_ONLY_THE_CORE_KNOWS: &str = "icons, composed and not";

fn folder() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/golden/snapshots")
}

fn read<T: DeserializeOwned>(name: &str) -> T {
    serde_json::from_slice(&std::fs::read(folder().join(name)).unwrap()).unwrap()
}

/// The numbered files, by name.
fn snapshots() -> Vec<(String, Vec<u8>)> {
    let mut files: Vec<(String, Vec<u8>)> = std::fs::read_dir(folder())
        .unwrap()
        .map(|entry| entry.unwrap())
        .map(|entry| (entry.file_name().into_string().unwrap(), entry.path()))
        .filter(|(name, _)| name.starts_with(|c: char| c.is_ascii_digit()))
        .map(|(name, path)| (name, std::fs::read(path).unwrap()))
        .collect();
    files.sort();
    assert_eq!(files.len(), 13);
    files
}

fn assert_same(name: &str, ours: &[u8], swift: &[u8]) {
    if ours == swift {
        return;
    }
    let at = ours.iter().zip(swift).take_while(|(a, b)| a == b).count();
    let part = |bytes: &[u8]| {
        let range = at.saturating_sub(60)..(at + 60).min(bytes.len());
        String::from_utf8_lossy(&bytes[range]).into_owned()
    };
    panic!(
        "{name} differs at byte {at}:\n  core  {}\n  Swift {}",
        part(ours),
        part(swift)
    );
}

fn snapshot() -> DeviceSnapshot {
    DeviceSnapshot {
        format_version: DeviceSnapshot::CURRENT_FORMAT,
        device_id: "d".to_owned(),
        device_name: "n".to_owned(),
        app_version: "v".to_owned(),
        exported_at_ms: 0,
        topics: vec![],
        tasks: vec![],
        sessions: vec![],
        settings: Default::default(),
        goals: vec![],
        unlocked_icons: vec![],
    }
}

fn with_active_seconds(active_seconds: f64) -> DeviceSnapshot {
    DeviceSnapshot {
        sessions: vec![SyncSession {
            id: "00000000-0000-0000-0000-00000000000A".to_owned(),
            meta: SyncMeta {
                modified_at_ms: 0,
                modified_by: "A".to_owned(),
                deleted: false,
            },
            kind: "focus".to_owned(),
            started_at_ms: 0,
            ended_at_ms: 0,
            active_seconds,
            completed: true,
            task_id: None,
        }],
        ..snapshot()
    }
}

/// The text between `before` and the next `after`.
fn between(snapshot: &DeviceSnapshot, before: &str, after: char) -> String {
    let text = String::from_utf8(snapshot.encode().unwrap()).unwrap();
    let (_, rest) = text.split_once(before).unwrap();
    rest.split_once(after).unwrap().0.to_owned()
}

fn exported_at(snapshot: &DeviceSnapshot) -> String {
    between(snapshot, "\"exportedAt\":\"", '"')
}

#[test]
fn decode_then_encode_is_byte_identical() {
    for (name, bytes) in snapshots() {
        let snapshot = DeviceSnapshot::decode(&bytes).unwrap_or_else(|e| panic!("{name}: {e}"));
        assert_same(&name, &snapshot.encode().unwrap(), &bytes);
    }
}

#[test]
fn the_order_of_records_does_not_change_the_bytes() {
    for (name, bytes) in snapshots() {
        // These have records that are equal to the sort, which stay in their order.
        if name == "09-dates.json" || name == "12-duplicates.json" {
            continue;
        }
        let mut snapshot = DeviceSnapshot::decode(&bytes).unwrap();
        snapshot.topics.reverse();
        snapshot.tasks.reverse();
        snapshot.sessions.reverse();
        snapshot.goals.reverse();
        snapshot.unlocked_icons.reverse();
        assert_same(&name, &snapshot.encode().unwrap(), &bytes);
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Case {
    name: String,
    input: Option<String>,
    input_hex: Option<String>,
    output: Option<String>,
    error: Option<String>,
}

impl Case {
    fn bytes(&self) -> Vec<u8> {
        match (&self.input, &self.input_hex) {
            (Some(text), None) => text.clone().into_bytes(),
            (None, Some(hex)) => (0..hex.len())
                .step_by(2)
                .map(|at| u8::from_str_radix(&hex[at..at + 2], 16).unwrap())
                .collect(),
            _ => panic!("{} has no input", self.name),
        }
    }
}

#[test]
fn reads_and_refuses_what_swift_does() {
    let cases: Vec<Case> = read("decoding.json");
    assert_eq!(cases.len(), 264);
    for case in cases {
        let ours = DeviceSnapshot::decode(&case.bytes());
        let name = &case.name;
        match (ours, case.output, case.error) {
            (ours, None, Some(_)) if name == ZERO_ONLY_THE_CORE_READS => {
                let ours = ours.expect(name);
                assert_eq!(ours.sessions.len(), 1);
                assert_eq!(ours.sessions[0].active_seconds.to_bits(), 0);
            }
            (Ok(ours), Some(swift), None) if name == ORDER_ONLY_THE_CORE_KNOWS => {
                assert!(swift.ends_with("[\"\u{C5}1\",\"\u{212B}\"]}"));
                let ours = String::from_utf8(ours.encode().unwrap()).unwrap();
                assert!(ours.ends_with("[\"\u{212B}\",\"\u{C5}1\"]}"));
            }
            (Ok(ours), Some(swift), None) => {
                assert_same(name, &ours.encode().unwrap(), swift.as_bytes());
            }
            (Err(CoreError::Snapshot { .. }), None, Some(_)) => {}
            (ours, output, error) => {
                panic!("{name}: core {ours:?}, Swift {output:?} {error:?}")
            }
        }
    }
}

#[derive(Deserialize)]
struct Dates {
    written: Vec<Written>,
    rounded: Vec<Rounded>,
    read: Vec<Read>,
}

#[derive(Deserialize)]
struct Written {
    ms: i64,
    text: String,
}

#[derive(Deserialize)]
struct Rounded {
    seconds: f64,
    text: String,
}

#[derive(Deserialize)]
struct Read {
    input: String,
    text: Option<String>,
}

#[test]
fn dates_match_swift() {
    let dates: Dates = read("dates.json");
    assert_eq!(
        (dates.written.len(), dates.rounded.len(), dates.read.len()),
        (234, 81, 814)
    );
    for Written { ms, text } in dates.written {
        let snapshot = DeviceSnapshot {
            exported_at_ms: ms,
            ..snapshot()
        };
        assert_eq!(exported_at(&snapshot), text, "{ms}");
    }
    let empty = String::from_utf8(snapshot().encode().unwrap()).unwrap();
    let mut refused = Vec::new();
    for Read { input, text } in dates.read {
        let quoted = serde_json::to_string(&input).unwrap();
        let file = empty.replace("\"1970-01-01T00:00:00.000Z\"", &quoted);
        let ours = DeviceSnapshot::decode(file.as_bytes());
        if ours.is_err() && text.is_some() {
            refused.push(input);
            continue;
        }
        assert_eq!(ours.ok().map(|s| exported_at(&s)), text, "{input:?}");
    }
    refused.sort();
    let mut expected = DATES_ONLY_SWIFT_READS;
    expected.sort_unstable();
    assert_eq!(refused, expected);
}

/// How a Swift date becomes the milliseconds of a snapshot. The core has none that are not whole;
/// this is the rule for whoever brings some in.
#[test]
fn swift_rounds_dates_half_up() {
    const REFERENCE: f64 = 978_307_200.0;
    let dates: Dates = read("dates.json");
    for Rounded { seconds, text } in dates.rounded {
        // A `Date` holds the seconds since 2001.
        let seconds_held = (seconds - REFERENCE) + REFERENCE;
        let snapshot = DeviceSnapshot {
            exported_at_ms: seconds_held.mul_add(1000.0, 0.5).floor() as i64,
            ..snapshot()
        };
        assert_eq!(exported_at(&snapshot), text, "{seconds}");
    }
}

#[derive(Deserialize)]
struct Double {
    bits: String,
    text: String,
}

#[test]
fn doubles_match_swift() {
    let doubles: Vec<Double> = read("doubles.json");
    assert_eq!(doubles.len(), 200);
    for Double { bits, text } in doubles {
        let value = f64::from_bits(u64::from_str_radix(&bits, 16).unwrap());
        let snapshot = with_active_seconds(value);
        assert_eq!(between(&snapshot, "\"activeSeconds\":", ','), text);
        let back = DeviceSnapshot::decode(&snapshot.encode().unwrap()).unwrap();
        assert_eq!(
            back.sessions[0].active_seconds.to_bits(),
            value.to_bits(),
            "{text}"
        );
    }
}

/// As with Swift's encoder, which throws.
#[test]
fn a_double_that_is_not_finite_is_an_error() {
    for value in [f64::NAN, f64::INFINITY, f64::NEG_INFINITY] {
        let result = with_active_seconds(value).encode();
        assert!(matches!(result, Err(CoreError::Snapshot { .. })), "{value}");
    }
}
