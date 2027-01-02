import Foundation

/// What is wrong with the old store.
enum ImportProblem: Error, Equatable {
    /// Not a database, not a whole one, or one that lost its log.
    case damaged
    /// A database, but not the app's.
    case unknownContents
    /// Saved by a version after the last one before the core, with data this one would drop.
    case newerVersion
    /// SwiftData left some out.
    case rowsMissing(expected: String, found: String)
    /// Another copy of the app was started meanwhile, and may have changed the old store since it was read.
    case otherInstance
}

/// Why TuneNook can't start with the user's data, for `ImportFailedView`: mostly because that of the earlier
/// version was not taken over.
struct ImportFailure: Equatable, Sendable {
    enum Cause: CaseIterable, Sendable {
        /// Something around the data, such as a full disk or a file out of reach. May pass.
        case temporary
        case damaged
        case unknownContents
        case newerVersion
        /// The file is fine, but some of what is in it can't be taken over.
        case rejected
        /// Another copy of the app is open and could still write to the old store.
        case alreadyRunning
        /// The data is where it belongs, but its store can't be opened. May pass.
        case cannotOpen
    }

    var cause: Cause
    /// For a report of the problem.
    var detail: String
    /// Nil if there was none, only settings. For `cannotOpen` the store that failed.
    var oldStoreURL: URL?

    init(cause: Cause, detail: String, oldStoreURL: URL?) {
        self.cause = cause
        self.detail = detail
        self.oldStoreURL = oldStoreURL
    }

    init(_ error: Error, oldStoreURL: URL?) {
        self.oldStoreURL = oldStoreURL
        switch error {
        case ImportProblem.damaged: (cause, detail) = (.damaged, "the store or its log is not whole")
        case ImportProblem.unknownContents: (cause, detail) = (.unknownContents, "not TuneNook's tables")
        case ImportProblem.newerVersion: (cause, detail) = (.newerVersion, "unknown columns")
        case ImportProblem.rowsMissing(let expected, let found):
            (cause, detail) = (.rejected, "the file has \(expected), but \(found) could be read")
        case ImportProblem.otherInstance: (cause, detail) = (.alreadyRunning, "another instance is running")
        case CoreStoreError.importFailed(let reason), CoreStoreError.invalid(let reason):
            (cause, detail) = (.rejected, reason)
        case CoreStoreError.schemaTooNew: (cause, detail) = (.newerVersion, "a newer store")
        case CoreStoreError.database(let reason): (cause, detail) = (.temporary, reason)
        default: (cause, detail) = (.temporary, error.localizedDescription)
        }
    }

    /// For a store that is not being imported but opened, the core's or the old one.
    static func opening(_ error: Error, storeURL: URL) -> ImportFailure {
        var failure = ImportFailure(error, oldStoreURL: storeURL)
        if failure.cause != .newerVersion { failure.cause = .cannotOpen }
        return failure
    }

    /// Whether another try can end differently.
    var canPass: Bool {
        switch cause {
        case .temporary, .alreadyRunning, .cannotOpen: true
        case .damaged, .unknownContents, .newerVersion, .rejected: false
        }
    }

    var title: String {
        switch cause {
        case .temporary, .damaged, .unknownContents, .rejected:
            "TuneNook couldn't move your data to its new format"
        case .newerVersion: "TuneNook is too old for your data"
        case .alreadyRunning: "TuneNook is already running"
        case .cannotOpen: "TuneNook couldn't open your data"
        }
    }

    /// The folder of the store and the name all its files start with. SQLite keeps them beside the file a
    /// link leads to, and what was saved last may be in one of the others.
    var oldFiles: (folder: String, name: String)? {
        oldStoreURL.map { url in
            let file = url.resolvingSymlinksInPath()
            return (file.deletingLastPathComponent().path(percentEncoded: false), file.lastPathComponent)
        }
    }

    var explanation: String {
        switch cause {
        case .temporary: "Your earlier data couldn't be read or saved just now."
        case .damaged: "The files with your earlier data are damaged or not complete."
        case .unknownContents: "The file with your earlier data holds something TuneNook doesn't know."
        case .newerVersion: "The file with your earlier data was saved by a newer version of TuneNook."
        case .rejected: "Some of your earlier data can't be moved, so none of it was."
        case .alreadyRunning:
            "TuneNook is already running. This version has to move your data to a new format, and can't while the other one may change it."
        case .cannotOpen: "The file with your data couldn't be opened just now."
        }
    }

    var nextStep: String {
        switch cause {
        case .alreadyRunning: "Quit the other TuneNook, then try again."
        case .temporary, .cannotOpen:
            "Make sure the disk isn't full, then try again. If that doesn't help, please report the problem."
        case .damaged, .unknownContents, .rejected:
            if let oldFiles {
                """
                Trying again won't help by itself. Copy every file whose name starts with “\(oldFiles.name)” \
                in the folder below to a safe place, then please report the problem.
                """
            } else {
                "Trying again won't help by itself. Please report the problem."
            }
        case .newerVersion:
            "Trying again won't help. Update TuneNook, then open it again."
        }
    }

    static let issuesURL = URL(string: "https://github.com/vantoantrinh96/tunenook/issues")!

    /// Where to report the problem, if `nextStep` asks for that.
    var reportURL: URL? {
        switch cause {
        case .temporary, .cannotOpen, .damaged, .unknownContents, .rejected: Self.issuesURL
        case .newerVersion, .alreadyRunning: nil
        }
    }

    /// What else the user can do meanwhile. Only said where it does no harm: with sync on, an earlier version
    /// that finds its store missing or not whole takes what it misses for deleted, on the other Macs too.
    var reinstallNote: String? {
        switch cause {
        case .temporary, .rejected:
            oldStoreURL == nil ? nil : """
            Until then you can safely reinstall the previous version of TuneNook: its data files are untouched.
            """
        case .cannotOpen:
            """
            You can safely reinstall the previous version of TuneNook if you still have its data files: they are \
            untouched. It shows your data as it was before the update.
            """
        case .damaged, .unknownContents, .newerVersion, .alreadyRunning: nil
        }
    }

    /// Only what is known: whether the files are whole is another matter.
    var oldDataNote: String {
        if cause == .cannotOpen { return "TuneNook didn't delete anything. Your data is in this folder:" }
        return oldStoreURL == nil
            ? "TuneNook didn't change or delete your earlier settings."
            : "TuneNook didn't change or delete the files of your earlier data. Their folder:"
    }
}
