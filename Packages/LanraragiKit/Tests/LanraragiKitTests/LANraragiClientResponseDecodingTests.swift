import XCTest
@testable import LanraragiKit

final class LANraragiClientResponseDecodingTests: XCTestCase {
    func testArchiveTankoubonsRejectsMalformedJSON() {
        XCTAssertThrowsError(
            try LANraragiClient.decodeArchiveTankoubonsResponse(from: Data("not-json".utf8))
        ) { error in
            guard let clientError = error as? LANraragiError, case .decoding = clientError else {
                return XCTFail("Expected decoding error, got \(error)")
            }
        }
    }

    func testArchiveTankoubonsRejectsMissingArray() {
        XCTAssertThrowsError(
            try LANraragiClient.decodeArchiveTankoubonsResponse(from: Data(#"{"tankoubons":"bad"}"#.utf8))
        ) { error in
            guard let clientError = error as? LANraragiError, case .decoding = clientError else {
                return XCTFail("Expected decoding error, got \(error)")
            }
        }
    }

    func testStampedPagesAcceptsNumericStringsAndSorts() throws {
        let data = Data(#"{"result":["12",2,7]}"#.utf8)
        XCTAssertEqual(try LANraragiClient.decodeStampedPagesResponse(from: data), [2, 7, 12])
    }

    func testStampedPagesRejectsInvalidValues() {
        let data = Data(#"{"result":[1,"page-two"]}"#.utf8)
        XCTAssertThrowsError(try LANraragiClient.decodeStampedPagesResponse(from: data)) { error in
            guard let clientError = error as? LANraragiError, case .decoding = clientError else {
                return XCTFail("Expected decoding error, got \(error)")
            }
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
            guard let clientError = error as? LANraragiError, case .decoding = clientError else {
                return XCTFail("Expected decoding error, got \(error)")
            }
        }
    }

    func testCategoriesRejectsUnexpectedTopLevelShape() {
        XCTAssertThrowsError(
            try LANraragiClient.decodeCategoriesResponse(from: Data(#""categories""#.utf8))
        ) { error in
            guard let clientError = error as? LANraragiError, case .decoding = clientError else {
                return XCTFail("Expected decoding error, got \(error)")
            }
        }
    }

    func testPluginsRejectsUnexpectedObjectShape() {
        XCTAssertThrowsError(
            try LANraragiClient.decodePluginsResponse(from: Data(#"{"error":"server error"}"#.utf8))
        ) { error in
            guard let clientError = error as? LANraragiError, case .decoding = clientError else {
                return XCTFail("Expected decoding error, got \(error)")
            }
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
}
