import Foundation
import LanraragiKit
import XCTest
@testable import LanraragiDesk

@MainActor
final class PairPagesStateTests: XCTestCase {
    func testLateResultForCancelledPreviousPairIsDropped() async throws {
        let probe = GatedPagesProbe()
        let loader = ArchiveLoader(fetchOverrides: ArchiveLoaderFetchOverrides(
            metadata: { arcid in ArchiveMetadata(arcid: arcid) },
            archiveFiles: { arcid, _ in
                await probe.fetch(arcid: arcid)
            },
            absoluteURL: { raw in URL(string: raw)! },
            bytes: { _ in Data() }
        ))
        let profile = Profile(name: "Test", baseURL: URL(string: "https://example.test")!)
        let state = PairPagesState()

        let firstPairTask = Task {
            await state.load(profile: profile, arcidA: "pair1-a", arcidB: "pair1-b", archives: loader)
        }
        await probe.waitUntilStarted(arcid: "pair1-a")
        await probe.waitUntilStarted(arcid: "pair1-b")

        firstPairTask.cancel()

        let secondPairTask = Task {
            await state.load(profile: profile, arcidA: "pair2-a", arcidB: "pair2-b", archives: loader)
        }
        await probe.waitUntilStarted(arcid: "pair2-a")
        await probe.waitUntilStarted(arcid: "pair2-b")

        await probe.complete(arcid: "pair2-a", pages: [
            "https://example.test/pair2-a-1.jpg",
            "https://example.test/pair2-a-2.jpg"
        ])
        await probe.complete(arcid: "pair2-b", pages: [
            "https://example.test/pair2-b-1.jpg",
            "https://example.test/pair2-b-2.jpg"
        ])
        await secondPairTask.value

        XCTAssertEqual(state.pagesA.map(\.absoluteString), [
            "https://example.test/pair2-a-1.jpg",
            "https://example.test/pair2-a-2.jpg"
        ])
        XCTAssertEqual(state.pagesB.map(\.absoluteString), [
            "https://example.test/pair2-b-1.jpg",
            "https://example.test/pair2-b-2.jpg"
        ])

        await probe.complete(arcid: "pair1-a", pages: [
            "https://example.test/pair1-a-1.jpg",
            "https://example.test/pair1-a-2.jpg"
        ])
        await probe.complete(arcid: "pair1-b", pages: [
            "https://example.test/pair1-b-1.jpg",
            "https://example.test/pair1-b-2.jpg"
        ])
        await firstPairTask.value

        XCTAssertEqual(state.pagesA.map(\.absoluteString), [
            "https://example.test/pair2-a-1.jpg",
            "https://example.test/pair2-a-2.jpg"
        ])
        XCTAssertEqual(state.pagesB.map(\.absoluteString), [
            "https://example.test/pair2-b-1.jpg",
            "https://example.test/pair2-b-2.jpg"
        ])
    }

    func testCancelledPairLoadDoesNotAssignPagesEvenWithoutSubsequentLoad() async throws {
        let probe = GatedPagesProbe()
        let loader = ArchiveLoader(fetchOverrides: ArchiveLoaderFetchOverrides(
            metadata: { arcid in ArchiveMetadata(arcid: arcid) },
            archiveFiles: { arcid, _ in
                await probe.fetch(arcid: arcid)
            },
            absoluteURL: { raw in URL(string: raw)! },
            bytes: { _ in Data() }
        ))
        let profile = Profile(name: "Test", baseURL: URL(string: "https://example.test")!)
        let state = PairPagesState()

        let task = Task {
            await state.load(profile: profile, arcidA: "only-a", arcidB: "only-b", archives: loader)
        }
        await probe.waitUntilStarted(arcid: "only-a")
        await probe.waitUntilStarted(arcid: "only-b")

        task.cancel()

        await probe.complete(arcid: "only-a", pages: [
            "https://example.test/only-a-1.jpg",
            "https://example.test/only-a-2.jpg"
        ])
        await probe.complete(arcid: "only-b", pages: [
            "https://example.test/only-b-1.jpg",
            "https://example.test/only-b-2.jpg"
        ])
        await task.value

        XCTAssertTrue(state.pagesA.isEmpty)
        XCTAssertTrue(state.pagesB.isEmpty)
    }

    func testNextPairSkipsSubsequentPairsRemovedByDeletingArchive() {
        let ab = DuplicateScanResult.Pair(arcidA: "A", arcidB: "B", reason: .exactCover)
        let ac = DuplicateScanResult.Pair(arcidA: "A", arcidB: "C", reason: .exactCover)
        let de = DuplicateScanResult.Pair(arcidA: "D", arcidB: "E", reason: .exactCover)
        let ordered = [ab, ac, de]

        XCTAssertEqual(
            PairReviewNavigation.nextPair(after: ab, in: ordered, excludingArcid: "A"),
            de
        )
        XCTAssertEqual(
            PairReviewNavigation.nextPair(after: ab, in: ordered, excludingArcid: nil),
            ac
        )
    }

    func testPairMetadataLoaderLoadsSidesIndependentlyAndReportsNonCancellationFailures() async {
        let partial = await PairMetadataLoader.load(
            arcidA: "left",
            arcidB: "right",
            fetch: { arcid in
                if arcid == "left" {
                    throw LANraragiError.httpStatus(500, body: nil)
                }
                return ArchiveMetadata(arcid: arcid, title: "Right Title")
            }
        )
        XCTAssertNil(partial.metaA)
        XCTAssertEqual(partial.metaB?.title, "Right Title")
        XCTAssertEqual(partial.errorMessage, "Metadata failed to load: left (HTTP 500)")

        let cancelled = await PairMetadataLoader.load(
            arcidA: "left",
            arcidB: "right",
            fetch: { _ in throw CancellationError() }
        )
        XCTAssertNil(cancelled.metaA)
        XCTAssertNil(cancelled.metaB)
        XCTAssertNil(cancelled.errorMessage)
    }
}

private actor GatedPagesProbe {
    private var started: Set<String> = []
    private var startWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var completions: [String: CheckedContinuation<ArchiveFilesResponse, Never>] = [:]
    private var precompleted: [String: ArchiveFilesResponse] = [:]

    func fetch(arcid: String) async -> ArchiveFilesResponse {
        started.insert(arcid)
        if let waiters = startWaiters.removeValue(forKey: arcid) {
            for waiter in waiters {
                waiter.resume()
            }
        }
        if let response = precompleted.removeValue(forKey: arcid) {
            return response
        }
        return await withCheckedContinuation { continuation in
            completions[arcid] = continuation
        }
    }

    func waitUntilStarted(arcid: String) async {
        if started.contains(arcid) { return }
        await withCheckedContinuation { continuation in
            startWaiters[arcid, default: []].append(continuation)
        }
    }

    func complete(arcid: String, pages: [String]) {
        let response = ArchiveFilesResponse(pages: pages)
        if let continuation = completions.removeValue(forKey: arcid) {
            continuation.resume(returning: response)
        } else {
            precompleted[arcid] = response
        }
    }
}
