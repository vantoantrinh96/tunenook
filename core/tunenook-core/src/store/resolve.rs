//! What the references in `tasks` and `sessions` point to for the views.
//!
//! `topic_id`, `task_id` and `merged_into` are kept as the records have them, so they may lead to
//! something deleted, merged or not known here. `visible_topic_id` and `visible_task_id` say what
//! comes of them: NULL in a task means it is hidden, and in a session that it has no task. They are
//! NULL in deleted rows too, so a query needs to look at nothing else.

use rusqlite::Connection;

use crate::error::CoreError;

/// How many merges a topic is followed through before its tasks are hidden.
const MAX_MERGE_HOPS: u32 = 16;

/// How many rows have a new visible topic or task.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Resolved {
    pub(crate) tasks: usize,
    pub(crate) sessions: usize,
}

/// Recomputes both columns for the whole store, writing only the rows where they differ. A command
/// may set them itself for the rows it touches, to the same values.
pub(crate) fn resolve(tx: &Connection) -> Result<Resolved, CoreError> {
    // `chain` walks from each topic along its merges until a live one. A loop never meets a live
    // topic, and the hops end it.
    let tasks = tx
        .prepare_cached(
            "WITH RECURSIVE
         chain (start, topic, hops) AS (
             SELECT id, id, 0 FROM topics
             UNION ALL
             SELECT chain.start, topics.merged_into, chain.hops + 1
             FROM chain JOIN topics ON topics.id = chain.topic
             WHERE topics.deleted = 1 AND topics.merged_into IS NOT NULL AND chain.hops < ?1
         ),
         shown (start, topic) AS MATERIALIZED (
             SELECT chain.start, chain.topic
             FROM chain JOIN topics ON topics.id = chain.topic WHERE topics.deleted = 0
         )
         UPDATE tasks SET visible_topic_id = new.topic
         FROM (
             SELECT t.rowid AS row, shown.topic
             FROM tasks t LEFT JOIN shown ON shown.start = t.topic_id AND t.deleted = 0
             WHERE t.visible_topic_id IS NOT shown.topic
         ) AS new
         WHERE new.row = tasks.rowid",
        )?
        .execute([MAX_MERGE_HOPS])?;
    // The list of shown tasks is made first: sessions come in any order after a sync, and looking
    // their tasks up in the table reads its pages over and over.
    let sessions = tx
        .prepare_cached(
            "WITH shown (id) AS MATERIALIZED (
             SELECT id FROM tasks WHERE visible_topic_id IS NOT NULL
         )
         UPDATE sessions SET visible_task_id = new.task
         FROM (
             SELECT s.rowid AS row, shown.id AS task
             FROM sessions s LEFT JOIN shown ON shown.id = s.task_id AND s.deleted = 0
             WHERE s.visible_task_id IS NOT shown.id
         ) AS new
         WHERE new.row = sessions.rowid",
        )?
        .execute([])?;
    Ok(Resolved { tasks, sessions })
}

#[cfg(test)]
mod tests {
    use rusqlite::params;

    use super::*;
    use crate::core::Core;
    use crate::store::testing::{Place, visible};

    /// Adds topics given as (ID, deleted, merged into), and one task `t-<ID>` in each of `in_topics`.
    fn fill(core: &Core, topics: &[(&str, bool, Option<&str>)], in_topics: &[&str]) {
        core.write(|tx| {
            for (id, deleted, merged_into) in topics {
                tx.execute(
                    "INSERT INTO topics VALUES (?1, 'Work', '#E5533D', 0, ?3, 0, 'other', ?2)",
                    params![id, deleted, merged_into],
                )?;
            }
            for topic in in_topics {
                insert_task(tx, &format!("t-{topic}"), Some(topic), false)?;
            }
            resolve(tx)?;
            Ok(())
        })
        .unwrap();
    }

