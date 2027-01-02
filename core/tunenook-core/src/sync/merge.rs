//! Merging the snapshots of every Mac record by record, and what this Mac shows of the result. Macs
//! on the version before the core merge the same files, so both must come to the same bytes:
//! `tests/merge_golden.rs` holds the rules to theirs.

use std::collections::hash_map::Entry;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::hash::Hash;

use super::snapshot::canonical;
use super::{
    DeviceSnapshot, SyncGoal, SyncMeta, SyncSession, SyncSetting, SyncTask, SyncTopic, SyncValue,
};

/// How long a deleted record is kept, so that every Mac hears of it: 90 days.
const TOMBSTONE_SECONDS: f64 = 90.0 * 86_400.0;

/// How many merges a topic is followed through before its tasks are hidden, as in `store::resolve`.
const MAX_MERGE_HOPS: usize = 16;

/// Of each record the version that wins, without deletes of more than 90 days ago, and the icons of
/// all. Where neither of two versions wins, with one stamp on both, it is the one that comes first,
/// so the order of the snapshots matters: this Mac's goes first.
///
/// The result is the file of `identity`, which gives its device and app version and nothing else.
pub fn merge(
    snapshots: &[&DeviceSnapshot],
    identity: &DeviceSnapshot,
    now_ms: i64,
) -> DeviceSnapshot {
    let all = || snapshots.iter().copied();
    DeviceSnapshot {
        format_version: DeviceSnapshot::CURRENT_FORMAT,
        device_id: identity.device_id.clone(),
        device_name: identity.device_name.clone(),
        app_version: identity.app_version.clone(),
        exported_at_ms: now_ms,
        topics: pick(all().flat_map(|s| &s.topics), |r| (&r.id, &r.meta), now_ms),
        tasks: pick(all().flat_map(|s| &s.tasks), |r| (&r.id, &r.meta), now_ms),
        sessions: pick(
            all().flat_map(|s| &s.sessions),
            |r| (&r.id, &r.meta),
            now_ms,
        ),
        settings: pick_settings(all().flat_map(|s| &s.settings), now_ms),
        goals: pick(
            all().flat_map(|s| &s.goals),
            |r| (r.day_ms, &r.meta),
            now_ms,
        ),
        unlocked_icons: unite(all().flat_map(|s| &s.unlocked_icons)),
    }
}

/// In the order the records were first seen.
fn pick<'a, R: Clone + 'a, K: Eq + Hash>(
    records: impl Iterator<Item = &'a R>,
    key_and_meta: impl Fn(&'a R) -> (K, &'a SyncMeta),
    now_ms: i64,
) -> Vec<R> {
    let mut best: Vec<(&R, &SyncMeta)> = Vec::new();
    let mut places: HashMap<K, usize> = HashMap::new();
    for record in records {
        let (key, meta) = key_and_meta(record);
        match places.entry(key) {
            Entry::Vacant(place) => {
                place.insert(best.len());
                best.push((record, meta));
            }
            Entry::Occupied(place) => {
                if let Some(existing) = best.get_mut(*place.get())
                    && meta.wins_over(existing.1)
                {
                    *existing = (record, meta);
                }
            }
        }
    }
    best.into_iter()
        .filter(|(_, meta)| !is_expired(meta, now_ms))
        .map(|(record, _)| record.clone())
        .collect()
}

/// Keys that are equal to Swift are one setting. It keeps the text of the first, whichever wins.
fn pick_settings<'a>(
    settings: impl Iterator<Item = (&'a String, &'a SyncSetting)>,
    now_ms: i64,
) -> BTreeMap<String, SyncSetting> {
    let mut best: HashMap<String, (&String, &SyncSetting)> = HashMap::new();
    for (key, setting) in settings {
        let (_, existing) = best.entry(canonical(key)).or_insert((key, setting));
        if setting.meta.wins_over(&existing.meta) {
            *existing = setting;
        }
    }
    best.into_values()
        .filter(|(_, setting)| !is_expired(&setting.meta, now_ms))
        .map(|(key, setting)| (key.clone(), setting.clone()))
        .collect()
}

/// Each icon once, in the order of a snapshot file. Of those equal to Swift it is the first.
fn unite<'a>(icons: impl Iterator<Item = &'a String>) -> Vec<String> {
    let mut united: BTreeMap<String, &String> = BTreeMap::new();
    for icon in icons {
        united.entry(canonical(icon)).or_insert(icon);
    }
    united.into_values().cloned().collect()
}

