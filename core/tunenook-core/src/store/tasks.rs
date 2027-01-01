//! Tasks: their commands and queries.

use std::cmp::Ordering;

use rusqlite::{Connection, OptionalExtension, Row, params};

use super::topics::{self, TopicRow, require_topic};
use super::{new_id, parse_id};
use crate::core::{Area, Core, Write, together};
use crate::error::CoreError;
use crate::locale::Locale;

/// Where an open task shows in the list.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TaskBucket {
    /// Its day has passed, or it has none.
    Overdue,
    Today,
    /// Tomorrow or any later day.
    Tomorrow,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TaskRow {
    pub id: String,
    pub title: String,
    pub estimated_sessions: i64,
    /// Completed focus sessions spent on the task. Changes with `Area::Sessions`, so a list of
    /// tasks follows that too.
    pub actual_sessions: u32,
    pub is_done: bool,
    pub created_at_ms: i64,
    pub completed_at_ms: Option<i64>,
    pub deadline_ms: Option<i64>,
    /// The topic the task shows in.
    pub topic_id: String,
    /// `None` when done.
    pub bucket: Option<TaskBucket>,
    /// Whether the task was done on a day that has passed, as has its deadline's, so it should not
    /// be reopened. The commands do not enforce it.
    pub locked: bool,
}

/// The open tasks by bucket, and how many are done.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct TaskBoard {
    /// The earliest deadline first; those without one last.
    pub overdue: Vec<TaskRow>,
    /// The oldest first, here and in `tomorrow`.
    pub today: Vec<TaskRow>,
    pub tomorrow: Vec<TaskRow>,
    pub done_count: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NewTask {
    pub title: String,
    pub estimated_sessions: i64,
    pub topic_id: String,
    pub deadline_ms: Option<i64>,
}

/// The tasks of one topic, or of all, with the topics. All as of one moment.
#[derive(Clone, Debug, PartialEq)]
pub struct TaskList {
    pub board: TaskBoard,
    /// The last done first. `None` if they were not asked for.
    pub done: Option<Vec<TaskRow>>,
    /// Every topic, the oldest first.
    pub topics: Vec<TopicRow>,
}

/// What to change of a task; `None` leaves a field as it is.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct TaskPatch {
    pub title: Option<String>,
    pub estimated_sessions: Option<i64>,
    pub topic_id: Option<String>,
    /// `Some(None)` removes the deadline.
    pub deadline_ms: Option<Option<i64>>,
    /// As `set_task_done`.
    pub is_done: Option<bool>,
}

/// Each command fails with `NotFound` if an ID is not that of a task (or topic) the views show, and
/// with `Invalid` if it is not a UUID.
impl Core {
    /// The tasks of one topic, or of all. An unknown topic has none.
    pub fn task_board(&self, topic_id: Option<&str>, now_ms: i64) -> Result<TaskBoard, CoreError> {
        let topic = topic_id.map(parse_id).transpose()?;
        let today = Today::new(self.locale(), now_ms);
        self.read(|c| board(c, topic.as_deref(), &today))
    }

    /// `task_board`, all of `done_tasks` if `with_done`, and `topics`, as of one moment.
    pub fn task_list(
        &self,
        topic_id: Option<&str>,
        with_done: bool,
        now_ms: i64,
    ) -> Result<TaskList, CoreError> {
        let topic = topic_id.map(parse_id).transpose()?;
        let topic = topic.as_deref();
        let today = Today::new(self.locale(), now_ms);
        self.read(|c| {
            together(c, |c| {
                let done = with_done.then(|| done(c, topic, 0, u32::MAX, &today));
                Ok(TaskList {
                    board: board(c, topic, &today)?,
                    done: done.transpose()?,
                    topics: topics::all(c)?,
                })
            })
        })
    }

    /// The done tasks of one topic, or of all, the last done first. An unknown topic has none.
    pub fn done_tasks(
        &self,
        topic_id: Option<&str>,
        offset: u32,
        limit: u32,
        now_ms: i64,
    ) -> Result<Vec<TaskRow>, CoreError> {
        let topic = topic_id.map(parse_id).transpose()?;
        let today = Today::new(self.locale(), now_ms);
        self.read(|c| done(c, topic.as_deref(), offset, limit, &today))
    }

    /// `None` if the views show no task with this ID.
    pub fn task(&self, id: &str, now_ms: i64) -> Result<Option<TaskRow>, CoreError> {
        let id = parse_id(id)?;
        let today = Today::new(self.locale(), now_ms);
        self.read(|c| today.find(c, &id))
    }

