//! The music rules across the bridge: mirrors of the core's types, converted both ways.

use tunenook_core::music;

#[derive(Clone, Copy, uniffi::Enum)]
pub enum BreakAction {
    KeepPlaying,
    LowerVolume,
    Stop,
    SwitchStation,
}

#[derive(Clone, Copy, uniffi::Enum)]
pub enum MusicMoment {
    Focus,
    BreakTime,
    FocusReady,
    Paused,
    Stopped,
}

#[derive(Debug, PartialEq, uniffi::Enum)]
pub enum RadioCommand {
    LeaveAlone,
    Play { station_id: String, volume: f32 },
    Suspend,
    Stop,
}

#[derive(Debug, PartialEq, uniffi::Enum)]
pub enum YouTubeCommand {
    LeaveAlone,
    Pause,
    Suspend,
    Resume { volume: f32 },
    SetVolume { volume: f32 },
}

impl From<BreakAction> for music::BreakAction {
    fn from(action: BreakAction) -> Self {
        match action {
            BreakAction::KeepPlaying => Self::KeepPlaying,
            BreakAction::LowerVolume => Self::LowerVolume,
            BreakAction::Stop => Self::Stop,
            BreakAction::SwitchStation => Self::SwitchStation,
        }
    }
}

impl From<music::BreakAction> for BreakAction {
    fn from(action: music::BreakAction) -> Self {
        match action {
            music::BreakAction::KeepPlaying => Self::KeepPlaying,
            music::BreakAction::LowerVolume => Self::LowerVolume,
            music::BreakAction::Stop => Self::Stop,
            music::BreakAction::SwitchStation => Self::SwitchStation,
        }
    }
}

impl From<MusicMoment> for music::MusicMoment {
    fn from(moment: MusicMoment) -> Self {
        match moment {
            MusicMoment::Focus => Self::Focus,
            MusicMoment::BreakTime => Self::BreakTime,
            MusicMoment::FocusReady => Self::FocusReady,
            MusicMoment::Paused => Self::Paused,
            MusicMoment::Stopped => Self::Stopped,
        }
    }
}

impl From<music::RadioCommand> for RadioCommand {
    fn from(command: music::RadioCommand) -> Self {
        match command {
            music::RadioCommand::LeaveAlone => Self::LeaveAlone,
            music::RadioCommand::Play { station_id, volume } => Self::Play { station_id, volume },
            music::RadioCommand::Suspend => Self::Suspend,
            music::RadioCommand::Stop => Self::Stop,
        }
    }
}

impl From<music::YouTubeCommand> for YouTubeCommand {
    fn from(command: music::YouTubeCommand) -> Self {
        match command {
            music::YouTubeCommand::LeaveAlone => Self::LeaveAlone,
            music::YouTubeCommand::Pause => Self::Pause,
            music::YouTubeCommand::Suspend => Self::Suspend,
            music::YouTubeCommand::Resume { volume } => Self::Resume { volume },
            music::YouTubeCommand::SetVolume { volume } => Self::SetVolume { volume },
        }
    }
}

/// The volume of a break that lowers the music.
#[uniffi::export]
pub fn break_volume() -> f32 {
    music::BREAK_VOLUME
}

/// What the radio should do at `moment`.
#[uniffi::export]
pub fn radio_command(
    moment: MusicMoment,
    playing: bool,
    suspended: bool,
    break_action: BreakAction,
    break_station_id: Option<String>,
    focus_station_id: String,
) -> RadioCommand {
    music::radio_command(
        moment.into(),
        playing,
        suspended,
        break_action.into(),
        break_station_id.as_deref(),
        &focus_station_id,
    )
    .into()
}

/// What YouTube Music should do at `moment`.
#[uniffi::export]
pub fn youtube_command(
    moment: MusicMoment,
    playing: bool,
    suspended: bool,
    break_action: BreakAction,
) -> YouTubeCommand {
    music::youtube_command(moment.into(), playing, suspended, break_action.into()).into()
}
