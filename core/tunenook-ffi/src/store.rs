//! Topics, tasks, sessions, goals, settings, rewards and the store's timer across the bridge.

use tunenook_core::{core, timer};

use crate::core::{Core, CoreError};
use crate::music::BreakAction;
use crate::rewards::{AchievementProgress, Celebration, CelebrationLevel};
use crate::timer::{SessionKind, SessionRecord, TimerState};

#[derive(Debug, uniffi::Record)]
pub struct TopicRow {
    pub id: String,
    pub name: String,
    pub color_hex: String,
    pub created_at_ms: i64,
    /// Changes with the topic's tasks, so a list of topics follows `Tasks` too.
    pub open_tasks: u32,
    pub done_tasks: u32,
}

/// Where an open task shows in the list.
#[derive(Clone, Copy, Debug, PartialEq, uniffi::Enum)]
pub enum TaskBucket {
    /// Its day has passed, or it has none.
    Overdue,
    Today,
    /// Tomorrow or any later day.
    Tomorrow,
}

#[derive(Debug, uniffi::Record)]
pub struct TaskRow {
    pub id: String,
    pub title: String,
    pub estimated_sessions: i64,
    /// Completed focus sessions spent on the task. Changes with `Sessions`.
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
#[derive(Debug, uniffi::Record)]
pub struct TaskBoard {
    /// The earliest deadline first; those without one last.
    pub overdue: Vec<TaskRow>,
    /// The oldest first, here and in `tomorrow`.
    pub today: Vec<TaskRow>,
    pub tomorrow: Vec<TaskRow>,
    pub done_count: u32,
}

/// The tasks of one topic, or of all, with the topics. All as of one moment.
#[derive(uniffi::Record)]
pub struct TaskList {
    pub board: TaskBoard,
    /// The last done first. `None` if they were not asked for.
    pub done: Option<Vec<TaskRow>>,
    /// Every topic, the oldest first.
    pub topics: Vec<TopicRow>,
}

#[derive(uniffi::Record)]
pub struct NewTask {
    pub title: String,
    pub estimated_sessions: i64,
    pub topic_id: String,
    pub deadline_ms: Option<i64>,
}

/// What to change of a task; `None` leaves a field as it is.
#[derive(Default, uniffi::Record)]
pub struct TaskPatch {
    pub title: Option<String>,
    pub estimated_sessions: Option<i64>,
    pub topic_id: Option<String>,
    /// `Some(None)` removes the deadline.
    pub deadline_ms: Option<Option<i64>>,
    /// As `set_task_done`.
    pub is_done: Option<bool>,
}

/// Which sessions to list; `None` leaves a field open.
#[derive(uniffi::Record)]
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

#[derive(Debug, uniffi::Record)]
pub struct SessionPage {
    pub rows: Vec<SessionRow>,
    /// Whether the filter lets through more sessions after these.
    pub has_more: bool,
}

/// A list of sessions follows `Tasks` and `Topics` too, for the names.
#[derive(Debug, uniffi::Record)]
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

/// What a goal counts.
#[derive(Clone, Copy, Debug, PartialEq, uniffi::Enum)]
pub enum GoalKind {
    /// Minutes of focus.
    Minutes,
    /// Completed focus sessions.
    Sessions,
}

/// What to reach each day.
#[derive(Clone, Copy, Debug, PartialEq, uniffi::Record)]
pub struct Goal {
    pub kind: GoalKind,
    pub target: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, uniffi::Enum)]
pub enum SettingKey {
    FocusMinutes,
    ShortBreakMinutes,
    LongBreakMinutes,
    LongBreakInterval,
    AutoStartBreaks,
    AutoStartFocus,
    PauseOnLock,
    IdleMinutes,
    BreakAction,
    BreakStationId,
    SelectedStationId,
    CelebrationLevel,
    DayStartHour,
    MenuBarIcon,
}

/// A setting's value as a snapshot holds it.
#[derive(Clone, Debug, PartialEq, uniffi::Enum)]
pub enum SettingValue {
    Int {
        value: i64,
    },
    Bool {
        value: bool,
    },
    Text {
        value: String,
    },
    /// No station chosen.
    Null,
}

