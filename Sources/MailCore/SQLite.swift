import Foundation
import SQLite3

public struct SQLError: Error, CustomStringConvertible { public var description: String }

/// One SQLite connection. Callers hold `lock` for a whole read or transaction.
final class SQLite: @unchecked Sendable {
    private var db: OpaquePointer?, cache: [String: OpaquePointer] = [:]
    let lock = NSRecursiveLock()
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// With `reading`, every change is refused, and everything read comes from one moment.
    /// After a crash the file is opened read-only, so the newest mail is read from beside it and nothing is tidied up. SQLite can't do that after the app has quit properly, because it needs two small files that are gone then. So there a setting refuses the changes.
    init(path: String, reading: Bool = false) throws {
        if reading {
            func open(_ how: Int32) throws {
                guard sqlite3_open_v2(path, &db, how | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { sqlite3_close_v2(db); db = nil; throw SQLError(description: "open failed") }
                sqlite3_busy_timeout(db, 5000); do { try script("PRAGMA query_only=ON; PRAGMA cache_size=-32000; BEGIN; SELECT count(*) FROM sqlite_master;") } catch { sqlite3_close_v2(db); db = nil; throw error }
            }
            do { try open(SQLITE_OPEN_READONLY) } catch { try open(SQLITE_OPEN_READWRITE) }; return
        }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { throw SQLError(description: "open failed") }
        sqlite3_busy_timeout(db, 5000)
        try script("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON; PRAGMA cache_size=-32000;")
    }
    deinit { for s in cache.values { sqlite3_finalize(s) }; sqlite3_close_v2(db) }

    func script(_ s: String) throws { if sqlite3_exec(db, s, nil, nil, nil) != SQLITE_OK { throw error() } }
    private func error() -> SQLError { SQLError(description: String(cString: sqlite3_errmsg(db))) }

    @discardableResult
    func run(_ sql: String, _ args: [Any?] = []) throws -> Int {
        let s = try bind(sql, args); defer { sqlite3_reset(s) }
        let r = sqlite3_step(s)
        guard r == SQLITE_DONE || r == SQLITE_ROW else { throw error() }
        return Int(sqlite3_changes(db))
    }
    var lastID: Int64 { sqlite3_last_insert_rowid(db) }

    func rows<T>(_ sql: String, _ args: [Any?] = [], _ f: (Row) -> T) throws -> [T] {
        let s = try bind(sql, args); defer { sqlite3_reset(s) }
        var out: [T] = []
        while true {
            let r = sqlite3_step(s)
            if r == SQLITE_ROW { out.append(f(Row(s: s))) } else if r == SQLITE_DONE { return out } else { throw error() }
        }
    }
    @discardableResult
    func transaction<T>(durable: Bool = false, _ f: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        // A durable write waits until the disk has it, so even a power cut can't undo it.
        if durable { try script("PRAGMA fullfsync=ON; PRAGMA synchronous=FULL;") }
        defer { if durable { try? script("PRAGMA synchronous=NORMAL; PRAGMA fullfsync=OFF;") } }
        try script("BEGIN IMMEDIATE")
        do { let r = try f(); try script("COMMIT"); return r } catch { try? script("ROLLBACK"); throw error }
    }
    private func bind(_ sql: String, _ args: [Any?]) throws -> OpaquePointer {
        let s: OpaquePointer
        if let c = cache[sql] { s = c } else {
            var p: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &p, nil) == SQLITE_OK, let p else { throw error() }
            // Queries with lists of IDs vary in length, so don't keep every shape.
            if cache.count > 200 { for c in cache.values { sqlite3_finalize(c) }; cache.removeAll() }
            cache[sql] = p; s = p
        }
        sqlite3_clear_bindings(s)
        for (i, a) in args.enumerated() {
            let n = Int32(i + 1)
            switch a {
            case nil: sqlite3_bind_null(s, n)
            case let v as String: sqlite3_bind_text(s, n, v, -1, Self.transient)
            case let v as Data: v.withUnsafeBytes { p in _ = sqlite3_bind_blob64(s, n, p.baseAddress ?? UnsafeRawPointer(bitPattern: 1), sqlite3_uint64(v.count), Self.transient) }
            case let v as Int: sqlite3_bind_int64(s, n, Int64(v))
            case let v as Int64: sqlite3_bind_int64(s, n, v)
            case let v as Bool: sqlite3_bind_int64(s, n, v ? 1 : 0)
            default: throw SQLError(description: "cannot bind argument \(i)")
            }
        }
        return s
    }
}
struct Row {
    let s: OpaquePointer
    func text(_ i: Int32) -> String { sqlite3_column_text(s, i).map { String(cString: $0) } ?? "" }
    func optText(_ i: Int32) -> String? { sqlite3_column_text(s, i).map { String(cString: $0) } }
    func int(_ i: Int32) -> Int64 { sqlite3_column_int64(s, i) }
    func data(_ i: Int32) -> Data { sqlite3_column_blob(s, i).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(s, i))) } ?? Data() }
    func bool(_ i: Int32) -> Bool { int(i) != 0 }
}
