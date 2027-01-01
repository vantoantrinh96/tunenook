//! Progress, the heatmap, weekly totals and estimates across the bridge.

use tunenook_core::core;

use crate::core::{Core, CoreError};
use crate::rewards::AchievementProgress;
use crate::store::Goal;

/// Where the user stands today.
#[derive(uniffi::Record)]
pub struct Progress {
    /// The start of today's focus day.
    pub today_ms: i64,
    pub today_seconds: f64,
    pub today_sessions: u32,
    /// The goal in force today.
    pub goal: Goal,
    pub today_met: bool,
    /// Days in a row that met their goal. Today counts once it has; until then it breaks nothing.
    pub streak_current: u32,
    pub streak_longest: u32,
    /// Missed days the streak can still survive.
    pub freezes_available: u32,
    /// Today and the six days before it.
    pub last_seven_days_seconds: f64,
    pub achievements: AchievementProgress,
}

/// One day of the heatmap.
#[derive(Debug, uniffi::Record)]
pub struct DayCell {
    /// The start of the focus day.
    pub day_ms: i64,
    pub seconds: f64,
    pub sessions: u32,
    /// 0 is nothing, 1 to 3 partway to the goal, and 4 the goal met.
    pub level: u8,
    /// Whether the day's total meets the goal of that day.
    pub met: bool,
    /// Whether the streak used a freeze to survive the day.
    pub frozen: bool,
}

/// Where the user stands today, and the days up to it.
#[derive(uniffi::Record)]
pub struct ProgressWithDays {
    pub progress: Progress,
    /// The last one is today.
    pub days: Vec<DayCell>,
}

/// Focus in one week.
#[derive(Debug, uniffi::Record)]
pub struct WeekTotal {
    /// The start of its first day.
    pub week_start_ms: i64,
    pub seconds: f64,
    pub sessions: u32,
}

/// Done tasks added up: what was estimated, and what it took.
#[derive(Debug, uniffi::Record)]
pub struct EstimateSummary {
    pub tasks: u32,
    /// In sessions, as is `actual`.
    pub estimated: i64,
    pub actual: i64,
    /// Tasks that took fewer sessions than estimated, as many, and more.
    pub under: u32,
    pub on_target: u32,
    pub over: u32,
    /// Actual sessions for each estimated one. `None` without tasks.
    pub ratio: Option<f64>,
}

#[derive(Debug, uniffi::Record)]
pub struct TopicEstimate {
    pub topic_id: String,
    pub summary: EstimateSummary,
}

/// A task that took more or fewer sessions than estimated.
#[derive(Debug, uniffi::Record)]
pub struct EstimateMiss {
    pub task_id: String,
    pub title: String,
    /// The topic the task shows in.
    pub topic_id: String,
    pub estimated: i64,
    pub actual: i64,
    /// When the task was created, if the time it was done is not known.
    pub completed_at_ms: i64,
}

#[derive(Debug, uniffi::Record)]
pub struct EstimateReport {
    pub summary: EstimateSummary,
    /// The topics with the most tasks first, then by name.
    pub by_topic: Vec<TopicEstimate>,
    /// The tasks furthest off first, in sessions, then the last done.
    pub biggest_misses: Vec<EstimateMiss>,
}

impl From<core::Progress> for Progress {
    fn from(progress: core::Progress) -> Self {
        Self {
            today_ms: progress.today_ms,
            today_seconds: progress.today_seconds,
            today_sessions: progress.today_sessions,
            goal: progress.goal.into(),
            today_met: progress.today_met,
            streak_current: progress.streak_current,
            streak_longest: progress.streak_longest,
            freezes_available: progress.freezes_available,
            last_seven_days_seconds: progress.last_seven_days_seconds,
            achievements: progress.achievements.into(),
        }
    }
}

impl From<core::DayCell> for DayCell {
    fn from(cell: core::DayCell) -> Self {
        Self {
            day_ms: cell.day_ms,
            seconds: cell.seconds,
            sessions: cell.sessions,
            level: cell.level,
            met: cell.met,
            frozen: cell.frozen,
        }
    }
}