/// What to set a setting to.
#[derive(uniffi::Record)]
pub struct SettingChange {
    pub key: SettingKey,
    pub value: SettingValue,
}

/// Every setting. A stored value that does not fit its key counts as the default. Numbers from
/// another Mac are taken as they are, even out of the range `set_setting` allows.
#[derive(uniffi::Record)]
pub struct SyncedSettings {
    pub focus_minutes: i64,
    pub short_break_minutes: i64,
    pub long_break_minutes: i64,
    /// Focus sessions per long break.
    pub long_break_interval: i64,
    pub auto_start_breaks: bool,
    pub auto_start_focus: bool,
    pub pause_on_lock: bool,
    /// 0 turns idle detection off.
    pub idle_minutes: i64,
    pub break_action: BreakAction,
    pub break_station_id: Option<String>,
    pub selected_station_id: Option<String>,
    pub celebration_level: CelebrationLevel,
    /// The hour a focus day starts at.
    pub day_start_hour: i64,
    /// The icon as chosen, on this Mac or another. `RewardState.selected_id` is the one to show.
    pub menu_bar_icon: String,
}

#[derive(uniffi::Record)]
pub struct RewardState {
    /// In alphabetical order. May hold icons only a newer version knows.
    pub unlocked_ids: Vec<String>,
    /// The chosen icon, or the free one while the choice is not unlocked here. Like the unlocked
    /// ones it may be an icon only a newer version knows.
    pub selected_id: String,
    /// As of the last time the timer was given: these do not change by themselves.
    pub achievements: AchievementProgress,
}

/// What a timer command did, in order, and the state it left.
#[derive(uniffi::Record)]
pub struct TimerOutcome {
    pub state: TimerState,
    pub events: Vec<TimerEvent>,
}

/// `TimerEvent`, with what the store made of a session that ended.
#[derive(uniffi::Enum)]
pub enum TimerEvent {
    /// A phase started or resumed running.
    RunningScheduled { kind: SessionKind, ends_at_ms: i64 },
    /// A running phase stopped before its end date, by a pause or for good.
    RunningCancelled { paused: bool },
    /// A phase ended, completed or not, and its session is saved.
    SessionEnded {
        record: SessionRecord,
        /// For a completed focus session.
        follow_up: Option<FollowUp>,
    },
}

/// What a completed focus session led to.
#[derive(uniffi::Record)]
pub struct FollowUp {
    /// The current streak, if this session met the day's goal.
    pub goal_reached_streak: Option<u32>,
    /// The most important first.
    pub celebrations: Vec<Celebration>,
    /// The icons it unlocked, in catalogue order.
    pub unlocked_ids: Vec<String>,
}

impl From<core::TopicRow> for TopicRow {
    fn from(row: core::TopicRow) -> Self {
        Self {
            id: row.id,
            name: row.name,
            color_hex: row.color_hex,
            created_at_ms: row.created_at_ms,
            open_tasks: row.open_tasks,
            done_tasks: row.done_tasks,
        }
    }
}

impl From<core::TaskBucket> for TaskBucket {
    fn from(bucket: core::TaskBucket) -> Self {
        match bucket {
            core::TaskBucket::Overdue => Self::Overdue,
            core::TaskBucket::Today => Self::Today,
            core::TaskBucket::Tomorrow => Self::Tomorrow,
        }
    }
}

impl From<core::TaskRow> for TaskRow {
    fn from(row: core::TaskRow) -> Self {
        Self {
            id: row.id,
            title: row.title,
            estimated_sessions: row.estimated_sessions,
            actual_sessions: row.actual_sessions,
            is_done: row.is_done,
            created_at_ms: row.created_at_ms,
            completed_at_ms: row.completed_at_ms,
            deadline_ms: row.deadline_ms,
            topic_id: row.topic_id,
            bucket: row.bucket.map(Into::into),
            locked: row.locked,
        }
    }
}

