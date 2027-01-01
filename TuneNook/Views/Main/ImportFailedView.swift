import SwiftUI

/// Shown instead of the app while the data of the earlier version can't be taken over.
struct ImportFailedView: View {
    /// From `ImportGate.Result.failed`.
    let reason: String
    let oldStoreURL: URL
    var onRetry: () -> Void
    var onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("TuneNook couldn't move your data to its new format", systemImage: "exclamationmark.triangle")
                .font(.headline)
            Text(reason)
                .textSelection(.enabled)
            Text("Nothing was changed or lost. Your topics, tasks and history are still in this file:")
                .foregroundStyle(.secondary)
            Text(oldStoreURL.path(percentEncoded: false))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            HStack {
                Spacer()
                Button("Quit", action: onQuit)
                    .keyboardShortcut(.cancelAction)
                Button("Retry", action: onRetry)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 420)
    }
}

#Preview {
    ImportFailedView(
        reason: "The earlier data couldn't be read or saved: the file is damaged.",
        oldStoreURL: ImportGate.oldStoreURL, onRetry: {}, onQuit: {})
}