    fn insert_task(
        tx: &Connection,
        id: &str,
        topic: Option<&str>,
        deleted: bool,
    ) -> Result<(), CoreError> {
        tx.execute(
            "INSERT INTO tasks (id, title, estimated_sessions, is_done, created_at, topic_id,
                                visible_topic_id, modified_at, modified_by, deleted)
             VALUES (?1, 'T', 1, 0, 0, ?2, 'stale', 0, 'other', ?3)",
            params![id, topic, deleted],
        )?;
        Ok(())
    }

    fn insert_session(
        tx: &Connection,
        id: &str,
        task: Option<&str>,
        deleted: bool,
    ) -> Result<(), CoreError> {
        tx.execute(
            "INSERT INTO sessions VALUES (?1, 'focus', 0, 1, 1, 1, ?2, 'stale', 0, 'other', ?3)",
            params![id, task, deleted],
        )?;
        Ok(())
    }

    #[test]
    fn resolve_hides_a_task_whose_topic_chain_loops() {
        let place = Place::new();
        let core = place.open_utc();
        fill(
            &core,
            &[
                ("a", true, Some("b")),
                ("b", true, Some("a")),
                ("self", true, Some("self")),
                ("into", true, Some("a")),
            ],
            &["a", "b", "self", "into"],
        );
        assert_eq!(visible(&core), ["t-a -", "t-b -", "t-into -", "t-self -"]);
    }

    #[test]
    fn resolve_follows_merges_and_hides_what_leads_nowhere() {
        let place = Place::new();
        let core = place.open_utc();
        fill(
            &core,
            &[
                // A live topic ends the chain, whatever its `merged_into` says.
                ("live", false, Some("gone")),
                ("one", true, Some("live")),
                ("two", true, Some("one")),
                ("gone", true, None),
                ("into-gone", true, Some("gone")),
                ("into-missing", true, Some("missing")),
            ],
            &[
                "live",
                "one",
                "two",
                "gone",
                "into-gone",
                "into-missing",
                "missing",
            ],
        );
        assert_eq!(
            visible(&core),
            [
                "t-gone -",
                "t-into-gone -",
                "t-into-missing -",
                "t-live live",
                "t-missing -",
                "t-one live",
                "t-two live",
            ]
        );
    }

    #[test]
    fn resolve_follows_at_most_16_merges() {
        let place = Place::new();
        let core = place.open_utc();
        let ids: Vec<String> = (0..=17).map(|n| n.to_string()).collect();
        // Topic n is merged into n - 1, and 0 is live.
        let topics: Vec<_> = (0..ids.len())
            .map(|n| {
                let into = n.checked_sub(1).map(|n| ids[n].as_str());
                (ids[n].as_str(), n > 0, into)
            })
            .collect();
        fill(&core, &topics, &["16", "17"]);
        assert_eq!(visible(&core), ["t-16 0", "t-17 -"]);
    }

    #[test]
    fn resolve_detaches_sessions_from_hidden_tasks() {
        let place = Place::new();
        let core = place.open_utc();
        fill(&core, &[("live", false, None)], &["live", "missing"]);
        core.write(|tx| {
            insert_task(tx, "t-none", None, false)?;
            insert_task(tx, "t-deleted", Some("live"), true)?;
            insert_session(tx, "s1", Some("t-live"), false)?;
            insert_session(tx, "s2", Some("t-missing"), false)?;
            insert_session(tx, "s3", Some("t-deleted"), false)?;
            insert_session(tx, "s4", Some("t-unknown"), false)?;
            insert_session(tx, "s5", None, false)?;
            insert_session(tx, "s6", Some("t-live"), true)?;
            resolve(tx)?;
            Ok(())
        })
        .unwrap();
        let expected = [
            "s1 t-live",
            "s2 -",
            "s3 -",
            "s4 -",
            "s5 -",
            "s6 -",
            "t-deleted -",
            "t-live live",
            "t-missing -",
            "t-none -",
        ];
        assert_eq!(visible(&core), expected);
        // What the records themselves say stays.
        core.read(|c| {
            let kept: i64 = c.query_row("SELECT count(task_id) FROM sessions", [], |r| r.get(0))?;
            assert_eq!(kept, 5);
            Ok(())
        })
        .unwrap();
    }
}
