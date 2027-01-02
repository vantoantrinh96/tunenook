//! Topics: their commands and queries.

use rusqlite::{Connection, OptionalExtension, Row, params};

use super::tasks::tombstone_tasks;
use super::{new_id, parse_id};
use crate::core::{Area, Core};
use crate::error::CoreError;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TopicRow {
    pub id: String,
    pub name: String,
    pub color_hex: String,
    pub created_at_ms: i64,
    /// Changes with the topic's tasks, so a list of topics follows `Area::Tasks` too.
    pub open_tasks: u32,
    pub done_tasks: u32,
}

/// Each command that takes an ID fails with `NotFound` if no topic the views show has it, and with
/// `Invalid` if it is not a UUID.
impl Core {
    /// Every topic, the oldest first.
    pub fn topics(&self) -> Result<Vec<TopicRow>, CoreError> {
        self.read(all)
    }

    pub fn add_topic(
        &self,
        name: &str,
        color_hex: &str,
        now_ms: i64,
    ) -> Result<TopicRow, CoreError> {
        let device_id = self.device_id();
        let topic = TopicRow {
            id: new_id(),
            name: name.to_owned(),
            color_hex: color_hex.to_owned(),
            created_at_ms: now_ms,
            open_tasks: 0,
            done_tasks: 0,
        };
        self.write(|tx| {
            tx.prepare_cached(
                "INSERT INTO topics (id, name, color_hex, created_at, modified_at, modified_by, deleted)
                 VALUES (?1, ?2, ?3, ?4, ?4, ?5, 0)",
            )?
            .execute(params![topic.id, name, color_hex, now_ms, device_id])?;
            tx.changed(Area::Topics);
            Ok(topic)
        })
    }

    /// Changes what is given and leaves the rest.
    pub fn update_topic(
        &self,
        id: &str,
        name: Option<&str>,
        color_hex: Option<&str>,
        now_ms: i64,
    ) -> Result<TopicRow, CoreError> {
        let id = parse_id(id)?;
        let device_id = self.device_id();
        self.write(|tx| {
            let old = find_topic(tx, &id)?;
            let mut new = old.clone();
            if let Some(name) = name {
                new.name = name.to_owned();
            }
            if let Some(color_hex) = color_hex {
                new.color_hex = color_hex.to_owned();
            }
            if new != old {
                tx.prepare_cached(
                    "UPDATE topics SET name = ?2, color_hex = ?3, merged_into = NULL,
                                       modified_at = ?4, modified_by = ?5
                     WHERE id = ?1",
                )?
                .execute(params![
                    id,
                    new.name,
                    new.color_hex,
                    now_ms,
                    device_id
                ])?;
                tx.changed(Area::Topics);
            }
            Ok(new)
        })
    }

    /// Deletes the topic and its tasks. Their sessions stay, without a task. `TaskInUse` while a
    /// focus session on one of them is in progress; otherwise the timer lets go of it.
    pub fn delete_topic(&self, id: &str, now_ms: i64) -> Result<(), CoreError> {
        let id = parse_id(id)?;
        let device_id = self.device_id();
        self.write(|tx| {
            require_topic(tx, &id)?;
            tombstone_tasks(tx, "visible_topic_id = ?1", &id, now_ms, &device_id)?;
            tombstone_topic(tx, &id, None, now_ms, &device_id)?;
            tx.changed(Area::Topics);
            Ok(())
        })
    }

