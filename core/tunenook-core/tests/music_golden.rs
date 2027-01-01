//! The core's music rules against the table dumped from the Swift rules they replaced.

#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::indexing_slicing
)]

use serde::Deserialize;
use tunenook_core::music::{
    BreakAction, MusicMoment, RadioCommand, YouTubeCommand, radio_command, youtube_command,
};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Row {
    moment: String,
    playing: bool,
    suspended: bool,
    break_action: String,
    #[serde(rename = "breakStationID")]
    break_station_id: Option<String>,
    radio: Command,
    youtube: Command,
}

#[derive(Deserialize)]
struct Command {
    kind: String,
    #[serde(rename = "stationID")]
    station_id: Option<String>,
    volume: Option<f32>,
}

fn moment(name: &str) -> MusicMoment {
    match name {
        "focus" => MusicMoment::Focus,
        "breakTime" => MusicMoment::BreakTime,
        "focusReady" => MusicMoment::FocusReady,
        "paused" => MusicMoment::Paused,
        "stopped" => MusicMoment::Stopped,
        other => panic!("unknown moment {other}"),
    }
}

fn break_action(name: &str) -> BreakAction {
    match name {
        "keepPlaying" => BreakAction::KeepPlaying,
        "lowerVolume" => BreakAction::LowerVolume,
        "stop" => BreakAction::Stop,
        "switchStation" => BreakAction::SwitchStation,
        other => panic!("unknown break action {other}"),
    }
}

fn radio(command: Command) -> RadioCommand {
    match command.kind.as_str() {
        "leaveAlone" => RadioCommand::LeaveAlone,
        "play" => RadioCommand::Play {
            station_id: command.station_id.unwrap(),
            volume: command.volume.unwrap(),
        },
        "suspend" => RadioCommand::Suspend,
        "stop" => RadioCommand::Stop,
        other => panic!("unknown radio command {other}"),
    }
}

fn youtube(command: Command) -> YouTubeCommand {
    match command.kind.as_str() {
        "leaveAlone" => YouTubeCommand::LeaveAlone,
        "pause" => YouTubeCommand::Pause,
        "suspend" => YouTubeCommand::Suspend,
        "resume" => YouTubeCommand::Resume {
            volume: command.volume.unwrap(),
        },
        "setVolume" => YouTubeCommand::SetVolume {
            volume: command.volume.unwrap(),
        },
        other => panic!("unknown YouTube command {other}"),
    }
}

#[test]
fn matches_the_swift_table() {
    let rows: Vec<Row> = serde_json::from_str(include_str!("golden/music_rules.json")).unwrap();
    assert_eq!(rows.len(), 160);
    for (index, row) in rows.into_iter().enumerate() {
        let at = moment(&row.moment);
        let action = break_action(&row.break_action);
        assert_eq!(
            radio_command(
                at,
                row.playing,
                row.suspended,
                action,
                row.break_station_id.as_deref(),
                "f",
            ),
            radio(row.radio),
            "radio, row {index}"
        );
        assert_eq!(
            youtube_command(at, row.playing, row.suspended, action),
            youtube(row.youtube),
            "YouTube, row {index}"
        );
    }
}
