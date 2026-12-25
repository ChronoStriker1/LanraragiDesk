import CoreGraphics
import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers
import XCTest
@testable import LanraragiKit

final class FingerprintStorageTests: XCTestCase {
    func testTransparentImageHashesDeterministicallyWithZeroedBuffer() throws {
        let width = 64
        let height = 64
        let transparentPNG = try makeTransparentPNG(width: width, height: height)

        let byteCount = width * height * 4
        var dirtyBlocks: [UnsafeMutableRawPointer] = []
        for _ in 0..<32 {
            let ptr = try XCTUnwrap(malloc(byteCount))
            let bytes = ptr.bindMemory(to: UInt8.self, capacity: byteCount)
            for i in 0..<byteCount {
                bytes[i] = ((i / 4) % 2 == 0) ? 0xFF : 0x00
            }
            dirtyBlocks.append(ptr)
        }
        for ptr in dirtyBlocks {
            free(ptr)
        }

        let result = try Fingerprinter.compute(from: transparentPNG)
        for (_, _, hash) in result.records {
            XCTAssertEqual(hash, 0)
        }
    }

    private func makeTransparentPNG(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    func testFingerprinterOmitsCenter75Records() throws {
        let onePixelPNG = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))

        let result = try Fingerprinter.compute(from: onePixelPNG)

        XCTAssertEqual(
            result.records.map { "\($0.0.rawValue):\($0.1.rawValue)" },
            ["0:0", "1:0", "0:1", "1:1"]
        )
    }

    func testMigrationPrunesOnlyExistingCenter75Rows() throws {
        let fixture = try TemporaryIndexDatabase()
        defer { fixture.remove() }
        let url = fixture.url

        let setupDB = try openSQLiteDatabase(at: url)
        do {
            try executeSQLite(setupDB, """
            CREATE TABLE fingerprints (
              profile_id TEXT NOT NULL,
              arcid TEXT NOT NULL,
              kind INTEGER NOT NULL,
              crop INTEGER NOT NULL,
              hash64 INTEGER NOT NULL,
              aspect_ratio REAL NOT NULL,
              thumb_checksum BLOB NOT NULL,
              updated_at INTEGER NOT NULL,
              PRIMARY KEY(profile_id, arcid, kind, crop)
            );
            CREATE TABLE not_duplicates (
              profile_id TEXT NOT NULL,
              arcid_a TEXT NOT NULL,
              arcid_b TEXT NOT NULL,
              created_at INTEGER NOT NULL,
              PRIMARY KEY(profile_id, arcid_a, arcid_b)
            );
            INSERT INTO fingerprints VALUES ('profile', 'archive', 0, 0, 10, 1.5, X'01', 100);
            INSERT INTO fingerprints VALUES ('profile', 'archive', 0, 1, 11, 1.5, X'01', 100);
            INSERT INTO fingerprints VALUES ('profile', 'archive', 1, 1, 12, 1.5, X'01', 100);
            INSERT INTO fingerprints VALUES ('profile', 'archive', 0, 2, 13, 1.5, X'01', 100);
            INSERT INTO fingerprints VALUES ('profile', 'archive', 1, 2, 14, 1.5, X'01', 100);
            INSERT INTO not_duplicates VALUES ('profile', 'left', 'right', 123456);
            """)
            sqlite3_close(setupDB)
        } catch {
            sqlite3_close(setupDB)
            throw error
        }

        let store = try IndexStore(url: url)

        XCTAssertEqual(try scalarInt64(url: url, sql: "PRAGMA user_version;"), 1)
        XCTAssertEqual(try scalarInt64(url: url, sql: "SELECT COUNT(*) FROM fingerprints WHERE crop = 2;"), 0)
        XCTAssertEqual(try scalarInt64(url: url, sql: "SELECT COUNT(*) FROM fingerprints WHERE crop IN (0, 1);"), 3)
        XCTAssertEqual(try scalarInt64(url: url, sql: "SELECT COUNT(*) FROM not_duplicates;"), 1)
        withExtendedLifetime(store) {}
    }

    func testIndexerConfigDefaultsToNoFallbackThumbnails() {
        let config = IndexerConfig()
        XCTAssertTrue(config.noFallbackThumbnails)
    }

    private func scalarInt64(url: URL, sql: String) throws -> Int64 {
        let db = try openSQLiteDatabase(at: url)
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        let prepareRC = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard prepareRC == SQLITE_OK, let statement else {
            throw IndexStore.IndexStoreError.sqlite(rc: prepareRC, message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }

        let stepRC = sqlite3_step(statement)
        guard stepRC == SQLITE_ROW else {
            throw IndexStore.IndexStoreError.sqlite(rc: stepRC, message: String(cString: sqlite3_errmsg(db)))
        }
        return sqlite3_column_int64(statement, 0)
    }
}
