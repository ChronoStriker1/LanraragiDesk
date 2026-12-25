import Foundation
import LanraragiKit

struct ThumbnailLoaderFetchOverride: Sendable {
    let bytes: @Sendable (Profile, String) async throws -> Data
}

actor ThumbnailLoader {
    private let limiter = AsyncLimiter(limit: 4)

    private let cache = NSCache<NSString, NSData>()
    private var cacheKeysByProfileID: [UUID: Set<String>] = [:]
    private var inflight = ArchiveLoaderInFlightRegistry<ThumbnailKey, Data>()
    private let fetchOverride: ThumbnailLoaderFetchOverride?

    init(fetchOverride: ThumbnailLoaderFetchOverride? = nil) {
        self.fetchOverride = fetchOverride
        cache.totalCostLimit = 256 * 1024 * 1024 // ~256MB
    }

    func thumbnailBytes(profile: Profile, arcid: String) async throws -> Data {
        let key = ThumbnailKey(profileID: profile.id, arcid: arcid)
        let cacheKeyString = key.cacheKey
        let cacheKey = cacheKeyString as NSString

        if let data = cache.object(forKey: cacheKey) {
            return Data(referencing: data)
        }

        if let operation = inflight[key] {
            return try await operation.task.value
        }

        let fetchBytes: @Sendable () async throws -> Data
        if let fetchOverride {
            fetchBytes = {
                try await fetchOverride.bytes(profile, arcid)
            }
        } else {
            fetchBytes = {
                let client = try await LANraragiClientProvider.shared.client(for: profile)
                return try await client.fetchCoverThumbnailBytes(arcid: arcid)
            }
        }
        let task = Task<Data, Error> {
            try await limiter.withPermit {
                try await fetchBytes()
            }
        }

        let operation = inflight.insert(task, for: key)

        do {
            let bytes = try await task.value
            if inflight.removeValue(for: key, ownedBy: operation.id) {
                cache.setObject(bytes as NSData, forKey: cacheKey, cost: bytes.count)
                cacheKeysByProfileID[profile.id, default: []].insert(cacheKeyString)
            }
            return bytes
        } catch {
            inflight.removeValue(for: key, ownedBy: operation.id)
            throw error
        }
    }

    func invalidate(profile: Profile, arcid: String) {
        let key = ThumbnailKey(profileID: profile.id, arcid: arcid)
        cache.removeObject(forKey: key.cacheKey as NSString)
        cacheKeysByProfileID[profile.id]?.remove(key.cacheKey)
        inflight.cancelAndRemoveValue(for: key)
    }

    /// Drops the thumbnail cache and cancels in-flight work for a profile.
    /// Call after the profile's base URL or API key changes.
    func invalidateClient(profileID: UUID) {
        for key in cacheKeysByProfileID.removeValue(forKey: profileID) ?? [] {
            cache.removeObject(forKey: key as NSString)
        }
        inflight.cancelAndRemoveAll { $0.profileID == profileID }
    }
}

private struct ThumbnailKey: Hashable, Sendable {
    let profileID: UUID
    let arcid: String

    var cacheKey: String {
        "\(profileID.uuidString)/\(arcid)"
    }
}
