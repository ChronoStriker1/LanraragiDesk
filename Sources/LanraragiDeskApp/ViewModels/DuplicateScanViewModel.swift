import Foundation
import LanraragiKit

@MainActor
final class DuplicateScanViewModel: ObservableObject {
    enum Strictness: Int, Sendable {
        case strict = 0
        case balanced = 1
        case loose = 2
    }

    enum Status {
        case idle
        case running(String)
        case completed(DuplicateScanStats)
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var result: DuplicateScanResult?
    @Published private(set) var resultRevision: Int = 0
    @Published private(set) var notMatches: [IndexStore.NotDuplicatePair] = []
    @Published private(set) var notMatchRefreshMessage: String?
    @Published private(set) var notMatchRefreshError: String?
    @Published private(set) var isRefreshingNotMatches: Bool = false
    @Published private(set) var hasUndoableNotMatchChange: Bool = false

    // Tuning knobs
    @Published var includeExactChecksum: Bool = true
    @Published var includeApproximate: Bool = true
    @Published var strictness: Strictness = .balanced

    let thumbnails: ThumbnailLoader
    let archives: ArchiveLoader
    var activitySink: ((ActivityEvent) -> Void)?

    private let indexDBURLProvider: () throws -> URL
    private let archiveExistsCheck: (@Sendable (Profile, String) async throws -> Bool)?
    private var task: Task<Void, Never>?
    private var runID: UUID?
    private var notMatchUndoStack: [NotMatchUndoAction] = []

    private enum NotMatchUndoAction {
        case removed(IndexStore.NotDuplicatePair)
        case cleared([IndexStore.NotDuplicatePair])
    }

    static let defaultIndexerConfig = IndexerConfig(
        concurrency: 4,
        resumeFromLastStart: false,
        skipExisting: true,
        noFallbackThumbnails: true
    )

    init(
        thumbnails: ThumbnailLoader = ThumbnailLoader(),
        archives: ArchiveLoader = ArchiveLoader(),
        indexDBURLProvider: @escaping () throws -> URL = AppPaths.indexDBURL,
        archiveExistsCheck: (@Sendable (Profile, String) async throws -> Bool)? = nil
    ) {
        self.thumbnails = thumbnails
        self.archives = archives
        self.indexDBURLProvider = indexDBURLProvider
        self.archiveExistsCheck = archiveExistsCheck
    }

    private func log(_ kind: ActivityEvent.Kind, _ title: String, detail: String? = nil) {
        activitySink?(.init(kind: kind, title: title, detail: detail))
    }

    func start(profile: Profile, rebuildIndex: Bool = false) {
        guard task == nil else {
            log(.warning, task?.isCancelled == true ? "Duplicate scan is still cancelling" : "Duplicate scan already running")
            return
        }

        let capturedStrictness = strictness
        let capturedIncludeExactChecksum = includeExactChecksum
        let capturedIncludeApproximate = includeApproximate
        let (dHashThreshold, aHashThreshold, bucketMaxSize): (Int, Int, Int) = {
            switch capturedStrictness {
            case .strict: return (4, 4, 48)
            case .balanced: return (6, 6, 64)
            case .loose: return (9, 9, 96)
            }
        }()
        let scanConfig = DuplicateScanConfig(
            includeExactChecksum: capturedIncludeExactChecksum,
            includeApproximate: capturedIncludeApproximate,
            dHashThreshold: dHashThreshold,
            aHashThreshold: aHashThreshold,
            bucketMaxSize: bucketMaxSize
        )

        let rid = UUID()
        runID = rid

        let strictnessLabel: String = {
            switch capturedStrictness {
            case .strict: return "Strict"
            case .balanced: return "Balanced"
            case .loose: return "Loose"
            }
        }()

        log(
            .action,
            "Duplicate scan started",
            detail: "Mode: \(strictnessLabel) • Exact: \(capturedIncludeExactChecksum ? "on" : "off") • Approx: \(capturedIncludeApproximate ? "on" : "off")\(rebuildIndex ? " • Full index rebuild" : "")"
        )

        status = .running("Preparing…")
        result = nil

        task = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.runID == rid {
                    self.task = nil
                    self.runID = nil
                    if Task.isCancelled, case .running = self.status {
                        self.status = .idle
                    }
                }
            }

