//! Test support behind the `testkit` feature, which the app never turns on: ten years of made-up
//! data, and putting it into a store.

#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::indexing_slicing,
    reason = "test support stops at the first surprise"
)]

use std::collections::BTreeMap;

use rusqlite::{Connection, params};
use uuid::Uuid;

use crate::core::{Area, Core, SettingKey};
use crate::error::CoreError;
use crate::import::{LegacyData, LegacyGoal, LegacySession, LegacyTask, LegacyTopic};
use crate::stats::days;
use crate::store;
use crate::sync::{self, DeviceSnapshot, SyncGoal, SyncMeta, SyncSession, SyncTask, SyncTopic};

const MINUTE_MS: i64 = 60_000;
const HOUR_MS: i64 = 60 * MINUTE_MS;
const DAY_MS: i64 = 24 * HOUR_MS;

/// 2027-01-15T08:00:00Z, a Friday: 15:00 at UTC+7, where the user of the data lives by then.
const NOW_MS: i64 = 1_800_000_000_000;
/// Ten years, today included.
const DAYS: i64 = 3_653;
/// The user's offset from UTC before and after they moved, and the day they did.
const OFFSETS_MS: [i64; 2] = [-5 * HOUR_MS, 7 * HOUR_MS];
const MOVED_ON: i64 = DAYS * 2 / 5;

const TOPICS: usize = 200;
const TASKS: usize = 5_000;
const SESSIONS: i64 = 50_000;
const GOALS: i64 = 15;
/// Topics deleted outright.
const DELETED_TOPICS: usize = 8;
/// Topics merged away: how many merges lead from the first of each chain to a live topic.
const MERGE_CHAINS: [usize; 6] = [1, 1, 2, 2, 3, 3];
const DELETED_TASKS: usize = 200;
/// The topics in use all along; the others come and go.
const LASTING_TOPICS: usize = 5;

const DEVICES: [&str; 2] = [
    "6B0C2B54-3B0E-4C53-9C0A-2E6C5B8A0F11",
    "C4D1E0A7-9F52-4B1D-8E36-70A2B95D3C48",
];

