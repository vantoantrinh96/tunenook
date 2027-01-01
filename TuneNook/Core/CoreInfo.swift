import CoreBindings

/// The shared Rust core linked into the app.
enum CoreInfo {
    /// The core's own version, which is separate from the app's.
    static var version: String { coreVersion() }
}
