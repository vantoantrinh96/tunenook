import Foundation

/// What is wrong with the old store.
enum ImportProblem: Error, Equatable {
    /// Not a database, or not a whole one.
    case damaged
    /// A database, but not the app's.
    case unknownContents
    /// Saved by a version after the last one before the core, with data this one would drop.
    case newerVersion
    /// SwiftData left some out.
    case rowsMissing(expected: String, found: String)
}

/// Why the data of the earlier version was not taken over, for `ImportFailedView`.
struct ImportFailure: Equatable {
    enum Cause: CaseIterable {
        /// Something around the data, such as a full disk or a file out of reach. May pass.
        case temporary
        case damaged
        case unknownContents
        case newerVersion
        /// The file is fine, but some of what is in it can't be taken over.
        case rejected
    }

    var cause: Cause
    /// For a report of the problem.
    var detail: String
    /// Nil if there was none, only settings.
    var oldStoreURL: URL?

    init(cause: Cause, detail: String, oldStoreURL: URL?) {
        self.cause = cause
        self.detail = detail
        self.oldStoreURL = oldStoreURL
    }

    init(_ error: Error, oldStoreURL: URL?) {
        self.oldStoreURL = oldStoreURL
        switch error {
        case ImportProblem.damaged: (cause, detail) = (.damaged, "not a whole database")
        case ImportProblem.unknownContents: (cause, detail) = (.unknownContents, "not TuneNook's tables")
        case ImportProblem.newerVersion: (cause, detail) = (.newerVersion, "unknown columns")
        case ImportProblem.rowsMissing(let expected, let found):
            (cause, detail) = (.rejected, "the file has \(expected), but \(found) could be read")
        case CoreStoreError.importFailed(let reason), CoreStoreError.invalid(let reason):
            (cause, detail) = (.rejected, reason)
        case CoreStoreError.schemaTooNew: (cause, detail) = (.newerVersion, "a newer store")
        case CoreStoreError.database(let reason): (cause, detail) = (.temporary, reason)
        default: (cause, detail) = (.temporary, error.localizedDescription)
        }
    }

    /// Whether another try can end differently with nothing else done.
    var canPass: Bool { cause == .temporary }

    var explanation: String {
        switch cause {
        case .temporary: "Your earlier data couldn't be read or saved just now."
        case .damaged: "The file with your earlier data is damaged."
        case .unknownContents: "The file with your earlier data holds something TuneNook doesn't know."
        case .newerVersion: "The file with your earlier data was saved by a newer version of TuneNook."
        case .rejected: "Some of your earlier data can't be moved, so none of it was."
        }
    }

    var nextStep: String {
        switch cause {
        case .temporary:
            "Make sure the disk isn't full, then try again. If that doesn't help, please report the problem."
        case .damaged, .unknownContents, .rejected:
            "Trying again won't help by itself. Keep a copy of the file, then please report the problem."
        case .newerVersion:
            "Trying again won't help. Update TuneNook, then open it again."
        }
    }

    /// Only what is known: whether the file is whole is another matter.
    var oldDataNote: String {
        oldStoreURL == nil
            ? "TuneNook didn't change or delete your earlier settings."
            : "TuneNook didn't change or delete the file. It is here:"
    }
}
