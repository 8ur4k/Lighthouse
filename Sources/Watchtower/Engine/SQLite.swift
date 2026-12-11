import Foundation
import SQLite3

let SQLITE_TRANSIENT_WT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Minimal SQLite wrapper. Each instance owns one connection; use from one queue.
final class SQLiteDB: @unchecked Sendable {
    private var db: OpaquePointer?
    let path: String

    init?(path: String, readOnly: Bool = false) {
        self.path = path
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        if sqlite3_open_v2(path, &db, flags | SQLITE_OPEN_NOMUTEX, nil) != SQLITE_OK {
            sqlite3_close(db)
            return nil
        }
        sqlite3_busy_timeout(db, 3000)
        if !readOnly {
            exec("PRAGMA journal_mode=WAL;")
            exec("PRAGMA synchronous=NORMAL;")
        }
    }

    deinit { sqlite3_close(db) }

    @discardableResult
    func exec(_ sql: String) -> Bool {
        var err: UnsafeMutablePointer<CChar>?
        let r = sqlite3_exec(db, sql, nil, nil, &err)
        if let err { sqlite3_free(err) }
        return r == SQLITE_OK
    }

    enum Value { case int(Int64), double(Double), text(String), null }

    @discardableResult
    func run(_ sql: String, _ params: [Value] = []) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, params)
        let r = sqlite3_step(stmt)
        return r == SQLITE_DONE || r == SQLITE_ROW
    }

    func query(_ sql: String, _ params: [Value] = []) -> [[Value]] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, params)
        var rows: [[Value]] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let n = sqlite3_column_count(stmt)
            var row: [Value] = []
            for i in 0..<n {
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER: row.append(.int(sqlite3_column_int64(stmt, i)))
                case SQLITE_FLOAT: row.append(.double(sqlite3_column_double(stmt, i)))
                case SQLITE_TEXT: row.append(.text(String(cString: sqlite3_column_text(stmt, i))))
                default: row.append(.null)
                }
            }
            rows.append(row)
        }
        return rows
    }

    func transaction(_ body: () -> Void) {
        exec("BEGIN IMMEDIATE;")
        body()
        exec("COMMIT;")
    }

    private func bind(_ stmt: OpaquePointer?, _ params: [Value]) {
        for (i, p) in params.enumerated() {
            let idx = Int32(i + 1)
            switch p {
            case .int(let v): sqlite3_bind_int64(stmt, idx, v)
            case .double(let v): sqlite3_bind_double(stmt, idx, v)
            case .text(let s): sqlite3_bind_text(stmt, idx, s, -1, SQLITE_TRANSIENT_WT)
            case .null: sqlite3_bind_null(stmt, idx)
            }
        }
    }
}

extension SQLiteDB.Value {
    var int: Int64 { if case .int(let v) = self { return v }; if case .double(let d) = self { return Int64(d) }; return 0 }
    var double: Double { if case .double(let v) = self { return v }; if case .int(let i) = self { return Double(i) }; return 0 }
    var text: String { if case .text(let s) = self { return s }; if case .int(let i) = self { return String(i) }; return "" }
}