            do {
                let store = try IndexStore(configuration: .init(url: AppPaths.indexDBURL()))

                // The index is incremental: existing fingerprints are reused, new archives
                // are indexed, and fingerprints of deleted archives are pruned after a full
                // enumeration. A rebuild re-downloads every cover (e.g. after covers changed
                // server-side) while keeping user-made exclusions.
                if rebuildIndex {
                    status = .running("Resetting local index…")
                    try store.resetFingerprintIndex(profileID: profile.id, keepNotDuplicates: true)
                }

                status = .running("Indexing covers…")

                let account = "apiKey.\(profile.id.uuidString)"
                let apiKeyString = try KeychainService.getString(account: account)
                let apiKey = apiKeyString.map { LANraragiAPIKey($0) }

                let client = LANraragiClient(configuration: .init(
                    baseURL: profile.baseURL,
                    apiKey: apiKey,
                    acceptLanguage: profile.language,
                    maxConnectionsPerHost: AppSettings.maxConnectionsPerHost(defaultValue: 8)
                ))

                let indexer = FingerprintIndexer()
                try await indexer.run(
                    profileID: profile.id,
                    client: client,
                    store: store,
                    baseURL: profile.baseURL,
                    language: profile.language,
                    config: Self.defaultIndexerConfig,
                    progress: { [weak self] p in
                        Task { @MainActor in
                            guard let self, self.runID == rid else { return }
                            let total = max(1, p.total)
                            let processed = min(total, p.startOffset + p.seen)
                            let failureDetail = p.firstError.map { " • First: \($0)" } ?? ""
                            let text = "Indexing covers: \(processed)/\(total) (\(p.failed) failed)\(failureDetail)"
                            self.status = .running(text)
                        }
                    }
                )

                status = .running("Loading fingerprints…")
                let fps = try store.loadScanFingerprints(profileID: profile.id)

                status = .running("Loading exclusions…")
                let notDup = try store.loadNotDuplicatePairs(profileID: profile.id)

                status = .running("Loading Tankoubon memberships…")
                let tankoubonMemberships = try await loadTankoubonMemberships(client: client)

                status = .running("Scanning for duplicates…")

                let res = try await DuplicateFinder.scan(
                    fingerprints: fps,
                    notDuplicates: notDup,
                    tankoubonMemberships: tankoubonMemberships,
                    config: scanConfig
                )

                if Task.isCancelled { return }
                if runID != rid { return }
                result = res
                status = .completed(res.stats)
                resultRevision &+= 1
                log(
                    .action,
                    "Duplicate scan completed",
                    detail: "Groups: \(res.groups.count) • Pairs: \(res.pairs.count) • Same Tankoubon excluded: \(res.stats.excludedSameTankoubon) • Archives: \(res.stats.archives) • \(String(format: "%.1fs", res.stats.durationSeconds))"
                )
            } catch {
                if Task.isCancelled || ErrorPresenter.isCancellationLike(error) { return }
                if runID == rid {
                    status = .failed(ErrorPresenter.short(error))
                    log(.error, "Duplicate scan failed", detail: String(describing: error))
                }
            }
        }
    }

    func setResultForTesting(_ scanResult: DuplicateScanResult?) {
        result = scanResult
    }

    func markNotDuplicate(profile: Profile, pair: DuplicateScanResult.Pair) {
        // Persist immediately so future scans won't show this again.
        let storedPair: IndexStore.NotDuplicatePair
        do {
            let store = try IndexStore(configuration: .init(url: try indexDBURLProvider()))
            storedPair = try store.addNotDuplicatePair(
                profileID: profile.id,
                arcidA: pair.arcidA,
                arcidB: pair.arcidB
            )
        } catch {
            notMatchRefreshError = "Failed to save exclusion: \(ErrorPresenter.short(error))"
            log(.error, "Failed to save Not a match pair", detail: "\(pair.arcidA) • \(pair.arcidB)\n\(error)")
            return
        }

        // Keep the Manage tab list fresh; newest decision should appear first.
        notMatches.removeAll { $0 == storedPair }
        notMatches.append(storedPair)
        notMatches = Self.sortNotMatchesForDisplay(notMatches)

        // Update the in-memory result to keep the UI responsive.
        if var r = result {
            r.pairs.removeAll { p in
                (p.arcidA == pair.arcidA && p.arcidB == pair.arcidB) ||
                (p.arcidA == pair.arcidB && p.arcidB == pair.arcidA)
            }
            r.groups = makeGroups(from: r.pairs)
            result = r
            resultRevision &+= 1
        }

        log(.action, "Marked Not a match", detail: "\(pair.arcidA) • \(pair.arcidB)")
    }

    func clearNotDuplicateDecisions(profile: Profile) {
        let previousCount = notMatches.count
        let previousMatches = notMatches
        do {
            let store = try IndexStore(configuration: .init(url: try indexDBURLProvider()))
            try store.clearNotDuplicatePairs(profileID: profile.id)
        } catch {
            notMatchRefreshError = "Failed to clear exclusions: \(ErrorPresenter.short(error))"
            log(.error, "Failed to clear Not a match pairs", detail: String(describing: error))
            return
        }
        if previousCount > 0 {
            notMatchUndoStack.append(.cleared(previousMatches))
            hasUndoableNotMatchChange = !notMatchUndoStack.isEmpty
        }
        notMatches = []
        log(.action, "Cleared Not a match pairs", detail: "\(previousCount) pairs")
    }

    func loadAndPruneNotDuplicatePairs(profile: Profile) async {
        if isRefreshingNotMatches { return }
        isRefreshingNotMatches = true
        notMatchRefreshError = nil
        notMatchRefreshMessage = "Loading Not a match list..."
        defer {
            isRefreshingNotMatches = false
            notMatchRefreshMessage = nil
        }

        do {
            let store = try IndexStore(configuration: .init(url: try indexDBURLProvider()))
            var pairs = try store.loadNotDuplicatePairsNewestFirst(profileID: profile.id)

            notMatches = pairs
            if pairs.isEmpty { return }

            var removedPairs = Set<IndexStore.NotDuplicatePair>()

            func prunePairs(containing arcid: String) throws -> Int {
                let matchingPairs = pairs.filter { $0.arcidA == arcid || $0.arcidB == arcid }
                if matchingPairs.isEmpty { return 0 }

                for pair in matchingPairs where !removedPairs.contains(pair) {
                    try store.removeNotDuplicatePair(profileID: profile.id, arcidA: pair.arcidA, arcidB: pair.arcidB)
                    removedPairs.insert(pair)
                }

                pairs.removeAll { $0.arcidA == arcid || $0.arcidB == arcid }
                notMatches.removeAll { $0.arcidA == arcid || $0.arcidB == arcid }
                return matchingPairs.count
            }

            // Each pair references two arcids; dedupe so a shared arcid across many
            // pairs is only checked once, and run the checks concurrently (ArchiveLoader
            // internally caps in-flight requests, so this is safe to fan out).
            var uniqueArcids: [String] = []
            var seenArcids = Set<String>()
            for pair in pairs {
                if seenArcids.insert(pair.arcidA).inserted { uniqueArcids.append(pair.arcidA) }
                if seenArcids.insert(pair.arcidB).inserted { uniqueArcids.append(pair.arcidB) }
            }

            let progress = NotMatchCheckProgress()
            let archives = self.archives
            let existsCheck = self.archiveExistsCheck
            let existsByArcid: [String: Bool] = try await withThrowingTaskGroup(
                of: (String, Bool).self,
                returning: [String: Bool].self
            ) { group in
                for arcid in uniqueArcids {
                    group.addTask {
                        let exists: Bool
                        if let existsCheck {
                            exists = try await existsCheck(profile, arcid)
                        } else {
                            exists = try await archives.archiveExists(profile: profile, arcid: arcid)
                        }
                        return (arcid, exists)
                    }
                }
                var out: [String: Bool] = [:]
                out.reserveCapacity(uniqueArcids.count)
                for try await (arcid, exists) in group {
                    out[arcid] = exists
                    let checked = await progress.increment()
                    notMatchRefreshMessage = "Checking archives \(checked)/\(uniqueArcids.count)..."
                }
                return out
            }

            for arcid in uniqueArcids where existsByArcid[arcid] == false {
                notMatchRefreshMessage = "Removing stale Not a match pairs for \(arcid)..."
                _ = try prunePairs(containing: arcid)
            }

            if !removedPairs.isEmpty {
                log(.action, "Cleaned Not a match list", detail: "Removed \(removedPairs.count) pairs with deleted archives")
            }
        } catch {
            notMatchRefreshError = "Failed to refresh Not a match list: \(ErrorPresenter.short(error))"
            log(.error, "Failed to refresh Not a match pairs", detail: String(describing: error))
        }
    }

    func removeNotDuplicatePair(profile: Profile, pair: IndexStore.NotDuplicatePair) {
        do {
            let store = try IndexStore(configuration: .init(url: try indexDBURLProvider()))
            try store.removeNotDuplicatePair(profileID: profile.id, arcidA: pair.arcidA, arcidB: pair.arcidB)
        } catch {
            notMatchRefreshError = "Failed to remove exclusion: \(ErrorPresenter.short(error))"
            log(.error, "Failed to remove Not a match pair", detail: "\(pair.arcidA) • \(pair.arcidB)\n\(error)")
            return
        }
        notMatchUndoStack.append(.removed(pair))
        hasUndoableNotMatchChange = !notMatchUndoStack.isEmpty
        notMatches.removeAll { $0 == pair }
        log(.action, "Removed Not a match pair", detail: "\(pair.arcidA) • \(pair.arcidB)")
    }

    func undoLastNotDuplicateChange(profile: Profile) {
        guard let action = notMatchUndoStack.popLast() else { return }
        hasUndoableNotMatchChange = !notMatchUndoStack.isEmpty

        do {
            let store = try IndexStore(configuration: .init(url: AppPaths.indexDBURL()))
            switch action {
            case .removed(let pair):
                try store.addNotDuplicatePair(profileID: profile.id, arcidA: pair.arcidA, arcidB: pair.arcidB, createdAt: pair.createdAt)
                mergeRestoredNotMatches([pair])
                log(.action, "Undo removed Not a match pair", detail: "\(pair.arcidA) • \(pair.arcidB)")
            case .cleared(let pairs):
                for pair in pairs {
                    try store.addNotDuplicatePair(profileID: profile.id, arcidA: pair.arcidA, arcidB: pair.arcidB, createdAt: pair.createdAt)
                }
                mergeRestoredNotMatches(pairs)
                log(.action, "Undo cleared Not a match pairs", detail: "\(pairs.count) pairs")
            }
        } catch {
            notMatchRefreshError = "Failed to undo Not a match change: \(ErrorPresenter.short(error))"
            log(.error, "Failed to undo Not a match change", detail: String(describing: error))
        }
    }

    func deleteArchive(profile: Profile, arcid: String) async throws {
        do {
            try await archives.deleteArchive(profile: profile, arcid: arcid)
        } catch {
            log(.error, "Delete archive failed", detail: "\(arcid)\n\(error)")
            throw error
        }

        await thumbnails.invalidate(profile: profile, arcid: arcid)

        let removedLocalNotMatches = notMatches.reduce(into: 0) { count, pair in
            if pair.arcidA == arcid || pair.arcidB == arcid {
                count += 1
            }
        }
        if removedLocalNotMatches > 0 {
            notMatches.removeAll { $0.arcidA == arcid || $0.arcidB == arcid }
        }

        do {
            let removedStoredNotMatches = try purgeStoredNotDuplicatePairs(profile: profile, containing: arcid)
            let removedTotal = max(removedLocalNotMatches, removedStoredNotMatches)
            if removedTotal > 0 {
                log(.action, "Cleaned Not a match pairs", detail: "\(arcid) • removed \(removedTotal)")
            }
        } catch {
            log(.warning, "Failed to clean Not a match pairs", detail: "\(arcid)\n\(error)")
        }

        if var r = result {
            r.pairs.removeAll { $0.arcidA == arcid || $0.arcidB == arcid }
            r.groups = makeGroups(from: r.pairs)
            result = r
            resultRevision &+= 1
        }

        log(.action, "Deleted archive", detail: arcid)
    }

    func cancel() {
        guard let task else { return }
        let wasAlreadyCancelled = task.isCancelled
        task.cancel()
        status = .running("Cancelling…")
        if !wasAlreadyCancelled {
            log(.warning, "Duplicate scan cancelled")
        }
    }

    func clearResults() {
        cancel()
        result = nil
        resultRevision &+= 1
        log(.action, "Cleared duplicate scan results")
    }

    private func makeGroups(from pairs: [DuplicateScanResult.Pair]) -> [[String]] {
        guard !pairs.isEmpty else { return [] }

        var adjacency: [String: Set<String>] = [:]
        adjacency.reserveCapacity(pairs.count * 2)

        for pair in pairs {
            adjacency[pair.arcidA, default: []].insert(pair.arcidB)
            adjacency[pair.arcidB, default: []].insert(pair.arcidA)
        }

        var visited: Set<String> = []
        visited.reserveCapacity(adjacency.count)

        var groups: [[String]] = []
        groups.reserveCapacity(adjacency.count)

        for arcid in adjacency.keys.sorted() {
            if visited.contains(arcid) { continue }

            var stack: [String] = [arcid]
            visited.insert(arcid)

            var component: [String] = []
            component.reserveCapacity(4)

            while let current = stack.popLast() {
                component.append(current)
                for next in adjacency[current, default: []] where !visited.contains(next) {
                    visited.insert(next)
                    stack.append(next)
                }
            }

            if component.count > 1 {
                groups.append(component.sorted())
            }
        }

        groups.sort { a, b in
            if a.count != b.count { return a.count > b.count }
            return (a.first ?? "") < (b.first ?? "")
        }
        return groups
    }

    private func loadTankoubonMemberships(client: LANraragiClient) async throws -> [String: Set<String>] {
        let tanks: [Tankoubon]
        do {
            tanks = try await client.listTankoubons(page: -1).result
        } catch let LANraragiError.httpStatus(code, _) where code == 404 || code == 405 {
            // Older LANraragi versions do not expose Tankoubons. Other failures abort
            // the scan so transient errors cannot reintroduce known sibling matches.
            return [:]
        }

        var memberships: [String: Set<String>] = [:]
        for tank in tanks where !tank.id.isEmpty {
            for arcid in tank.archives where !arcid.isEmpty {
                memberships[arcid, default: []].insert(tank.id)
            }
        }
        return memberships
    }

    private func purgeStoredNotDuplicatePairs(profile: Profile, containing arcid: String) throws -> Int {
        let store = try IndexStore(configuration: .init(url: AppPaths.indexDBURL()))
        let stored = try store.loadNotDuplicatePairs(profileID: profile.id)

        var removed = 0
        for pair in stored where pair.arcidA == arcid || pair.arcidB == arcid {
            try store.removeNotDuplicatePair(profileID: profile.id, arcidA: pair.arcidA, arcidB: pair.arcidB)
            removed += 1
        }

        return removed
    }

    private func mergeRestoredNotMatches(_ pairs: [IndexStore.NotDuplicatePair]) {
        if pairs.isEmpty { return }
        for pair in pairs where !notMatches.contains(pair) {
            notMatches.append(pair)
        }
        notMatches = Self.sortNotMatchesForDisplay(notMatches)
    }

    private static func sortNotMatchesForDisplay(_ pairs: [IndexStore.NotDuplicatePair]) -> [IndexStore.NotDuplicatePair] {
        pairs.sorted { a, b in
            if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
            if a.arcidA != b.arcidA { return a.arcidA < b.arcidA }
            return a.arcidB < b.arcidB
        }
    }

}

/// Tracks how many concurrent archive-existence checks have completed, so progress
/// text can be reported while requests are in flight rather than only at the end.
private actor NotMatchCheckProgress {
    private var checked = 0

    func increment() -> Int {
        checked += 1
        return checked
    }
}
