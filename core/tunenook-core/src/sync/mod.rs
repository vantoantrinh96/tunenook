//! Sync between a user's Macs: each one writes what it has as a snapshot file into a shared folder.
//! Macs on the version before the core read and write the same files.

mod date;
pub mod first_sync;
mod json;
mod merge;
mod snapshot;
#[cfg(test)]
mod testing;

pub use merge::{ResolvedState, merge, resolve};
pub use snapshot::{
    DeviceSnapshot, SnapshotHeader, SyncGoal, SyncMeta, SyncSession, SyncSetting, SyncTask,
    SyncTopic, SyncValue,
};
