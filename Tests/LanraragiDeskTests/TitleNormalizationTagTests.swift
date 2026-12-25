import XCTest
@testable import LanraragiDesk

final class TitleNormalizationTagTests: XCTestCase {
    func testAdjustTagsDoesNotSplitOriginalTitleContainingCommas() {
        let adjusted = TitleNormalizationRunService.adjustTags(
            tags: "artist:foo",
            originalTitle: "Senpai, Daisuki",
            detectedLanguage: "romanji"
        )

        let tokens = TagParsing.tokens(adjusted)
        XCTAssertEqual(
            tokens,
            ["artist:foo", "language:japanese", "romanji_title:Senpai， Daisuki"]
        )
    }
}