    /// Moves the source's tasks, with their sessions, to the target and deletes the source. Its
    /// record says where it went, so tasks other Macs still add to it follow. `Invalid` if the two
    /// are the same topic.
    pub fn merge_topic(
        &self,
        source_id: &str,
        target_id: &str,
        now_ms: i64,
    ) -> Result<(), CoreError> {
        let (source, target) = (parse_id(source_id)?, parse_id(target_id)?);
        if source == target {
            return Err(CoreError::Invalid {
                reason: "a topic cannot be merged into itself".to_owned(),
            });
        }
        let device_id = self.device_id();
        self.write(|tx| {
            require_topic(tx, &source)?;
            require_topic(tx, &target)?;
            let moved = tx
                .prepare_cached(
                    "UPDATE tasks SET topic_id = ?2, visible_topic_id = ?2, modified_at = ?3, modified_by = ?4
                     WHERE visible_topic_id = ?1",
                )?
                .execute(params![source, target, now_ms, device_id])?;
            if moved > 0 {
                tx.changed(Area::Tasks);
            }
            // Straight to the target, so chains stay short. Merges the other Macs have heard of
            // stay as they are, as the version before the core left them.
            tx.prepare_cached(
                "UPDATE topics SET merged_into = ?2, modified_at = ?3, modified_by = ?4
                 WHERE merged_into = ?1 AND deleted = 1
                     AND (NOT EXISTS (SELECT 1 FROM meta WHERE key = 'sync.has_baseline')
                          OR EXISTS (SELECT 1 FROM published_topics p
                                     WHERE p.id = topics.id AND p.deleted IS NOT 1))",
            )?
            .execute(params![source, target, now_ms, device_id])?;
            tombstone_topic(tx, &source, Some(&target), now_ms, &device_id)?;
            tx.changed(Area::Topics);
            Ok(())
        })
    }
}

/// `NotFound` unless the topic is live.
pub(super) fn require_topic(c: &Connection, id: &str) -> Result<(), CoreError> {
    let found = c
        .prepare_cached("SELECT 1 FROM topics WHERE id = ?1 AND deleted = 0")?
        .exists([id])?;
    if found {
        Ok(())
    } else {
        Err(CoreError::NotFound)
    }
}

fn find_topic(c: &Connection, id: &str) -> Result<TopicRow, CoreError> {
    c.prepare_cached(&select_topics("p.id = ?1"))?
        .query_row([id], topic_row)
        .optional()?
        .ok_or(CoreError::NotFound)
}

fn tombstone_topic(
    c: &Connection,
    id: &str,
    merged_into: Option<&str>,
    now_ms: i64,
    device_id: &str,
) -> Result<(), CoreError> {
    c.prepare_cached(
        "UPDATE topics SET deleted = 1, merged_into = ?2, modified_at = ?3, modified_by = ?4
         WHERE id = ?1",
    )?
    .execute(params![id, merged_into, now_ms, device_id])?;
    Ok(())
}

/// Every topic, the oldest first.
pub(super) fn all(c: &Connection) -> Result<Vec<TopicRow>, CoreError> {
    let mut statement = c.prepare_cached(&select_topics("TRUE"))?;
    let rows = statement.query_map([], topic_row)?;
    Ok(rows.collect::<Result<_, _>>()?)
}

fn select_topics(filter: &str) -> String {
    format!(
        "SELECT p.id, p.name, p.color_hex, p.created_at,
                count(t.id) FILTER (WHERE t.is_done = 0), count(t.id) FILTER (WHERE t.is_done = 1)
         FROM topics p LEFT JOIN tasks t ON t.visible_topic_id = p.id
         WHERE p.deleted = 0 AND {filter}
         GROUP BY p.id ORDER BY p.created_at, p.id"
    )
}

