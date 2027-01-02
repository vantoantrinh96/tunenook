import AppKit
import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class RadioPlayer {
    enum State: Equatable {
        case stopped
        case buffering
        case playing
        case failed(String)
    }

    let stations: [RadioStation]
    private(set) var state: State = .stopped
    /// The station on air, which a music rule may set apart from the picked one.
    private(set) var playingStationID: String?
    /// Set by the timer rules: 0–1, eased toward its target so changes don't jolt. What sounds is
    /// this times `userVolume`.
    private(set) var volume: Float = 1
    /// The user's own volume, 0–1.
    @ObservationIgnored var userVolume: Float = 1 {
        didSet { player.volume = volume * userVolume }
    }
    /// What the player is set to.
    var outputVolume: Float { player.volume }
    var selectedStationID: String {
        didSet {
            guard oldValue != selectedStationID, !isGoingBack else { return }
            guard onSelect(selectedStationID) else {
                isGoingBack = true
                selectedStationID = oldValue
                isGoingBack = false
                return
            }
            if state != .stopped { play() }
        }
    }

    /// Called with each station picked after the start, to save it, and returns whether it was: if not, the
    /// radio goes back to the one before. Never with the first station that stands in while none is picked.
    @ObservationIgnored private let onSelect: (String) -> Bool
    @ObservationIgnored private var isGoingBack = false
    /// Called when the radio is about to come on from off. Not for fades or station switches while on.
    @ObservationIgnored var onWillPlay: (() -> Void)?
    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var itemObservation: NSKeyValueObservation?
    @ObservationIgnored private var fadeTask: Task<Void, Never>?
    @ObservationIgnored private var wakeObservers: [NSObjectProtocol] = []

    /// - Parameter selectedID: the station picked before, or nil if none was. Then, and if there is no such
    ///   station any more, it is the first one.
    init(
        stations: [RadioStation] = RadioStation.bundled(),
        selectedID: String? = nil,
        onSelect: @escaping (String) -> Bool = { _ in true }
    ) {
        self.stations = stations
        self.onSelect = onSelect
        self.selectedStationID = stations.first { $0.id == selectedID }?.id ?? stations.first?.id ?? ""
        player.automaticallyWaitsToMinimizeStalling = true
        statusObservation = player.observe(\.timeControlStatus, options: [.new]) { @Sendable [weak self] _, _ in
            Task { @MainActor in self?.syncWithPlayer() }
        }
        // The player can stop while the Mac sleeps or the screen is locked; check again on the way back.
        let center = NSWorkspace.shared.notificationCenter
        wakeObservers = [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification].map {
            center.addObserver(forName: $0, object: nil, queue: .main) { @Sendable [weak self] _ in
                Task { @MainActor in self?.syncWithPlayer() }
            }
        }
    }

    var selectedStation: RadioStation? {
        stations.first { $0.id == selectedStationID }
    }

    /// The station on air, or the picked one when nothing plays.
    var currentStation: RadioStation? {
        stations.first { $0.id == (playingStationID ?? selectedStationID) }
    }

    var isOn: Bool {
        state == .playing || state == .buffering
    }

    func toggle() {
        isOn ? stop() : play()
    }

    func play() {
        play(stationID: selectedStationID, volume: 1)
    }

    /// Plays a station, fading to `volume`. A station already on air keeps playing.
    func play(stationID: String, volume: Float) {
        guard let station = stations.first(where: { $0.id == stationID }) else { return }
        if isOn, playingStationID == station.id {
            if volume != self.volume { DiagnosticLog.write(.radio, "fade \(station.id) to volume \(volume)") }
            fade(to: volume)
            return
        }
        DiagnosticLog.write(.radio, "play \(station.id) at volume \(volume) (was \(state))")
        if !isOn { onWillPlay?() }
        fadeTask?.cancel()
        self.volume = volume
        player.volume = volume * userVolume
        playingStationID = station.id
        let item = AVPlayerItem(url: station.url)
        itemObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let message = item.error?.localizedDescription ?? "Stream unavailable"
            DiagnosticLog.write(.radio, "stream failed: \(message)")
            Task { @MainActor in self?.state = .failed(message) }
        }
        player.replaceCurrentItem(with: item)
        state = .buffering
        player.play()
    }

    /// Selects a station and plays it, even when it was already selected.
    func pick(_ id: String) {
        // Already on air: playing it again would undo a quieter break.
        if isOn, playingStationID == id, selectedStationID == id { return }
        selectedStationID = id
        // Not if it could not be saved.
        if selectedStationID == id { play() }
    }

    /// Picks the next or previous station, wrapping around. Keeps playing if the radio is on.
    func selectStation(offset: Int) {
        guard !stations.isEmpty else { return }
        let index = stations.firstIndex { $0.id == selectedStationID } ?? 0
        let next = (index + offset % stations.count + stations.count) % stations.count
        selectedStationID = stations[next].id
    }

    func stop() {
        if state != .stopped { DiagnosticLog.write(.radio, "stop (was \(state))") }
        fadeTask?.cancel()
        playingStationID = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        itemObservation = nil
        state = .stopped
    }

    private func fade(to target: Float) {
        fadeTask?.cancel()
        let start = volume
        guard start != target else { return }
        fadeTask = Task { [weak self] in
            let steps = 20
            for step in 1...steps {
                try? await Task.sleep(for: .milliseconds(40))
                guard !Task.isCancelled, let self else { return }
                let value = start + (target - start) * Float(step) / Float(steps)
                self.volume = value
                self.player.volume = value * self.userVolume
            }
        }
    }

    /// Mirrors the player into `state`. Reads the player's current status rather than the one
    /// a KVO change carried, so a stale change queued before a stop or play can't undo it.
    func syncWithPlayer() {
        guard state != .stopped else { return }
        if case .failed = state { return }
        if player.currentItem?.status == .failed {
            state = .failed(player.currentItem?.error?.localizedDescription ?? "Stream unavailable")
            return
        }
        switch player.timeControlStatus {
        case .playing: state = .playing
        case .waitingToPlayAtSpecifiedRate: state = .buffering
        // Nothing in the app pauses without stopping, so the system did it (sleep, lock, lost stream).
        case .paused:
            DiagnosticLog.write(.radio, "the system paused the player: stopping")
            stop()
        @unknown default: break
        }
    }
}
