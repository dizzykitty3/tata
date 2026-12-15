import Foundation
import SQLite3

// Only the serial writer accesses the connection after initialization.
nonisolated final class ReviewStore: @unchecked Sendable {
    struct Entry: Codable, Equatable, Sendable {
        let identifier: String
        let source: String
    }

    enum Change: Sendable {
        case keep(String)
        case forget(String)
        case clearKept
        case enqueue([Entry])
        case remove([String])
    }

    private let queue = DispatchQueue(label: "TATA.review.writer", qos: .utility)
    private var db: OpaquePointer?
    private var backlog: [Change] = []
    private enum Failure: Error { case database }

    init(url: URL, defaults: UserDefaults) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw Failure.database }
        sqlite3_busy_timeout(db, 2000)
        try execute("PRAGMA journal_mode=WAL")
        try execute("PRAGMA synchronous=NORMAL")
        try execute("CREATE TABLE IF NOT EXISTS kept (id TEXT PRIMARY KEY) WITHOUT ROWID")
        try execute("CREATE TABLE IF NOT EXISTS pending (position INTEGER PRIMARY KEY, id TEXT UNIQUE, source TEXT)")
        // Commit the import marker with the rows so an interrupted cleanup cannot replay old decisions.
        var imported = false
        try rows("PRAGMA user_version") { imported = sqlite3_column_int($0, 0) != 0 }
        if !imported {
            let kept = defaults.stringArray(forKey: "keptMediaIdentifiers") ?? []
            let pending = try defaults.data(forKey: "pendingDeletionAssets").map {
                try JSONDecoder().decode([Entry].self, from: $0)
            } ?? []
            try transaction {
                try write("INSERT OR IGNORE INTO kept VALUES (?)", kept)
                try apply(.enqueue(pending))
                try execute("PRAGMA user_version=1")
            }
        }
        defaults.removeObject(forKey: "keptMediaIdentifiers")
        defaults.removeObject(forKey: "pendingDeletionAssets")
    }

    deinit { sqlite3_close(db) }

    func snapshot() throws -> (kept: Set<String>, pending: [Entry]) {
        try queue.sync {
            try drain()
            var kept = Set<String>()
            var pending = [Entry]()
            try rows("SELECT id FROM kept") { kept.insert(String(cString: sqlite3_column_text($0, 0))) }
            try rows("SELECT id, source FROM pending ORDER BY position") {
                pending.append(Entry(identifier: String(cString: sqlite3_column_text($0, 0)),
                                     source: String(cString: sqlite3_column_text($0, 1))))
            }
            return (kept, pending)
        }
    }

    func submit(_ change: Change) {
        queue.async {
            self.backlog.append(change)
            do { try self.drain() }
            catch { NSLog("Review changes queued for retry: %@", String(describing: error)) }
        }
    }

    func flush() throws {
        try queue.sync { try drain() }
    }

    private func drain() throws {
        guard !backlog.isEmpty else { return }
        try transaction {
            for change in backlog { try apply(change) }
        }
        backlog.removeAll(keepingCapacity: true)
    }

    private func apply(_ change: Change) throws {
        switch change {
        case .keep(let id): try write("INSERT OR IGNORE INTO kept VALUES (?)", [id])
        case .forget(let id): try write("DELETE FROM kept WHERE id=?", [id])
        case .clearKept: try execute("DELETE FROM kept")
        case .remove(let ids): try write("DELETE FROM pending WHERE id=?", ids)
        case .enqueue(let entries):
            try write("INSERT OR IGNORE INTO pending (id, source) VALUES (?, ?)",
                      entries.map(\.identifier), sources: entries.map(\.source))
        }
    }

    private func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure.database }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw Failure.database }
        return statement
    }

    private func rows(_ sql: String, read: (OpaquePointer) -> Void) throws {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: read(statement)
            case SQLITE_DONE: return
            default: throw Failure.database
            }
        }
    }

    private func write(_ sql: String, _ ids: [String], sources: [String]? = nil) throws {
        guard !ids.isEmpty else { return }
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, id) in ids.enumerated() {
            guard sqlite3_bind_text(statement, 1, id, -1, transient) == SQLITE_OK else { throw Failure.database }
            if let sources {
                guard sqlite3_bind_text(statement, 2, sources[index], -1, transient) == SQLITE_OK else {
                    throw Failure.database
                }
            }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw Failure.database }
            sqlite3_reset(statement)
        }
    }
}
