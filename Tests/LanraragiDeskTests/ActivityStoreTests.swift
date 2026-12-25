import Foundation
import XCTest
@testable import LanraragiDesk

@MainActor
final class ActivityStoreTests: XCTestCase {
    func testFlushPersistsNewestSnapshot() async throws {
        let fixture = try JSONStoreFixture<ActivityEvent>(fileName: "activity.json")
        defer { fixture.remove() }
        let store = ActivityStore(fileURL: fixture.fileURL, debounceDelay: .seconds(60))
        let first = ActivityEvent(kind: .info, title: "First")
        let second = ActivityEvent(kind: .action, title: "Second")

        store.add(first)
        store.add(second)
        await store.flush()

        XCTAssertEqual(try fixture.read(), [second, first])
    }

    func testClearDurablyPersistsEmptyLog() async throws {
        let fixture = try JSONStoreFixture<ActivityEvent>(fileName: "activity.json")
        defer { fixture.remove() }
        let store = ActivityStore(fileURL: fixture.fileURL, debounceDelay: .seconds(60))

        store.add(ActivityEvent(kind: .warning, title: "Pending"))
        await store.clear()

        XCTAssertTrue(store.events.isEmpty)
        XCTAssertEqual(try fixture.read(), [])
    }

    func testTerminationFlushPersistsWithoutWaitingForDebounce() throws {
        let fixture = try JSONStoreFixture<ActivityEvent>(fileName: "activity.json")
        defer { fixture.remove() }
        let store = ActivityStore(fileURL: fixture.fileURL, debounceDelay: .seconds(60))
        let event = ActivityEvent(kind: .warning, title: "Before quit")

        store.add(event)
        store.flushForTermination()

        XCTAssertEqual(try fixture.read(), [event])
    }

    func testPersistenceCoalescesScheduledSnapshots() async throws {
        let fixture = try JSONStoreFixture<ActivityEvent>(fileName: "activity.json")
        defer { fixture.remove() }
        let recorder = WriteRecorder()
        let persistence = ActivityLogPersistence(
            fileURL: fixture.fileURL,
            debounceDelay: .seconds(60),
            writer: { data, _ in recorder.record(data) }
        )
        let older = ActivityEvent(kind: .info, title: "Older")
        let newest = ActivityEvent(kind: .info, title: "Newest")

        await persistence.schedule(events: [older], revision: 1)
        await persistence.schedule(events: [newest, older], revision: 2)
        try await persistence.flush(events: [newest, older], revision: 2)

        XCTAssertEqual(recorder.writeCount, 1)
        XCTAssertEqual(try recorder.events(), [newest, older])
    }

    func testOlderAsyncRequestCannotOverwriteNewerRevision() async throws {
        let fixture = try JSONStoreFixture<ActivityEvent>(fileName: "activity.json")
        defer { fixture.remove() }
        let recorder = WriteRecorder()
        let persistence = ActivityLogPersistence(
            fileURL: fixture.fileURL,
            debounceDelay: .seconds(60),
            writer: { data, _ in recorder.record(data) }
        )
        let stale = ActivityEvent(kind: .info, title: "Stale")
        let current = ActivityEvent(kind: .info, title: "Current")

        await persistence.schedule(events: [current], revision: 2)
        await persistence.schedule(events: [stale], revision: 1)
        try await persistence.flush(events: [current], revision: 2)

        XCTAssertEqual(recorder.writeCount, 1)
        XCTAssertEqual(try recorder.events(), [current])
    }

    func testExportJSONEncodesDatesAsISO8601() throws {
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        let event = ActivityEvent(date: date, kind: .info, title: "Export check")

        let data = try ActivityView.encodeExportJSON([event])
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))

        XCTAssertTrue(json.contains(#""date" : "2026-01-01T00:00:00Z""#), json)
    }

    func testCorruptActivityLogIsBackedUpAndSurfacedAsWarning() throws {
        let fixture = try JSONStoreFixture<ActivityEvent>(fileName: "activity.json")
        defer { fixture.remove() }
        let corruptBytes = Data("{not valid json".utf8)
        try corruptBytes.write(to: fixture.fileURL, options: [.atomic])

        let store = ActivityStore(fileURL: fixture.fileURL, debounceDelay: .seconds(60))
        let backupURL = fixture.fileURL.deletingPathExtension().appendingPathExtension("corrupt.json")

        XCTAssertEqual(try Data(contentsOf: backupURL), corruptBytes)
        XCTAssertEqual(store.events.count, 1)
        XCTAssertEqual(store.events.first?.kind, .warning)
        XCTAssertTrue(store.events.first?.detail?.contains("activity.corrupt.json") == true)
    }

    func testMissingActivityLogStartsEmptyWithoutWarning() throws {
        let fixture = try JSONStoreFixture<ActivityEvent>(fileName: "activity.json")
        defer { fixture.remove() }

        let store = ActivityStore(fileURL: fixture.fileURL, debounceDelay: .seconds(60))

        XCTAssertTrue(store.events.isEmpty)
    }
}

private final class WriteRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var writes: [Data] = []

    var writeCount: Int {
        lock.withLock { writes.count }
    }

    func record(_ data: Data) {
        lock.withLock {
            writes.append(data)
        }
    }

    func events() throws -> [ActivityEvent] {
        let data = lock.withLock { writes.last }
        return try JSONDecoder().decode([ActivityEvent].self, from: XCTUnwrap(data))
    }
}
