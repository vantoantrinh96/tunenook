//! The sync pass across the bridge.

use tunenook_core::sync;
use tunenook_core::sync::first_sync;

use crate::core::{Core, StoreError};
use crate::store::SettingValue;

#[derive(uniffi::Record)]
pub struct SyncPassInput {
    /// The other Macs' files in the order of their names, which decides between records with the
    /// same stamp. This Mac's own file is left out.
    pub remote_files: Vec<Vec<u8>>,
    /// Whether a Mac's file is known to be there but could not be read yet.
    pub incomplete: bool,
    /// The answer to `AwaitingChoice`: whether to keep this Mac's settings and goals where they
    /// differ. Not applied on a Mac that has synced before.
    pub first_sync_choice: Option<bool>,
    /// Whether a new station can be taken; otherwise a later pass does it.
    pub radio_is_stopped: bool,
    pub device_name: String,
    pub app_version: String,
    pub now_ms: i64,
}

/// Places are those in `remote_files`.
#[derive(Debug, uniffi::Enum)]
pub enum SyncPassOutcome {
    /// This Mac has not synced before and cannot read every file, so it does not know yet what
    /// there is to choose between. Nothing was changed; try again later.
    WaitingForDownload {
        unreadable: Vec<u32>,
        devices: Vec<RemoteDevice>,
        newer: Vec<NewerFile>,
    },
    /// This Mac has not synced before and the user has to choose. Nothing was changed; run the pass
    /// again with the choice.
    AwaitingChoice {
        differences: Vec<Difference>,
        devices: Vec<RemoteDevice>,
        newer: Vec<NewerFile>,
    },
    Done {
        /// This Mac's file, which need not be written if it is there with these bytes.
        file: Vec<u8>,
        /// Files that are not snapshots, or not whole. They were left out.
        unreadable: Vec<u32>,
        effects: Vec<SyncEffect>,
        devices: Vec<RemoteDevice>,
        newer: Vec<NewerFile>,
    },
}

/// Another Mac whose file could be read.
#[derive(Debug, uniffi::Record)]
pub struct RemoteDevice {
    pub device_id: String,
    pub device_name: String,
    pub exported_at_ms: i64,
    /// Not heard of for more than 90 days. Its file was left out.
    pub is_stale: bool,
}

/// A file in a format only a newer version reads. It was left out.
#[derive(Debug, uniffi::Record)]
pub struct NewerFile {
    pub index: u32,
    pub device_name: Option<String>,
}

/// What the host has to do after a pass.
#[derive(Debug, uniffi::Enum)]
pub enum SyncEffect {
    /// Tune the stopped radio to a station chosen on another Mac. The setting is saved already.
    SetRadioStation { id: String },
    /// Tell the user that the task of the timer in progress was deleted on another Mac. The timer
    /// goes on without one.
    RunningTaskDeleted { title: String },
}

/// A setting or goal that is not the same here and on the other Macs, as the records have it.
#[derive(Debug, uniffi::Enum)]
pub enum Difference {
    Setting {
        /// As in a snapshot, such as `timer.focusMinutes`. May be one this version does not know.
        key: String,
        here: SettingValue,
        there: SettingValue,
    },
    Goal {
        /// The start of the focus day both count from.
        day_ms: i64,
        here: DifferingGoal,
        there: DifferingGoal,
    },
}

/// A goal as a record has it, which `Goal` may have no room for: a newer version may have sent
/// another kind.
#[derive(Debug, uniffi::Record)]
pub struct DifferingGoal {
    pub kind: String,
    pub target: i64,
}

impl From<SyncPassInput> for sync::SyncPassInput {
    fn from(input: SyncPassInput) -> Self {
        Self {
            remote_files: input.remote_files,
            incomplete: input.incomplete,
            first_sync_choice: input.first_sync_choice,
            radio_is_stopped: input.radio_is_stopped,
            device_name: input.device_name,
            app_version: input.app_version,
            now_ms: input.now_ms,
        }
    }
}

impl From<sync::SyncPassOutcome> for SyncPassOutcome {
    fn from(outcome: sync::SyncPassOutcome) -> Self {
        match outcome {
            sync::SyncPassOutcome::WaitingForDownload {
                unreadable,
                devices,
                newer,
            } => Self::WaitingForDownload {
                unreadable,
                devices: all(devices),
                newer: all(newer),
            },
            sync::SyncPassOutcome::AwaitingChoice {
                differences,
                devices,
                newer,
            } => Self::AwaitingChoice {
                differences: all(differences),
                devices: all(devices),
                newer: all(newer),
            },
            sync::SyncPassOutcome::Done {
                file,
                unreadable,
                effects,
                devices,
                newer,
            } => Self::Done {
                file,
                unreadable,
                effects: all(effects),
                devices: all(devices),
                newer: all(newer),
            },
        }
    }
}

fn all<T, U: From<T>>(values: Vec<T>) -> Vec<U> {
    values.into_iter().map(Into::into).collect()
}

impl From<sync::RemoteDevice> for RemoteDevice {
    fn from(device: sync::RemoteDevice) -> Self {
        Self {
            device_id: device.device_id,
            device_name: device.device_name,
            exported_at_ms: device.exported_at_ms,
            is_stale: device.is_stale,
        }
    }
}

impl From<sync::NewerFile> for NewerFile {
    fn from(file: sync::NewerFile) -> Self {
        Self {
            index: file.index,
            device_name: file.device_name,
        }
    }
}

impl From<sync::SyncEffect> for SyncEffect {
    fn from(effect: sync::SyncEffect) -> Self {
        match effect {
            sync::SyncEffect::SetRadioStation { id } => Self::SetRadioStation { id },
            sync::SyncEffect::RunningTaskDeleted { title } => Self::RunningTaskDeleted { title },
        }
    }
}

impl From<first_sync::Difference> for Difference {
    fn from(difference: first_sync::Difference) -> Self {
        match difference {
            first_sync::Difference::Setting { key, here, there } => Self::Setting {
                key,
                here: here.into(),
                there: there.into(),
            },
            first_sync::Difference::Goal {
                day_ms,
                here,
                there,
            } => Self::Goal {
                day_ms,
                here: here.into(),
                there: there.into(),
            },
        }
    }
}

impl From<first_sync::Goal> for DifferingGoal {
    fn from(goal: first_sync::Goal) -> Self {
        Self {
            kind: goal.kind,
            target: goal.target,
        }
    }
}

#[uniffi::export]
impl Core {
    /// Merges the other Macs' files with the store and returns this Mac's file. It happens as a
    /// whole or, if it fails, not at all. It may take a few hundred milliseconds, so call it from a
    /// background thread; the listener hears of the changes there.
    ///
    /// What the host has to do:
    ///
    /// - Write the returned file whenever the bytes in the folder are others, not only when the
    ///   pass changed something.
    /// - Not repeat the pass if that write fails: the next one returns the file again.
    /// - Check that the radio is still stopped before it follows `SetRadioStation`, and do nothing
    ///   if it has that station already.
    /// - Never start a pass because of a change the pass itself reported to the listener.
    pub fn sync_pass(&self, input: SyncPassInput) -> Result<SyncPassOutcome, StoreError> {
        Ok(self.inner.sync_pass(input.into())?.into())
    }

    /// Whether this Mac has synced before, and so knows which of its records the others have seen.
    pub fn sync_has_baseline(&self) -> Result<bool, StoreError> {
        Ok(self.inner.sync_has_baseline()?)
    }
}
