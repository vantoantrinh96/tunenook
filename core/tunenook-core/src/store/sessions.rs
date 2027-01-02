//! Sessions: saving the timer's, and listing them. A saved session never changes, except that it
//! loses a task that is deleted.

use rusqlite::{Row, ToSql, params};

use super::{new_id, parse_id};
use crate::core::{Area, Core, Write};
use crate::error::CoreError;
use crate::timer::{SessionKind, SessionRecord};

/// The most sessions one page holds.
const MAX_PAGE: u32 = 500;

/// Which sessions to list; `None` leaves a field open.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SessionFilter {
    /// Sessions that started from here...
    pub from_ms: i64,
    /// ...to here, both included.
    pub to_ms: i64,
    pub kind: Option<SessionKind>,
    /// The task the views show the session under.
    pub task_id: Option<String>,
    /// The topic the views show that task in.
    pub topic_id: Option<String>,
    pub completed: Option<bool>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct SessionPage {
    pub rows: Vec<SessionRow>,
    /// Whether the filter lets through more sessions after these.
    pub has_more: bool,
}

/// A list of sessions follows `Area::Tasks` and `Area::Topics` too, for the names.
#[derive(Clone, Debug, PartialEq)]
pub struct SessionRow {
    pub id: String,
    pub kind: SessionKind,
    pub started_at_ms: i64,
    pub ended_at_ms: i64,
    /// Running time, excluding pauses. 0 in sessions saved before the app recorded it.
    pub active_seconds: f64,
    pub completed: bool,
    /// `None` if there was no task, or it is gone.
    pub task_id: Option<String>,
    pub task_title: Option<String>,
    /// The topic the task shows in; `None` if `task_id` is.
    pub topic_id: Option<String>,
    pub topic_name: Option<String>,
}

impl Core {
    /// The sessions `filter` lets through, the last started first. A page holds at most 500. An
    /// unknown task or topic has none; an ID that is not a UUID is `Invalid`.
    pub fn sessions_page(
        &self,
        filter: SessionFilter,
        offset: u32,
        limit: u32,
    ) -> Result<SessionPage, CoreError> {
        let task_id = filter.task_id.as_deref().map(parse_id).transpose()?;
        let topic_id = filter.topic_id.as_deref().map(parse_id).transpose()?;
        let limit = limit.min(MAX_PAGE);
        // One more than the page holds, to know whether there is more.
        let fetched = limit.saturating_add(1);
        let mut values: Vec<&dyn ToSql> = vec![&filter.from_ms, &filter.to_ms, &offset, &fetched];
        let mut conditions = String::new();
        match filter.kind {
            None => {}
            // As in `session_row`, a kind this version does not know is focus.
            Some(SessionKind::Focus) => {
                conditions.push_str(" AND kind NOT IN ('shortBreak', 'longBreak')");
            }
            Some(SessionKind::ShortBreak) => conditions.push_str(" AND kind = 'shortBreak'"),
            Some(SessionKind::LongBreak) => conditions.push_str(" AND kind = 'longBreak'"),
        }
        match filter.completed {
            None => {}
            Some(true) => conditions.push_str(" AND completed = 1"),
            Some(false) => conditions.push_str(" AND completed = 0"),
        }
        if let Some(task_id) = &task_id {
            values.push(task_id);
            conditions.push_str(&format!(" AND visible_task_id = ?{}", values.len()));
        }
        if let Some(topic_id) = &topic_id {
            values.push(topic_id);
            conditions.push_str(&format!(
                " AND visible_task_id IN (SELECT id FROM tasks WHERE visible_topic_id = ?{})",
                values.len()
            ));
        }
        // The page is cut first, so only its sessions are read whole.
        let sql = format!(
            "WITH page AS (
                 SELECT rowid AS row FROM sessions
                 WHERE deleted = 0 AND started_at BETWEEN ?1 AND ?2{conditions}
                 ORDER BY started_at DESC, id DESC LIMIT ?4 OFFSET ?3
             )
             SELECT s.id, s.kind, s.started_at, s.ended_at, s.active_seconds, s.completed,
                    s.visible_task_id, t.title, t.visible_topic_id, p.name
             FROM page JOIN sessions s ON s.rowid = page.row
                 LEFT JOIN tasks t ON t.id = s.visible_task_id
                 LEFT JOIN topics p ON p.id = t.visible_topic_id
             ORDER BY s.started_at DESC, s.id DESC"
        );
        self.read(|c| {
            let mut statement = c.prepare_cached(&sql)?;
            let mut rows = statement
                .query_map(values.as_slice(), session_row)?
                .collect::<Result<Vec<_>, _>>()?;
            let limit = usize::try_from(limit).unwrap_or(usize::MAX);
            let has_more = rows.len() > limit;
            rows.truncate(limit);
            Ok(SessionPage { rows, has_more })
        })
    }
}

