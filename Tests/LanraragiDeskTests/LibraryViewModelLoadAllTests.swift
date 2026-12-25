import Foundation
import LanraragiKit
import XCTest
@testable import LanraragiDesk

@MainActor
final class LibraryViewModelLoadAllTests: XCTestCase {
    func testImmediateFailureStopsAfterOneRequestAndAllowsLaterRetry() async {
        let loader = ScriptedLoadAllPageLoader(steps: [
            .failure,
            .page(arcids: ["recovered"], recordsFiltered: 1),
        ])
        let viewModel = makeViewModel(loader: loader)

        let selected = await viewModel.loadAll(profile: makeProfile())
        let failedRequestCount = await loader.requestCount

        XCTAssertEqual(selected, [])
        XCTAssertEqual(failedRequestCount, 1)
        XCTAssertNotNil(viewModel.errorText)

        let retryOutcome = await viewModel.loadMore(profile: makeProfile())
        let requestCountAfterRetry = await loader.requestCount
        XCTAssertEqual(retryOutcome, .reachedEnd)
        XCTAssertEqual(viewModel.arcids, ["recovered"])
        XCTAssertEqual(requestCountAfterRetry, 2)
    }

    func testFailureAfterOnePageReturnsPartialResultsWithoutRetrying() async {
        let loader = ScriptedLoadAllPageLoader(steps: [
            .page(arcids: ["first"], recordsFiltered: 3),
            .failure,
        ])
        let viewModel = makeViewModel(loader: loader)

        let selected = await viewModel.loadAll(profile: makeProfile())
        let requestCount = await loader.requestCount

        XCTAssertEqual(selected, ["first"])
        XCTAssertEqual(viewModel.arcids, ["first"])
        XCTAssertEqual(requestCount, 2)
        XCTAssertNotNil(viewModel.errorText)
    }

    func testSuccessPaginatesUntilTheServerReportedTotalIsLoaded() async {
        let loader = ScriptedLoadAllPageLoader(steps: [
            .page(arcids: ["first", "second"], recordsFiltered: 3),
            .page(arcids: ["third"], recordsFiltered: 3),
        ])
        let viewModel = makeViewModel(loader: loader)

        let selected = await viewModel.loadAll(profile: makeProfile())
        let requestCount = await loader.requestCount
        let requestStarts = await loader.requestStarts

        XCTAssertEqual(selected, ["first", "second", "third"])
        XCTAssertEqual(requestCount, 2)
        XCTAssertEqual(requestStarts, [0, 2])
        XCTAssertNil(viewModel.errorText)
    }

    func testAlreadyLoadingGenerationMakesLoadAllReturnWithoutSpinning() async {
        let loader = ControlledLibraryPageLoader()
        let viewModel = makeViewModel(loader: loader)
        let profile = makeProfile()

        let pendingLoad = Task { await viewModel.loadMore(profile: profile) }
        await loader.waitForRequestCount(1)

        let selected = await viewModel.loadAll(profile: profile)
        let requestCount = await loader.requestCount

        XCTAssertEqual(selected, [])
        XCTAssertEqual(requestCount, 1)

        await loader.succeed(call: 0, arcids: ["first"], recordsFiltered: 1)
        let pendingOutcome = await pendingLoad.value
        XCTAssertEqual(pendingOutcome, .reachedEnd)
    }

    func testRefreshDuringLoadAllTerminatesOldGenerationWithoutSelectingNewResults() async {
        let loader = ControlledLibraryPageLoader()
        let viewModel = makeViewModel(loader: loader)
        let profile = makeProfile()

        viewModel.query = "old"
        let oldLoadAll = Task { await viewModel.loadAll(profile: profile) }
        await loader.waitForRequestCount(1)

        viewModel.query = "new"
        viewModel.refresh(profile: profile)
        await loader.waitForRequestCount(2)

        await loader.succeed(call: 0, arcids: ["stale"], recordsFiltered: 2)
        let oldSelection = await oldLoadAll.value
        let requestCount = await loader.requestCount

        XCTAssertEqual(oldSelection, [])
        XCTAssertEqual(requestCount, 2)

        await loader.succeed(call: 1, arcids: ["current"], recordsFiltered: 1)
        let refreshed = await eventually { viewModel.arcids == ["current"] && !viewModel.isLoading }
        XCTAssertTrue(refreshed)
        XCTAssertEqual(viewModel.arcids, ["current"])
    }

