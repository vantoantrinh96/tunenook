//! The synchronous UniFFI surface of `tunenook-core`.

#![cfg_attr(
    test,
    allow(
        clippy::unwrap_used,
        clippy::expect_used,
        clippy::panic,
        clippy::indexing_slicing
    )
)]

mod core;
mod import;
mod music;
mod rewards;
mod stats;
mod store;
mod sync;
mod timer;

uniffi::setup_scaffolding!();

/// The version of the core that is linked into the app.
#[uniffi::export]
pub fn core_version() -> String {
    tunenook_core::version().to_owned()
}

/// Does nothing; measures the cost of a call across the bridge.
#[uniffi::export]
pub fn bridge_probe_noop() {}

/// Returns `value`; measures the cost of passing a string both ways.
#[uniffi::export]
pub fn bridge_probe_echo(value: String) -> String {
    value
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn echo_returns_its_input() {
        assert_eq!(bridge_probe_echo("nốt ♪".into()), "nốt ♪");
    }
}