/// As the store has it.
pub(crate) fn active_seconds(session: &SessionRecord) -> f64 {
    // Whole milliseconds well below 2^53, so nothing is lost.
    session.active_ms as f64 / 1000.0
}

/// Saves a session the timer ended. For a completed focus session, go through
/// `stats::progress::follow_up`, which keeps the stats in step.
pub(super) fn save(
    tx: &mut Write<'_>,
    session: &SessionRecord,
    now_ms: i64,
    device_id: &str,
) -> Result<(), CoreError> {
    tx.prepare_cached(
        "INSERT INTO sessions (id, kind, started_at, ended_at, active_seconds, completed, task_id,
                               visible_task_id, modified_at, modified_by, deleted)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7,
                 (SELECT id FROM tasks WHERE id = ?7 AND visible_topic_id IS NOT NULL), ?8, ?9, 0)",
    )?
    .execute(params![
        new_id(),
        kind_name(session.kind),
        session.started_at_ms,
        session.ended_at_ms,
        active_seconds(session),
        session.completed,
        session.task_id,
        now_ms,
        device_id
    ])?;
    tx.changed(Area::Sessions);
    // Their `actual_sessions` counts sessions.
    tx.changed(Area::Tasks);
    Ok(())
}

/// As a snapshot writes it.
fn kind_name(kind: SessionKind) -> &'static str {
    match kind {
        SessionKind::Focus => "focus",
        SessionKind::ShortBreak => "shortBreak",
        SessionKind::LongBreak => "longBreak",
    }
}