impl From<core::WeekTotal> for WeekTotal {
    fn from(week: core::WeekTotal) -> Self {
        Self {
            week_start_ms: week.week_start_ms,
            seconds: week.seconds,
            sessions: week.sessions,
        }
    }
}

impl From<core::EstimateSummary> for EstimateSummary {
    fn from(summary: core::EstimateSummary) -> Self {
        Self {
            tasks: summary.tasks,
            estimated: summary.estimated,
            actual: summary.actual,
            under: summary.under,
            on_target: summary.on_target,
            over: summary.over,
            ratio: summary.ratio,
        }
    }
}

impl From<core::TopicEstimate> for TopicEstimate {
    fn from(estimate: core::TopicEstimate) -> Self {
        Self {
            topic_id: estimate.topic_id,
            summary: estimate.summary.into(),
        }
    }
}

impl From<core::EstimateMiss> for EstimateMiss {
    fn from(miss: core::EstimateMiss) -> Self {
        Self {
            task_id: miss.task_id,
            title: miss.title,
            topic_id: miss.topic_id,
            estimated: miss.estimated,
            actual: miss.actual,
            completed_at_ms: miss.completed_at_ms,
        }
    }
}

impl From<core::EstimateReport> for EstimateReport {
    fn from(report: core::EstimateReport) -> Self {
        Self {
            summary: report.summary.into(),
            by_topic: report.by_topic.into_iter().map(Into::into).collect(),
            biggest_misses: report.biggest_misses.into_iter().map(Into::into).collect(),
        }
    }
}

/// Every so many days that meet their goal, a streak earns one freeze.
#[uniffi::export]
pub fn freeze_every() -> u32 {
    core::FREEZE_EVERY
}

/// The most freezes a streak can hold.
#[uniffi::export]
pub fn max_freezes() -> u32 {
    core::MAX_FREEZES
}

/// The first of `progress`, `heatmap` and `weekly_totals` after a change of the time zone or of the
/// hour days start at counts every day anew, which takes some 20 ms for ten years of sessions.
#[uniffi::export]
impl Core {
    /// Changes with `Sessions`, `Goals` and `Settings`, and with the day.
    pub fn progress(&self, now_ms: i64) -> Result<Progress, CoreError> {
        Ok(self.inner.progress(now_ms)?.into())
    }

    /// Every day from the one `from_day_ms` is in to the one `to_day_ms` is in, both included.
    /// `Invalid` for more than 400 days, or if they are the wrong way round.
    pub fn heatmap(
        &self,
        from_day_ms: i64,
        to_day_ms: i64,
        now_ms: i64,
    ) -> Result<Vec<DayCell>, CoreError> {
        let cells = self.inner.heatmap(from_day_ms, to_day_ms, now_ms)?;
        Ok(cells.into_iter().map(Into::into).collect())
    }

    /// `progress` and the `heatmap` of the last `days` days up to today, as of one moment. `Invalid` for
    /// more than 400 days; none counts as one.
    pub fn progress_with_days(
        &self,
        days: u32,
        now_ms: i64,
    ) -> Result<ProgressWithDays, CoreError> {
        let (progress, days) = self.inner.progress_with_days(days, now_ms)?;
        Ok(ProgressWithDays {
            progress: progress.into(),
            days: days.into_iter().map(Into::into).collect(),
        })
    }

    /// Focus in each of the last `weeks` weeks, at most 520, the oldest first and this one last.
    /// Changes with `Sessions` and `Settings`, and with the day.
    pub fn weekly_totals(&self, weeks: u32, now_ms: i64) -> Result<Vec<WeekTotal>, CoreError> {
        let totals = self.inner.weekly_totals(weeks, now_ms)?;
        Ok(totals.into_iter().map(Into::into).collect())
    }

    /// How the estimates of done tasks held up, for those done at `since_ms` or later, or for all.
    /// Tasks with no estimate or no completed focus session are left out. Changes with `Tasks`,
    /// `Sessions` and `Topics`.
    pub fn estimate_report(
        &self,
        since_ms: Option<i64>,
        miss_limit: u32,
    ) -> Result<EstimateReport, CoreError> {
        Ok(self.inner.estimate_report(since_ms, miss_limit)?.into())
    }
}
