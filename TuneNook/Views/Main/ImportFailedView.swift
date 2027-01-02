import SwiftUI

/// Shown instead of the app while it can't start with the user's data.
struct ImportFailedView: View {
    let failure: ImportFailure
    var canCheckForUpdates = true
    var onCheckForUpdates: () -> Void
    var onRetry: () -> Void
    var onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(failure.title, systemImage: "exclamationmark.triangle")
                .font(.headline)
            Text(failure.explanation)
            Text(failure.nextStep)
            if let url = failure.reportURL {
                Link(url.absoluteString, destination: url)
            }
            if let note = failure.reinstallNote {
                Text(note)
            }
            Text(failure.oldDataNote)
                .foregroundStyle(.secondary)
            if let oldFiles = failure.oldFiles {
                Text(oldFiles.folder)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Text("Details: \(failure.detail)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            HStack {
                // A newer version may be able to do what this one can't.
                Button("Check for Updates…", action: onCheckForUpdates)
                    .disabled(!canCheckForUpdates)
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
        failure: ImportFailure(ImportProblem.damaged, oldStoreURL: ImportGate.oldStoreURL),
        onCheckForUpdates: {}, onRetry: {}, onQuit: {})
}
