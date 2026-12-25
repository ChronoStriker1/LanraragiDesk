import XCTest
@testable import LanraragiKit

final class LANraragiClientResponseDecodingTests: XCTestCase {
    private func assertDecodingError(_ error: Error, file: StaticString = #filePath, line: UInt = #line) {
        guard let clientError = error as? LANraragiError, case .decoding = clientError else {
            XCTFail("Expected decoding error, got \(error)", file: file, line: line)
            return
        }
    }

    func testStampedPagesAcceptsNumericStringsAndSorts() throws {
        let data = Data(#"{"result":["12",2,7]}"#.utf8)
        XCTAssertEqual(try LANraragiClient.decodeStampedPagesResponse(from: data), [2, 7, 12])
    }

    func testStampedPagesRejectsInvalidValues() {
        let data = Data(#"{"result":[1,"page-two"]}"#.utf8)
        XCTAssertThrowsError(try LANraragiClient.decodeStampedPagesResponse(from: data)) { error in
            assertDecodingError(error)
        }
    }

    func testAddedStampRequiresNonEmptyID() throws {
        XCTAssertEqual(
            try LANraragiClient.decodeAddedStampResponse(from: Data(#"{"stamp_id":"stamp-1"}"#.utf8)),
            "stamp-1"
        )

        XCTAssertThrowsError(
            try LANraragiClient.decodeAddedStampResponse(from: Data(#"{"stamp_id":""}"#.utf8))
        ) { error in
            assertDecodingError(error)
        }
    }

    func testCategoriesDecodesArrayAndRejectsUnexpectedShapes() throws {
        let validJSON = #"[{"id":"SET_1","name":"Favorites","pinned":"1"},{"id":"SET_2","name":"Other","pinned":0}]"#
        let decoded = try JSONDecoder().decode([LanraragiKit.Category].self, from: Data(validJSON.utf8))
        XCTAssertEqual(decoded, [
            LanraragiKit.Category(id: "SET_1", name: "Favorites", pinned: true),
            LanraragiKit.Category(id: "SET_2", name: "Other", pinned: false),
        ])

        XCTAssertThrowsError(
            try JSONDecoder().decode([LanraragiKit.Category].self, from: Data(#""categories""#.utf8))
        )
        XCTAssertThrowsError(
            try JSONDecoder().decode([LanraragiKit.Category].self, from: Data(#"{"error":"msg"}"#.utf8))
        )
    }

    func testPluginsRejectsUnexpectedObjectShape() {
        XCTAssertThrowsError(
            try LANraragiClient.decodePluginsResponse(from: Data(#"{"error":"server error"}"#.utf8))
        ) { error in
            assertDecodingError(error)
        }
    }

    func testPluginParameterPreservesNumericZeroAndOneDistinctFromBooleans() throws {
        let json = """
        [
          {
            "id": "demo",
            "name": "Demo",
            "parameters": [
              {"name": "delay", "type": "int", "default_value": 1, "value": 0},
              {"name": "enabled", "type": "bool", "default_value": true, "value": false}
            ]
          }
        ]
        """
        let plugins = try LANraragiClient.decodePluginsResponse(from: Data(json.utf8))
        let params = try XCTUnwrap(plugins.first?.parameters)
        XCTAssertEqual(params.count, 2)
        XCTAssertEqual(params[0].defaultValue, "1")
        XCTAssertEqual(params[0].value, "0")
        XCTAssertEqual(params[1].defaultValue, "true")
        XCTAssertEqual(params[1].value, "false")
    }

    func testPluginParameterTreatsJSONNullAsNilAndUsesFallbacks() throws {
        let json = """
        [
          {
            "id": "demo",
            "name": "Demo",
            "parameters": [
              {"name": "cookie", "default_value": null, "desc": null},
              {"name": "fallback", "default_value": null, "default": "abc", "desc": null, "description": "Fallback help"}
            ]
          }
        ]
        """
        let plugins = try LANraragiClient.decodePluginsResponse(from: Data(json.utf8))
        let params = try XCTUnwrap(plugins.first?.parameters)
        XCTAssertEqual(params.count, 2)
        XCTAssertNil(params[0].defaultValue)
        XCTAssertNil(params[0].description)
        XCTAssertEqual(params[1].defaultValue, "abc")
        XCTAssertEqual(params[1].description, "Fallback help")
    }

    func testTankoubonListRejectsMissingOrInvalidResult() throws {
        XCTAssertThrowsError(
            try JSONDecoder().decode(TankoubonList.self, from: Data(#"{"error":"database busy"}"#.utf8))
        )
        XCTAssertThrowsError(
            try JSONDecoder().decode(TankoubonList.self, from: Data(#"{"result":"not-an-array"}"#.utf8))
        )
        let valid = try JSONDecoder().decode(TankoubonList.self, from: Data(#"{"result":[],"total":0,"filtered":0}"#.utf8))
        XCTAssertTrue(valid.result.isEmpty)
    }

    func testQueuedPluginJobDecodesStrictlyAndRejectsGuessedIDs() throws {
        let valid = try LANraragiClient.decodeQueuedPluginJob(
            from: Data(#"{"operation":"queue_plugin","success":1,"job":42}"#.utf8)
        )
        XCTAssertEqual(valid, MinionJob(job: 42))

        XCTAssertThrowsError(
            try LANraragiClient.decodeQueuedPluginJob(from: Data(#"{"error":"Failed job 99","id":5}"#.utf8))
        ) { error in
            assertDecodingError(error)
        }
        XCTAssertThrowsError(
            try LANraragiClient.decodeQueuedPluginJob(from: Data(#"{"job":0}"#.utf8))
        ) { error in
            assertDecodingError(error)
        }
    }
}