impl From<core::TaskBoard> for TaskBoard {
    fn from(board: core::TaskBoard) -> Self {
        let rows = |rows: Vec<core::TaskRow>| rows.into_iter().map(Into::into).collect();
        Self {
            overdue: rows(board.overdue),
            today: rows(board.today),
            tomorrow: rows(board.tomorrow),
            done_count: board.done_count,
        }
    }
}

impl From<NewTask> for core::NewTask {
    fn from(task: NewTask) -> Self {
        Self {
            title: task.title,
            estimated_sessions: task.estimated_sessions,
            topic_id: task.topic_id,
            deadline_ms: task.deadline_ms,
        }
    }
}

impl From<TaskPatch> for core::TaskPatch {
    fn from(patch: TaskPatch) -> Self {
        Self {
            title: patch.title,
            estimated_sessions: patch.estimated_sessions,
            topic_id: patch.topic_id,
            deadline_ms: patch.deadline_ms,
            is_done: patch.is_done,
        }
    }
}

impl From<SessionKind> for timer::SessionKind {
    fn from(kind: SessionKind) -> Self {
        match kind {
            SessionKind::Focus => Self::Focus,
            SessionKind::ShortBreak => Self::ShortBreak,
            SessionKind::LongBreak => Self::LongBreak,
        }
    }
}

impl From<SessionFilter> for core::SessionFilter {
    fn from(filter: SessionFilter) -> Self {
        Self {
            from_ms: filter.from_ms,
            to_ms: filter.to_ms,
            kind: filter.kind.map(Into::into),
            task_id: filter.task_id,
            topic_id: filter.topic_id,
            completed: filter.completed,
        }
    }
}

impl From<core::SessionPage> for SessionPage {
    fn from(page: core::SessionPage) -> Self {
        Self {
            rows: page.rows.into_iter().map(Into::into).collect(),
            has_more: page.has_more,
        }
    }
}

impl From<core::SessionRow> for SessionRow {
    fn from(row: core::SessionRow) -> Self {
        Self {
            id: row.id,
            kind: row.kind.into(),
            started_at_ms: row.started_at_ms,
            ended_at_ms: row.ended_at_ms,
            active_seconds: row.active_seconds,
            completed: row.completed,
            task_id: row.task_id,
            task_title: row.task_title,
            topic_id: row.topic_id,
            topic_name: row.topic_name,
        }
    }
}

impl From<GoalKind> for core::GoalKind {
    fn from(kind: GoalKind) -> Self {
        match kind {
            GoalKind::Minutes => Self::Minutes,
            GoalKind::Sessions => Self::Sessions,
        }
    }
}

impl From<core::GoalKind> for GoalKind {
    fn from(kind: core::GoalKind) -> Self {
        match kind {
            core::GoalKind::Minutes => Self::Minutes,
            core::GoalKind::Sessions => Self::Sessions,
        }
    }
}

impl From<Goal> for core::Goal {
    fn from(goal: Goal) -> Self {
        core::Goal {
            kind: goal.kind.into(),
            target: goal.target,
        }
    }
}

impl From<core::Goal> for Goal {
    fn from(goal: core::Goal) -> Self {
        Self {
            kind: goal.kind.into(),
            target: goal.target,
        }
    }
}

impl From<SettingKey> for core::SettingKey {
    fn from(key: SettingKey) -> Self {
        match key {
            SettingKey::FocusMinutes => Self::FocusMinutes,
            SettingKey::ShortBreakMinutes => Self::ShortBreakMinutes,
            SettingKey::LongBreakMinutes => Self::LongBreakMinutes,
            SettingKey::LongBreakInterval => Self::LongBreakInterval,
            SettingKey::AutoStartBreaks => Self::AutoStartBreaks,
            SettingKey::AutoStartFocus => Self::AutoStartFocus,
            SettingKey::PauseOnLock => Self::PauseOnLock,
            SettingKey::IdleMinutes => Self::IdleMinutes,
            SettingKey::BreakAction => Self::BreakAction,
            SettingKey::BreakStationId => Self::BreakStationId,
            SettingKey::SelectedStationId => Self::SelectedStationId,
            SettingKey::CelebrationLevel => Self::CelebrationLevel,
            SettingKey::DayStartHour => Self::DayStartHour,
            SettingKey::MenuBarIcon => Self::MenuBarIcon,
        }
    }
}

