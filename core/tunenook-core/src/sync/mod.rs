//! Sync between a user's Macs: each one writes what it has as a snapshot file into a shared folder.
//! Macs on the version before the core read and write the same files.

mod date;
mod json;
mod snapshot;

pub use snapshot::{
    DeviceSnapshot, SnapshotHeader, SyncGoal, SyncMeta, SyncSession, SyncSetting, SyncTask,
    SyncTopic, SyncValue,
};