    pub fn add_task(&self, task: NewTask, now_ms: i64) -> Result<TaskRow, CoreError> {
        let id = new_id();
        let topic = parse_id(&task.topic_id)?;
        let device_id = self.device_id();
        let today = Today::new(self.locale(), now_ms);
        self.write(|tx| {
            require_topic(tx, &topic)?;
            tx.prepare_cached(
                "INSERT INTO tasks (id, title, estimated_sessions, is_done, created_at, deadline,
                                    topic_id, visible_topic_id, modified_at, modified_by, deleted)
                 VALUES (?1, ?2, ?3, 0, ?4, ?5, ?6, ?6, ?4, ?7, 0)",
            )?
            .execute(params![
                id,
                task.title,
                task.estimated_sessions,
                now_ms,
                task.deadline_ms,
                topic,
                device_id
            ])?;
            tx.changed(Area::Tasks);
            today.find(tx, &id)?.ok_or(CoreError::NotFound)
        })
    }

    pub fn update_task(
        &self,
        id: &str,
        patch: TaskPatch,
        now_ms: i64,
    ) -> Result<TaskRow, CoreError> {
        let topic = patch.topic_id.as_deref().map(parse_id).transpose()?;
        self.edit_task(id, now_ms, |tx, task| {
            if let Some(topic) = topic {
                require_topic(tx, &topic)?;
                task.topic_id = topic;
            }
            if let Some(title) = patch.title {
                task.title = title;
            }
            if let Some(estimated_sessions) = patch.estimated_sessions {
                task.estimated_sessions = estimated_sessions;
            }
            if let Some(deadline_ms) = patch.deadline_ms {
                task.deadline_ms = deadline_ms;
            }
            if let Some(done) = patch.is_done {
                mark(task, done, now_ms);
            }
            Ok(())
        })
    }

    /// Marks the task done at `now_ms`, or open. A task that is so already keeps its time.
    pub fn set_task_done(&self, id: &str, done: bool, now_ms: i64) -> Result<TaskRow, CoreError> {
        self.edit_task(id, now_ms, |_, task| {
            mark(task, done, now_ms);
            Ok(())
        })
    }

    /// Deletes the task. Its sessions stay, without a task. `TaskInUse` while a focus session on
    /// it is in progress; otherwise the timer lets go of it.
    pub fn delete_task(&self, id: &str, now_ms: i64) -> Result<(), CoreError> {
        let id = parse_id(id)?;
        let device_id = self.device_id();
        self.write(|tx| {
            let which = "id = ?1 AND visible_topic_id IS NOT NULL";
            match tombstone_tasks(tx, which, &id, now_ms, &device_id)? {
                0 => Err(CoreError::NotFound),
                _ => Ok(()),
            }
        })
    }

    /// Saves what `edit` changes of a task, if anything.
    fn edit_task(
        &self,
        id: &str,
        now_ms: i64,
        edit: impl FnOnce(&Connection, &mut TaskRow) -> Result<(), CoreError>,
    ) -> Result<TaskRow, CoreError> {
        let id = parse_id(id)?;
        let device_id = self.device_id();
        let today = Today::new(self.locale(), now_ms);
        self.write(|tx| {
            let old = today.find(tx, &id)?.ok_or(CoreError::NotFound)?;
            let mut new = old.clone();
            edit(tx, &mut new)?;
            if new == old {
                return Ok(old);
            }
            // `topic_id` takes the topic the task shows in even if only something else changed: the
            // stored one may be a topic merged into it, which the record should not go back to.
            tx.prepare_cached(
                "UPDATE tasks SET title = ?2, estimated_sessions = ?3, is_done = ?4,
                                  completed_at = ?5, deadline = ?6, topic_id = ?7,
                                  visible_topic_id = ?7, modified_at = ?8, modified_by = ?9
                 WHERE id = ?1",
            )?
            .execute(params![
                id,
                new.title,
                new.estimated_sessions,
                new.is_done,
                new.completed_at_ms,
                new.deadline_ms,
                new.topic_id,
                now_ms,
                device_id
            ])?;
            tx.changed(Area::Tasks);
            today.find(tx, &id)?.ok_or(CoreError::NotFound)
        })
    }
}

fn board(c: &Connection, topic: Option<&str>, today: &Today) -> Result<TaskBoard, CoreError> {
    let in_topic = in_topic(topic);
    let mut statement = c.prepare_cached(&open_tasks(in_topic))?;
    let open = statement
        .query_map([topic], |row| today.task_row(row))?
        .collect::<Result<Vec<_>, _>>()?;
    let sql = format!("SELECT count(*) FROM tasks t WHERE {in_topic} AND t.is_done = 1");
    let done_count = c
        .prepare_cached(&sql)?
        .query_row([topic], |row| row.get(0))?;
    let mut board = TaskBoard {
        done_count,
        ..TaskBoard::default()
    };
    for task in open {
        match task.bucket {
            Some(TaskBucket::Overdue) => board.overdue.push(task),
            Some(TaskBucket::Today) => board.today.push(task),
            Some(TaskBucket::Tomorrow) => board.tomorrow.push(task),
            None => {}
        }
    }
    board.overdue.sort_by(|a, b| {
        let no_deadline = |task: &TaskRow| task.deadline_ms.is_none();
        (no_deadline(a).cmp(&no_deadline(b)))
            .then_with(|| a.deadline_ms.cmp(&b.deadline_ms))
            .then_with(|| by_creation(a, b))
    });
    board.today.sort_by(by_creation);
    board.tomorrow.sort_by(by_creation);
    Ok(board)
}

