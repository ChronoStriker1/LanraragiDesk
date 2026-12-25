import Foundation
import LanraragiKit
import XCTest
@testable import LanraragiDesk

@MainActor
final class MetadataWriteFreshnessTests: XCTestCase {
    func testTagBatchFetchesFreshServerMetadataBeforeWriting() async throws {
        let server = StubMetadataServer(initial: [
            "arc-1": ArchiveMetadata(
                arcid: "arc-1",
                title: "Old Title",
                tags: "tag:a",
                summary: "Old Summary"
            )
        ])
        let loader = server.makeLoader()
        let profile = Profile(name: "Test", baseURL: URL(string: "https://example.test")!)

        let cached = try await loader.metadata(profile: profile, arcid: "arc-1")
        XCTAssertEqual(cached.tags, "tag:a")

        await server.setMetadata(
            ArchiveMetadata(
                arcid: "arc-1",
                title: "Server Title",
                tags: "tag:a, tag:b",
                summary: "Server Summary"
            )
        )

        let outcome = try await TagBatchArchiveUpdater.apply(
            profile: profile,
            arcid: "arc-1",
            add: ["tag:c"],
            remove: [],
            archives: loader
        )

        guard case .updated(_, let afterTags) = outcome else {
            return XCTFail("Expected updated outcome, got \(outcome)")
        }
        XCTAssertEqual(afterTags, "tag:a, tag:b, tag:c")

        let writes = await server.writes
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes[0].title, "Server Title")
        XCTAssertEqual(writes[0].tags, "tag:a, tag:b, tag:c")
        XCTAssertEqual(writes[0].summary, "Server Summary")
    }

    func testTagBatchAbortsWriteWhenFreshFetchFails() async throws {
        let server = StubMetadataServer(initial: [
            "arc-1": ArchiveMetadata(
                arcid: "arc-1",
                title: "Cached Title",
                tags: "tag:a",
                summary: "Cached Summary"
            )
        ])
        let loader = server.makeLoader()
        let profile = Profile(name: "Test", baseURL: URL(string: "https://example.test")!)

        _ = try await loader.metadata(profile: profile, arcid: "arc-1")
        await server.setFetchError(StubServerError.offline)

        do {
            _ = try await TagBatchArchiveUpdater.apply(
                profile: profile,
                arcid: "arc-1",
                add: ["tag:c"],
                remove: [],
                archives: loader
            )
            XCTFail("Expected fresh metadata fetch error")
        } catch StubServerError.offline {
        }

        let writes = await server.writes
        XCTAssertTrue(writes.isEmpty)
    }
}

private enum StubServerError: Error {
    case notFound
    case offline
}

private actor StubMetadataServer {
    struct WriteRecord: Equatable, Sendable {
        let arcid: String
        let title: String
        let tags: String
        let summary: String
    }

    private var store: [String: ArchiveMetadata]
    private var fetchError: Error?
    private(set) var writes: [WriteRecord] = []

    init(initial: [String: ArchiveMetadata]) {
        self.store = initial
    }

    func setMetadata(_ meta: ArchiveMetadata) {
        store[meta.arcid] = meta
    }

    func setFetchError(_ error: Error?) {
        fetchError = error
    }

    func get(arcid: String) throws -> ArchiveMetadata {
        if let fetchError { throw fetchError }
        guard let meta = store[arcid] else { throw StubServerError.notFound }
        return meta
    }

    func put(arcid: String, title: String, tags: String, summary: String) {
        writes.append(.init(arcid: arcid, title: title, tags: tags, summary: summary))
        let existing = store[arcid]
        store[arcid] = ArchiveMetadata(
            arcid: arcid,
            title: title,
            tags: tags,
            summary: summary,
            pagecount: existing?.pagecount,
            progress: existing?.progress
        )
    }

    nonisolated func makeLoader() -> ArchiveLoader {
        ArchiveLoader(fetchOverrides: ArchiveLoaderFetchOverrides(
            metadata: { arcid in
                try await self.get(arcid: arcid)
            },
            archiveFiles: { _, _ in ArchiveFilesResponse(pages: []) },
            absoluteURL: { raw in URL(string: raw)! },
            bytes: { _ in Data() },
            updateMetadata: { arcid, title, tags, summary in
                await self.put(arcid: arcid, title: title, tags: tags, summary: summary)
            }
        ))
    }
}
