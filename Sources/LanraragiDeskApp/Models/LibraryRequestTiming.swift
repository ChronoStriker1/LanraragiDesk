import Foundation

enum LibraryRequestTimingCategory: String, CaseIterable, Sendable {
    case search
    case archivePage
    case metadata

    var title: String {
        switch self {
        case .search: return "Search"
        case .archivePage: return "Archive page"
        case .metadata: return "Metadata"
        }
    }
}

enum LibraryRequestTimingOperation: String, CaseIterable, Sendable {
    case search
    case archivePage
    case metadataRefresh
    case metadataUpdate

    var category: LibraryRequestTimingCategory {
        switch self {
        case .search: return .search
        case .archivePage: return .archivePage
        case .metadataRefresh, .metadataUpdate: return .metadata
        }
    }

    var title: String {
        switch self {
        case .search: return "Search"
        case .archivePage: return "Archive page"
        case .metadataRefresh: return "Metadata refresh"
        case .metadataUpdate: return "Metadata update"
        }
    }

    /// Only the first page of a non-empty text query is labeled a search.
    /// Empty-query loads and every subsequent page are archive page fetches.
    static func pageLoad(start: Int, query: String) -> Self {
        let hasTextQuery = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return start == 0 && hasTextQuery ? .search : .archivePage
    }
}

enum LibraryRequestTimingOutcome: String, CaseIterable, Sendable {
    case succeeded
    case failed
    case cancelled
    case superseded

    var title: String {
        switch self {
        case .succeeded: return "Succeeded"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        case .superseded: return "Superseded"
        }
    }
}

struct LibraryRequestTiming: Identifiable, Equatable, Sendable {
    let id: UUID
    let operation: LibraryRequestTimingOperation
    let duration: Duration
    let outcome: LibraryRequestTimingOutcome
    let completedAt: Date

    var category: LibraryRequestTimingCategory { operation.category }

    init(
        id: UUID = UUID(),
        operation: LibraryRequestTimingOperation,
        duration: Duration,
        outcome: LibraryRequestTimingOutcome,
        completedAt: Date = Date()
    ) {
        self.id = id
        self.operation = operation
        self.duration = duration
        self.outcome = outcome
        self.completedAt = completedAt
    }
}

struct LibraryRequestTimingHistory: Equatable, Sendable {
    let capacity: Int
    private(set) var entries: [LibraryRequestTiming] = []

    init(capacity: Int = 12) {
        self.capacity = max(1, capacity)
    }

    mutating func record(_ timing: LibraryRequestTiming) {
        entries.insert(timing, at: 0)
        if entries.count > capacity {
            entries.removeLast(entries.count - capacity)
        }
    }
}

enum LibraryRequestTimingFormatter {
    static func duration(_ duration: Duration) -> String {
        let components = duration.components
        let rawSeconds = Double(components.seconds)
            + Double(components.attoseconds) / 1_000_000_000_000_000_000
        let seconds = max(0, rawSeconds)

        if seconds < 1 {
            let roundedMilliseconds = Int64((seconds * 1_000).rounded())
            if roundedMilliseconds < 1_000 {
                return "\(roundedMilliseconds) ms"
            }
        }
        if seconds < 10 {
            let roundedHundredths = Int64((seconds * 100).rounded())
            if roundedHundredths < 1_000 {
                return String(format: "%.2f s", Double(roundedHundredths) / 100)
            }
        }
        let roundedTenths = Int64((seconds * 10).rounded())
        if roundedTenths < 600 {
            return String(format: "%.1f s", Double(roundedTenths) / 10)
        }

        let minutes = roundedTenths / 600
        let remainingTenths = roundedTenths % 600
        return String(format: "%dm %.1f s", minutes, Double(remainingTenths) / 10)
    }
}
