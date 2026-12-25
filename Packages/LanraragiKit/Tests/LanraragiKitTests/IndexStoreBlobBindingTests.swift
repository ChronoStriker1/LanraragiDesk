import Foundation
import SQLite3
import XCTest
@testable import LanraragiKit

final class IndexStoreBlobBindingTests: XCTestCase {
    func testEmptyDataIsStoredAsEmptyBlob() throws {
        let fixture = try TemporaryIndexDatabase()
        defer { fixture.remove() }

        let store = try IndexStore(url: fixture.url)
        let profileID = try XCTUnwrap(UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"))
        try store.upsertFingerprints([
            .init(
                profileID: profileID,
                arcid: "archive",
                kind: .dHash,
                crop: .center90,
                hash64: 1,
                aspectRatio: 1.5,
                thumbChecksum: Data(),
                updatedAt: 123
            ),
        ])

        let database = try openSQLiteDatabase(at: fixture.url, flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX)
        defer { sqlite3_close(database) }

        var statement: OpaquePointer?
        let prepareRC = sqlite3_prepare_v2(
            database,
            "SELECT typeof(thumb_checksum), length(thumb_checksum) FROM fingerprints;",
            -1,
            &statement,
            nil
        )
        XCTAssertEqual(prepareRC, SQLITE_OK)
        let prepared = try XCTUnwrap(statement)
        defer { sqlite3_finalize(prepared) }

        XCTAssertEqual(sqlite3_step(prepared), SQLITE_ROW)
        let type = sqlite3_column_text(prepared, 0).map { String(cString: $0) }
        XCTAssertEqual(type, "blob")
        XCTAssertEqual(sqlite3_column_int64(prepared, 1), 0)
        withExtendedLifetime(store) {}
    }
}