fn session_row(row: &Row<'_>) -> rusqlite::Result<SessionRow> {
    let kind: String = row.get(1)?;
    Ok(SessionRow {
        id: row.get(0)?,
        kind: match kind.as_str() {
            "shortBreak" => SessionKind::ShortBreak,
            "longBreak" => SessionKind::LongBreak,
            _ => SessionKind::Focus,
        },
        started_at_ms: row.get(2)?,
        ended_at_ms: row.get(3)?,
        active_seconds: row.get(4)?,
        completed: row.get(5)?,
        task_id: row.get(6)?,
        task_title: row.get(7)?,
        topic_id: row.get(8)?,
        topic_name: row.get(9)?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::testing::{Place, add_task};

    const ALL: SessionFilter = SessionFilter {
        from_ms: i64::MIN,
        to_ms: i64::MAX,
        kind: None,
        task_id: None,
        topic_id: None,
        completed: None,
    };

    /// Adds a session of 10 ms.
    fn insert(core: &Core, id: &str, started_at_ms: i64, kind: &str, completed: bool) {
        core.write(|tx| {
            tx.execute(
                "INSERT INTO sessions VALUES (?1, ?2, ?3, ?3 + 10, 0.01, ?4, NULL, NULL, 1, 'other', 0)",
                params![id, kind, started_at_ms, completed],
            )?;
            Ok(())
        })
        .unwrap();
    }

    fn page(core: &Core, filter: SessionFilter, offset: u32, limit: u32) -> String {
        let page = core.sessions_page(filter, offset, limit).unwrap();
        let ids: Vec<_> = page.rows.iter().map(|row| row.id.as_str()).collect();
        ids.join(" ")
    }

    #[test]
    fn sessions_page_is_newest_first_and_bounded() {
        let place = Place::new();
        let core = place.open_utc();
        for (id, started) in [("b", 20), ("a", 10), ("d", 30), ("c", 30)] {
            insert(&core, id, started, "focus", true);
        }
        assert_eq!(page(&core, ALL, 0, 10), "d c b a");
        assert_eq!(page(&core, ALL, 0, 2), "d c");
        assert_eq!(page(&core, ALL, 1, 2), "c b");
        assert_eq!(page(&core, ALL, 3, 2), "a");
        assert_eq!(page(&core, ALL, 4, 2), "");
        assert_eq!(page(&core, ALL, 0, 0), "");
        assert_eq!(page(&core, ALL, u32::MAX, u32::MAX), "");

        core.write(|tx| {
            tx.execute(
                "WITH RECURSIVE n (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM n WHERE n < 600)
                 INSERT INTO sessions
                 SELECT 'x' || n, 'focus', n, n, 0, 1, NULL, NULL, 1, 'other', 0 FROM n",
                [],
            )?;
            Ok(())
        })
        .unwrap();
        let size = |offset, limit| {
            let page = core.sessions_page(ALL, offset, limit).unwrap();
            (page.rows.len(), page.has_more)
        };
        assert_eq!(size(0, u32::MAX), (500, true));
        assert_eq!(size(500, 500), (104, false));
        // The last page is full and the one after it empty.
        assert_eq!(size(103, 501), (500, true));
        assert_eq!(size(104, 500), (500, false));
        assert_eq!(size(604, 500), (0, false));
        assert_eq!(size(0, 0), (0, true));
    }

    #[test]
    fn sessions_can_be_filtered() {
        let place = Place::new();
        let core = place.open_utc();
        insert(&core, "a", 10, "focus", true);
        insert(&core, "b", 20, "shortBreak", true);
        insert(&core, "c", 30, "longBreak", false);
        insert(&core, "d", 40, "focus", false);
        insert(&core, "e", 50, "nap", true);
        let kind = |kind| SessionFilter {
            kind: Some(kind),
            ..ALL
        };
        assert_eq!(page(&core, kind(SessionKind::Focus), 0, 9), "e d a");
        assert_eq!(page(&core, kind(SessionKind::ShortBreak), 0, 9), "b");
        assert_eq!(page(&core, kind(SessionKind::LongBreak), 0, 9), "c");
        let completed = |completed| SessionFilter {
            completed: Some(completed),
            ..ALL
        };
        assert_eq!(page(&core, completed(true), 0, 9), "e b a");
        assert_eq!(page(&core, completed(false), 0, 9), "d c");
        let between = |from_ms, to_ms| SessionFilter {
            from_ms,
            to_ms,
            ..ALL
        };
        assert_eq!(page(&core, between(20, 40), 0, 9), "d c b");
        assert_eq!(page(&core, between(40, 20), 0, 9), "");
        let both = SessionFilter {
            kind: Some(SessionKind::Focus),
            completed: Some(true),
            ..between(0, 45)
        };
        assert_eq!(page(&core, both, 0, 9), "a");
    }

    #[test]
    fn sessions_show_their_visible_task_and_deleted_ones_are_left_out() {
        let place = Place::new();
        let core = place.open_utc();
        let topic = core.add_topic("Work", "#E5533D", 1).unwrap().id;
        let task = add_task(&core, &topic, "Write", None, 1).id;
        let other = add_task(&core, &topic, "Other", None, 1).id;
        for (id, started) in [("a", 10), ("b", 20), ("c", 30), ("d", 40)] {
            insert(&core, id, started, "focus", true);
        }
        core.write(|tx| {
            tx.execute(
                "UPDATE sessions SET task_id = ?1, visible_task_id = ?1",
                [&task],
            )?;
            // Its task is not shown.
            tx.execute(
                "UPDATE sessions SET visible_task_id = NULL WHERE id = 'b'",
                [],
            )?;
            tx.execute(
                "UPDATE sessions SET deleted = 1, visible_task_id = NULL WHERE id = 'c'",
                [],
            )?;
            tx.execute(
                "UPDATE sessions SET visible_task_id = ?1 WHERE id = 'd'",
                [&other],
            )?;
            Ok(())
        })
        .unwrap();
        assert_eq!(page(&core, ALL, 0, 9), "d b a");
        let rows = core.sessions_page(ALL, 0, 9).unwrap().rows;
        assert_eq!((&rows[1].task_id, &rows[1].task_title), (&None, &None));
        assert_eq!((&rows[1].topic_id, &rows[1].topic_name), (&None, &None));
        assert_eq!(
            rows[2],
            SessionRow {
                id: "a".to_owned(),
                kind: SessionKind::Focus,
                started_at_ms: 10,
                ended_at_ms: 20,
                active_seconds: 0.01,
                completed: true,
                task_id: Some(task.clone()),
                task_title: Some("Write".to_owned()),
                topic_id: Some(topic.clone()),
                topic_name: Some("Work".to_owned()),
            }
        );
        let of_task = |id: &str| SessionFilter {
            task_id: Some(id.to_owned()),
            ..ALL
        };
        assert_eq!(page(&core, of_task(&task.to_lowercase()), 0, 9), "a");
        assert_eq!(page(&core, of_task(&topic), 0, 9), "");
        assert!(matches!(
            core.sessions_page(of_task("x"), 0, 9),
            Err(CoreError::Invalid { .. })
        ));
    }

    #[test]
    fn sessions_can_be_of_one_topic() {
        let place = Place::new();
        let core = place.open_utc();
        let topic = |name| core.add_topic(name, "#E5533D", 1).unwrap().id;
        let (work, home) = (topic("Work"), topic("Home"));
        let tasks = [
            add_task(&core, &work, "Write", None, 1).id,
            add_task(&core, &work, "Review", None, 1).id,
            add_task(&core, &home, "Cook", None, 1).id,
        ];
        for (id, started, task) in [
            ("a", 10, Some(0)),
            ("b", 20, Some(1)),
            ("c", 30, Some(2)),
            ("d", 40, None),
            ("e", 50, Some(0)),
        ] {
            insert(&core, id, started, "focus", id != "e");
            let task = task.map(|n: usize| &tasks[n]);
            core.write(|tx| {
                tx.execute(
                    "UPDATE sessions SET task_id = ?2, visible_task_id = ?2 WHERE id = ?1",
                    params![id, task],
                )?;
                Ok(())
            })
            .unwrap();
        }
        let of_topic = |id: &str| SessionFilter {
            topic_id: Some(id.to_owned()),
            ..ALL
        };
        assert_eq!(page(&core, of_topic(&work.to_lowercase()), 0, 9), "e b a");
        assert_eq!(page(&core, of_topic(&work), 1, 1), "b");
        assert!(core.sessions_page(of_topic(&work), 1, 1).unwrap().has_more);
        assert!(!core.sessions_page(of_topic(&work), 1, 2).unwrap().has_more);
        // A task is no topic.
        assert_eq!(page(&core, of_topic(&tasks[0]), 0, 9), "");
        assert!(matches!(
            core.sessions_page(of_topic("x"), 0, 9),
            Err(CoreError::Invalid { .. })
        ));
        // With the other filters.
        let filter = |task: &str, completed| SessionFilter {
            task_id: Some(task.to_owned()),
            completed,
            ..of_topic(&work)
        };
        assert_eq!(page(&core, filter(&tasks[0], None), 0, 9), "e a");
        assert_eq!(page(&core, filter(&tasks[0], Some(true)), 0, 9), "a");
        assert_eq!(page(&core, filter(&tasks[2], None), 0, 9), "");

        // It is the topic the views show that counts.
        core.merge_topic(&home, &work, 2).unwrap();
        assert_eq!(page(&core, of_topic(&work), 0, 9), "e c b a");
        assert_eq!(page(&core, of_topic(&home), 0, 9), "");
        let cook = &core.sessions_page(ALL, 2, 1).unwrap().rows[0];
        assert_eq!(
            (&cook.topic_id, cook.topic_name.as_deref()),
            (&Some(work.clone()), Some("Work"))
        );
    }
}
