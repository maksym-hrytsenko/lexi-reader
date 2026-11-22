import Foundation
import SQLite3

/// Thin wrapper over the system SQLite (no third-party dependencies allowed in a module).
/// All access is serialized by a lock, so one instance can be shared across tasks.
public final class SQLiteDatabase: @unchecked Sendable {
    public enum SQLiteError: Error, Equatable {
        case open(String)
        case statement(String)
    }

    private var handle: OpaquePointer?
    private let lock = NSLock()
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            throw SQLiteError.open(message)
        }
        try execute("PRAGMA journal_mode=WAL")
    }

    deinit {
        sqlite3_close(handle)
    }

    public func execute(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw SQLiteError.statement(String(cString: sqlite3_errmsg(handle)))
        }
    }

    /// Runs a statement with text/real/int/null parameters and returns rows as string columns.
    @discardableResult
    public func query(_ sql: String, _ parameters: [Any?] = []) throws -> [[String?]] {
        lock.lock(); defer { lock.unlock() }
        return try run(sql, parameters)
    }

    /// Several statements in one transaction.
    public func transaction(_ body: (_ run: (String, [Any?]) throws -> Void) throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        sqlite3_exec(handle, "BEGIN", nil, nil, nil)
        do {
            try body { sql, parameters in _ = try self.run(sql, parameters) }
            sqlite3_exec(handle, "COMMIT", nil, nil, nil)
        } catch {
            sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    private func run(_ sql: String, _ parameters: [Any?]) throws -> [[String?]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw SQLiteError.statement(String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in parameters.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case let text as String: sqlite3_bind_text(statement, position, text, -1, Self.transient)
            case let number as Int: sqlite3_bind_int64(statement, position, Int64(number))
            case let number as Double: sqlite3_bind_double(statement, position, number)
            default: sqlite3_bind_null(statement, position)
            }
        }
        var rows: [[String?]] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw SQLiteError.statement(String(cString: sqlite3_errmsg(handle))) }
            let count = sqlite3_column_count(statement)
            rows.append((0..<count).map { column in
                sqlite3_column_text(statement, column).map { String(cString: $0) }
            })
        }
        return rows
    }
}