fn is_expired(meta: &SyncMeta, now_ms: i64) -> bool {
    meta.deleted && is_past_window(meta.modified_at_ms, now_ms)
}

/// Whether `ms` was more than 90 days ago. Also what makes a whole file too old to be merged.
///
/// Worked out in seconds, as a Swift `Date` holds them. Those of 19 January 2038 and later are less
/// exact than those before, so until 90 days after it some deletes of exactly 90 days ago count as
/// older.
pub(super) fn is_past_window(ms: i64, now_ms: i64) -> bool {
    let seconds = |ms: i64| ms as f64 / 1000.0 - 978_307_200.0;
    seconds(now_ms) - seconds(ms) > TOMBSTONE_SECONDS
}

/// What a Mac shows of a merged snapshot: what is not deleted, with merged topics followed.
#[derive(Clone, Debug, PartialEq)]
pub struct ResolvedState {
    pub topics: Vec<SyncTopic>,
    /// Those that lead to a topic in `topics`, which is their `topic_id` here. The others are
    /// hidden, but stay in the snapshot.
    pub tasks: Vec<SyncTask>,
    /// Without the `task_id` of a task that is not in `tasks`.
    pub sessions: Vec<SyncSession>,
    pub settings: BTreeMap<String, SyncValue>,
    /// By day.
    pub goals: Vec<SyncGoal>,
    /// Each once, in the order of a snapshot file.
    pub unlocked_icons: Vec<String>,
}

/// `store::resolve` does the same to the rows of a store.
pub fn resolve(snapshot: &DeviceSnapshot) -> ResolvedState {
    let mut by_id: HashMap<&str, &SyncTopic> = HashMap::with_capacity(snapshot.topics.len());
    for topic in &snapshot.topics {
        by_id.entry(&topic.id).or_insert(topic);
    }
    // A loop never meets a live topic, and the hops end it.
    let live_topic = |start: &str| {
        let mut topic = *by_id.get(start)?;
        for _ in 0..MAX_MERGE_HOPS {
            if !topic.meta.deleted {
                break;
            }
            topic = *by_id.get(topic.merged_into.as_deref()?)?;
        }
        (!topic.meta.deleted).then(|| topic.id.clone())
    };

    let tasks: Vec<SyncTask> = (snapshot.tasks.iter())
        .filter(|task| !task.meta.deleted)
        .filter_map(|task| {
            let topic_id = live_topic(task.topic_id.as_deref()?)?;
            Some(SyncTask {
                topic_id: Some(topic_id),
                ..task.clone()
            })
        })
        .collect();
    let live_tasks: HashSet<&str> = tasks.iter().map(|task| task.id.as_str()).collect();
    let sessions = (snapshot.sessions.iter())
        .filter(|session| !session.meta.deleted)
        .map(|session| {
            let mut session = session.clone();
            session.task_id = (session.task_id).filter(|id| live_tasks.contains(id.as_str()));
            session
        })
        .collect();
    let mut goals: Vec<SyncGoal> = (snapshot.goals.iter())
        .filter(|goal| !goal.meta.deleted)
        .cloned()
        .collect();
    goals.sort_by_key(|goal| goal.day_ms);

    ResolvedState {
        topics: (snapshot.topics.iter())
            .filter(|topic| !topic.meta.deleted)
            .cloned()
            .collect(),
        sessions,
        tasks,
        settings: (snapshot.settings.iter())
            .filter(|(_, setting)| !setting.meta.deleted)
            .map(|(key, setting)| (key.clone(), setting.value.clone()))
            .collect(),
        goals,
        unlocked_icons: unite(snapshot.unlocked_icons.iter()),
    }
}

#[cfg(test)]
mod tests {
    use rusqlite::params;

    use super::*;
    use crate::core::Core;
    use crate::store;
    use crate::store::testing::{Place, visible};
    use crate::sync::testing::{
        DAY, T0, goal, gone, merged, meta, session, setting, snapshot, task, topic,
    };
    use crate::testkit::Random;
    use SyncValue::Int;

    fn with_topics(device: &str, topics: Vec<SyncTopic>) -> DeviceSnapshot {
        DeviceSnapshot {
            topics,
            ..snapshot(device)
        }
    }

    fn with_settings(device: &str, settings: [(&str, SyncSetting); 2]) -> DeviceSnapshot {
        DeviceSnapshot {
            settings: settings.map(|(k, s)| (k.to_owned(), s)).into(),
            ..snapshot(device)
        }
    }

