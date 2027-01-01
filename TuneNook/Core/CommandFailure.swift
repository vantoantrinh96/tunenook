import SwiftUI

/// What to tell the user about something they asked for and didn't get.
struct CommandFailure: Equatable {
    let title: String
    let message: String

    init(_ title: String, message: String) {
        self.title = title
        self.message = message
    }

    init(_ title: String, _ error: any Error) {
        self.title = title
        message = error.localizedDescription
    }
}

@MainActor
extension Binding where Value == CommandFailure? {
    /// Runs a command. If it fails this is set, for `failureAlert` to show, and the log has a line.
    /// - Returns: whether it succeeded.
    @discardableResult
    func attempt(_ title: String, _ command: () throws -> Void) -> Bool {
        do {
            try command()
            return true
        } catch {
            DiagnosticLog.write(.system, "\(title): \(error)")
            wrappedValue = CommandFailure(title, error)
            return false
        }
    }
}

extension View {
    func failureAlert(_ failure: Binding<CommandFailure?>) -> some View {
        alert(
            failure.wrappedValue?.title ?? "",
            isPresented: Binding(
                get: { failure.wrappedValue != nil }, set: { if !$0 { failure.wrappedValue = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure.wrappedValue?.message ?? "")
        }
    }
}