fn done(
    c: &Connection,
    topic: Option<&str>,
    offset: u32,
    limit: u32,
    today: &Today,
) -> Result<Vec<TaskRow>, CoreError> {
    // The page is cut first, so only its tasks have their sessions counted.
    let sql = format!(
        "WITH page AS (
             SELECT t.id, coalesce(t.completed_at, t.created_at) AS done_at FROM tasks t
             WHERE {} AND t.is_done = 1
             ORDER BY done_at DESC, t.id LIMIT ?3 OFFSET ?2
         )
         SELECT {} FROM page JOIN tasks t ON t.id = page.id
         ORDER BY page.done_at DESC, t.id",
        in_topic(topic),
        columns()
    );
    let mut statement = c.prepare_cached(&sql)?;
    let rows = statement.query_map(params![topic, offset, limit], |row| today.task_row(row))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// A task that is so already keeps its time.
fn mark(task: &mut TaskRow, done: bool, now_ms: i64) {
    if task.is_done != done {
        task.is_done = done;
        task.completed_at_ms = done.then_some(now_ms);
    }
}

/// Deletes the tasks that `which`, a condition on `tasks` about `?1`, picks among those the views
/// show. Their sessions stay, without a task. Reports the areas and returns how many tasks it were.
///
/// A session with a stamp ahead of `now_ms`, from a Mac whose clock is, gets its task back in the
/// next sync, as the schema notes no changes of sessions: see `sync::capture`. The views show it
/// without one all the same.
pub(super) fn tombstone_tasks(
    tx: &mut Write<'_>,
    which: &str,
    id: &str,
    now_ms: i64,
    device_id: &str,
) -> Result<usize, CoreError> {
    release_from_timer(tx, which, id)?;
    let detached = tx
        .prepare_cached(&format!(
            "UPDATE sessions SET task_id = NULL, visible_task_id = NULL,
                                 modified_at = ?2, modified_by = ?3
             WHERE visible_task_id IN (SELECT id FROM tasks WHERE {which})"
        ))?
        .execute(params![id, now_ms, device_id])?;
    let deleted = tx
        .prepare_cached(&format!(
            "UPDATE tasks SET deleted = 1, visible_topic_id = NULL,
                              modified_at = ?2, modified_by = ?3
             WHERE {which}"
        ))?
        .execute(params![id, now_ms, device_id])?;
    if detached > 0 {
        tx.changed(Area::Sessions);
    }
    if deleted > 0 {
        tx.changed(Area::Tasks);
    }
    Ok(deleted)
}

/// If the timer's task is among those about to be deleted, deselects it, or refuses with
/// `TaskInUse` while a focus session on it is in progress.
fn release_from_timer(tx: &mut Write<'_>, which: &str, id: &str) -> Result<(), CoreError> {
    let Some(current) = tx.timer.state().current_task_id else {
        return Ok(());
    };
    let is_among = tx
        .prepare_cached(&format!("SELECT 1 FROM tasks WHERE {which} AND id = ?2"))?
        .exists([id, &current])?;
    if is_among {
        if tx.timer.is_task_locked() {
            return Err(CoreError::TaskInUse);
        }
        tx.timer.set_current_task(None);
    }
    Ok(())
}

/// The condition for tasks the views show, in one topic or in any. It uses `?1` either way.
fn in_topic(topic: Option<&str>) -> &'static str {
    match topic {
        Some(_) => "t.visible_topic_id = ?1",
        None => "t.visible_topic_id IS NOT NULL AND ?1 IS NULL",
    }
}

fn by_creation(a: &TaskRow, b: &TaskRow) -> Ordering {
    (a.created_at_ms, &a.id).cmp(&(b.created_at_ms, &b.id))
}

/// How many completed focus sessions the views show under the task in `tasks t`.
pub(crate) const ACTUAL_SESSIONS: &str = "(SELECT count(*) FROM sessions s
     WHERE s.visible_task_id = t.id AND s.kind = 'focus' AND s.completed = 1)";

/// What `Today::task_row` reads, from `tasks t`.
fn columns() -> String {
    format!(
        "t.id, t.title, t.estimated_sessions, {ACTUAL_SESSIONS},
         t.is_done, t.created_at, t.completed_at, t.deadline, t.visible_topic_id"
    )
}

/// Reads the open tasks that meet `condition`.
fn open_tasks(condition: &str) -> String {
    format!(
        "SELECT {} FROM tasks t WHERE {condition} AND t.is_done = 0",
        columns()
    )
}

/// The day buckets and locks are told by. Days start at midnight here, whatever hour the goals'
/// days start at.
struct Today {
    locale: Locale,
    start_ms: i64,
}

impl Today {
    fn new(locale: Locale, now_ms: i64) -> Self {
        let start_ms = locale.start_of_day(now_ms);
        Self { locale, start_ms }
    }

    fn bucket(&self, deadline_ms: Option<i64>) -> TaskBucket {
        let Some(deadline_ms) = deadline_ms else {
            return TaskBucket::Overdue;
        };
        match self.locale.start_of_day(deadline_ms).cmp(&self.start_ms) {
            Ordering::Less => TaskBucket::Overdue,
            Ordering::Equal => TaskBucket::Today,
            Ordering::Greater => TaskBucket::Tomorrow,
        }
    }

    /// Whether a done task is locked: both its deadline's day and the day it was done have passed.
    fn locks(&self, deadline_ms: Option<i64>, completed_at_ms: Option<i64>) -> bool {
        deadline_ms
            .max(completed_at_ms)
            .is_none_or(|last| self.locale.start_of_day(last) < self.start_ms)
    }

