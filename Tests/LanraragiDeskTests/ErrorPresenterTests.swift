import Foundation
import XCTest
@testable import LanraragiDesk

final class ErrorPresenterTests: XCTestCase {
    private enum UnknownError: Error {
        case opaque
    }

    func testShortPresentsCodexServiceErrors() {
        XCTAssertEqual(
            ErrorPresenter.short(CodexCLITranslationService.ServiceError.notLoggedIn),
            "Codex is installed but not logged in. Run `codex login` first."
        )
        XCTAssertEqual(
            ErrorPresenter.short(CodexCLITranslationService.ServiceError.codexNotFound),
            "Codex CLI not found in PATH."
        )
    }

    func testShortPresentsArchiveLoaderMissingAPIKey() {
        XCTAssertEqual(
            ErrorPresenter.short(ArchiveLoader.ArchiveLoaderError.missingAPIKey),
            "API key missing"
        )
    }

    func testShortPresentsOpenAINSErrorAndTruncatesLongDescriptions() {
        let shortError = NSError(
            domain: "OpenAITranslationService",
            code: 429,
            userInfo: [NSLocalizedDescriptionKey: "Rate limit exceeded\nTry again later"]
        )
        XCTAssertEqual(
            ErrorPresenter.short(shortError),
            "Rate limit exceeded Try again later"
        )

        let longMessage = String(repeating: "a", count: 150)
        let longError = NSError(
            domain: "OpenAITranslationService",
            code: 500,
            userInfo: [NSLocalizedDescriptionKey: longMessage]
        )
        XCTAssertEqual(
            ErrorPresenter.short(longError),
            String(repeating: "a", count: 120) + "…"
        )

        let statusOnlyError = NSError(domain: "OpenAITranslationService", code: 502)
        XCTAssertEqual(ErrorPresenter.short(statusOnlyError), "HTTP 502")
    }

    func testShortFallsBackToErrorForOpaqueSwiftErrors() {
        XCTAssertEqual(ErrorPresenter.short(UnknownError.opaque), "Error")
    }
}
