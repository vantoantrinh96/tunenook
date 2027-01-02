import CoreBindings
import Foundation

/// Why the store refused or failed.
enum CoreStoreError: Error, Equatable {
    case unknownTimeZone(id: String)
    /// The store could not be read or written. The reason is for logs; it quotes no stored values.
    case database(reason: String)
    /// Nothing has the given ID, or it was deleted.
    case notFound
    /// An argument is not acceptable.
    case invalid(reason: String)
    /// The store is in use: another process is writing, or the core is just moving its log into the file.
    case busy
    /// A focus session on the task, or on a task of the topic, is in progress. Stop it first.
    case taskInUse
    case importFailed(reason: String)
    case badSnapshot(reason: String)
    /// The store was written by a newer version of the app.
    case schemaTooNew
}

extension CoreStoreError {
    init(_ error: CoreError) {
        self = switch error {
        case .UnknownTimeZone(let id): .unknownTimeZone(id: id)
        case .Database(let reason): .database(reason: reason)
        case .NotFound: .notFound
        case .Invalid(let reason): .invalid(reason: reason)
        case .Busy: .busy
        case .TaskInUse: .taskInUse
        case .Import(let reason): .importFailed(reason: reason)
        case .Snapshot(let reason): .badSnapshot(reason: reason)
        case .SchemaTooNew: .schemaTooNew
        }
    }
}

extension CoreStoreError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .unknownTimeZone: "TuneNook doesn't know this Mac's time zone."
        case .database(let reason) where reason.hasPrefix("DiskFull "):
            "TuneNook couldn't save its data. Your disk may be full."
        case .database: "TuneNook couldn't read or save its data."
        case .notFound: "This item no longer exists."
        case .invalid: "This value can't be used."
        case .busy: "TuneNook's data is in use. Try again in a moment."
        case .taskInUse: "A focus session on this task is in progress. Stop it first."
        case .importFailed: "TuneNook couldn't take over the data of the earlier version."
        case .badSnapshot: "TuneNook couldn't read a sync file."
        case .schemaTooNew: "This data was saved by a newer version of TuneNook. Update the app to open it."
        }
    }
}
