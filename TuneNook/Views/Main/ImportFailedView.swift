import SwiftUI

/// Shown instead of the app while the data of the earlier version can't be taken over.
struct ImportFailedView: View {
    let failure: ImportFailure
    var onRetry: () -> Void
    var onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("TuneNook couldn't move your data to its new format", systemImage: "exclamationmark.triangle")
                .font(.headline)
            Text(failure.explanation)
            Text(failure.nextStep)
            Text(failure.oldDataNote)
                .foregroundStyle(.secondary)
            if let url = failure.oldStoreURL {
                Text(url.path(percentEncoded: false))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Text("Details: \(failure.detail)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            HStack {
                Spacer()
                // Return does what may help.
                Button("Quit", action: onQuit)
                    .keyboardShortcut(failure.canPass ? .cancelAction : .defaultAction)
                Button("Retry", action: onRetry)
                    .keyboardShortcut(failure.canPass ? .defaultAction : nil)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 420)
    }
}

#Preview {
    ImportFailedView(
        failure: ImportFailure(ImportProblem.damaged, oldStoreURL: ImportGate.oldStoreURL), onRetry: {}, onQuit: {})
}
