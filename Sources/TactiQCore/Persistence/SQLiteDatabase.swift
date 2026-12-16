import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// SQLITE_TRANSIENT tells SQLite to copy bound text/blob memory immediately.
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum SQLValue: Equatable, Sendable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
}

public protocol SQLBindable { var sqlValue: SQLValue { get } }
extension Int: SQLBindable { public var sqlValue: SQLValue { .integer(Int64(self)) } }
extension Int64: SQLBindable { public var sqlValue: SQLValue { .integer(self) } }
extension Double: SQLBindable { public var sqlValue: SQLValue { .real(self) } }
extension String: SQLBindable { public var sqlValue: SQLValue { .text(self) } }
extension Bool: SQLBindable { public var sqlValue: SQLValue { .integer(self ? 1 : 0) } }
extension Data: SQLBindable { public var sqlValue: SQLValue { .blob(self) } }
extension UUID: SQLBindable { public var sqlValue: SQLValue { .text(uuidString) } }
extension Date: SQLBindable { public var sqlValue: SQLValue { .real(timeIntervalSince1970) } }
extension Optional: SQLBindable where Wrapped: SQLBindable {
    public var sqlValue: SQLValue { self?.sqlValue ?? .null }
}

public struct SQLiteError: Error, CustomStringConvertible, Equatable {
    public let code: Int32
    public let message: String
    public var description: String { "SQLite error \(code): \(message)" }
}

/// One result row, addressable by column name.
public struct SQLRow: Sendable {
    public let values: [String: SQLValue]

    public subscript(_ column: String) -> SQLValue { values[column] ?? .null }

    public func string(_ c: String) -> String? {
        if case let .text(s) = self[c] { return s }
        return nil
    }
    public func int(_ c: String) -> Int? {
        switch self[c] {
        case let .integer(i): return Int(i)
        case let .real(d): return Int(d)
        default: return nil
        }
    }
    public func double(_ c: String) -> Double? {
        switch self[c] {
        case let .real(d): return d
        case let .integer(i): return Double(i)
        default: return nil
        }
    }
    public func bool(_ c: String) -> Bool? { int(c).map { $0 != 0 } }
    public func uuid(_ c: String) -> UUID? { string(c).flatMap(UUID.init(uuidString:)) }
    public func date(_ c: String) -> Date? { double(c).map(Date.init(timeIntervalSince1970:)) }
    public func data(_ c: String) -> Data? {
        if case let .blob(d) = self[c] { return d }
        return nil
    }
}