impl From<SettingValue> for core::SettingValue {
    fn from(value: SettingValue) -> Self {
        match value {
            SettingValue::Int { value } => Self::Int(value),
            SettingValue::Bool { value } => Self::Bool(value),
            SettingValue::Text { value } => Self::Text(value),
            SettingValue::Null => Self::Null,
        }
    }
}

impl From<core::SettingValue> for SettingValue {
    fn from(value: core::SettingValue) -> Self {
        match value {
            core::SettingValue::Int(value) => Self::Int { value },
            core::SettingValue::Bool(value) => Self::Bool { value },
            core::SettingValue::Text(value) => Self::Text { value },
            core::SettingValue::Null => Self::Null,
        }
    }
}

/// What `set_settings` leaves.
#[derive(uniffi::Record)]
pub struct SettingsAndGoal {
    pub settings: SyncedSettings,
    pub goal: Goal,
}

impl From<core::SyncedSettings> for SyncedSettings {
    fn from(settings: core::SyncedSettings) -> Self {
        Self {
            focus_minutes: settings.focus_minutes,
            short_break_minutes: settings.short_break_minutes,
            long_break_minutes: settings.long_break_minutes,
            long_break_interval: settings.long_break_interval,
            auto_start_breaks: settings.auto_start_breaks,
            auto_start_focus: settings.auto_start_focus,
            pause_on_lock: settings.pause_on_lock,
            idle_minutes: settings.idle_minutes,
            break_action: settings.break_action.into(),
            break_station_id: settings.break_station_id,
            selected_station_id: settings.selected_station_id,
            celebration_level: settings.celebration_level.into(),
            day_start_hour: settings.day_start_hour,
            menu_bar_icon: settings.menu_bar_icon,
        }
    }
}

impl From<core::RewardState> for RewardState {
    fn from(state: core::RewardState) -> Self {
        Self {
            unlocked_ids: state.unlocked_ids,
            selected_id: state.selected_id,
            achievements: state.achievements.into(),
        }
    }
}

impl From<core::TimerOutcome> for TimerOutcome {
    fn from(outcome: core::TimerOutcome) -> Self {
        Self {
            state: outcome.state.into(),
            events: outcome.events.into_iter().map(Into::into).collect(),
        }
    }
}

impl From<core::TimerEvent> for TimerEvent {
    fn from(event: core::TimerEvent) -> Self {
        match event {
            core::TimerEvent::RunningScheduled { kind, ends_at_ms } => Self::RunningScheduled {
                kind: kind.into(),
                ends_at_ms,
            },
            core::TimerEvent::RunningCancelled { paused } => Self::RunningCancelled { paused },
            core::TimerEvent::SessionEnded { record, follow_up } => Self::SessionEnded {
                record: record.into(),
                follow_up: follow_up.map(Into::into),
            },
        }
    }
}

impl From<core::FollowUp> for FollowUp {
    fn from(follow_up: core::FollowUp) -> Self {
        Self {
            goal_reached_streak: follow_up.goal_reached_streak,
            celebrations: follow_up.celebrations.into_iter().map(Into::into).collect(),
            unlocked_ids: follow_up.unlocked_ids,
        }
    }
}

/// Each command that takes an ID fails with `NotFound` if the views show nothing with it, and with
/// `Invalid` if it is not a UUID.
#[uniffi::export]
impl Core {
    /// Every topic, the oldest first.
    pub fn topics(&self) -> Result<Vec<TopicRow>, CoreError> {
        Ok(self.inner.topics()?.into_iter().map(Into::into).collect())
    }

    pub fn add_topic(
        &self,
        name: String,
        color_hex: String,
        now_ms: i64,
    ) -> Result<TopicRow, CoreError> {
        Ok(self.inner.add_topic(&name, &color_hex, now_ms)?.into())
    }

