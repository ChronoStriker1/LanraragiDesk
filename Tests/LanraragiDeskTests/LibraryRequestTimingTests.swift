import Foundation
import LanraragiKit
import XCTest
@testable import LanraragiDesk

final class LibraryRequestTimingTests: XCTestCase {
    func testDurationFormattingUsesReadableScales() {
        XCTAssertEqual(LibraryRequestTimingFormatter.duration(.milliseconds(482)), "482 ms")
        XCTAssertEqual(LibraryRequestTimingFormatter.duration(.milliseconds(1_234)), "1.23 s")
        XCTAssertEqual(LibraryRequestTimingFormatter.duration(.milliseconds(12_340)), "12.3 s")
        XCTAssertEqual(LibraryRequestTimingFormatter.duration(.milliseconds(62_500)), "1m 2.5 s")
    }

    func testDurationFormattingPromotesUnitsAcrossRoundingBoundaries() {
        XCTAssertEqual(LibraryRequestTimingFormatter.duration(.microseconds(999_600)), "1.00 s")
        XCTAssertEqual(LibraryRequestTimingFormatter.duration(.milliseconds(9_996)), "10.0 s")
        XCTAssertEqual(LibraryRequestTimingFormatter.duration(.milliseconds(59_970)), "1m 0.0 s")
        XCTAssertEqual(LibraryRequestTimingFormatter.duration(.milliseconds(119_970)), "2m 0.0 s")
    }

    func testPageLoadClassificationBoundaries() {
        XCTAssertEqual(LibraryRequestTimingOperation.pageLoad(start: 0, query: "artist:test"), .search)
        XCTAssertEqual(LibraryRequestTimingOperation.pageLoad(start: 0, query: "  \n  "), .archivePage)
        XCTAssertEqual(LibraryRequestTimingOperation.pageLoad(start: 100, query: "artist:test"), .archivePage)
    }

    func testHistoryIsNewestFirstAndBounded() {
        var history = LibraryRequestTimingHistory(capacity: 2)
        let first = timing(id: 1, operation: .search, outcome: .succeeded)
        let second = timing(id: 2, operation: .archivePage, outcome: .failed)
        let third = timing(id: 3, operation: .metadataRefresh, outcome: .superseded)

        history.record(first)
        history.record(second)
        history.record(third)

        XCTAssertEqual(history.entries, [third, second])
        XCTAssertEqual(history.entries.map(\.outcome), [.superseded, .failed])
    }

    private func timing(
        id: UInt8,
        operation: LibraryRequestTimingOperation,
        outcome: LibraryRequestTimingOutcome
    ) -> LibraryRequestTiming {
        LibraryRequestTiming(
            id: UUID(uuid: (id, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)),
            operation: operation,
            duration: .milliseconds(Int64(id)),
            outcome: outcome,
            completedAt: Date(timeIntervalSince1970: TimeInterval(id))
        )
    }
}

@MainActor
final class LibraryRequestTimingGenerationTests: XCTestCase {
    func testStaleSuccessIsRecordedAsSupersededAndCurrentSuccessRemainsLatest() async {
        let loader = ControlledLibraryPageLoader()
        let viewModel = makeViewModel(loader: loader)
        let profile = makeProfile()

        viewModel.query = "old search"
        let oldLoad = Task { await viewModel.loadMore(profile: profile) }
        await loader.waitForRequestCount(1)

        viewModel.query = "new search"
        viewModel.refresh(profile: profile)
        await loader.waitForRequestCount(2)

        await loader.succeed(call: 0, arcids: ["stale"], recordsFiltered: 1)
        _ = await oldLoad.value
        XCTAssertEqual(viewModel.requestTimingHistory.entries.first?.outcome, .superseded)

        await loader.succeed(call: 1, arcids: ["current"], recordsFiltered: 1)
        let finished = await eventually {
            viewModel.arcids == ["current"] && !viewModel.isLoading
        }
        XCTAssertTrue(finished)
        XCTAssertEqual(viewModel.requestTimingHistory.entries.map(\.outcome), [.succeeded, .superseded])
        XCTAssertEqual(viewModel.requestTimingHistory.entries.map(\.operation), [.search, .search])
    }

    func testFailureOutcomeIsRetained() async {
        let loader = ControlledLibraryPageLoader()
        let viewModel = makeViewModel(loader: loader)
        let profile = makeProfile()

        let failedLoad = Task { await viewModel.loadMore(profile: profile) }
        await loader.waitForRequestCount(1)
        await loader.fail(call: 0)
        _ = await failedLoad.value
        XCTAssertEqual(viewModel.requestTimingHistory.entries.first?.outcome, .failed)
    }

    func testTaskCancellationIsRecordedAsCancelled() async {
        let loader = ControlledLibraryPageLoader()
        let viewModel = makeViewModel(loader: loader)
        let profile = makeProfile()

        let cancelledLoad = Task { await viewModel.loadMore(profile: profile) }
        await loader.waitForRequestCount(1)
        cancelledLoad.cancel()
        await loader.succeed(call: 0, arcids: ["ignored"], recordsFiltered: 1)
        let outcome = await cancelledLoad.value

        XCTAssertEqual(outcome, .cancelledOrStale)
        XCTAssertTrue(viewModel.arcids.isEmpty)
        XCTAssertFalse(viewModel.isLoading)
        XCTAssertEqual(viewModel.requestTimingHistory.entries.map(\.outcome), [.cancelled])
    }

    func testCancellationErrorIsRecordedAsCancelled() async {
        let loader = ControlledLibraryPageLoader()
        let viewModel = makeViewModel(loader: loader)
        let profile = makeProfile()

        let load = Task { await viewModel.loadMore(profile: profile) }
        await loader.waitForRequestCount(1)
        await loader.fail(call: 0, error: CancellationError())
        let outcome = await load.value

        XCTAssertEqual(outcome, .cancelledOrStale)
        XCTAssertFalse(viewModel.isLoading)
        XCTAssertNil(viewModel.errorText)
        XCTAssertEqual(viewModel.requestTimingHistory.entries.map(\.outcome), [.cancelled])
    }

    private func makeViewModel(loader: ControlledLibraryPageLoader) -> LibraryViewModel {
        LibraryViewModel(pageLoader: { _, request in
            try await loader.load(request: request)
        })
    }
}