    fn with_goals(device: &str, goals: Vec<SyncGoal>) -> DeviceSnapshot {
        DeviceSnapshot {
            goals,
            ..snapshot(device)
        }
    }

    fn with_icons(device: &str, icons: &[&str]) -> DeviceSnapshot {
        DeviceSnapshot {
            unlocked_icons: icons.iter().map(|&icon| icon.to_owned()).collect(),
            ..snapshot(device)
        }
    }

    fn merge_at_t0(snapshots: &[&DeviceSnapshot]) -> DeviceSnapshot {
        let identity = DeviceSnapshot {
            device_name: "My Mac".to_owned(),
            app_version: "9.9".to_owned(),
            ..snapshot("ME")
        };
        merge(snapshots, &identity, T0)
    }

    fn names(snapshot: &DeviceSnapshot) -> Vec<&str> {
        snapshot.topics.iter().map(|t| t.name.as_str()).collect()
    }

    // The cases of `SyncMergeTests.swift`, under their names.

    #[test]
    fn newer_edit_wins() {
        let a = with_topics("A", vec![topic("x", "old", meta(0, "A"))]);
        let b = with_topics("B", vec![topic("x", "new", meta(10, "B"))]);
        assert_eq!(names(&merge_at_t0(&[&a, &b])), ["new"]);
        assert_eq!(names(&merge_at_t0(&[&b, &a])), ["new"]);
    }

    #[test]
    fn newer_delete_beats_older_edit() {
        let a = with_topics("A", vec![topic("x", "x", meta(0, "A"))]);
        let b = with_topics("B", vec![topic("x", "x", gone(10, "B"))]);
        let result = merge_at_t0(&[&a, &b]);
        assert_eq!(result.topics, b.topics);
    }

    #[test]
    fn newer_edit_beats_older_delete() {
        let a = with_topics("A", vec![topic("x", "x", gone(0, "A"))]);
        let b = with_topics("B", vec![topic("x", "back", meta(10, "B"))]);
        let result = merge_at_t0(&[&a, &b]);
        assert_eq!(result.topics, b.topics);
    }

    #[test]
    fn tie_breaks_on_device_id() {
        let a = with_topics("A", vec![topic("x", "fromA", meta(5, "A"))]);
        let b = with_topics("B", vec![topic("x", "fromB", meta(5, "B"))]);
        assert_eq!(names(&merge_at_t0(&[&a, &b])), ["fromB"]);
        assert_eq!(names(&merge_at_t0(&[&b, &a])), ["fromB"]);
    }

    #[test]
    fn records_from_one_side_are_kept() {
        let one_of_each = |device: &str| DeviceSnapshot {
            topics: vec![topic(device, device, meta(0, device))],
            tasks: vec![task(device, None, meta(0, device))],
            sessions: vec![session(device, None, meta(0, device))],
            ..snapshot(device)
        };
        let result = merge_at_t0(&[&one_of_each("A"), &one_of_each("B")]);
        assert_eq!(
            (
                result.topics.len(),
                result.tasks.len(),
                result.sessions.len()
            ),
            (2, 2, 2)
        );
    }

    #[test]
    fn settings_merge_per_key() {
        let a = with_settings(
            "A",
            [
                ("timer.focusMinutes", setting(Int(30), meta(10, "A"))),
                ("away.idleMinutes", setting(Int(1), meta(0, "A"))),
            ],
        );
        let b = with_settings(
            "B",
            [
                ("timer.focusMinutes", setting(Int(20), meta(0, "B"))),
                ("away.idleMinutes", setting(Int(7), meta(10, "B"))),
            ],
        );
        let result = merge_at_t0(&[&a, &b]);
        assert_eq!(result.settings["timer.focusMinutes"].value, Int(30));
        assert_eq!(result.settings["away.idleMinutes"].value, Int(7));
    }

    #[test]
    fn goals_merge_per_day() {
        let a = with_goals(
            "A",
            vec![
                goal(-10 * DAY, "sessions", 3, meta(0, "A")),
                goal(-12 * DAY, "sessions", 4, meta(0, "A")),
            ],
        );
        let b = with_goals("B", vec![goal(-12 * DAY, "sessions", 9, meta(10, "B"))]);
        let mut result = merge_at_t0(&[&a, &b]).goals;
        result.sort_by_key(|goal| goal.day_ms);
        assert_eq!(result, [b.goals[0].clone(), a.goals[0].clone()]);
    }

