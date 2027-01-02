import Foundation
import SQLite3

package struct SQLiteError: Error, LocalizedError {
    package let code: Int32
    package let message: String
    package var errorDescription: String? { "SQLite error \(code): \(message)" }
}

/// A read-only connection. Photos keeps its database in WAL mode, so a reader
/// neither blocks Photos nor is blocked by it.
package final class SQLiteDatabase {
    private var handle: OpaquePointer?

    package init(readOnly url: URL) throws {
        let code = sqlite3_open_v2(url.path(percentEncoded: false), &handle, SQLITE_OPEN_READONLY, nil)
        guard code == SQLITE_OK else {
            let error = lastError(code)
            sqlite3_close_v2(handle)
            throw error
        }
        sqlite3_busy_timeout(handle, 5_000)
    }

    deinit { sqlite3_close_v2(handle) }

    package func query(_ sql: String, _ body: (Row) -> Void) throws {
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard prepared == SQLITE_OK, let statement else { throw lastError(prepared) }
        defer { sqlite3_finalize(statement) }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: body(Row(statement: statement))
            case SQLITE_DONE: return
            case let code: throw lastError(code)
            }
        }
    }

    package func execute(_ sql: String) throws { try query(sql) { _ in } }

    package func tableNames() throws -> [String] {
        var names: [String] = []
        try query("SELECT name FROM sqlite_master WHERE type = 'table'") { row in
            if let name = row.string(0) { names.append(name) }
        }
        return names
    }

    package func columnNames(of table: String) throws -> Set<String> {
        var names: Set<String> = []
        try query("SELECT name FROM pragma_table_info('\(table)')") { row in
            if let name = row.string(0) { names.insert(name) }
        }
        return names
    }

    private func lastError(_ code: Int32) -> SQLiteError {
        SQLiteError(code: code, message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown")
    }

    package struct Row {
        fileprivate let statement: OpaquePointer

        package func isNull(_ i: Int32) -> Bool { sqlite3_column_type(statement, i) == SQLITE_NULL }
        package func int(_ i: Int32) -> Int? { isNull(i) ? nil : Int(sqlite3_column_int64(statement, i)) }
        package func double(_ i: Int32) -> Double? { isNull(i) ? nil : sqlite3_column_double(statement, i) }
        package func bool(_ i: Int32) -> Bool { (int(i) ?? 0) != 0 }

        /// Empty strings are reported as nil; Photos uses both for "not set".
        package func string(_ i: Int32) -> String? {
            guard let text = sqlite3_column_text(statement, i) else { return nil }
            let string = String(cString: text)
            return string.isEmpty ? nil : string
        }

        package func data(_ i: Int32) -> Data? {
            sqlite3_column_blob(statement, i).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(statement, i))) }
        }

        /// Core Data stores dates as seconds since 2001-01-01 UTC.
        package func date(_ i: Int32) -> Date? { double(i).map(Date.init(timeIntervalSinceReferenceDate:)) }
    }
}