    /// Changes what is given and leaves the rest.
    pub fn update_topic(
        &self,
        id: String,
        name: Option<String>,
        color_hex: Option<String>,
        now_ms: i64,
    ) -> Result<TopicRow, CoreError> {
        let topic =
            (self.inner).update_topic(&id, name.as_deref(), color_hex.as_deref(), now_ms)?;
        Ok(topic.into())
    }

    /// Deletes the topic and its tasks. Their sessions stay, without a task. `TaskInUse` while a
    /// focus session on one of them is in progress; otherwise the timer lets go of it.
    pub fn delete_topic(&self, id: String, now_ms: i64) -> Result<(), CoreError> {
        Ok(self.inner.delete_topic(&id, now_ms)?)
    }

    /// Moves the source's tasks, with their sessions, to the target and deletes the source.
    /// `Invalid` if the two are the same topic.
    pub fn merge_topic(
        &self,
        source_id: String,
        target_id: String,
        now_ms: i64,
    ) -> Result<(), CoreError> {
        Ok(self.inner.merge_topic(&source_id, &target_id, now_ms)?)
    }

    /// The tasks of one topic, or of all. An unknown topic has none.
    pub fn task_board(
        &self,
        topic_id: Option<String>,
        now_ms: i64,
    ) -> Result<TaskBoard, CoreError> {
        Ok(self.inner.task_board(topic_id.as_deref(), now_ms)?.into())
    }

    /// `task_board`, all of `done_tasks` if `with_done`, and `topics`, as of one moment.
    pub fn task_list(
        &self,
        topic_id: Option<String>,
        with_done: bool,
        now_ms: i64,
    ) -> Result<TaskList, CoreError> {
        let list = (self.inner).task_list(topic_id.as_deref(), with_done, now_ms)?;
        Ok(TaskList {
            board: list.board.into(),
            done: (list.done).map(|tasks| tasks.into_iter().map(Into::into).collect()),
            topics: list.topics.into_iter().map(Into::into).collect(),
        })
    }

    /// The done tasks of one topic, or of all, the last done first. An unknown topic has none.
    pub fn done_tasks(
        &self,
        topic_id: Option<String>,
        offset: u32,
        limit: u32,
        now_ms: i64,
    ) -> Result<Vec<TaskRow>, CoreError> {
        let rows = (self.inner).done_tasks(topic_id.as_deref(), offset, limit, now_ms)?;
        Ok(rows.into_iter().map(Into::into).collect())
    }

    /// `None` if the views show no task with this ID.
    pub fn task(&self, id: String, now_ms: i64) -> Result<Option<TaskRow>, CoreError> {
        Ok(self.inner.task(&id, now_ms)?.map(Into::into))
    }

    pub fn add_task(&self, task: NewTask, now_ms: i64) -> Result<TaskRow, CoreError> {
        Ok(self.inner.add_task(task.into(), now_ms)?.into())
    }

    pub fn update_task(
        &self,
        id: String,
        patch: TaskPatch,
        now_ms: i64,
    ) -> Result<TaskRow, CoreError> {
        Ok(self.inner.update_task(&id, patch.into(), now_ms)?.into())
    }

    /// Marks the task done at `now_ms`, or open. A task that is so already keeps its time.
    pub fn set_task_done(&self, id: String, done: bool, now_ms: i64) -> Result<TaskRow, CoreError> {
        Ok(self.inner.set_task_done(&id, done, now_ms)?.into())
    }

    /// Deletes the task. Its sessions stay, without a task. `TaskInUse` while a focus session on
    /// it is in progress; otherwise the timer lets go of it.
    pub fn delete_task(&self, id: String, now_ms: i64) -> Result<(), CoreError> {
        Ok(self.inner.delete_task(&id, now_ms)?)
    }

    /// The sessions `filter` lets through, the last started first. A page holds at most 500. An
    /// unknown task or topic has none.
    pub fn sessions_page(
        &self,
        filter: SessionFilter,
        offset: u32,
        limit: u32,
    ) -> Result<SessionPage, CoreError> {
        let page = self.inner.sessions_page(filter.into(), offset, limit)?;
        Ok(page.into())
    }

    /// The goal set last, or the default.
    pub fn current_goal(&self) -> Result<Goal, CoreError> {
        Ok(self.inner.current_goal()?.into())
    }