    fn find(&self, c: &Connection, id: &str) -> Result<Option<TaskRow>, CoreError> {
        let sql = format!(
            "SELECT {} FROM tasks t WHERE t.id = ?1 AND t.visible_topic_id IS NOT NULL",
            columns()
        );
        let task = c
            .prepare_cached(&sql)?
            .query_row([id], |row| self.task_row(row))
            .optional()?;
        Ok(task)
    }

    /// Reads `columns`.
    fn task_row(&self, row: &Row<'_>) -> rusqlite::Result<TaskRow> {
        let is_done = row.get(4)?;
        let completed_at_ms = row.get(6)?;
        let deadline_ms = row.get(7)?;
        Ok(TaskRow {
            id: row.get(0)?,
            title: row.get(1)?,
            estimated_sessions: row.get(2)?,
            actual_sessions: row.get(3)?,
            is_done,
            created_at_ms: row.get(5)?,
            completed_at_ms,
            deadline_ms,
            topic_id: row.get(8)?,
            bucket: (!is_done).then(|| self.bucket(deadline_ms)),
            locked: is_done && self.locks(deadline_ms, completed_at_ms),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::testing::{
        DEVICE, Place, add_task, assert_counts_by_index, assert_resolved, at, insert_session,
        listen, strings,
    };

    const MISSING: &str = "00000000-0000-4000-8000-000000000000";
    const NOW: &str = "2026-11-25T15:00";
    const AFTER_MIDNIGHT: &str = "2026-11-26T00:01";
    const CREATED: &str = "2026-11-01T00:00";

    struct Fixture {
        core: Core,
        topic: String,
        _place: Place,
    }

    impl Fixture {
        fn new() -> Self {
            let place = Place::new();
            let core = place.open_utc();
            let topic = core.add_topic("Work", "#E5533D", at(CREATED)).unwrap().id;
            Self {
                core,
                topic,
                _place: place,
            }
        }

        fn add(&self, title: &str, due: Option<&str>, created: &str) -> String {
            add_task(&self.core, &self.topic, title, due.map(at), at(created)).id
        }

        fn add_done(&self, title: &str, due: Option<&str>, completed: &str) -> String {
            let id = self.add(title, due, CREATED);
            self.core.set_task_done(&id, true, at(completed)).unwrap();
            id
        }

        fn get(&self, id: &str, now: &str) -> TaskRow {
            self.core.task(id, at(now)).unwrap().unwrap()
        }

        fn records(&self) -> Vec<String> {
            self.core
                .read(|c| {
                    Ok(strings(
                        c,
                        "SELECT concat_ws(' ', title, modified_at, modified_by, deleted)
                         FROM tasks ORDER BY title",
                    ))
                })
                .unwrap()
        }
    }

    fn titles(rows: &[TaskRow]) -> Vec<&str> {
        rows.iter().map(|row| row.title.as_str()).collect()
    }

    #[test]
    fn a_board_counts_sessions_by_the_index() {
        let place = Place::new();
        let core = place.open_utc();
        for topic in [None, Some("")] {
            assert_counts_by_index(&core, &open_tasks(in_topic(topic)));
        }
    }

    // TaskGroupsTests.swift

    #[test]
    fn buckets_by_deadline_day() {
        let f = Fixture::new();
        let bucket = |due| f.get(&f.add("T", due, CREATED), NOW).bucket;
        assert_eq!(bucket(Some("2026-11-24T00:00")), Some(TaskBucket::Overdue));
        assert_eq!(bucket(None), Some(TaskBucket::Overdue));
        assert_eq!(bucket(Some("2026-11-25T00:00")), Some(TaskBucket::Today));
        assert_eq!(bucket(Some("2026-11-26T00:00")), Some(TaskBucket::Tomorrow));
        assert_eq!(bucket(Some("2026-11-30T00:00")), Some(TaskBucket::Tomorrow));
        let done = f.add_done("T", Some("2026-11-25T00:00"), NOW);
        assert_eq!(f.get(&done, NOW).bucket, None);
    }

    #[test]
    fn rolls_over_at_midnight() {
        let f = Fixture::new();
        let tomorrow = f.add("T", Some("2026-11-26T00:00"), CREATED);
        assert_eq!(f.get(&tomorrow, NOW).bucket, Some(TaskBucket::Tomorrow));
        assert_eq!(
            f.get(&tomorrow, AFTER_MIDNIGHT).bucket,
            Some(TaskBucket::Today)
        );
        let today = f.add("T", Some("2026-11-25T00:00"), CREATED);
        assert_eq!(f.get(&today, NOW).bucket, Some(TaskBucket::Today));
        assert_eq!(
            f.get(&today, AFTER_MIDNIGHT).bucket,
            Some(TaskBucket::Overdue)
        );
    }

    #[test]
    fn lock_only_done_on_a_past_day() {
        let f = Fixture::new();
        let locked = |due, completed, now| f.get(&f.add_done("T", due, completed), now).locked;
        let yesterday = "2026-11-24T18:00";
        // Done yesterday and due yesterday (or no deadline): locked.
        assert!(locked(Some("2026-11-24T00:00"), yesterday, NOW));
        assert!(locked(None, yesterday, NOW));
        // Done today, even if overdue or without a deadline: can still be undone today.
        assert!(!locked(Some("2026-11-24T00:00"), NOW, NOW));
        assert!(!locked(None, NOW, NOW));
        // ...and locks once that day has passed.
        assert!(locked(Some("2026-11-24T00:00"), NOW, AFTER_MIDNIGHT));
        // Due today, done today: open until the day ends.
        assert!(!locked(Some("2026-11-25T00:00"), NOW, NOW));
        assert!(locked(Some("2026-11-25T00:00"), NOW, AFTER_MIDNIGHT));
        // Done yesterday but due tomorrow: not locked until tomorrow has passed.
        assert!(!locked(Some("2026-11-26T00:00"), yesterday, AFTER_MIDNIGHT));
        // Open tasks never lock.
        let open = f.add("T", Some("2026-11-24T00:00"), CREATED);
        assert!(!f.get(&open, NOW).locked);
    }

    #[test]
    fn groups_and_orders() {
        let f = Fixture::new();
        f.add("none", None, CREATED);
        f.add("due23", Some("2026-11-23T00:00"), CREATED);
        f.add("due20", Some("2026-11-20T00:00"), CREATED);
        f.add("todayLate", Some("2026-11-25T00:00"), "2026-11-25T09:00");
        f.add("todayEarly", Some("2026-11-25T00:00"), "2026-11-25T08:00");
        f.add("tomorrowB", Some("2026-11-26T00:00"), "2026-11-25T10:00");
        f.add("tomorrowA", Some("2026-11-26T00:00"), "2026-11-25T07:00");
        f.add_done("doneOld", Some("2026-11-25T00:00"), "2026-11-25T09:00");
        f.add_done("doneNew", Some("2026-11-25T00:00"), "2026-11-25T11:00");

        let board = f.core.task_board(None, at(NOW)).unwrap();
        assert_eq!(titles(&board.overdue), ["due20", "due23", "none"]);
        assert_eq!(titles(&board.today), ["todayEarly", "todayLate"]);
        assert_eq!(titles(&board.tomorrow), ["tomorrowA", "tomorrowB"]);
        assert_eq!(board.done_count, 2);
        let done = f.core.done_tasks(None, 0, 10, at(NOW)).unwrap();
        assert_eq!(titles(&done), ["doneNew", "doneOld"]);
    }

    // End of TaskGroupsTests.swift

    #[test]
    fn a_task_done_before_today_is_locked() {
        let f = Fixture::new();
        let id = f.add_done("T", Some("2026-11-24T00:00"), "2026-11-24T18:00");
        assert!(f.get(&id, NOW).locked);
        assert!(f.core.done_tasks(None, 0, 1, at(NOW)).unwrap()[0].locked);
        // A done record of another Mac may say neither when it was due nor when it was done.
        f.core
            .write(|tx| {
                tx.execute("UPDATE tasks SET deadline = NULL, completed_at = NULL", [])?;
                Ok(())
            })
            .unwrap();
        assert!(f.get(&id, NOW).locked);
    }

    #[test]
    fn days_are_those_of_the_locale() {
        let f = Fixture::new();
        // 17:00 UTC on the 24th is midnight of the 25th in Ho Chi Minh City.
        let id = f.add("T", Some("2026-11-24T17:00"), CREATED);
        assert_eq!(f.get(&id, NOW).bucket, Some(TaskBucket::Overdue));
        f.core.set_locale("Asia/Ho_Chi_Minh", 0, 2);
        assert_eq!(f.get(&id, NOW).bucket, Some(TaskBucket::Today));
        // 17:00 UTC starts the 26th there.
        assert_eq!(
            f.get(&id, "2026-11-25T17:00").bucket,
            Some(TaskBucket::Overdue)
        );
    }

    #[test]
    fn days_without_a_midnight_and_with_two_are_whole_days() {
        let f = Fixture::new();
        f.core.set_locale("America/Havana", 0, 1);
        // 10 March 2024 starts at 01:00 (05:00 UTC): its midnight is skipped.
        let due = f.add("T", Some("2024-03-10T05:00"), CREATED);
        let done = f.add_done("T", Some("2024-03-10T05:00"), "2024-03-10T12:00");
        for (now, bucket, locked) in [
            ("2024-03-10T04:59", TaskBucket::Tomorrow, false),
            ("2024-03-10T05:00", TaskBucket::Today, false),
            ("2024-03-11T03:59", TaskBucket::Today, false),
            ("2024-03-11T04:00", TaskBucket::Overdue, true),
        ] {
            assert_eq!(f.get(&due, now).bucket, Some(bucket), "{now}");
            assert_eq!(f.get(&done, now).locked, locked, "{now}");
        }
        // 3 November 2024 has midnight twice, at 04:00 and 05:00 UTC, and lasts 25 hours.
        let due = f.add("T", Some("2024-11-03T05:00"), CREATED);
        let done = f.add_done("T", None, "2024-11-03T04:30");
        for (now, bucket, locked) in [
            ("2024-11-03T03:59", TaskBucket::Tomorrow, false),
            ("2024-11-03T04:00", TaskBucket::Today, false),
            ("2024-11-04T04:59", TaskBucket::Today, false),
            ("2024-11-04T05:00", TaskBucket::Overdue, true),
        ] {
            assert_eq!(f.get(&due, now).bucket, Some(bucket), "{now}");
            assert_eq!(f.get(&done, now).locked, locked, "{now}");
        }
    }

    #[test]
    fn overdue_tasks_with_one_deadline_are_ordered_by_creation() {
        let f = Fixture::new();
        f.add("none late", None, "2026-11-03T00:00");
        f.add("none early", None, "2026-11-02T00:00");
        f.add("late", Some("2026-11-20T00:00"), "2026-11-03T00:00");
        f.add("early", Some("2026-11-20T00:00"), "2026-11-02T00:00");
        let board = f.core.task_board(None, at(NOW)).unwrap();
        assert_eq!(
            titles(&board.overdue),
            ["early", "late", "none early", "none late"]
        );
    }

    #[test]
    fn lists_can_be_of_one_topic() {
        let f = Fixture::new();
        f.add("work", None, CREATED);
        f.add_done("work done", None, NOW);
        let home = f.core.add_topic("Home", "#43AA8B", 1).unwrap().id;
        add_task(&f.core, &home, "home", None, 2);

        let board = f
            .core
            .task_board(Some(&f.topic.to_lowercase()), at(NOW))
            .unwrap();
        assert_eq!(
            (titles(&board.overdue), board.done_count),
            (vec!["work"], 1)
        );
        let board = f.core.task_board(Some(&home), at(NOW)).unwrap();
        assert_eq!(
            (titles(&board.overdue), board.done_count),
            (vec!["home"], 0)
        );
        assert_eq!(f.core.done_tasks(Some(&home), 0, 9, 0), Ok(vec![]));
        assert_eq!(
            titles(&f.core.done_tasks(Some(&f.topic), 0, 9, 0).unwrap()),
            ["work done"]
        );

        f.core.delete_topic(&home, 3).unwrap();
        assert_eq!(f.core.task_board(Some(&home), 0), Ok(TaskBoard::default()));
        assert!(matches!(
            f.core.task_board(Some("x"), 0),
            Err(CoreError::Invalid { .. })
        ));
    }

    #[test]
    fn a_task_list_is_its_parts() {
        let f = Fixture::new();
        f.add("work", None, CREATED);
        f.add_done("work done", None, NOW);
        let home = f.core.add_topic("Home", "#43AA8B", 1).unwrap().id;
        add_task(&f.core, &home, "home", None, 2);
        let now = at(NOW);
        for topic in [None, Some(f.topic.as_str()), Some(&home)] {
            let list = f.core.task_list(topic, true, now).unwrap();
            assert_eq!(list.board, f.core.task_board(topic, now).unwrap());
            assert_eq!(
                list.done,
                Some(f.core.done_tasks(topic, 0, 9, now).unwrap())
            );
            assert_eq!(list.topics, f.core.topics().unwrap());
            let open = f.core.task_list(topic, false, now).unwrap();
            assert_eq!(open, TaskList { done: None, ..list });
        }
        assert!(matches!(
            f.core.task_list(Some("x"), true, now),
            Err(CoreError::Invalid { .. })
        ));
    }

    #[test]
    fn done_tasks_come_in_pages() {
        let f = Fixture::new();
        for hour in 10..15 {
            f.add_done(&hour.to_string(), None, &format!("2026-11-25T{hour}:00"));
        }
        // Done, but when is not recorded: its creation counts.
        let id = f.add_done("undated", None, NOW);
        f.core
            .write(|tx| {
                tx.execute("UPDATE tasks SET completed_at = NULL WHERE id = ?1", [&id])?;
                Ok(())
            })
            .unwrap();
        let page = |offset, limit| {
            let rows = f.core.done_tasks(None, offset, limit, at(NOW)).unwrap();
            titles(&rows).join(" ")
        };
        assert_eq!(page(0, 2), "14 13");
        assert_eq!(page(2, 2), "12 11");
        assert_eq!(page(4, 9), "10 undated");
        assert_eq!(page(6, 2), "");
        assert_eq!(page(0, 0), "");
        assert_eq!(page(u32::MAX, u32::MAX), "");
    }

    #[test]
    fn actual_sessions_counts_completed_focus_only() {
        let f = Fixture::new();
        let id = f.add("T", None, CREATED);
        let other = f.add("Other", None, CREATED);
        insert_session(&f.core, "s1", Some(&id), "focus", true);
        insert_session(&f.core, "s2", Some(&id), "focus", true);
        insert_session(&f.core, "s3", Some(&id), "focus", false);
        insert_session(&f.core, "s4", Some(&id), "shortBreak", true);
        insert_session(&f.core, "s5", Some(&other), "focus", true);
        insert_session(&f.core, "s6", None, "focus", true);
        assert_eq!(f.get(&id, NOW).actual_sessions, 2);
        let board = f.core.task_board(None, at(NOW)).unwrap();
        let counts: Vec<_> = board
            .overdue
            .iter()
            .map(|t| (t.id.as_str(), t.actual_sessions))
            .collect();
        assert!(counts.contains(&(id.as_str(), 2)) && counts.contains(&(other.as_str(), 1)));
    }

    #[test]
    fn a_new_task_is_stored_as_given() {
        let f = Fixture::new();
        let heard = listen(&f.core);
        let new = NewTask {
            title: " Plan ".to_owned(),
            estimated_sessions: -3,
            topic_id: f.topic.to_lowercase(),
            deadline_ms: Some(at("2026-11-25T09:30")),
        };
        let row = f.core.add_task(new, at(NOW)).unwrap();
        assert_eq!(
            row,
            TaskRow {
                id: row.id.clone(),
                title: " Plan ".to_owned(),
                estimated_sessions: -3,
                actual_sessions: 0,
                is_done: false,
                created_at_ms: at(NOW),
                completed_at_ms: None,
                deadline_ms: Some(at("2026-11-25T09:30")),
                topic_id: f.topic.clone(),
                bucket: Some(TaskBucket::Today),
                locked: false,
            }
        );
        assert_eq!(f.core.task(&row.id.to_lowercase(), at(NOW)), Ok(Some(row)));
        assert_eq!(heard.take(), [[Area::Tasks]]);
        assert_eq!(f.records(), [format!(" Plan  {} {DEVICE} 0", at(NOW))]);
        assert_resolved(&f.core);
    }

    #[test]
    fn an_update_changes_only_what_the_patch_names() {
        let f = Fixture::new();
        let home = f.core.add_topic("Home", "#43AA8B", 1).unwrap().id;
        let id = f.add("T", Some("2026-11-25T00:00"), CREATED);
        let before = f.get(&id, NOW);
        let heard = listen(&f.core);
        let update = |patch| f.core.update_task(&id, patch, at(NOW)).unwrap();

        let mut expected = TaskRow {
            title: "New".to_owned(),
            estimated_sessions: 4,
            ..before
        };
        let patch = TaskPatch {
            title: Some("New".to_owned()),
            estimated_sessions: Some(4),
            ..TaskPatch::default()
        };
        assert_eq!(update(patch), expected);

        expected.topic_id = home.clone();
        expected.deadline_ms = None;
        expected.bucket = Some(TaskBucket::Overdue);
        let patch = TaskPatch {
            topic_id: Some(home),
            deadline_ms: Some(None),
            ..TaskPatch::default()
        };
        assert_eq!(update(patch), expected);

        expected.deadline_ms = Some(at("2026-11-26T00:00"));
        expected.bucket = Some(TaskBucket::Tomorrow);
        let patch = TaskPatch {
            deadline_ms: Some(expected.deadline_ms),
            ..TaskPatch::default()
        };
        assert_eq!(update(patch), expected);

        assert_eq!(heard.take(), [[Area::Tasks], [Area::Tasks], [Area::Tasks]]);
        assert_eq!(f.records(), [format!("New {} {DEVICE} 0", at(NOW))]);
        assert_resolved(&f.core);
    }

    #[test]
    fn an_unchanged_update_does_not_stamp_or_notify() {
        let f = Fixture::new();
        let id = f.add("T", Some("2026-11-25T00:00"), CREATED);
        let done = f.add_done("U", None, "2026-11-25T09:00");
        let before = (f.records(), f.core.revision());
        let heard = listen(&f.core);

        let row = f.get(&id, NOW);
        let same = TaskPatch {
            title: Some(row.title.clone()),
            estimated_sessions: Some(row.estimated_sessions),
            topic_id: Some(row.topic_id.clone()),
            deadline_ms: Some(row.deadline_ms),
            is_done: Some(row.is_done),
        };
        assert_eq!(f.core.update_task(&id, same, at(NOW)), Ok(row.clone()));
        assert_eq!(
            f.core.update_task(&id, TaskPatch::default(), at(NOW)),
            Ok(row.clone())
        );
        assert_eq!(f.core.set_task_done(&id, false, at(NOW)), Ok(row));
        let again = f.core.set_task_done(&done, true, at(NOW)).unwrap();
        assert_eq!(again.completed_at_ms, Some(at("2026-11-25T09:00")));

        assert_eq!((f.records(), f.core.revision()), before);
        assert!(heard.take().is_empty());
    }

    #[test]
    fn one_update_can_change_done_and_other_fields() {
        let f = Fixture::new();
        let id = f.add("T", None, CREATED);
        let heard = listen(&f.core);
        let revision = f.core.revision().unwrap();
        let patch = |title: &str, done| TaskPatch {
            title: Some(title.to_owned()),
            is_done: Some(done),
            ..TaskPatch::default()
        };
        let row = f
            .core
            .update_task(&id, patch("New", true), at(NOW))
            .unwrap();
        assert_eq!(
            (row.title.as_str(), row.is_done, row.completed_at_ms),
            ("New", true, Some(at(NOW)))
        );
        assert_eq!(f.core.revision(), Ok(revision + 1));
        // Done already, so it keeps its time.
        let later = at(AFTER_MIDNIGHT);
        let row = f
            .core
            .update_task(&id, patch("Newer", true), later)
            .unwrap();
        assert_eq!(row.completed_at_ms, Some(at(NOW)));
        let row = f
            .core
            .update_task(&id, patch("Newer", false), later)
            .unwrap();
        assert_eq!((row.is_done, row.completed_at_ms), (false, None));
        assert_eq!(heard.take(), [[Area::Tasks]; 3]);
    }

    #[test]
    fn a_task_can_be_done_and_reopened() {
        let f = Fixture::new();
        let id = f.add("T", None, CREATED);
        let heard = listen(&f.core);
        let done = f.core.set_task_done(&id, true, at(NOW)).unwrap();
        assert_eq!(
            (done.is_done, done.completed_at_ms, done.bucket),
            (true, Some(at(NOW)), None)
        );
        let open = f
            .core
            .set_task_done(&id, false, at(AFTER_MIDNIGHT))
            .unwrap();
        assert_eq!((open.is_done, open.completed_at_ms), (false, None));
        assert_eq!(heard.take(), [[Area::Tasks], [Area::Tasks]]);
        assert_eq!(
            f.records(),
            [format!("T {} {DEVICE} 0", at(AFTER_MIDNIGHT))]
        );
    }

    #[test]
    fn deleting_a_task_clears_and_restamps_its_sessions() {
        let f = Fixture::new();
        let id = f.add("T", None, CREATED);
        let other = f.add("U", None, CREATED);
        insert_session(&f.core, "s1", Some(&id), "focus", true);
        insert_session(&f.core, "s2", Some(&id), "shortBreak", false);
        insert_session(&f.core, "s3", Some(&other), "focus", true);
        // Already deleted: its record stays as it is.
        insert_session(&f.core, "s4", Some(&id), "focus", true);
        f.core
            .write(|tx| {
                tx.execute(
                    "UPDATE sessions SET deleted = 1, visible_task_id = NULL WHERE id = 's4'",
                    [],
                )?;
                Ok(())
            })
            .unwrap();
        let heard = listen(&f.core);

        f.core.delete_task(&id.to_lowercase(), at(NOW)).unwrap();

        assert_eq!(heard.take(), [[Area::Tasks, Area::Sessions]]);
        assert_eq!(
            f.records(),
            [
                format!("T {} {DEVICE} 1", at(NOW)),
                format!("U {} {DEVICE} 0", at(CREATED))
            ]
        );
        let sessions = f
            .core
            .read(|c| {
                Ok(strings(
                    c,
                    "SELECT concat_ws(' ', s.id, coalesce(t.title, '-'), s.modified_at, s.modified_by, s.deleted)
                     FROM sessions s LEFT JOIN tasks t ON t.id = s.task_id ORDER BY s.id",
                ))
            })
            .unwrap();
        assert_eq!(
            sessions,
            [
                format!("s1 - {} {DEVICE} 0", at(NOW)),
                format!("s2 - {} {DEVICE} 0", at(NOW)),
                "s3 U 1 other 0".to_owned(),
                "s4 T 1 other 1".to_owned(),
            ]
        );
        assert_resolved(&f.core);

        f.core
            .delete_task(&f.add("V", None, CREATED), at(NOW))
            .unwrap();
        assert_eq!(heard.take()[1], [Area::Tasks], "it had no sessions");
    }

    #[test]
    fn unknown_deleted_and_hidden_tasks_are_not_found() {
        let f = Fixture::new();
        let deleted = f.add("Deleted", None, CREATED);
        f.core.delete_task(&deleted, 5).unwrap();
        let hidden = f.add("Hidden", None, CREATED);
        f.core
            .write(|tx| {
                tx.execute(
                    "UPDATE tasks SET topic_id = ?2 WHERE id = ?1",
                    [&hidden, MISSING],
                )?;
                crate::store::resolve::resolve(tx)
            })
            .unwrap();
        let live = f.add("Live", None, CREATED);
        let before = f.records();
        let heard = listen(&f.core);
        for id in [deleted.as_str(), &hidden, MISSING] {
            let patch = TaskPatch {
                title: Some("X".to_owned()),
                ..TaskPatch::default()
            };
            assert_eq!(f.core.task(id, 6), Ok(None));
            assert_eq!(f.core.update_task(id, patch, 6), Err(CoreError::NotFound));
            assert_eq!(f.core.set_task_done(id, true, 6), Err(CoreError::NotFound));
            assert_eq!(f.core.delete_task(id, 6), Err(CoreError::NotFound));
        }
        assert!(matches!(
            f.core.task("x", 6),
            Err(CoreError::Invalid { .. })
        ));
        assert!(matches!(
            f.core.delete_task("x", 6),
            Err(CoreError::Invalid { .. })
        ));

        // A task cannot go into a topic that is not there either.
        let gone = f.core.add_topic("Gone", "#43AA8B", 1).unwrap().id;
        f.core.delete_topic(&gone, 2).unwrap();
        heard.take();
        for topic in [gone.as_str(), MISSING] {
            let new = NewTask {
                title: "X".to_owned(),
                estimated_sessions: 1,
                topic_id: topic.to_owned(),
                deadline_ms: None,
            };
            assert_eq!(f.core.add_task(new, 6), Err(CoreError::NotFound));
            let patch = TaskPatch {
                topic_id: Some(topic.to_owned()),
                ..TaskPatch::default()
            };
            assert_eq!(
                f.core.update_task(&live, patch, 6),
                Err(CoreError::NotFound)
            );
        }
        assert_eq!(f.records(), before);
        assert!(heard.take().is_empty());
        assert_eq!(f.core.task_board(None, 6).unwrap().overdue.len(), 1);
    }
}