    #[test]
    fn icons_are_unioned() {
        let a = with_icons("A", &["note", "timer"]);
        let b = with_icons("B", &["note", "flame"]);
        let result = merge_at_t0(&[&a, &b]);
        assert_eq!(result.unlocked_icons, ["flame", "note", "timer"]);
    }

    #[test]
    fn old_tombstones_are_pruned() {
        let a = with_topics(
            "A",
            vec![
                topic("old", "old", gone(-91 * DAY, "A")),
                topic("recent", "recent", gone(-89 * DAY, "A")),
                topic("live", "live", meta(-200 * DAY, "A")),
            ],
        );
        assert_eq!(names(&merge_at_t0(&[&a])), ["recent", "live"]);
    }

    /// Exactly 90 days are not past the window, but for the rounding of seconds. Counted from 2001,
    /// as in Swift, these are kept; counted from 1970 they would come out as longer.
    #[test]
    fn the_window_is_measured_in_seconds_since_2001() {
        let now_ms = 274_754_462_299;
        let ms = now_ms - 90 * DAY;
        assert!(!is_past_window(ms, now_ms));
        assert!(is_past_window(ms - 1, now_ms));
        let since_1970 = now_ms as f64 / 1000.0 - ms as f64 / 1000.0;
        assert!(since_1970 > TOMBSTONE_SECONDS);
    }

    #[test]
    fn result_carries_identity() {
        let expected = DeviceSnapshot {
            device_name: "My Mac".to_owned(),
            app_version: "9.9".to_owned(),
            exported_at_ms: T0,
            ..snapshot("ME")
        };
        assert_eq!(merge_at_t0(&[]), expected);
    }

    // The cases of `SyncResolveTests.swift`, under their names.

    fn live(id: &str) -> SyncTopic {
        topic(id, "n", meta(0, "A"))
    }

    fn deleted(id: &str) -> SyncTopic {
        topic(id, "n", gone(0, "A"))
    }

    fn resolved(
        topics: Vec<SyncTopic>,
        tasks: Vec<SyncTask>,
        sessions: Vec<SyncSession>,
    ) -> ResolvedState {
        resolve(&DeviceSnapshot {
            topics,
            tasks,
            sessions,
            ..snapshot("A")
        })
    }

    /// The topic the task `t` is shown in when it was last changed at `ms`.
    fn topic_of_t(topics: Vec<SyncTopic>, in_topic: Option<&str>, ms: i64) -> Option<String> {
        let state = resolved(topics, vec![task("t", in_topic, meta(ms, "A"))], vec![]);
        state.tasks.into_iter().next()?.topic_id
    }

    #[test]
    fn task_in_merged_topic_follows_target() {
        let topics = vec![merged("x", "y"), live("y")];
        let state = resolved(topics, vec![task("t", Some("x"), meta(0, "A"))], vec![]);
        assert_eq!(state.tasks, [task("t", Some("y"), meta(0, "A"))]);
        assert_eq!(state.topics, [live("y")]);
    }

    #[test]
    fn task_added_offline_to_merged_topic_follows_target() {
        let topics = vec![merged("x", "y"), live("y")];
        assert_eq!(topic_of_t(topics, Some("x"), 50).as_deref(), Some("y"));
    }

    #[test]
    fn merge_chain_is_followed() {
        let topics = vec![merged("x", "y"), merged("y", "z"), live("z")];
        assert_eq!(topic_of_t(topics, Some("x"), 0).as_deref(), Some("z"));
    }

    #[test]
    fn merge_cycle_counts_as_deleted() {
        let topics = vec![merged("x", "y"), merged("y", "x")];
        assert_eq!(topic_of_t(topics, Some("x"), 0), None);
    }

    #[test]
    fn task_in_deleted_topic_is_dropped() {
        assert_eq!(topic_of_t(vec![deleted("x")], Some("x"), 99), None);
    }

    #[test]
    fn task_with_unknown_topic_is_held_back() {
        let state = resolved(
            vec![],
            vec![task("t", Some("unknown"), meta(0, "A"))],
            vec![session("s", Some("t"), meta(0, "A"))],
        );
        assert_eq!(state.tasks, []);
        assert_eq!(state.sessions, [session("s", None, meta(0, "A"))]);
    }

    #[test]
    fn task_without_topic_is_dropped() {
        assert_eq!(topic_of_t(vec![live("x")], None, 0), None);
    }

    #[test]
    fn session_of_dropped_task_loses_task() {
        let state = resolved(
            vec![deleted("x")],
            vec![task("t", Some("x"), meta(0, "A"))],
            vec![session("s", Some("t"), meta(0, "A"))],
        );
        assert_eq!(state.sessions, [session("s", None, meta(0, "A"))]);
    }