    /// Sets the goal from today's focus day on. Whether past days met theirs never changes.
    pub fn set_goal(&self, kind: GoalKind, target: u32, now_ms: i64) -> Result<(), CoreError> {
        Ok(self.inner.set_goal(kind.into(), target, now_ms)?)
    }

    pub fn settings(&self) -> Result<SyncedSettings, CoreError> {
        Ok(self.inner.settings()?.into())
    }

    /// `Invalid` if the value has the wrong type or is not one the settings offer. Any text is a
    /// station ID; an icon must be unlocked.
    pub fn set_setting(
        &self,
        key: SettingKey,
        value: SettingValue,
        now_ms: i64,
    ) -> Result<(), CoreError> {
        Ok((self.inner).set_setting(key.into(), value.into(), now_ms)?)
    }

    /// Like `set_setting` for each and then `set_goal`, but as one change: all of it is saved or, if
    /// one is `Invalid`, nothing is. An hour the days start at among them counts for the goal.
    pub fn set_settings(
        &self,
        values: Vec<SettingChange>,
        goal: Option<Goal>,
        now_ms: i64,
    ) -> Result<SettingsAndGoal, CoreError> {
        let values = (values.into_iter())
            .map(|change| (change.key.into(), change.value.into()))
            .collect();
        let (settings, goal) = (self.inner).set_settings(values, goal.map(Into::into), now_ms)?;
        Ok(SettingsAndGoal {
            settings: settings.into(),
            goal: goal.into(),
        })
    }

    /// Changes with `Rewards`, and `achievements` with `Sessions`, `Goals` and `Settings` too.
    pub fn reward_state(&self) -> Result<RewardState, CoreError> {
        Ok(self.inner.reward_state()?.into())
    }

    /// Puts an icon in the menu bar. `Invalid` unless it is unlocked.
    pub fn select_icon(&self, id: String, now_ms: i64) -> Result<(), CoreError> {
        Ok(self.inner.select_icon(&id, now_ms)?)
    }

    /// Unlocks what the sessions and goals so far have earned and returns what was not unlocked
    /// before, in catalogue order. To be called at launch, for icons that are no reason to
    /// celebrate.
    pub fn unlock_earned(&self, now_ms: i64) -> Result<Vec<String>, CoreError> {
        Ok(self.inner.unlock_earned(now_ms)?)
    }
}

/// The timer. A command that fails leaves it as it was. Every command waits for another thread's
/// write; `timer_state` and `timer_is_task_locked` do not.
#[uniffi::export]
impl Core {
    pub fn timer_state(&self) -> TimerState {
        self.inner.timer_state().into()
    }

    /// Whether a focus session on this task is in progress: switching tasks or deleting it means
    /// stopping the session.
    pub fn timer_is_task_locked(&self, task_id: String) -> bool {
        self.inner.timer_is_task_locked(&task_id)
    }

    /// Replaces the task without touching a session in progress.
    pub fn timer_set_current_task(
        &self,
        task_id: Option<String>,
    ) -> Result<TimerOutcome, CoreError> {
        Ok((self.inner)
            .timer_set_current_task(task_id.as_deref())?
            .into())
    }

    /// Starts the current phase if the timer is idle. Passing a task switches the active task,
    /// idle or not.
    pub fn timer_start(
        &self,
        task_id: Option<String>,
        now_ms: i64,
    ) -> Result<TimerOutcome, CoreError> {
        Ok(self.inner.timer_start(task_id.as_deref(), now_ms)?.into())
    }

    /// Picks the task to focus on, stopping a focus session in progress for another task.
    pub fn timer_select_task(
        &self,
        task_id: Option<String>,
        now_ms: i64,
    ) -> Result<TimerOutcome, CoreError> {
        Ok((self.inner)
            .timer_select_task(task_id.as_deref(), now_ms)?
            .into())
    }

    /// Starts a focus session on the task, abandoning any phase in progress.
    pub fn timer_start_focus(
        &self,
        task_id: String,
        now_ms: i64,
    ) -> Result<TimerOutcome, CoreError> {
        Ok(self.inner.timer_start_focus(&task_id, now_ms)?.into())
    }

