import Foundation

@MainActor
final class ActivityStore: ObservableObject {
    @Published private(set) var events: [ActivityEvent] = []

    private let maxEvents = 2000
    private let fileURL: URL
    private let persistence: ActivityLogPersistence
    private var revision: UInt64 = 0

    init(
        fileURL: URL = AppPaths.activityLogURL(),
        debounceDelay: Duration = .seconds(1)
    ) {
        self.fileURL = fileURL
        self.persistence = ActivityLogPersistence(
            fileURL: fileURL,
            debounceDelay: debounceDelay
        )
        load()
    }

    func add(_ event: ActivityEvent) {
        events.insert(enriched(event), at: 0)
        if events.count > maxEvents {
            events.removeLast(events.count - maxEvents)
        }
        revision &+= 1
        scheduleSave()
    }

    func clear() async {
        events = []
        revision &+= 1
        await flush()
    }

    func flush() async {
        let snapshot = events
        let snapshotRevision = revision
        do {
            try await persistence.flush(events: snapshot, revision: snapshotRevision)
        } catch {
            ActivityLogPersistence.log(error: error, fileURL: fileURL)
        }
    }

    func flushForTermination() {
        persistence.flushSynchronously(events: events, revision: revision)
    }

    private func load() {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            events = []
            return
        } catch {
            NSLog(
                "ActivityStore: failed to read activity log at %@: %@",
                fileURL.path,
                String(describing: error)
            )
            events = [enriched(ActivityEvent(
                kind: .warning,
                title: "Activity log could not be read",
                detail: "\(fileURL.lastPathComponent): \(error.localizedDescription)"
            ))]
            return
        }

        do {
            let decoded = try JSONDecoder().decode([ActivityEvent].self, from: data)
            events = decoded.sorted { $0.date > $1.date }
        } catch {
            let backupURL = fileURL.deletingPathExtension().appendingPathExtension("corrupt.json")
            do {
                try data.write(to: backupURL, options: [.atomic])
                NSLog(
                    "ActivityStore: failed to decode %@ (%@); backed up to %@",
                    fileURL.path,
                    String(describing: error),
                    backupURL.path
                )
                events = [enriched(ActivityEvent(
                    kind: .warning,
                    title: "Activity log was corrupt and backed up",
                    detail: "Saved original file to \(backupURL.lastPathComponent)."
                ))]
            } catch let backupError {
                NSLog(
                    "ActivityStore: failed to decode %@ (%@) and failed to back up to %@: %@",
                    fileURL.path,
                    String(describing: error),
                    backupURL.path,
                    String(describing: backupError)
                )
                events = [enriched(ActivityEvent(
                    kind: .warning,
                    title: "Activity log was corrupt and could not be backed up",
                    detail: backupError.localizedDescription
                ))]
            }
        }
    }

    private func scheduleSave() {
        let snapshot = events
        let snapshotRevision = revision
        Task { [persistence] in
            await persistence.schedule(events: snapshot, revision: snapshotRevision)
        }
    }

    private func enriched(_ event: ActivityEvent) -> ActivityEvent {
        var out = event
        if out.component == nil {
            out.component = inferComponent(from: out.title)
        }
        if out.metadata == nil {
            out.metadata = inferMetadata(title: out.title, detail: out.detail)
        }
        return out
    }

    private func inferComponent(from title: String) -> String? {
        let t = title.lowercased()
        if t.contains("plugin") { return "Plugin" }
        if t.contains("batch") { return "Batch" }
        if t.contains("duplicate") || t.contains("scan") { return "Duplicates" }
        if t.contains("stat") { return "Statistics" }
        if t.contains("reader") { return "Reader" }
        if t.contains("metadata") || t.contains("cover") { return "Metadata" }
        if t.contains("thumbnail") { return "Thumbnails" }
        if t.contains("tag suggestion") { return "Tag Suggestions" }
        if t.contains("archive") || t.contains("library") { return "Library" }
        return nil
    }

    private func inferMetadata(title: String, detail: String?) -> [String: String]? {
        let raw = (detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return nil }
        var out: [String: String] = [:]

        let firstLine = raw.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? raw
        let bulletParts = firstLine.split(separator: "•").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if bulletParts.count >= 1, title.lowercased().contains("plugin") {
            out["plugin"] = bulletParts[0]
        }
        if bulletParts.count >= 2 {
            out["archive"] = bulletParts[1]
        }
        if bulletParts.count >= 3 {
            out["status"] = bulletParts[2]
        }

        if let range = raw.range(of: "job ", options: [.caseInsensitive]) {
            let suffix = raw[range.upperBound...]
            let job = suffix.prefix { $0.isNumber }
            if !job.isEmpty {
                out["job"] = String(job)
            }
        }

        if out.isEmpty {
            return nil
        }
        return out
    }
}