    #[test]
    fn session_keeps_live_task() {
        let state = resolved(
            vec![live("x")],
            vec![task("t", Some("x"), meta(0, "A"))],
            vec![session("s", Some("t"), meta(0, "A"))],
        );
        assert_eq!(state.sessions, [session("s", Some("t"), meta(0, "A"))]);
    }

    #[test]
    fn tombstones_are_not_resolved() {
        let live_goal = goal(-DAY, "focus", 2, meta(0, "A"));
        let earlier_goal = goal(-2 * DAY, "focus", 4, meta(0, "A"));
        let settings = [
            ("a", setting(Int(1), meta(0, "A"))),
            ("b", setting(Int(2), gone(0, "A"))),
        ];
        let state = resolve(&DeviceSnapshot {
            topics: vec![deleted("x"), live("live")],
            tasks: vec![task("t", Some("live"), gone(0, "A"))],
            sessions: vec![session("s", None, gone(0, "A"))],
            goals: vec![
                goal(0, "focus", 3, gone(0, "A")),
                live_goal.clone(),
                earlier_goal.clone(),
            ],
            unlocked_icons: vec!["note".to_owned(), "bolt".to_owned()],
            ..with_settings("A", settings)
        });
        let expected = ResolvedState {
            topics: vec![live("live")],
            tasks: vec![],
            sessions: vec![],
            settings: [("a".to_owned(), Int(1))].into(),
            goals: vec![earlier_goal, live_goal],
            unlocked_icons: vec!["bolt".to_owned(), "note".to_owned()],
        };
        assert_eq!(state, expected);
    }

    /// A merge never leaves one, but the function takes any snapshot. Swift takes the first too.
    #[test]
    fn of_a_topic_given_twice_the_first_counts() {
        let topics = vec![live("x"), deleted("x")];
        assert_eq!(topic_of_t(topics, Some("x"), 0).as_deref(), Some("x"));
        assert_eq!(
            topic_of_t(vec![deleted("x"), live("x")], Some("x"), 0),
            None
        );
    }

    // The resolver here and the one in SQL.

    /// Puts the topics, tasks and sessions into the store in place of what it has, and checks that
    /// both resolvers show the same. Returns what that is.
    fn assert_resolvers_agree(core: &Core, name: &str, snapshot: &DeviceSnapshot) -> Vec<String> {
        core.write(|tx| {
            tx.execute_batch("DELETE FROM topics; DELETE FROM tasks; DELETE FROM sessions;")?;
            for t in &snapshot.topics {
                tx.execute(
                    "INSERT INTO topics VALUES (?1, 'n', '#fff', 0, ?2, ?3, ?4, ?5)",
                    params![
                        t.id,
                        t.merged_into,
                        t.meta.modified_at_ms,
                        t.meta.modified_by,
                        t.meta.deleted
                    ],
                )?;
            }
            for t in &snapshot.tasks {
                tx.execute(
                    "INSERT INTO tasks VALUES (?1, 't', 1, 0, 0, NULL, NULL, ?2, 'stale', ?3, ?4, ?5)",
                    params![
                        t.id,
                        t.topic_id,
                        t.meta.modified_at_ms,
                        t.meta.modified_by,
                        t.meta.deleted
                    ],
                )?;
            }
            for s in &snapshot.sessions {
                tx.execute(
                    "INSERT INTO sessions VALUES (?1, 'focus', 0, 1, 1, 1, ?2, 'stale', ?3, ?4, ?5)",
                    params![
                        s.id,
                        s.task_id,
                        s.meta.modified_at_ms,
                        s.meta.modified_by,
                        s.meta.deleted
                    ],
                )?;
            }
            store::resolve(tx)
        })
        .unwrap();

        let state = resolve(snapshot);
        let tasks: HashMap<_, _> = (state.tasks.iter()).map(|t| (&t.id, &t.topic_id)).collect();
        let sessions: HashMap<_, _> = (state.sessions.iter())
            .map(|s| (&s.id, &s.task_id))
            .collect();
        let line = |id: &String, shown: Option<&&Option<String>>| {
            let to = shown.and_then(|to| to.as_deref()).unwrap_or("-");
            format!("{id} {to}")
        };
        let mut ours: Vec<String> = (snapshot.tasks.iter())
            .map(|t| line(&t.id, tasks.get(&t.id)))
            .chain((snapshot.sessions.iter()).map(|s| line(&s.id, sessions.get(&s.id))))
            .collect();
        ours.sort();
        assert_eq!(visible(core), ours, "{name}: {snapshot:#?}");
        ours
    }

