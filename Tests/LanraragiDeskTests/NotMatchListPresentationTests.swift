import AppKit
import XCTest
import LanraragiKit
@testable import LanraragiDesk

@MainActor
final class NotMatchListPresentationTests: XCTestCase {
    private let pairs = [
        IndexStore.NotDuplicatePair(arcidA: "alpha-10", arcidB: "zeta-30", createdAt: 1_725_228_000_000),
        IndexStore.NotDuplicatePair(arcidA: "beta-20", arcidB: "delta-10", createdAt: 1_725_314_400_000),
        IndexStore.NotDuplicatePair(arcidA: "alpha-20", arcidB: "gamma-20", createdAt: 1_725_314_400_000)
    ]

    func testFiltersByEitherArchiveIDUsingAllSearchTokens() {
        let leftMatches = results(query: "alpha")
        XCTAssertEqual(leftMatches.map(\.arcidA), ["alpha-20", "alpha-10"])

        let rightMatches = results(query: "delta-10")
        XCTAssertEqual(rightMatches.map(\.arcidA), ["beta-20"])

        let tokenMatch = results(query: "alpha, gamma")
        XCTAssertEqual(tokenMatch.map(\.arcidA), ["alpha-20"])
    }

    func testFiltersByVisibleCreatedTextAndRawTimestamp() {
        let pair = pairs[0]
        let visibleText = NotMatchListPresentation.createdText(for: pair)
        let isoDate = String(
            ISO8601DateFormatter()
                .string(from: NotMatchListPresentation.createdDate(for: pair))
                .prefix(10)
        )

        XCTAssertEqual(results(query: visibleText), [pair])
        XCTAssertEqual(results(query: String(pair.createdAt)), [pair])
        XCTAssertEqual(results(query: isoDate), [pair])
    }