    /// Pauses the running phase, as of `as_of_ms` if that is earlier than now.
    pub fn timer_pause(
        &self,
        as_of_ms: Option<i64>,
        now_ms: i64,
    ) -> Result<TimerOutcome, CoreError> {
        Ok(self.inner.timer_pause(as_of_ms, now_ms)?.into())
    }

    pub fn timer_resume(&self, now_ms: i64) -> Result<TimerOutcome, CoreError> {
        Ok(self.inner.timer_resume(now_ms)?.into())
    }

    /// Starts, pauses or resumes, whichever comes next.
    pub fn timer_toggle(&self, now_ms: i64) -> Result<TimerOutcome, CoreError> {
        Ok(self.inner.timer_toggle(now_ms)?.into())
    }

    /// Stops the current phase without counting it. A stopped break returns to focus.
    pub fn timer_abandon(&self, now_ms: i64) -> Result<TimerOutcome, CoreError> {
        Ok(self.inner.timer_abandon(now_ms)?.into())
    }

    /// Stops the current phase like `timer_abandon`, but throws its session away instead of saving it.
    /// For when it cannot be saved and the user would rather lose it than wait. Touches no store.
    pub fn timer_discard(&self, now_ms: i64) -> TimerOutcome {
        self.inner.timer_discard(now_ms).into()
    }

    /// Ends a break early and moves on to focus.
    pub fn timer_skip_break(&self, now_ms: i64) -> Result<TimerOutcome, CoreError> {
        Ok(self.inner.timer_skip_break(now_ms)?.into())
    }

    /// Moves the clock on, completing every phase that has ended since. To be called about once a
    /// second. If a session cannot be saved, the next call tries again.
    pub fn timer_tick(&self, now_ms: i64) -> Result<TimerOutcome, CoreError> {
        Ok(self.inner.timer_tick(now_ms)?.into())
    }

    /// Saves the phase that has ended and leaves the timer idle, whatever starts by itself. For when a
    /// tick could not save it.
    pub fn timer_finish_phase(&self, now_ms: i64) -> Result<TimerOutcome, CoreError> {
        Ok(self.inner.timer_finish_phase(now_ms)?.into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::tests::{NOW_MS, open};

    /// The one field whose absence and whose emptiness mean different things.
    #[test]
    fn a_patch_tells_no_change_from_no_deadline() {
        let place = open();
        let core = &place.core;
        let topic = (core.add_topic("Work".into(), "#000000".into(), NOW_MS)).unwrap();
        let task = NewTask {
            title: "Write".into(),
            estimated_sessions: 2,
            topic_id: topic.id,
            deadline_ms: Some(NOW_MS),
        };
        let task = core.add_task(task, NOW_MS).unwrap();

        let patch = TaskPatch {
            is_done: Some(true),
            ..TaskPatch::default()
        };
        let done = (core.update_task(task.id.clone(), patch, NOW_MS)).unwrap();
        assert_eq!((done.is_done, done.deadline_ms), (true, Some(NOW_MS)));

        let patch = TaskPatch {
            deadline_ms: Some(None),
            ..TaskPatch::default()
        };
        let free = core.update_task(task.id, patch, NOW_MS).unwrap();
        assert_eq!((free.is_done, free.deadline_ms), (true, None));
    }

    #[test]
    fn a_finished_session_says_what_it_led_to() {
        let place = open();
        let core = &place.core;
        core.set_goal(GoalKind::Sessions, 1, NOW_MS).unwrap();
        core.timer_start(None, NOW_MS).unwrap();
        let outcome = core.timer_tick(NOW_MS + 25 * 60_000).unwrap();
        let follow_up = outcome.events.into_iter().find_map(|event| match event {
            TimerEvent::SessionEnded { follow_up, .. } => follow_up,
            _ => None,
        });
        assert_eq!(follow_up.unwrap().goal_reached_streak, Some(1));
        assert_eq!(core.progress(NOW_MS).unwrap().today_sessions, 1);
    }
}