/// Minimal, dependency-free SQLite wrapper. All access is serialised through a
/// lock, so one instance can be shared across actors; the app wraps it in
/// `AppDatabase` (an actor) for async use from SwiftUI.
public final class SQLiteDatabase: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    public let path: String

    /// Opens (creating if needed) a database. Use ":memory:" for tests.
    public init(path: String) throws {
        self.path = path
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &db, flags, nil)
        guard rc == SQLITE_OK, let db else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(db)
            throw SQLiteError(code: rc, message: msg)
        }
        handle = db
        try execute("PRAGMA foreign_keys = ON")
        if path != ":memory:" {
            try execute("PRAGMA journal_mode = WAL")
            try execute("PRAGMA synchronous = NORMAL")
        }
    }

    deinit { sqlite3_close_v2(handle) }

    private func error(_ rc: Int32) -> SQLiteError {
        SQLiteError(code: rc, message: String(cString: sqlite3_errmsg(handle)))
    }

    /// Execute one or more statements with no parameters and no results.
    public func execute(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(err)
            throw SQLiteError(code: rc, message: msg)
        }
    }

    /// Run a single parameterised statement that returns no rows.
    public func run(_ sql: String, _ params: [SQLBindable] = []) throws {
        _ = try query(sql, params)
    }

    /// Run a single parameterised statement and return all rows.
    public func query(_ sql: String, _ params: [SQLBindable] = []) throws -> [SQLRow] {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        try bind(params.map(\.sqlValue), to: stmt)
        return try collect(stmt)
    }

    /// Execute the same statement for many parameter sets inside one
    /// transaction. Used for batch-writing tracking samples (thousands per
    /// minute) without per-row transaction overhead.
    public func batch(_ sql: String, _ rows: [[SQLBindable]]) throws {
        guard !rows.isEmpty else { return }
        try transaction {
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            for params in rows {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                try bind(params.map(\.sqlValue), to: stmt)
                let rc = sqlite3_step(stmt)
                guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw error(rc) }
            }
        }
    }

    private var transactionDepth = 0

    /// Runs `body` in a transaction. Nested calls use savepoints, so a batch
    /// write can be composed inside a larger transaction.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        let depth = transactionDepth
        let savepoint = "sp\(depth)"
        try execute(depth == 0 ? "BEGIN IMMEDIATE" : "SAVEPOINT \(savepoint)")
        transactionDepth += 1
        defer { transactionDepth -= 1 }
        do {
            let result = try body()
            try execute(depth == 0 ? "COMMIT" : "RELEASE \(savepoint)")
            return result
        } catch {
            if depth == 0 {
                try? execute("ROLLBACK")
            } else {
                try? execute("ROLLBACK TO \(savepoint)")
                try? execute("RELEASE \(savepoint)")
            }
            throw error
        }
    }

    public var userVersion: Int {
        let rows = (try? query("PRAGMA user_version")) ?? []
        return rows.first?.int("user_version") ?? 0
    }

    public func setUserVersion(_ v: Int) throws { try execute("PRAGMA user_version = \(v)") }

    public var lastInsertRowID: Int64 {
        lock.lock(); defer { lock.unlock() }
        return sqlite3_last_insert_rowid(handle)
    }

    public var changes: Int {
        lock.lock(); defer { lock.unlock() }
        return Int(sqlite3_changes(handle))
    }

    // MARK: - Internals

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else { throw error(rc) }
        return stmt
    }

    private func bind(_ values: [SQLValue], to stmt: OpaquePointer) throws {
        let expected = Int(sqlite3_bind_parameter_count(stmt))
        guard expected == values.count else {
            throw SQLiteError(code: SQLITE_RANGE,
                              message: "statement expects \(expected) parameters, got \(values.count)")
        }
        for (i, v) in values.enumerated() {
            let idx = Int32(i + 1)
            let rc: Int32
            switch v {
            case .null: rc = sqlite3_bind_null(stmt, idx)
            case let .integer(n): rc = sqlite3_bind_int64(stmt, idx, n)
            case let .real(d): rc = sqlite3_bind_double(stmt, idx, d)
            case let .text(s): rc = sqlite3_bind_text(stmt, idx, s, -1, SQLITE_TRANSIENT)
            case let .blob(d):
                rc = d.withUnsafeBytes { buf in
                    sqlite3_bind_blob(stmt, idx, buf.baseAddress, Int32(buf.count), SQLITE_TRANSIENT)
                }
            }
            guard rc == SQLITE_OK else { throw error(rc) }
        }
    }

    private func collect(_ stmt: OpaquePointer) throws -> [SQLRow] {
        var rows: [SQLRow] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw error(rc) }
            let n = sqlite3_column_count(stmt)
            var values: [String: SQLValue] = [:]
            for c in 0..<n {
                let name = String(cString: sqlite3_column_name(stmt, c))
                switch sqlite3_column_type(stmt, c) {
                case SQLITE_INTEGER: values[name] = .integer(sqlite3_column_int64(stmt, c))
                case SQLITE_FLOAT: values[name] = .real(sqlite3_column_double(stmt, c))
                case SQLITE_TEXT: values[name] = .text(String(cString: sqlite3_column_text(stmt, c)))
                case SQLITE_BLOB:
                    let count = Int(sqlite3_column_bytes(stmt, c))
                    if count > 0, let ptr = sqlite3_column_blob(stmt, c) {
                        values[name] = .blob(Data(bytes: ptr, count: count))
                    } else {
                        values[name] = .blob(Data())
                    }
                default: values[name] = .null
                }
            }
            rows.append(SQLRow(values: values))
        }
        return rows
    }
}