    func testFullFieldMatchTakesPrecedenceOverTokensAcrossUnrelatedFields() {
        let target = pairs[0]
        let query = NotMatchListPresentation.createdText(for: target)
        let queryTokens = query
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace || $0 == "," })
            .map(String.init)
        let decoy = IndexStore.NotDuplicatePair(
            arcidA: queryTokens.enumerated()
                .filter { $0.offset.isMultiple(of: 2) }
                .map(\.element)
                .joined(separator: "-"),
            arcidB: queryTokens.enumerated()
                .filter { !$0.offset.isMultiple(of: 2) }
                .map(\.element)
                .joined(separator: "-"),
            createdAt: target.createdAt + 86_400_000
        )

        XCTAssertEqual(
            results(in: [target, decoy], query: query),
            [target],
            "A pasted display value must not match a row that only contains its tokens across other fields"
        )
    }

    func testSortsCreatedInEitherDirectionWithDeterministicTies() {
        XCTAssertEqual(
            results(sortColumn: .created, ascending: false).map(\.arcidA),
            ["alpha-20", "beta-20", "alpha-10"]
        )
        XCTAssertEqual(
            results(sortColumn: .created, ascending: true).map(\.arcidA),
            ["alpha-10", "alpha-20", "beta-20"]
        )
    }

    func testSortsEachArchiveIDColumnInEitherDirection() {
        XCTAssertEqual(
            results(sortColumn: .leftArchiveID, ascending: true).map(\.arcidA),
            ["alpha-10", "alpha-20", "beta-20"]
        )
        XCTAssertEqual(
            results(sortColumn: .leftArchiveID, ascending: false).map(\.arcidA),
            ["beta-20", "alpha-20", "alpha-10"]
        )
        XCTAssertEqual(
            results(sortColumn: .rightArchiveID, ascending: true).map(\.arcidB),
            ["delta-10", "gamma-20", "zeta-30"]
        )
        XCTAssertEqual(
            results(sortColumn: .rightArchiveID, ascending: false).map(\.arcidB),
            ["zeta-30", "gamma-20", "delta-10"]
        )
    }

    func testCopyToPasteboardClearsContentsAndWritesString() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        pasteboard.setString("previous", forType: .string)
        let beforeCount = pasteboard.changeCount

        let ok = NotMatchesView.copyToPasteboard("arc-left-123", pasteboard: pasteboard)

        XCTAssertTrue(ok)
        XCTAssertGreaterThan(pasteboard.changeCount, beforeCount)
        XCTAssertEqual(pasteboard.string(forType: .string), "arc-left-123")
    }

    func testMarkNotDuplicateFailureSetsNotMatchRefreshErrorWithoutOverwritingScanStatus() {
        enum StoreFailure: Error { case locked }
        let profile = Profile(name: "Test", baseURL: URL(string: "https://example.test")!)
        let vm = DuplicateScanViewModel(indexDBURLProvider: { throw StoreFailure.locked })
        let pair = DuplicateScanResult.Pair(arcidA: "a", arcidB: "b", reason: .exactCover)

        let message = vm.markNotDuplicate(profile: profile, pair: pair)

        XCTAssertEqual(message?.hasPrefix("Failed to save exclusion: "), true)
        if case .failed = vm.status {
            XCTFail("Saving an exclusion must not overwrite scan status with .failed")
        }
        XCTAssertNotNil(vm.notMatchRefreshError)
    }

    func testMarkNotDuplicateRebuildsResultGroups() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuplicateScanGroups-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("index.sqlite")

        let profile = Profile(name: "Test", baseURL: URL(string: "https://example.test")!)
        let vm = DuplicateScanViewModel(indexDBURLProvider: { dbURL })
        let pair = DuplicateScanResult.Pair(arcidA: "a", arcidB: "b", reason: .exactCover)
        let stats = DuplicateScanStats(
            archives: 2,
            exactGroups: 1,
            skippedExactGroups: 0,
            approximateCandidates: 0,
            approximateEdges: 0,
            skippedBuckets: 0,
            excludedNotDuplicates: 0,
            excludedSameTankoubon: 0,
            durationSeconds: 0.1
        )
        vm.result = DuplicateScanResult(groups: [["a", "b"]], pairs: [pair], stats: stats)

        vm.markNotDuplicate(profile: profile, pair: pair)

        XCTAssertEqual(vm.result?.pairs, [])
        XCTAssertEqual(vm.result?.groups, [])
    }

    func testPruningStaleNotMatchesDoesNotRestorePairRemovedDuringChecks() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DuplicateScanPrune-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("index.sqlite")

        let profile = Profile(name: "Test", baseURL: URL(string: "https://example.test")!)
        let store = try IndexStore(configuration: .init(url: dbURL))
        _ = try store.addNotDuplicatePair(profileID: profile.id, arcidA: "stale", arcidB: "kept", createdAt: 100)
        let userRemoved = try store.addNotDuplicatePair(profileID: profile.id, arcidA: "live-1", arcidB: "live-2", createdAt: 200)

        let gate = ExistsCheckGate()
        let vm = DuplicateScanViewModel(
            indexDBURLProvider: { dbURL },
            archiveExistsCheck: { _, arcid in
                await gate.check(arcid: arcid)
            }
        )

        let refreshTask = Task {
            await vm.loadAndPruneNotDuplicatePairs(profile: profile)
        }
        await gate.waitUntilChecked(count: 4)

        vm.removeNotDuplicatePair(profile: profile, pair: userRemoved)
        await gate.finish(missing: ["stale"])
        await refreshTask.value

        XCTAssertEqual(vm.notMatches, [])
    }

    private func results(
        query: String = "",
        sortColumn: NotMatchSortColumn = .created,
        ascending: Bool = false
    ) -> [IndexStore.NotDuplicatePair] {
        results(
            in: pairs,
            query: query,
            sortColumn: sortColumn,
            ascending: ascending
        )
    }

    private func results(
        in pairs: [IndexStore.NotDuplicatePair],
        query: String = "",
        sortColumn: NotMatchSortColumn = .created,
        ascending: Bool = false
    ) -> [IndexStore.NotDuplicatePair] {
        NotMatchListPresentation.filterAndSort(
            pairs,
            query: query,
            sortColumn: sortColumn,
            ascending: ascending
        )
    }
}

private actor ExistsCheckGate {
    private var pending: [(String, CheckedContinuation<Bool, Never>)] = []
    private var targetCount: Int?
    private var readyWaiter: CheckedContinuation<Void, Never>?

    func check(arcid: String) async -> Bool {
        await withCheckedContinuation { continuation in
            pending.append((arcid, continuation))
            if let targetCount, pending.count >= targetCount, let waiter = readyWaiter {
                readyWaiter = nil
                self.targetCount = nil
                waiter.resume()
            }
        }
    }

    func waitUntilChecked(count: Int) async {
        if pending.count >= count { return }
        targetCount = count
        await withCheckedContinuation { continuation in
            readyWaiter = continuation
        }
    }

    func finish(missing: Set<String>) {
        let items = pending
        pending = []
        for (arcid, continuation) in items {
            continuation.resume(returning: !missing.contains(arcid))
        }
    }
}