/// The data of somebody who has used the app on two Macs for ten years, as snapshot records. No
/// stamp is later than `now_ms`.
#[derive(Clone, Debug, PartialEq)]
pub struct GeneratedData {
    /// The moment the data is as of: deadlines are spread around its day, at UTC+7.
    pub now_ms: i64,
    /// The oldest first, like the tasks, sessions and goals.
    pub topics: Vec<Topic>,
    pub tasks: Vec<Task>,
    pub sessions: Vec<Session>,
    pub goals: Vec<Goal>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Stamp {
    pub modified_at_ms: i64,
    pub modified_by: &'static str,
    pub deleted: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Topic {
    pub id: String,
    pub name: String,
    pub color_hex: &'static str,
    pub created_at_ms: i64,
    pub merged_into: Option<String>,
    pub stamp: Stamp,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Task {
    pub id: String,
    pub title: String,
    pub estimated_sessions: i64,
    pub is_done: bool,
    pub created_at_ms: i64,
    pub completed_at_ms: Option<i64>,
    pub deadline_ms: Option<i64>,
    pub topic_id: String,
    pub stamp: Stamp,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Session {
    pub id: String,
    /// As a snapshot writes it.
    pub kind: &'static str,
    pub started_at_ms: i64,
    pub ended_at_ms: i64,
    pub active_ms: i64,
    pub completed: bool,
    pub task_id: Option<String>,
    pub stamp: Stamp,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Goal {
    pub day_ms: i64,
    /// As a snapshot writes it.
    pub kind: &'static str,
    pub target: i64,
    pub stamp: Stamp,
}

/// SplitMix64: the same numbers from the same seed everywhere. Only integers are used, so nothing
/// depends on how a platform rounds.
pub(crate) struct Random(pub(crate) u64);

impl Random {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    /// From 0 up to `end`, which is left out.
    fn below(&mut self, end: i64) -> i64 {
        (self.next() % u64::try_from(end).unwrap()).cast_signed()
    }

    fn index(&mut self, length: usize) -> usize {
        usize::try_from(self.below(i64::try_from(length).unwrap())).unwrap()
    }

    pub(crate) fn between(&mut self, first: i64, last: i64) -> i64 {
        first + self.below(last - first + 1)
    }

    pub(crate) fn percent(&mut self, chance: i64) -> bool {
        self.below(100) < chance
    }

    pub(crate) fn pick<T: Copy>(&mut self, choices: &[T]) -> T {
        choices[self.index(choices.len())]
    }

    /// The index of one of the last `window` of `length` items, the later the likelier.
    fn recent(&mut self, length: usize, window: usize) -> usize {
        let back = self.index(window).min(self.index(window));
        (length - 1).saturating_sub(back)
    }

    fn id(&mut self) -> String {
        let bytes = (u128::from(self.next()) << 64 | u128::from(self.next())).to_be_bytes();
        uuid::Builder::from_random_bytes(bytes)
            .into_uuid()
            .hyphenated()
            .encode_upper(&mut Uuid::encode_buffer())
            .to_owned()
    }

    fn stamp(&mut self, modified_at_ms: i64) -> Stamp {
        Stamp {
            modified_at_ms: modified_at_ms.min(NOW_MS),
            modified_by: DEVICES[usize::from(self.percent(30))],
            deleted: false,
        }
    }
}

/// Midnight where the user is on day `day` of the data.
fn midnight(day: i64) -> i64 {
    let offset = OFFSETS_MS[usize::from(day >= MOVED_ON)];
    let today = (NOW_MS + OFFSETS_MS[1]).div_euclid(DAY_MS);
    (today - (DAYS - 1) + day) * DAY_MS - offset
}

/// 0 is Sunday.
fn weekday(day: i64) -> i64 {
    // 1970 started on a Thursday.
    (midnight(day) + DAY_MS / 2)
        .div_euclid(DAY_MS)
        .wrapping_add(4)
        % 7
}

/// 200 topics, 5,000 tasks and 50,000 sessions, deleted ones included. The same seed gives the same
/// data on every platform.
pub fn ten_years(seed: u64) -> GeneratedData {
    let mut random = Random(seed);
    let mut topics = topics(&mut random);
    let merges = delete_topics(&mut random, &mut topics);
    let mut tasks = tasks(&mut random, &topics, &merges);
    let gone_at = deleted_with_topic(&topics, &tasks);
    let sessions = sessions(&mut random, &mut tasks, &gone_at);
    finish_tasks(&mut random, &mut tasks, &gone_at);
    GeneratedData {
        now_ms: NOW_MS,
        goals: goals(&mut random),
        topics,
        tasks,
        sessions,
    }
}

fn topics(random: &mut Random) -> Vec<Topic> {
    const NAMES: [&str; 10] = [
        "Client work",
        "Thesis",
        "Tiếng Nhật",
        "Home",
        "Side project",
        "Reading",
        "Admin",
        "Music practice",
        "Research",
        "Writing",
    ];
    const COLORS: [&str; 6] = [
        "#E5533D", "#4D8FD6", "#43AA8B", "#F2A541", "#8E6BBF", "#6B7A8F",
    ];
    (0_i64..)
        .take(TOPICS)
        .map(|n| {
            let day = n * DAYS / i64::try_from(TOPICS).unwrap();
            // Before the day's tasks.
            let created_at_ms = midnight(day) + 7 * HOUR_MS + random.below(HOUR_MS);
            Topic {
                id: random.id(),
                name: format!("{} {}", random.pick(&NAMES), n + 1),
                color_hex: random.pick(&COLORS),
                created_at_ms,
                merged_into: None,
                stamp: random.stamp(created_at_ms),
            }
        })
        .collect()
}

/// Deletes some topics and merges others away, each into one that is there at that moment. Returns
/// where each merged one led in the end, as indices.
fn delete_topics(random: &mut Random, topics: &mut [Topic]) -> Vec<(usize, usize)> {
    let mut left: Vec<usize> = (LASTING_TOPICS..TOPICS).collect();
    let mut take = |random: &mut Random| left.swap_remove(random.index(left.len()));
    for _ in 0..DELETED_TOPICS {
        let topic = &mut topics[take(random)];
        let gone_at_ms = random.between(topic.created_at_ms + 1, NOW_MS);
        topic.stamp = random.stamp(gone_at_ms);
        topic.stamp.deleted = true;
    }
    let mut merges = Vec::new();
    for hops in MERGE_CHAINS {
        // From the first topic merged away to the live one at the end.
        let chain: Vec<usize> = (0..=hops).map(|_| take(random)).collect();
        let mut after = 0;
        for (step, pair) in chain.windows(2).enumerate() {
            let (gone, into) = (pair[0], pair[1]);
            let earliest = after
                .max(topics[gone].created_at_ms)
                .max(topics[into].created_at_ms)
                + 1;
            // Leaves time for the merges still to come.
            let merges_left = i64::try_from(hops - step).unwrap();
            let gone_at_ms = earliest + random.below((NOW_MS - earliest) / merges_left);
            topics[gone].stamp = random.stamp(gone_at_ms);
            topics[gone].stamp.deleted = true;
            topics[gone].merged_into = Some(topics[into].id.clone());
            merges.push((gone, chain[hops]));
            after = gone_at_ms;
        }
    }
    merges
}

fn tasks(random: &mut Random, topics: &[Topic], merges: &[(usize, usize)]) -> Vec<Task> {
    const VERBS: [&str; 8] = [
        "Write",
        "Review",
        "Plan",
        "Fix",
        "Read",
        "Đọc lại",
        "Prepare",
        "Send",
    ];
    const THINGS: [&str; 10] = [
        "the quarterly report",
        "chapter notes",
        "the release checklist",
        "slides for Monday",
        "bài tập ngữ pháp",
        "invoices",
        "the onboarding guide",
        "interview questions",
        "the data import",
        "practice pieces",
    ];
    let count = i64::try_from(TASKS).unwrap();
    let mut created: Vec<i64> = (0..count)
        .map(|n| midnight(n * DAYS / count) + 9 * HOUR_MS + random.below(9 * HOUR_MS))
        .map(|created| created.min(NOW_MS - HOUR_MS))
        .collect();
    created.sort_unstable();
    let mut tasks: Vec<Task> = created
        .into_iter()
        .map(|created_at_ms| {
            let known = topics.partition_point(|topic| topic.created_at_ms <= created_at_ms);
            let mut topic = loop {
                let topic = if random.percent(15) {
                    random.index(known.min(LASTING_TOPICS))
                } else {
                    random.recent(known, 15)
                };
                let stamp = &topics[topic].stamp;
                if !stamp.deleted || created_at_ms < stamp.modified_at_ms {
                    break topic;
                }
            };
            // Most went along with the merge; the rest another Mac was changing at the time.
            if let Some((_, end)) = merges.iter().find(|(gone, _)| *gone == topic)
                && random.percent(75)
            {
                topic = *end;
            }
            let topic = &topics[topic];
            let mut stamp = random.stamp(created_at_ms);
            // Deleted with its topic, but for the few another Mac changed after that.
            stamp.deleted =
                topic.stamp.deleted && topic.merged_into.is_none() && random.percent(95);
            Task {
                id: random.id(),
                title: format!("{} {}", random.pick(&VERBS), random.pick(&THINGS)),
                estimated_sessions: random.between(1, 8),
                is_done: false,
                created_at_ms,
                completed_at_ms: None,
                deadline_ms: None,
                topic_id: topic.id.clone(),
                stamp,
            }
        })
        .collect();
    let mut deleted = tasks.iter().filter(|task| task.stamp.deleted).count();
    while deleted < DELETED_TASKS {
        let task = &mut tasks[random.index(TASKS)];
        if !task.stamp.deleted {
            task.stamp.deleted = true;
            deleted += 1;
        }
    }
    tasks
}

/// When each task that was deleted along with its topic went.
fn deleted_with_topic(topics: &[Topic], tasks: &[Task]) -> Vec<Option<i64>> {
    tasks
        .iter()
        .map(|task| {
            let topic = topics.iter().find(|topic| topic.id == task.topic_id)?;
            (task.stamp.deleted && topic.stamp.deleted && topic.merged_into.is_none())
                .then_some(topic.stamp.modified_at_ms)
        })
        .collect()
}

/// How many sessions each day has: most on weekdays, few at weekends, none on holidays.
fn sessions_by_day(random: &mut Random) -> Vec<i64> {
    let weights: Vec<i64> = (0..DAYS)
        .map(|day| match weekday(day) {
            // So far.
            _ if day == DAYS - 1 => 45,
            _ if (200..214).contains(&(day % 365)) => 0,
            // Half a day long, and spent on the plane.
            _ if day == MOVED_ON - 1 => 0,
            0 | 6 if random.percent(25) => random.between(20, 50),
            0 | 6 => 0,
            _ => random.between(60, 140),
        })
        .collect();
    let total: i64 = weights.iter().sum();
    let (mut so_far, mut given) = (0, 0);
    weights
        .into_iter()
        .map(|weight| {
            so_far += weight;
            let count = SESSIONS * so_far / total - given;
            given += count;
            count
        })
        .collect()
}

/// Also leaves the time of each task's last session in its stamp.
fn sessions(random: &mut Random, tasks: &mut [Task], gone_at: &[Option<i64>]) -> Vec<Session> {
    let mut sessions = Vec::new();
    for (day, count) in (0..).zip(sessions_by_day(random)) {
        let mut now = midnight(day) + 8 * HOUR_MS + 30 * MINUTE_MS + random.below(HOUR_MS);
        let lunch = midnight(day) + 12 * HOUR_MS + random.below(HOUR_MS);
        let mut had_lunch = false;
        let mut focused = 0;
        let mut kind = "focus";
        for _ in 0..count {
            if !had_lunch && now > lunch {
                now += 45 * MINUTE_MS;
                had_lunch = true;
            }
            let length = match kind {
                "focus" => 25 * MINUTE_MS,
                "shortBreak" => 5 * MINUTE_MS,
                _ => 15 * MINUTE_MS,
            };
            // The rest were abandoned, or the break skipped.
            let completed = random.percent(if kind == "focus" { 93 } else { 80 });
            let active_ms = if completed {
                length
            } else {
                random.between(1_000, length - 1)
            };
            let paused = if random.percent(10) {
                random.below(10 * MINUTE_MS)
            } else {
                0
            };
            let ended_at_ms = now + active_ms + paused;
            let known = tasks.partition_point(|task| task.created_at_ms <= now);
            let task = (kind == "focus" && known > 0 && random.percent(93)).then(|| {
                loop {
                    // Some tasks take far more sessions than others.
                    let first = random.recent(known, 30);
                    let choice = if first.is_multiple_of(4) {
                        first
                    } else {
                        random.recent(known, 30)
                    };
                    if gone_at[choice].is_none_or(|gone_at| ended_at_ms <= gone_at) {
                        break &mut tasks[choice];
                    }
                }
            });
            sessions.push(Session {
                id: random.id(),
                kind,
                started_at_ms: now,
                ended_at_ms,
                active_ms,
                completed,
                task_id: task.as_ref().map(|task| task.id.clone()),
                stamp: random.stamp(ended_at_ms),
            });
            if let Some(task) = task {
                task.stamp.modified_at_ms = ended_at_ms;
            }
            now = ended_at_ms + random.below(4 * MINUTE_MS);
            kind = if kind != "focus" || !completed {
                "focus"
            } else {
                focused += 1;
                if focused % 4 == 0 {
                    "longBreak"
                } else {
                    "shortBreak"
                }
            };
        }
    }
    sessions
}

/// Marks most tasks done and gives them deadlines, now that their last sessions are known.
fn finish_tasks(random: &mut Random, tasks: &mut [Task], gone_at: &[Option<i64>]) {
    let today = DAYS - 1;
    let recent = TASKS - 250;
    for (index, task) in tasks.iter_mut().enumerate() {
        let last = gone_at[index].unwrap_or(NOW_MS);
        let after = task.stamp.modified_at_ms;
        task.is_done = !random.percent(if index < recent { 6 } else { 85 });
        if task.is_done {
            let done_at = (after + random.below(DAY_MS)).min(last);
            task.completed_at_ms = Some(done_at);
            task.stamp.modified_at_ms = done_at;
            let created_on = (0..DAYS)
                .rev()
                .find(|day| midnight(*day) <= task.created_at_ms)
                .unwrap();
            if random.percent(75) {
                task.deadline_ms = Some(midnight(created_on + random.below(11)));
            }
        } else {
            let day = match random.below(100) {
                0..12 => None,
                12..42 => Some(today - random.between(1, 45)),
                42..60 => Some(today),
                60..75 => Some(today + 1),
                _ => Some(today + random.between(2, 30)),
            };
            task.deadline_ms = day.map(midnight);
        }
        if gone_at[index].is_some() {
            task.stamp.modified_at_ms = last;
        }
    }
}

fn goals(random: &mut Random) -> Vec<Goal> {
    (0..GOALS)
        .map(|n| {
            let day_ms = midnight(n * DAYS / GOALS + random.below(DAYS / GOALS));
            let (kind, target) = if n % 3 == 2 {
                ("sessions", random.between(2, 12))
            } else {
                ("minutes", 15 * random.between(2, 20))
            };
            Goal {
                day_ms,
                kind,
                target,
                stamp: random.stamp(day_ms + 10 * HOUR_MS),
            }
        })
        .collect()
}

/// The data as the file of one Mac, with no settings or icons.
pub fn snapshot(data: &GeneratedData) -> DeviceSnapshot {
    let meta = |stamp: &Stamp| SyncMeta {
        modified_at_ms: stamp.modified_at_ms,
        modified_by: stamp.modified_by.to_owned(),
        deleted: stamp.deleted,
    };
    let topics = data.topics.iter().map(|topic| SyncTopic {
        id: topic.id.clone(),
        meta: meta(&topic.stamp),
        name: topic.name.clone(),
        color_hex: topic.color_hex.to_owned(),
        created_at_ms: topic.created_at_ms,
        merged_into: topic.merged_into.clone(),
    });
    let tasks = data.tasks.iter().map(|task| SyncTask {
        id: task.id.clone(),
        meta: meta(&task.stamp),
        title: task.title.clone(),
        estimated_sessions: task.estimated_sessions,
        is_done: task.is_done,
        created_at_ms: task.created_at_ms,
        completed_at_ms: task.completed_at_ms,
        deadline_ms: task.deadline_ms,
        topic_id: Some(task.topic_id.clone()),
    });
    let sessions = data.sessions.iter().map(|session| SyncSession {
        id: session.id.clone(),
        meta: meta(&session.stamp),
        kind: session.kind.to_owned(),
        started_at_ms: session.started_at_ms,
        ended_at_ms: session.ended_at_ms,
        active_seconds: session.active_ms as f64 / 1000.0,
        completed: session.completed,
        task_id: session.task_id.clone(),
    });
    let goals = data.goals.iter().map(|goal| SyncGoal {
        day_ms: goal.day_ms,
        meta: meta(&goal.stamp),
        kind: goal.kind.to_owned(),
        target: goal.target,
    });
    DeviceSnapshot {
        format_version: DeviceSnapshot::CURRENT_FORMAT,
        device_id: DEVICES[0].to_owned(),
        device_name: "MacBook Pro".to_owned(),
        app_version: "1.0.0".to_owned(),
        exported_at_ms: data.now_ms,
        topics: topics.collect(),
        tasks: tasks.collect(),
        sessions: sessions.collect(),
        settings: BTreeMap::new(),
        goals: goals.collect(),
        unlocked_icons: Vec::new(),
    }
}

/// What the version before the core has on a Mac that has applied `file`, its baseline, and changed
/// nothing since. As of the time of the file.
pub fn legacy_data(file: &DeviceSnapshot) -> LegacyData {
    let shown = sync::resolve(file);
    let topics = shown.topics.into_iter().map(|topic| LegacyTopic {
        id: topic.id,
        name: topic.name,
        color_hex: topic.color_hex,
        created_at_ms: topic.created_at_ms,
    });
    let tasks = shown.tasks.into_iter().map(|task| LegacyTask {
        id: task.id,
        title: task.title,
        estimated_sessions: task.estimated_sessions,
        is_done: task.is_done,
        created_at_ms: task.created_at_ms,
        completed_at_ms: task.completed_at_ms,
        deadline_ms: task.deadline_ms,
        topic_id: task.topic_id,
    });
    let sessions = shown.sessions.into_iter().map(|session| LegacySession {
        id: session.id,
        kind: session.kind,
        started_at_ms: session.started_at_ms,
        ended_at_ms: session.ended_at_ms,
        active_seconds: session.active_seconds,
        completed: session.completed,
        task_id: session.task_id,
    });
    let goals = shown.goals.into_iter().map(|goal| LegacyGoal {
        day_ms: goal.day_ms,
        kind: goal.kind,
        target: goal.target,
    });
    let mut settings = shown.settings;
    settings.retain(|name, _| {
        let mut known = SettingKey::ALL.into_iter();
        known.any(|key| key != SettingKey::MenuBarIcon && key.name() == name)
    });
    LegacyData {
        topics: topics.collect(),
        tasks: tasks.collect(),
        sessions: sessions.collect(),
        goals: goals.collect(),
        settings: settings.into_iter().collect(),
        unlocked_icons: shown.unlocked_icons,
        selected_icon: "note".to_owned(),
        merged_topics: Vec::new(),
        baseline: Some(file.encode().unwrap()),
        no_topic_name: "No topic".to_owned(),
        no_topic_color_hex: "#8A8F98".to_owned(),
        now_ms: file.exported_at_ms,
    }
}

/// Puts the data into a new store, in one transaction. Stops if the derived columns then are not
/// what `resolve` makes of the records.
pub fn fill(core: &Core, data: &GeneratedData) {
    core.write(|tx| {
        insert(tx, data)?;
        store::resolve(tx)?;
        days::forget(tx)?;
        for area in [Area::Topics, Area::Tasks, Area::Sessions, Area::Goals] {
            tx.changed(area);
        }
        Ok(())
    })
    .unwrap();
    assert_eq!(resolve(core), 0, "a second resolve found rows to change");
}

fn insert(tx: &Connection, data: &GeneratedData) -> Result<(), CoreError> {
    let mut topics = tx.prepare("INSERT INTO topics VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)")?;
    for topic in &data.topics {
        topics.execute(params![
            topic.id,
            topic.name,
            topic.color_hex,
            topic.created_at_ms,
            topic.merged_into,
            topic.stamp.modified_at_ms,
            topic.stamp.modified_by,
            topic.stamp.deleted
        ])?;
    }
    let mut tasks = tx
        .prepare("INSERT INTO tasks VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, NULL, ?9, ?10, ?11)")?;
    for task in &data.tasks {
        tasks.execute(params![
            task.id,
            task.title,
            task.estimated_sessions,
            task.is_done,
            task.created_at_ms,
            task.completed_at_ms,
            task.deadline_ms,
            task.topic_id,
            task.stamp.modified_at_ms,
            task.stamp.modified_by,
            task.stamp.deleted
        ])?;
    }
    let mut sessions =
        tx.prepare("INSERT INTO sessions VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, NULL, ?8, ?9, ?10)")?;
    for session in &data.sessions {
        sessions.execute(params![
            session.id,
            session.kind,
            session.started_at_ms,
            session.ended_at_ms,
            session.active_ms as f64 / 1000.0,
            session.completed,
            session.task_id,
            session.stamp.modified_at_ms,
            session.stamp.modified_by,
            session.stamp.deleted
        ])?;
    }
    let mut goals = tx.prepare("INSERT INTO goals VALUES (?1, ?2, ?3, ?4, ?5, ?6)")?;
    for goal in &data.goals {
        goals.execute(params![
            goal.day_ms,
            goal.kind,
            goal.target,
            goal.stamp.modified_at_ms,
            goal.stamp.modified_by,
            goal.stamp.deleted
        ])?;
    }
    Ok(())
}

/// Recomputes the derived columns as a sync does, and returns how many rows that changed.
pub fn resolve(core: &Core) -> u64 {
    core.write(|tx| {
        let before = tx.total_changes();
        store::resolve(tx)?;
        Ok(tx.total_changes() - before)
    })
    .unwrap()
}

/// A copy of what a store holds, to undo commands with. It leaves out `meta`: the revision only
/// goes up.
pub struct Original {
    after_ms: i64,
    /// Each table whose rows have a stamp, with its columns.
    tables: Vec<(&'static str, String)>,
}

impl Original {
    /// Keeps the rows as they are now, in temporary tables of the core's own connection: changes
    /// through another one would empty its page cache. Every later command must be given a time
    /// after `after_ms`, and no row may have such a stamp yet.
    pub fn keep(core: &Core, after_ms: i64) -> Self {
        let tables = ["topics", "tasks", "sessions", "goals", "settings"].map(|table| {
            core.write(|tx| {
                let columns: String = tx.query_row(
                    "SELECT group_concat(name, ', ') FROM pragma_table_info(?1)",
                    [table],
                    |row| row.get(0),
                )?;
                tx.execute_batch(&format!(
                    "CREATE TEMP TABLE kept_{table} AS SELECT rowid AS row, * FROM main.{table};
                     CREATE UNIQUE INDEX temp.kept_{table}_row ON kept_{table} (row);"
                ))?;
                Ok((table, columns))
            })
            .unwrap()
        });
        core.write(|tx| {
            tx.execute_batch("CREATE TEMP TABLE kept_icons AS SELECT id FROM main.unlocked_icons")?;
            Ok(())
        })
        .unwrap();
        Self {
            after_ms,
            tables: tables.into(),
        }
    }

    /// Puts back the rows that commands changed and removes the ones they added. Stops the timer
    /// and deselects its task.
    pub fn restore(&self, core: &Core) {
        core.timer_abandon(self.after_ms + 1).unwrap();
        core.timer_set_current_task(None).unwrap();
        core.write(|tx| {
            for (table, columns) in &self.tables {
                let changed = tx
                    .prepare_cached(&format!(
                        "DELETE FROM {table} WHERE modified_at > ?1 RETURNING rowid"
                    ))?
                    .query_map([self.after_ms], |row| row.get(0))?
                    .collect::<Result<Vec<i64>, _>>()?;
                let mut insert = tx.prepare_cached(&format!(
                    "INSERT INTO {table} (rowid, {columns})
                     SELECT * FROM temp.kept_{table} WHERE row = ?1"
                ))?;
                for row in changed {
                    insert.execute([row])?;
                }
            }
            tx.prepare_cached(
                "DELETE FROM unlocked_icons WHERE id NOT IN (SELECT id FROM temp.kept_icons)",
            )?
            .execute([])?;
            days::forget(tx)
        })
        .unwrap();
    }
}

#[cfg(test)]
mod tests {
    use std::collections::{HashMap, HashSet};

    use super::*;
    use crate::core::{GoalKind, SettingKey, SettingValue, TaskPatch};
    use crate::store::icons;
    use crate::store::testing::{Place, assert_resolved, strings};
    use crate::timer::TimerStatus;

    /// FNV-1a over the whole set as text.
    fn fingerprint(data: &GeneratedData) -> u64 {
        format!("{data:?}")
            .bytes()
            .fold(0xCBF2_9CE4_8422_2325, |hash, byte| {
                (hash ^ u64::from(byte)).wrapping_mul(0x0000_0100_0000_01B3)
            })
    }

    #[test]
    fn a_seed_gives_the_same_data_everywhere() {
        let data = ten_years(1);
        assert!(data == ten_years(1));
        assert!(data.sessions != ten_years(2).sessions);
        // Pinned, so a platform that differs fails here. A change to the generator changes it too.
        assert_eq!(fingerprint(&data), 13_190_594_089_348_949_687);
    }

    #[test]
    fn the_data_looks_like_ten_years_of_use() {
        let data = ten_years(1);
        assert_eq!(data.topics.len(), 200);
        assert_eq!(data.tasks.len(), 5_000);
        assert_eq!(data.sessions.len(), 50_000);
        assert_eq!(data.goals.len(), 15);

        let gone: Vec<_> = data.topics.iter().filter(|t| t.stamp.deleted).collect();
        assert_eq!(gone.len(), 20);
        assert_eq!(gone.iter().filter(|t| t.merged_into.is_some()).count(), 12);
        let deleted: HashSet<_> = (data.tasks.iter())
            .filter(|task| task.stamp.deleted)
            .map(|task| &task.id)
            .collect();
        assert_eq!(deleted.len(), 200);
        let without_task = (data.sessions.iter())
            .filter(|s| s.task_id.as_ref().is_some_and(|id| deleted.contains(id)))
            .count();
        assert!((800..1_300).contains(&without_task), "{without_task}");
        let open = data.tasks.iter().filter(|task| !task.is_done).count();
        assert!((400..600).contains(&open), "{open}");

        let count = |is: fn(&Session) -> bool| data.sessions.iter().filter(|s| is(s)).count();
        let focus = count(|s| s.kind == "focus");
        assert!((25_000..30_000).contains(&focus), "{focus}");
        let abandoned = count(|s| s.kind == "focus" && !s.completed);
        assert!(abandoned * 20 > focus && abandoned * 10 < focus);
        let (first, last) = (&data.sessions[0], &data.sessions[49_999]);
        assert!(last.ended_at_ms - first.started_at_ms > 3_640 * DAY_MS);
        // One after the other, in the daytime, and mostly on weekdays.
        for pair in data.sessions.windows(2) {
            assert!(pair[0].ended_at_ms <= pair[1].started_at_ms);
        }
        let mut weekend = 0;
        let mut day = 0;
        for session in &data.sessions {
            while midnight(day + 1) <= session.started_at_ms {
                day += 1;
            }
            weekend += i32::from([0, 6].contains(&weekday(day)));
            let hour = (session.ended_at_ms - midnight(day)) / HOUR_MS;
            assert!((8..22).contains(&hour), "{hour}");
        }
        assert!((500..5_000).contains(&weekend), "{weekend}");

        // No record is from the future.
        let stamps = (data.topics.iter().map(|t| &t.stamp))
            .chain(data.tasks.iter().map(|t| &t.stamp))
            .chain(data.sessions.iter().map(|s| &s.stamp))
            .chain(data.goals.iter().map(|g| &g.stamp));
        assert!(stamps.into_iter().all(|s| s.modified_at_ms <= data.now_ms));
        assert!(last.ended_at_ms <= data.now_ms);
        assert!(data.tasks.iter().all(|t| t.created_at_ms <= data.now_ms));
    }

    #[test]
    fn nothing_refers_to_what_is_not_there_yet_or_any_more() {
        let data = ten_years(1);
        let topics: HashMap<_, _> = data.topics.iter().map(|t| (t.id.as_str(), t)).collect();
        // When a topic was deleted or merged away.
        let gone_at = |topic: &Topic| match &topic.stamp {
            stamp if stamp.deleted => stamp.modified_at_ms,
            _ => i64::MAX,
        };

        let mut depths = [0; 4];
        for topic in &data.topics {
            assert!(topic.created_at_ms < gone_at(topic));
            let (mut topic, mut hops) = (topic, 0);
            while let Some(into) = &topic.merged_into {
                let into = topics[into.as_str()];
                let merged_at = gone_at(topic);
                assert!(into.created_at_ms < merged_at && merged_at < gone_at(into));
                (topic, hops) = (into, hops + 1);
            }
            depths[hops] += usize::from(!topic.stamp.deleted);
        }
        // Chains of 1, 2 and 3 merges, two of each.
        assert_eq!(depths, [180, 6, 4, 2]);

        let tasks: HashMap<_, _> = data.tasks.iter().map(|t| (t.id.as_str(), t)).collect();
        for task in &data.tasks {
            let topic = topics[task.topic_id.as_str()];
            assert!(task.created_at_ms < gone_at(topic));
            assert!(task.created_at_ms <= task.stamp.modified_at_ms);
            assert!((task.completed_at_ms).is_none_or(|done| done <= task.stamp.modified_at_ms));
        }
        for session in &data.sessions {
            if let Some(task) = &session.task_id {
                let task = tasks[task.as_str()];
                assert!(task.created_at_ms <= session.started_at_ms);
                // Its last change is its deletion, if it was deleted.
                assert!(session.ended_at_ms <= task.stamp.modified_at_ms);
            }
        }
    }

    /// The topic the views should show a task in, worked out from the records alone.
    fn expected_topic<'a>(topics: &HashMap<&'a str, &'a Topic>, task: &'a Task) -> Option<&'a str> {
        let mut topic = topics[task.topic_id.as_str()];
        while topic.stamp.deleted {
            topic = topics[topic.merged_into.as_deref()?];
        }
        (!task.stamp.deleted).then_some(&topic.id)
    }

    #[test]
    fn a_filled_store_shows_what_the_records_say() {
        let data = ten_years(1);
        let place = Place::new();
        let core = place.open().unwrap();
        fill(&core, &data);
        assert_resolved(&core);

        let topics: HashMap<_, _> = data.topics.iter().map(|t| (t.id.as_str(), t)).collect();
        let shown: HashMap<_, _> = (data.tasks.iter())
            .filter_map(|task| Some((task.id.as_str(), expected_topic(&topics, task)?)))
            .collect();
        assert!(shown.len() < data.tasks.len() - 200, "some are hidden");
        let mut expected: Vec<_> = (data.tasks.iter())
            .map(|task| (&task.id, shown.get(task.id.as_str()).copied()))
            .chain(data.sessions.iter().map(|session| {
                let task = session.task_id.as_deref();
                (&session.id, task.filter(|id| shown.contains_key(id)))
            }))
            .map(|(id, to)| format!("{id} {}", to.unwrap_or("-")))
            .collect();
        expected.sort_unstable();
        assert!(crate::store::testing::visible(&core) == expected);

        // Every bucket has tasks.
        let board = core.task_board(None, data.now_ms).unwrap();
        for bucket in [&board.overdue, &board.today, &board.tomorrow] {
            assert!(bucket.len() > 50, "{}", bucket.len());
        }
        assert!(board.overdue.iter().any(|task| task.deadline_ms.is_none()));
        assert!(board.done_count > 4_000);
        let topics = core.topics().unwrap();
        assert_eq!(topics.len(), 180);
        let sizes: Vec<_> = topics.iter().map(|t| t.open_tasks + t.done_tasks).collect();
        assert!(sizes.contains(&25));
    }

    #[test]
    fn restore_undoes_commands() {
        let data = ten_years(1);
        let place = Place::new();
        let core = place.open().unwrap();
        fill(&core, &data);
        let dump = || {
            let all = |table: &str, columns: &str| {
                let sql = format!("SELECT concat_ws(' ', rowid, {columns}) FROM {table}");
                core.read(|c| Ok(strings(c, &sql))).unwrap()
            };
            let stamp = "modified_at, modified_by, deleted";
            [
                all(
                    "topics",
                    &format!("id, name, coalesce(merged_into, '-'), {stamp}"),
                ),
                all(
                    "tasks",
                    &format!(
                        "id, title, is_done, topic_id, coalesce(visible_topic_id, '-'), {stamp}"
                    ),
                ),
                all(
                    "sessions",
                    &format!("id, coalesce(task_id, '-'), coalesce(visible_task_id, '-'), {stamp}"),
                ),
                all("goals", &format!("day, kind, target, {stamp}")),
                all("settings", &format!("key, value, {stamp}")),
                all("unlocked_icons", "id"),
            ]
        };
        let before = dump();
        let original = Original::keep(&core, data.now_ms);
        let now = data.now_ms + 1;
        let topics = core.topics().unwrap();
        core.merge_topic(&topics[0].id, &topics[1].id, now).unwrap();
        core.delete_topic(&topics[1].id, now).unwrap();
        let task = core.done_tasks(None, 0, 1, now).unwrap().remove(0);
        let patch = TaskPatch {
            title: Some("New".to_owned()),
            topic_id: Some(topics[2].id.clone()),
            ..TaskPatch::default()
        };
        core.update_task(&task.id, patch, now).unwrap();
        core.timer_start_focus(&task.id, now).unwrap();
        core.timer_abandon(now + 1).unwrap();
        core.add_topic("New", "#E5533D", now).unwrap();
        core.set_goal(GoalKind::Sessions, 99, now).unwrap();
        core.set_setting(SettingKey::FocusMinutes, SettingValue::Int(50), now)
            .unwrap();
        core.write(|tx| icons::unlock(tx, &["crown".to_owned()]))
            .unwrap();
        core.timer_start_focus(&task.id, now + 1).unwrap();
        for (table, before) in dump().iter().zip(&before) {
            assert!(table != before);
        }
        original.restore(&core);
        assert!(dump() == before);
        let timer = core.timer_state();
        assert_eq!(
            (timer.status, timer.current_task_id),
            (TimerStatus::Idle, None)
        );
        assert_eq!(resolve(&core), 0);
    }
}
