import Foundation
import SQLite3
@testable import LanraragiKit

struct TemporaryIndexDatabase: Sendable {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LanraragiKitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("index.sqlite")
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

func openSQLiteDatabase(
    at url: URL,
    flags: Int32 = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
) throws -> OpaquePointer {
    var database: OpaquePointer?
    let rc = sqlite3_open_v2(url.path, &database, flags, nil)
    guard rc == SQLITE_OK, let database else {
        let message = database.map { String(cString: sqlite3_errmsg($0)) }
        if let database {
            sqlite3_close(database)
        }
        throw IndexStore.IndexStoreError.sqlite(rc: rc, message: message)
    }
    return database
}

func executeSQLite(_ database: OpaquePointer, _ sql: String) throws {
    let rc = sqlite3_exec(database, sql, nil, nil, nil)
    guard rc == SQLITE_OK else {
        throw IndexStore.IndexStoreError.sqlite(
            rc: rc,
            message: String(cString: sqlite3_errmsg(database))
        )
    }
}
