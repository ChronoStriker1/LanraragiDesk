import Foundation

public struct IndexerConfig: Sendable {
    public var concurrency: Int
    public var resumeFromLastStart: Bool
    public var skipExisting: Bool
    public var noFallbackThumbnails: Bool

    public init(
        concurrency: Int = 6,
        resumeFromLastStart: Bool = true,
        skipExisting: Bool = true,
        noFallbackThumbnails: Bool = true
    ) {
        self.concurrency = max(1, concurrency)
        self.resumeFromLastStart = resumeFromLastStart
        self.skipExisting = skipExisting
        self.noFallbackThumbnails = noFallbackThumbnails
    }
}

public struct IndexerProgress: Sendable {
    public var startOffset: Int
    public var total: Int
    public var seen: Int
    public var failed: Int
    public var firstError: String?

    public init(
        startOffset: Int,
        total: Int,
        seen: Int,
        failed: Int,
        firstError: String? = nil
    ) {
        self.startOffset = startOffset
        self.total = total
        self.seen = seen
        self.failed = failed
        self.firstError = firstError
    }
}

public struct FingerprintIndexer {
    public init() {}

    public func run(
        profileID: UUID,
        client: LANraragiClient,
        store: IndexStore,
        baseURL: URL,
        language: String,
        config: IndexerConfig = IndexerConfig(),
        progress: @escaping @Sendable (IndexerProgress) -> Void
    ) async throws {
        try store.upsertProfile(profileID: profileID, baseURL: baseURL, language: language)

        let startOffset = config.resumeFromLastStart ? (try store.getLastStart(profileID: profileID)) : 0

        let counters = Counters(startOffset: startOffset)
        let ticker = ProgressTicker(minInterval: .milliseconds(500))
        let limiter = AsyncLimiter(limit: config.concurrency)

        progress(await counters.snapshot(total: 0))

        var start = startOffset

        // First page establishes total.
        // Tanks must never enter the fingerprint index; always enumerate raw archives.
        var page = try await client.search(start: start, groupByTanks: false)
        let total = page.recordsTotal
        progress(await counters.snapshot(total: total))

        var seenArcids = Set<String>()
        seenArcids.reserveCapacity(total)

        // Preload once instead of issuing one "does this arcid exist?" query per archive.
        let indexedArcids: Set<String> = config.skipExisting
            ? (try store.loadIndexedArcids(profileID: profileID))
            : []

        while true {
            try Task.checkCancellation()
            if page.data.isEmpty {
                break
            }

            progress(await counters.snapshot(total: total))

            try await withThrowingTaskGroup(of: Void.self) { group in
                for item in page.data {
                    try Task.checkCancellation()
                    let arcid = item.arcid
                    seenArcids.insert(arcid)

                    await counters.didSee()

                    if config.skipExisting, indexedArcids.contains(arcid) {
                        continue
                    }

                    group.addTask {
                        try await limiter.withPermit {
                            do {
                                let thumb = try await client.fetchCoverThumbnailBytes(
                                    arcid: arcid,
                                    noFallback: config.noFallbackThumbnails
                                )

                                let fp = try Fingerprinter.compute(from: thumb)
                                let now = Int64(Date().timeIntervalSince1970)

                                let records = fp.records.map { kind, crop, hash in
                                    // Store checksum once per archive to keep the DB smaller.
                                    let checksum = (kind == .dHash && crop == .full) ? fp.checksumSHA256 : Data()
                                    return FingerprintRecord(
                                        profileID: profileID,
                                        arcid: arcid,
                                        kind: kind,
                                        crop: crop,
                                        hash64: hash,
                                        aspectRatio: fp.aspectRatio,
                                        thumbChecksum: checksum,
                                        updatedAt: now
                                    )
                                }
                                try store.upsertFingerprints(records)
                            } catch {
                                await counters.didFail(message: "\(arcid): \(String(describing: error))")
                            }

                            if await ticker.shouldEmit() {
                                progress(await counters.snapshot(total: total))
                            }
                        }
                    }
                }

                try await group.waitForAll()
            }

            start += page.data.count
            try store.setLastStart(profileID: profileID, lastStart: start)

            if start >= total {
                break
            }

            page = try await client.search(start: start, groupByTanks: false)
        }

        // After a full enumeration we know every arcid on the server, so drop
        // fingerprints of archives deleted server-side. A resumed run only saw a
        // suffix of the library and must not prune.
        if startOffset == 0 {
            try store.pruneFingerprints(profileID: profileID, keeping: seenArcids)
        }

        progress(await counters.snapshot(total: total))
    }
}

private actor Counters {
    private let startOffset: Int

    private var seen: Int = 0
    private var failed: Int = 0
    private var firstError: String?

    init(startOffset: Int) {
        self.startOffset = startOffset
    }

    func didSee() {
        seen += 1
    }

    func didFail(message: String) {
        failed += 1
        if firstError == nil {
            firstError = String(message.prefix(500))
        }
    }

    func snapshot(total: Int) -> IndexerProgress {
        IndexerProgress(
            startOffset: startOffset,
            total: total,
            seen: seen,
            failed: failed,
            firstError: firstError
        )
    }
}

private actor ProgressTicker {
    private let minInterval: Duration
    private let clock = ContinuousClock()
    private var last: ContinuousClock.Instant?

    init(minInterval: Duration) {
        self.minInterval = minInterval
    }

    func shouldEmit() -> Bool {
        let now = clock.now
        defer { last = now }
        guard let last else { return true }
        return last.duration(to: now) >= minInterval
    }
}
