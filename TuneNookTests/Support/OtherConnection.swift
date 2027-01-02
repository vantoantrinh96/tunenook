import Foundation

/// Another connection to a store, in a process of its own, as SQLite's locks are between processes.
final class OtherConnection {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()

    init(to url: URL) throws {
        process.executableURL = URL(filePath: "/usr/bin/sqlite3")
        process.arguments = [url.path]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
    }

    deinit {
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
    }

    /// Takes the write lock, and returns once it has it.
    func lock() throws { try run("BEGIN IMMEDIATE;") }

    func unlock() throws { try run("ROLLBACK;") }

    /// Has the store fail every change of a table from now on.
    func refuseWrites(to table: String) throws {
        for change in ["INSERT", "UPDATE", "DELETE"] {
            try run("CREATE TRIGGER refuse_\(table)_\(change) BEFORE \(change) ON \(table) BEGIN SELECT RAISE(ABORT, 'refused'); END;")
        }
    }

    /// Has the store fail every read of a table from now on.
    func refuseReads(of table: String) throws { try run("ALTER TABLE \(table) RENAME TO hidden_\(table);") }

    private func run(_ sql: String) throws {
        try input.fileHandleForWriting.write(contentsOf: Data("\(sql)\nSELECT 'done';\n".utf8))
        // It writes nothing else.
        _ = output.fileHandleForReading.availableData
    }
}
