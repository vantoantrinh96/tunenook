import SwiftUI

/// Turns every source off and takes TuneNook out of macOS's Now Playing. Unlike pausing, nothing
/// is left to resume.
struct StopMusicAction {
    var perform: @MainActor () -> Void = {}

    @MainActor func callAsFunction() { perform() }
}

private struct StopMusicKey: EnvironmentKey {
    static let defaultValue = StopMusicAction()
}

extension EnvironmentValues {
    var stopMusic: StopMusicAction {
        get { self[StopMusicKey.self] }
        set { self[StopMusicKey.self] = newValue }
    }
}
