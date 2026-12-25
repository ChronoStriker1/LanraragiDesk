import Foundation
import LanraragiKit

@MainActor
final class PluginsViewModel: ObservableObject {
    enum TrackedPluginJob {
        enum State: String, Equatable {
            case queued
            case running
            case finished
            case failed
            case unknown

            var isTerminal: Bool {
                switch self {
                case .finished, .failed:
                    return true
                case .queued, .running, .unknown:
                    return false
                }
            }
        }
    }

    struct PluginJobCompletion: Equatable {
        let state: TrackedPluginJob.State
        let metadataResult: QueuedPluginMetadataResult?
    }

    @Published private(set) var plugins: [PluginInfo] = []
    @Published private(set) var statusText: String?
    @Published private(set) var isLoading: Bool = false

    private let clientProvider = LANraragiClientProvider.shared

    func load(profile: Profile) async {
        isLoading = true
        statusText = "Loading plugins…"
        defer { isLoading = false }

        do {
            let client = try await clientProvider.client(for: profile)
            plugins = try await client.listPlugins()
            statusText = plugins.isEmpty ? "No plugins found." : "Loaded \(plugins.count) plugins."
        } catch {
            statusText = "Failed: \(ErrorPresenter.short(error))"
        }
    }

    func queue(profile: Profile, pluginID: String, arcid: String, arg: String?) async throws -> MinionJob {
        let client = try await clientProvider.client(for: profile)
        return try await client.queuePlugin(pluginID: pluginID, arcid: arcid, arg: arg)
    }

    func run(profile: Profile, pluginID: String, arcid: String, arg: String?) async throws -> String {
        let client = try await clientProvider.client(for: profile)
        return try await client.runPlugin(pluginID: pluginID, arcid: arcid, arg: arg)
    }

    func waitForJobCompletion(
        profile: Profile,
        jobID: Int
    ) async -> PluginJobCompletion {
        guard jobID > 0 else {
            return .init(state: .finished, metadataResult: .missing)
        }

        do {
            let client = try await clientProvider.client(for: profile)
            let maxPolls = 180
            let pollInterval: Duration = .seconds(1)
            let maxConsecutiveStatusErrors = 4
            var consecutiveStatusErrors = 0

            for pollIndex in 0..<maxPolls {
                if Task.isCancelled { return .init(state: .unknown, metadataResult: nil) }
                var nextPollDelay = pollInterval
                do {
                    let status = try await client.getMinionJobDetail(job: jobID)
                    let raw = status.state ?? status.data?.state
                    let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    var mapped = mapJobState(normalized: normalized)
                    let metadataResult = mapped.isTerminal
                        ? PluginMetadataSupport.queuedResult(from: status)
                        : nil
                    if let metadataResult, case .failed = metadataResult {
                        mapped = .failed
                    }
                    consecutiveStatusErrors = 0
                    if mapped.isTerminal {
                        return .init(state: mapped, metadataResult: metadataResult)
                    }
                } catch LANraragiError.httpStatus(let code, _) where code == 404 || code == 410 {
                    return .init(state: .finished, metadataResult: .missing)
                } catch {
                    consecutiveStatusErrors += 1
                    if consecutiveStatusErrors >= maxConsecutiveStatusErrors {
                        return .init(state: .unknown, metadataResult: nil)
                    }
                    nextPollDelay = Self.statusErrorRetryDelay(
                        base: pollInterval,
                        consecutiveFailure: consecutiveStatusErrors
                    )
                }
                if pollIndex + 1 < maxPolls {
                    do {
                        try await Task.sleep(for: nextPollDelay)
                    } catch {
                        return .init(state: .unknown, metadataResult: nil)
                    }
                }
            }
        } catch {
            statusText = "Failed to wait for job: \(ErrorPresenter.short(error))"
        }

        return .init(state: .unknown, metadataResult: nil)
    }

    nonisolated static func statusErrorRetryDelay(
        base: Duration,
        consecutiveFailure: Int
    ) -> Duration {
        let exponent = min(max(0, consecutiveFailure - 1), 3)
        var delay = base
        for _ in 0..<exponent {
            delay = delay + delay
        }
        return delay
    }

    private func mapJobState(normalized: String?) -> TrackedPluginJob.State {
        guard let normalized, !normalized.isEmpty else { return .finished }

        switch normalized {
        case "queued", "pending", "waiting", "enqueued", "inactive":
            return .queued
        case "running", "processing", "active", "started":
            return .running
        case "finished", "done", "complete", "completed", "success", "succeeded", "ok":
            return .finished
        case "failed", "error", "errored", "cancelled", "canceled", "aborted", "timeout":
            return .failed
        default:
            if normalized.contains("fail") || normalized.contains("error") {
                return .failed
            }
            if normalized.contains("finish") || normalized.contains("done") || normalized.contains("success") {
                return .finished
            }
            if normalized.contains("run") || normalized.contains("process") {
                return .running
            }
            return .unknown
        }
    }
}
