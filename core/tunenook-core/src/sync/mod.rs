//! Sync between a user's Macs: each one writes what it has as a snapshot file into a shared folder.
//! Macs on the version before the core read and write the same files.

mod apply;
pub(crate) mod capture;
mod date;
pub mod first_sync;
mod json;
mod merge;
pub(crate) mod pass;
pub(crate) mod rows;
pub(crate) mod snapshot;
#[cfg(test)]
pub(crate) mod testing;

pub use merge::{ResolvedState, merge, resolve};
pub use pass::{NewerFile, RemoteDevice, SyncEffect, SyncPassInput, SyncPassOutcome};
pub use snapshot::{
    DeviceSnapshot, SnapshotHeader, SyncGoal, SyncMeta, SyncSession, SyncSetting, SyncTask,
    SyncTopic, SyncValue,
};