/// Reads the columns of `select_topics`.
fn topic_row(row: &Row<'_>) -> rusqlite::Result<TopicRow> {
    Ok(TopicRow {
        id: row.get(0)?,
        name: row.get(1)?,
        color_hex: row.get(2)?,
        created_at_ms: row.get(3)?,
        open_tasks: row.get(4)?,
        done_tasks: row.get(5)?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::{Area, TaskPatch};
    use crate::store::testing::{
        DEVICE, Place, add_task, assert_resolved, insert_session, listen, strings,
    };

    const MISSING: &str = "00000000-0000-4000-8000-000000000000";

    fn topic(core: &Core, name: &str) -> String {
        core.add_topic(name, "#E5533D", 1).unwrap().id
    }

    fn dump(core: &Core, sql: &str) -> Vec<String> {
        core.read(|c| Ok(strings(c, sql))).unwrap()
    }

    /// Every topic's merge target and stamp, by name.
    fn topic_records(core: &Core) -> Vec<String> {
        dump(
            core,
            "SELECT concat_ws(' ', t.name, coalesce(into_.name, '-'), t.modified_at, t.deleted)
             FROM topics t LEFT JOIN topics into_ ON into_.id = t.merged_into ORDER BY t.name",
        )
    }

    fn session_records(core: &Core) -> Vec<String> {
        dump(
            core,
            "SELECT concat_ws(' ', s.id, coalesce(t.title, '-'), s.modified_at, s.modified_by)
             FROM sessions s LEFT JOIN tasks t ON t.id = s.task_id ORDER BY s.id",
        )
    }

    #[test]
    fn topics_are_sorted_by_creation_and_count_their_tasks() {
        let place = Place::new();
        let core = place.open_utc();
        let later = core.add_topic("Later", "#4D8FD6", 20).unwrap();
        let first = core.add_topic("First", "#E5533D", 10).unwrap();
        assert_eq!(
            first,
            TopicRow {
                id: first.id.clone(),
                name: "First".to_owned(),
                color_hex: "#E5533D".to_owned(),
                created_at_ms: 10,
                open_tasks: 0,
                done_tasks: 0,
            }
        );
        add_task(&core, &first.id, "A", None, 30);
        add_task(&core, &first.id, "B", None, 30);
        let done = add_task(&core, &first.id, "C", None, 30);
        core.set_task_done(&done.id, true, 40).unwrap();
        let counted = TopicRow {
            open_tasks: 2,
            done_tasks: 1,
            ..first
        };
        assert_eq!(core.topics(), Ok(vec![counted, later]));
    }

    #[test]
    fn a_topic_is_stamped_and_reported_when_it_changes() {
        let place = Place::new();
        let core = place.open_utc();
        let heard = listen(&core);
        let id = topic(&core, "Work");
        assert_eq!(heard.take(), [[Area::Topics]]);

        let renamed = core
            .update_topic(&id.to_lowercase(), Some("Office"), None, 5)
            .unwrap();
        assert_eq!(
            (renamed.name.as_str(), renamed.color_hex.as_str()),
            ("Office", "#E5533D")
        );
        let colored = core.update_topic(&id, None, Some("#43AA8B"), 6).unwrap();
        assert_eq!(
            (colored.name.as_str(), colored.color_hex.as_str()),
            ("Office", "#43AA8B")
        );
        assert_eq!(heard.take(), [[Area::Topics], [Area::Topics]]);
        assert_eq!(
            dump(
                &core,
                "SELECT modified_at || ' ' || modified_by || ' ' || created_at FROM topics"
            ),
            [format!("6 {DEVICE} 1")]
        );
        assert_eq!(core.revision(), Ok(3));
    }

    #[test]
    fn an_unchanged_topic_update_does_not_stamp_or_notify() {
        let place = Place::new();
        let core = place.open_utc();
        let id = topic(&core, "Work");
        let heard = listen(&core);
        let same = core
            .update_topic(&id, Some("Work"), Some("#E5533D"), 9)
            .unwrap();
        assert_eq!(same.name, "Work");
        core.update_topic(&id, None, None, 9).unwrap();
        assert_eq!(topic_records(&core), ["Work - 1 0"]);
        assert!(heard.take().is_empty());
        assert_eq!(core.revision(), Ok(1));
    }

    #[test]
    fn deleting_a_topic_tombstones_its_tasks() {
        let place = Place::new();
        let core = place.open_utc();
        let (work, home) = (topic(&core, "Work"), topic(&core, "Home"));
        let a = add_task(&core, &work, "A", None, 2);
        add_task(&core, &work, "B", None, 2);
        let c = add_task(&core, &home, "C", None, 2);
        insert_session(&core, "s1", Some(&a.id), "focus", true);
        insert_session(&core, "s2", Some(&c.id), "focus", true);
        let heard = listen(&core);

        core.delete_topic(&work, 7).unwrap();

        assert_eq!(heard.take(), [[Area::Topics, Area::Tasks, Area::Sessions]]);
        assert_eq!(topic_records(&core), ["Home - 1 0", "Work - 7 1"]);
        // The tombstones keep their content, the topic too.
        assert_eq!(
            dump(
                &core,
                "SELECT concat_ws(' ', t.title, p.name, t.modified_at, t.modified_by, t.deleted)
                 FROM tasks t JOIN topics p ON p.id = t.topic_id ORDER BY t.title"
            ),
            [
                format!("A Work 7 {DEVICE} 1"),
                format!("B Work 7 {DEVICE} 1"),
                format!("C Home 2 {DEVICE} 0"),
            ]
        );
        assert_eq!(
            session_records(&core),
            [format!("s1 - 7 {DEVICE}"), "s2 C 1 other".to_owned()]
        );
        assert_resolved(&core);
        assert_eq!(core.topics().unwrap().len(), 1);
        assert_eq!(core.task(&a.id, 8), Ok(None));
    }

    #[test]
    fn deleting_an_empty_topic_reports_topics_only() {
        let place = Place::new();
        let core = place.open_utc();
        let id = topic(&core, "Work");
        let heard = listen(&core);
        core.delete_topic(&id, 7).unwrap();
        assert_eq!(heard.take(), [[Area::Topics]]);
    }

    #[test]
    fn unknown_and_deleted_topics_are_not_found() {
        let place = Place::new();
        let core = place.open_utc();
        let live = topic(&core, "Live");
        let gone = topic(&core, "Gone");
        core.delete_topic(&gone, 2).unwrap();
        let heard = listen(&core);
        for id in [gone.as_str(), MISSING] {
            assert_eq!(
                core.update_topic(id, Some("X"), None, 3),
                Err(CoreError::NotFound)
            );
            assert_eq!(core.delete_topic(id, 3), Err(CoreError::NotFound));
            assert_eq!(core.merge_topic(id, &live, 3), Err(CoreError::NotFound));
            assert_eq!(core.merge_topic(&live, id, 3), Err(CoreError::NotFound));
        }
        assert!(matches!(
            core.delete_topic("x", 3),
            Err(CoreError::Invalid { .. })
        ));
        assert!(heard.take().is_empty());
        assert_eq!(topic_records(&core), ["Gone - 2 1", "Live - 1 0"]);
    }

    // TopicMergerTests.swift

    #[test]
    fn moves_tasks_and_sessions() {
        let place = Place::new();
        let core = place.open_utc();
        let (source, target) = (topic(&core, "Work"), topic(&core, "Office"));
        let a = add_task(&core, &source, "A", None, 2);
        add_task(&core, &source, "B", None, 2);
        add_task(&core, &target, "C", None, 2);
        for id in ["s1", "s2", "s3"] {
            insert_session(&core, id, Some(&a.id), "focus", true);
        }
        let heard = listen(&core);

        core.merge_topic(&source, &target, 7).unwrap();

        assert_eq!(heard.take(), [[Area::Topics, Area::Tasks]]);
        let topics = core.topics().unwrap();
        assert_eq!(topics.len(), 1);
        assert_eq!(
            (topics[0].id.as_str(), topics[0].open_tasks),
            (target.as_str(), 3)
        );
        let moved = core.task(&a.id, 8).unwrap().unwrap();
        assert_eq!(
            (moved.topic_id.as_str(), moved.actual_sessions),
            (target.as_str(), 3)
        );
        assert_eq!(
            dump(
                &core,
                "SELECT title || ' ' || modified_at FROM tasks ORDER BY title"
            ),
            ["A 7", "B 7", "C 2"]
        );
        assert_eq!(
            session_records(&core),
            ["s1 A 1 other", "s2 A 1 other", "s3 A 1 other"]
        );
        assert_resolved(&core);
    }

    #[test]
    fn records_merge_for_sync() {
        let place = Place::new();
        let core = place.open_utc();
        let (source, target) = (topic(&core, "Work"), topic(&core, "Office"));
        core.merge_topic(&source, &target, 7).unwrap();
        assert_eq!(topic_records(&core), ["Office - 1 0", "Work Office 7 1"]);
    }

    #[test]
    fn merge_into_self_throws() {
        let place = Place::new();
        let core = place.open_utc();
        let id = topic(&core, "Work");
        for same in [id.clone(), id.to_lowercase()] {
            assert!(matches!(
                core.merge_topic(&id, &same, 7),
                Err(CoreError::Invalid { .. })
            ));
        }
        assert_eq!(topic_records(&core), ["Work - 1 0"]);
    }

    #[test]
    fn merge_repoints_earlier_merges() {
        let place = Place::new();
        let core = place.open_utc();
        let [a, b, c, other] = ["A", "B", "C", "Other"].map(|name| topic(&core, name));
        let gone = topic(&core, "Gone");
        core.merge_topic(&gone, &other, 2).unwrap();
        core.merge_topic(&a, &b, 3).unwrap();
        // A task another Mac added to A before it heard of the merge.
        core.write(|tx| {
            tx.execute(
                "INSERT INTO tasks VALUES ('late', 'Late', 1, 0, 0, NULL, NULL, ?1, ?2, 1, 'other', 0)",
                [&a, &b],
            )?;
            Ok(())
        })
        .unwrap();
        assert_resolved(&core);

        core.merge_topic(&b, &c, 7).unwrap();

        assert_eq!(
            topic_records(&core),
            [
                "A C 7 1",
                "B C 7 1",
                "C - 1 0",
                "Gone Other 2 1",
                "Other - 1 0"
            ]
        );
        // It was in B for the views, so it moved with B's tasks.
        assert_eq!(
            dump(
                &core,
                "SELECT modified_at || ' ' || (topic_id = visible_topic_id) FROM tasks"
            ),
            ["7 1"]
        );
        assert_resolved(&core);
        assert_eq!(core.task_board(Some(&c), 8).unwrap().overdue.len(), 1);

        // Deleting what A and B were merged into takes the task along.
        core.delete_topic(&c, 8).unwrap();
        assert_eq!(topic_records(&core)[2], "C - 8 1");
        assert_resolved(&core);
    }

    #[test]
    fn editing_a_task_that_followed_a_merge_records_the_topic_it_shows_in() {
        let place = Place::new();
        let core = place.open_utc();
        let (source, target) = (topic(&core, "Work"), topic(&core, "Office"));
        let task = add_task(&core, &target, "A", None, 2);
        core.merge_topic(&source, &target, 3).unwrap();
        core.write(|tx| {
            tx.execute("UPDATE tasks SET topic_id = ?1", [&source])?;
            Ok(())
        })
        .unwrap();
        assert_resolved(&core);
        let in_source =
            "SELECT p.name || ' ' || t.modified_at FROM tasks t JOIN topics p ON p.id = t.topic_id";

        let same = TaskPatch {
            topic_id: Some(target.clone()),
            ..TaskPatch::default()
        };
        core.update_task(&task.id, same, 8).unwrap();
        assert_eq!(dump(&core, in_source), ["Work 2"], "nothing changed");

        core.set_task_done(&task.id, true, 9).unwrap();
        assert_eq!(dump(&core, in_source), ["Office 9"]);
        assert_resolved(&core);
    }
}
