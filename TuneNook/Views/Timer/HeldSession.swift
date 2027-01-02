import SwiftUI

extension TimerFailure {
    var title: String {
        switch step {
        case .phaseEnd: "This session is over but not saved yet"
        case .stop, .skip: "The timer stopped, but the session isn't saved yet"
        case .command: "Couldn't change the timer"
        }
    }

    var message: String {
        let reason = error.localizedDescription
        return holdsSession ? "\(reason) TuneNook keeps trying. Leave it open until then." : reason
    }
}

/// Says what the timer could not do, where the user looks at it.
struct TimerFailureNotice: View {
    let failure: TimerFailure

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(failure.title).fontWeight(.semibold)
                Text(failure.message).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// Asks whether to go on trying to save the session held or to lose it. Goes away if it gets saved.
    func discardConfirmation(_ isAsking: Binding<Bool>, engine: TimerEngine) -> some View {
        alert(
            "This session couldn't be saved",
            isPresented: Binding(
                get: { isAsking.wrappedValue && engine.isHoldingSession }, set: { isAsking.wrappedValue = $0 })
        ) {
            Button("Keep Trying", role: .cancel) {}
            Button("Discard Session", role: .destructive, action: engine.discardSession)
        } message: {
            Text("""
            \(engine.failure?.error.localizedDescription ?? "") TuneNook can keep trying to save it. If you \
            discard it, it is lost for good, and the timer is free again.
            """)
        }
        // So that the question doesn't come back by itself with the next session.
        .onChange(of: engine.isHoldingSession) { _, isHolding in
            if !isHolding { isAsking.wrappedValue = false }
        }
    }
}