    /// Two to four snapshots of 24 topics, 30 tasks and 30 sessions, where most topics of a random
    /// length are merged one into the other, and the rest anywhere.
    fn random_snapshots(random: &mut Random) -> Vec<DeviceSnapshot> {
        const DEVICES: [&str; 4] = ["A", "B", "C", "D"];
        const TOPICS: i64 = 24;
        let chain = random.between(1, 20);
        let stamp = |random: &mut Random, deleted: bool| SyncMeta {
            deleted,
            ..meta(-random.between(0, 95) * DAY, random.pick(&DEVICES))
        };
        DEVICES[..random.between(2, 4) as usize]
            .iter()
            .map(|device| {
                let mut s = snapshot(device);
                for n in 0..TOPICS {
                    let in_chain = n > 0 && n <= chain;
                    if random.percent(if in_chain { 3 } else { 30 }) {
                        continue;
                    }
                    let deleted = random.percent(if in_chain { 98 } else { 30 * (n.min(1)) });
                    let mut record = topic(&format!("topic {n}"), "n", stamp(random, deleted));
                    // Topic 24 does not exist.
                    let into = if in_chain {
                        n - 1
                    } else {
                        random.between(0, TOPICS)
                    };
                    if in_chain || random.percent(60) {
                        record.merged_into = Some(format!("topic {into}"));
                    }
                    s.topics.push(record);
                }
                for n in 0..30 {
                    let deleted = random.percent(10);
                    let into = format!("topic {}", random.between(0, TOPICS));
                    let into = random.percent(95).then_some(into);
                    if random.percent(70) {
                        let meta = stamp(random, deleted);
                        s.tasks
                            .push(task(&format!("task {n}"), into.as_deref(), meta));
                    }
                    let of = format!("task {}", random.between(0, 30));
                    let of = random.percent(90).then_some(of);
                    if random.percent(70) {
                        let meta = stamp(random, deleted);
                        s.sessions
                            .push(session(&format!("session {n}"), of.as_deref(), meta));
                    }
                }
                s
            })
            .collect()
    }

    /// What `hops` gives for a loop: more than there are topics.
    const LOOP: usize = 30;

    /// How many merges lead from the topic to where they end.
    fn hops(snapshot: &DeviceSnapshot, start: &str) -> usize {
        let find = |id: &str| snapshot.topics.iter().find(|t| t.id == id);
        let mut at = find(start);
        let mut hops = 0;
        while let Some(topic) = at.filter(|t| t.meta.deleted && hops < LOOP) {
            at = topic.merged_into.as_deref().and_then(find);
            hops += 1;
        }
        hops
    }

    #[test]
    fn the_resolver_of_the_store_agrees_on_random_snapshots() {
        let place = Place::new();
        let core = place.open_utc();
        let mut random = Random(8);
        let mut seen = HashSet::new();
        for round in 0..500 {
            let snapshots = random_snapshots(&mut random);
            let merged = merge(&snapshots.iter().collect::<Vec<_>>(), &snapshots[0], T0);
            let shown = assert_resolvers_agree(&core, &format!("round {round}"), &merged);
            for task in merged.tasks.iter().filter(|task| !task.meta.deleted) {
                let hidden = shown.contains(&format!("{} -", task.id));
                if let Some(topic) = &task.topic_id {
                    seen.insert((hops(&merged, topic), hidden));
                }
            }
        }
        // The data is of use only if it has chains up to the limit and past it, and loops.
        for expected in [
            (0, false),
            (0, true),
            (1, false),
            (16, false),
            (17, true),
            (LOOP, true),
        ] {
            assert!(seen.contains(&expected), "{expected:?} of {seen:?}");
        }
        assert!(!seen.contains(&(17, false)));
    }

    #[test]
    fn the_resolver_of_the_store_agrees_on_the_golden_cases() {
        let golden = include_str!("../../tests/golden/merge_cases.json");
        let golden: serde_json::Value = serde_json::from_str(golden).unwrap();
        let place = Place::new();
        let core = place.open_utc();
        for case in golden["merges"].as_array().unwrap() {
            let merged = case["merged"].as_str().unwrap();
            let merged = DeviceSnapshot::decode(merged.as_bytes()).unwrap();
            assert_resolvers_agree(&core, case["name"].as_str().unwrap(), &merged);
        }
    }
}