    func testCancellationStopsLoadAllWithoutApplyingLateResponse() async {
        let loader = ControlledLibraryPageLoader()
        let viewModel = makeViewModel(loader: loader)
        let profile = makeProfile()

        let loadAll = Task { await viewModel.loadAll(profile: profile) }
        await loader.waitForRequestCount(1)
        loadAll.cancel()
        await loader.succeed(call: 0, arcids: ["late"], recordsFiltered: 2)
        let selected = await loadAll.value
        let requestCount = await loader.requestCount

        XCTAssertEqual(selected, [])
        XCTAssertTrue(viewModel.arcids.isEmpty)
        XCTAssertEqual(requestCount, 1)
        XCTAssertNil(viewModel.errorText)
    }

    func testLoadAllWithOutcomeFiltersTankoubonIDsAndReportsPartialFailure() async {
        let completedLoader = ScriptedLoadAllPageLoader(steps: [
            .page(arcids: ["arc-1", "TANK_1234", "arc-2"], recordsFiltered: 3),
        ])
        let completedVM = makeViewModel(loader: completedLoader)
        let completedResult = await completedVM.loadAllWithOutcome(profile: makeProfile())

        XCTAssertEqual(completedResult.outcome, .completed)
        XCTAssertEqual(completedResult.arcids, ["arc-1", "TANK_1234", "arc-2"])
        XCTAssertEqual(completedResult.selectableArcids, ["arc-1", "arc-2"])

        let partialLoader = ScriptedLoadAllPageLoader(steps: [
            .page(arcids: ["arc-1", "TANK_999"], recordsFiltered: 4),
            .failure,
        ])
        let partialVM = makeViewModel(loader: partialLoader)
        let partialResult = await partialVM.loadAllWithOutcome(profile: makeProfile())

        XCTAssertEqual(partialResult.outcome, .partialFailure)
        XCTAssertEqual(partialResult.selectableArcids, ["arc-1"])
    }

    private func makeViewModel(loader: ScriptedLoadAllPageLoader) -> LibraryViewModel {
        LibraryViewModel(pageLoader: { _, request in
            try await loader.load(request: request)
        })
    }

    private func makeViewModel(loader: ControlledLibraryPageLoader) -> LibraryViewModel {
        LibraryViewModel(pageLoader: { _, request in
            try await loader.load(request: request)
        })
    }
}

private enum LoadAllTestError: Error, Sendable {
    case failure
}

private actor ScriptedLoadAllPageLoader {
    typealias Request = LibraryViewModel.SearchRequest
    typealias Result = LibraryViewModel.PageLoadResult

    enum Step: Sendable {
        case page(arcids: [String], recordsFiltered: Int)
        case failure
    }

    private var steps: [Step]
    private var requests: [Request] = []

    init(steps: [Step]) {
        self.steps = steps
    }

    var requestCount: Int { requests.count }
    var requestStarts: [Int] { requests.map(\.start) }

    func load(request: Request) throws -> Result {
        requests.append(request)
        guard !steps.isEmpty else { throw LoadAllTestError.failure }

        switch steps.removeFirst() {
        case let .page(arcids, recordsFiltered):
            return Self.result(arcids: arcids, recordsFiltered: recordsFiltered)
        case .failure:
            throw LoadAllTestError.failure
        }
    }

    private static func result(arcids: [String], recordsFiltered: Int) -> Result {
        Result(response: ArchiveSearch(
            data: arcids.map(ArchiveIdOnly.init),
            recordsFiltered: recordsFiltered,
            recordsTotal: recordsFiltered
        ))
    }
}
