import Foundation
import XCTest
@testable import LanraragiDesk

final class TagParsingTimestampTests: XCTestCase {
    func testDateAddedParsesUnixSeconds() throws {
        let date = try XCTUnwrap(TagParsing.parseDateAddedTag("artist:test, date_added:1712345678"))
        XCTAssertEqual(date.timeIntervalSince1970, 1_712_345_678, accuracy: 0.001)
    }

    func testDateAddedParsesUnixMilliseconds() throws {
        let date = try XCTUnwrap(TagParsing.parseDateAddedTag("date_added:1712345678123"))
        XCTAssertEqual(date.timeIntervalSince1970, 1_712_345_678.123, accuracy: 0.001)
    }

    func testOneTrillionBoundaryRetainsExistingSecondsBehavior() throws {
        let date = try XCTUnwrap(TagParsing.parseDateAddedTag("date_added:1000000000000"))
        XCTAssertEqual(date.timeIntervalSince1970, 1_000_000_000_000, accuracy: 0.001)
    }

    func testDateAddedTrimsWhitespaceAndQuotes() throws {
        let date = try XCTUnwrap(TagParsing.parseDateAddedTag(" date_added :  '1712345678123' "))
        XCTAssertEqual(date.timeIntervalSince1970, 1_712_345_678.123, accuracy: 0.001)
    }

    func testMalformedDateAddedReturnsNil() {
        XCTAssertNil(TagParsing.parseDateAddedTag("artist:test, date_added:not-a-date"))
    }

    func testNegativeUnixSecondsRemainParseable() throws {
        let date = try XCTUnwrap(TagParsing.parseDateAddedTag("date_added:-1"))
        XCTAssertEqual(date.timeIntervalSince1970, -1, accuracy: 0.001)
    }

    func testDateOnlyTagFormatsCalendarDayWithoutWestOfUTCShift() throws {
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let enUS = Locale(identifier: "en_US_POSIX")

        XCTAssertEqual(
            TagParsing.formatDateTagValue("2024-01-05", timeZone: newYork, locale: enUS),
            "Jan 5, 2024"
        )
        XCTAssertEqual(
            TagParsing.formatDateTagValue("2024/01/05", timeZone: newYork, locale: enUS),
            "Jan 5, 2024"
        )
        XCTAssertEqual(
            TagParsing.formatDateTagValue("1704412800", timeZone: newYork, locale: enUS),
            "Jan 4, 2024"
        )
    }

    func testTagSuggestionSettingsUseSharedDefaultsWhenUnsetAndPreserveStoredZero() throws {
        let suiteName = "AppSettingsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let unset = AppSettings.tagSuggestionSettings(defaults: defaults)
        XCTAssertEqual(unset.minWeight, 2)
        XCTAssertEqual(unset.ttlSeconds, 24 * 60 * 60)

        defaults.set(0, forKey: AppSettings.tagMinWeightKey)
        defaults.set(6, forKey: AppSettings.tagTTLHoursKey)

        let stored = AppSettings.tagSuggestionSettings(defaults: defaults)
        XCTAssertEqual(stored.minWeight, 0)
        XCTAssertEqual(stored.ttlSeconds, 6 * 60 * 60)
    }
}
