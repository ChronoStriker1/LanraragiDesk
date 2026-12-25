import Foundation
import SwiftUI
import LanraragiKit

// MARK: - Tag batch run engine

extension BatchView {
    func run() {
        guard let profile = appModel.selectedProfile else { return }
        let add = TagParsing.tokens(addTagsText)
        let remove = TagParsing.tokens(removeTagsText)
        let arcids = appModel.selection.arcids.filter { !LANraragiID.isTankoubon($0) }.sorted()
        if arcids.isEmpty { return }
        if add.isEmpty && remove.isEmpty { return }

        let checkpoint = TagBatchCheckpoint(
            profileID: profile.id,
            profileBaseURL: profile.baseURL.absoluteString,
            arcids: arcids,
            nextIndex: 0,
            addTagsText: addTagsText,
            removeTagsText: removeTagsText,
            inProgress: true,
            paused: false,
            interrupted: false,
            errorCount: 0,
            lastProgressText: "Starting…",
            lastCurrentArchive: nil,
            lastErrors: [],
            lastLiveEvents: []
        )
        saveTagBatchCheckpoint(checkpoint)
        refreshResumableTagBatch()

        startTagBatch(
            profile: profile,
            arcids: arcids,
            add: add,
            remove: remove,
            startIndex: 0,
            resumed: false
        )
    }

    func startTagBatch(
        profile: Profile,
        arcids: [String],
        add: [String],
        remove: [String],
        startIndex: Int,
        resumed: Bool,
        initialDone: Int = 0,
        initialErrors: [String] = [],
        initialErrorCount: Int = 0
    ) {
        let startingDone = resumed ? min(max(0, initialDone), arcids.count) : 0
        let startingErrors = resumed ? initialErrors : []
        let carriedErrorCount = resumed ? max(initialErrorCount, startingErrors.count) : 0
        let overflowPriorErrors = max(0, carriedErrorCount - startingErrors.count)

        runState.running = true
        runState.batchCancelRequested = false
        runState.batchPauseRequested = false
        runState.batchCurrentArchive = nil
        runState.errors = startingErrors
        if !resumed {
            runState.batchLiveEvents = []
        }
        if resumed {
            let startHuman = min(max(startIndex + 1, 1), max(arcids.count, 1))
            runState.progressText = "Resumed at archive \(startHuman)/\(arcids.count)…"
            appendBatchLiveEvent("Resumed at \(startHuman)/\(arcids.count)")
            appModel.activity.add(.init(kind: .action, title: "Tag batch resumed", detail: "\(startHuman)/\(arcids.count)"))
        } else {
            runState.progressText = "Starting…"
            appModel.activity.add(.init(kind: .action, title: "Batch started", detail: "\(arcids.count) archives"))
            appendBatchLiveEvent("Started \(arcids.count) archives")
        }
        persistTagCheckpointUI(
            inProgress: true,
            paused: false,
            errorCount: carriedErrorCount,
            progressText: runState.progressText,
            currentArchive: nil
        )

        runState.task?.cancel()
        runState.task = Task {
            var done = startingDone
            for index in startIndex..<arcids.count {
                let arcid = arcids[index]
                if runState.batchCancelRequested || runState.batchPauseRequested { break }
                runState.batchCurrentArchive = displayName(for: arcid)

                let currentErrorsBefore = runState.errors.count + overflowPriorErrors
                persistTagCheckpointIndexAndUI(nextIndex: index, errorCount: currentErrorsBefore)

                do {
                    let outcome = try await TagBatchArchiveUpdater.apply(
                        profile: profile,
                        arcid: arcid,
                        add: add,
                        remove: remove,
                        archives: appModel.archives,
                        isCancelled: { await MainActor.run { runState.batchCancelRequested } }
                    )
                    if case .cancelled = outcome { break }
                    switch outcome {
                    case .cancelled:
                        break
                    case .unchanged:
                        appendBatchLiveEvent("No changes for \(displayName(for: arcid))")
                        done += 1
                        runState.progressText = TagBatchResumeState.progressLine(forIndex: index, total: arcids.count)
                        let unchangedErrors = runState.errors.count + overflowPriorErrors
                        persistTagCheckpointIndexAndUI(nextIndex: index, errorCount: unchangedErrors)
                        continue
                    case .updated(let meta, let newTags):
                        appendBatchLiveEvent(metadataChangeLiveMessage(
                            prefix: "Saved",
                            arcid: arcid,
                            beforeTitle: meta.title ?? "",
                            beforeTags: meta.tags ?? "",
                            beforeSummary: meta.summary ?? "",
                            afterTitle: meta.title ?? "",
                            afterTags: newTags,
                            afterSummary: meta.summary ?? ""
                        ))
                    }
                } catch {
                    let msg = "\(arcid): \(ErrorPresenter.short(error))"
                    runState.errors.append(msg)
                    appendBatchLiveEvent("Failed \(displayName(for: arcid)): \(ErrorPresenter.short(error))")
                }

                done += 1
                runState.progressText = TagBatchResumeState.progressLine(forIndex: index, total: arcids.count)
                let currentErrorsAfter = runState.errors.count + overflowPriorErrors
                persistTagCheckpointIndexAndUI(nextIndex: index, errorCount: currentErrorsAfter)

                if runState.batchPauseRequested {
                    if let existing = loadTagBatchCheckpoint() {
                        var updated = existing
                        // Redo the last touched archive on resume.
                        updated.nextIndex = max(0, index)
                        updated.paused = true
                        updated.inProgress = true
                        updated.interrupted = false
                        updated.lastProgressText = runState.progressText
                        updated.lastCurrentArchive = runState.batchCurrentArchive
                        updated.errorCount = currentErrorsAfter
                        updated.lastErrors = Array(runState.errors.prefix(50))
                        updated.lastLiveEvents = trimmedCheckpointEvents(runState.batchLiveEvents)
                        saveTagBatchCheckpoint(updated)
                    }
                    break
                }
            }

            let cancelledByRequest = runState.batchCancelRequested
            let pausedByRequest = runState.batchPauseRequested
            let wasCancelled = cancelledByRequest || Task.isCancelled
            let finalErrorCount = runState.errors.count + overflowPriorErrors

            runState.running = false
            runState.batchCurrentArchive = nil
            if pausedByRequest {
                runState.progressText = "Paused. Processed \(done)/\(arcids.count) with \(finalErrorCount) errors."
            } else if wasCancelled {
                runState.progressText = "Cancelled."
            } else {
                runState.progressText = TagBatchResumeState.completionStatus(errorCount: finalErrorCount)
            }
            runState.batchCancelRequested = false
            runState.batchPauseRequested = false
            runState.task = nil

            if pausedByRequest {
                appModel.activity.add(.init(kind: .warning, title: "Batch paused"))
                persistTagCheckpointUI(
                    inProgress: true,
                    paused: true,
                    errorCount: finalErrorCount,
                    progressText: runState.progressText,
                    currentArchive: nil
                )
                refreshResumableTagBatch()
            } else {
                clearTagBatchCheckpoint()
                refreshResumableTagBatch()
                if wasCancelled {
                    appModel.activity.add(.init(kind: .warning, title: "Batch cancelled"))
                } else if finalErrorCount == 0 {
                    appModel.activity.add(.init(kind: .action, title: "Batch completed", detail: "\(arcids.count) archives"))
                } else {
                    appModel.activity.add(.init(kind: .warning, title: "Batch completed with errors", detail: "\(finalErrorCount) errors"))
                }
            }
        }
    }

    func requestBatchCancel() {
        guard runState.running, !runState.batchCancelRequested else { return }
        runState.batchCancelRequested = true
        runState.progressText = "Stopping after current archive save finishes…"
        persistTagCheckpointUI(
            inProgress: true,
            paused: false,
            errorCount: nil,
            progressText: runState.progressText,
            currentArchive: runState.batchCurrentArchive
        )
        appModel.activity.add(.init(kind: .warning, title: "Batch cancel requested"))
    }

    func requestBatchPause() {
        guard runState.running, !runState.batchPauseRequested else { return }
        runState.batchPauseRequested = true
        runState.progressText = "Pausing after current archive save finishes…"
        persistTagCheckpointUI(
            inProgress: true,
            paused: false,
            errorCount: nil,
            progressText: runState.progressText,
            currentArchive: runState.batchCurrentArchive
        )
        appModel.activity.add(.init(kind: .warning, title: "Batch pause requested"))
    }

    func resumeTagBatchFromCheckpoint() {
        guard let profile = appModel.selectedProfile else { return }
        guard let checkpoint = resumableTagBatch else { return }
        guard !checkpoint.arcids.isEmpty else {
            clearTagBatchCheckpoint()
            refreshResumableTagBatch()
            return
        }

        // Make the UI reflect the resumable batch context.
        appModel.selection.clear()
        appModel.selection.add(checkpoint.arcids)

        addTagsText = checkpoint.addTagsText
        removeTagsText = checkpoint.removeTagsText
        restoreTagUIFromCheckpointIfNeeded(checkpoint)

        let add = TagParsing.tokens(checkpoint.addTagsText)
        let remove = TagParsing.tokens(checkpoint.removeTagsText)
        if add.isEmpty && remove.isEmpty {
            clearTagBatchCheckpoint()
            refreshResumableTagBatch()
            return
        }

        let resumeState = TagBatchResumeState(checkpoint: checkpoint, existingErrors: runState.errors)
        startTagBatch(
            profile: profile,
            arcids: checkpoint.arcids,
            add: add,
            remove: remove,
            startIndex: resumeState.startIndex,
            resumed: true,
            initialDone: resumeState.initialDone,
            initialErrors: resumeState.initialErrors,
            initialErrorCount: resumeState.initialErrorCount
        )
    }

    func refreshResumableTagBatch() {
        guard let profile = appModel.selectedProfile else {
            resumableTagBatch = nil
            return
        }
        guard let checkpoint = loadTagBatchCheckpoint() else {
            resumableTagBatch = nil
            return
        }
        if checkpoint.profileID == profile.id || checkpoint.profileBaseURL == profile.baseURL.absoluteString {
            resumableTagBatch = checkpoint
            restoreTagUIFromCheckpointIfNeeded(checkpoint)
        } else {
            resumableTagBatch = nil
        }
    }

    func loadTagBatchCheckpoint() -> TagBatchCheckpoint? {
        guard let data = UserDefaults.standard.data(forKey: tagBatchCheckpointKey) else { return nil }
        return try? JSONDecoder().decode(TagBatchCheckpoint.self, from: data)
    }

    func saveTagBatchCheckpoint(_ checkpoint: TagBatchCheckpoint) {
        if let data = try? JSONEncoder().encode(checkpoint) {
            UserDefaults.standard.set(data, forKey: tagBatchCheckpointKey)
        }
    }

    func clearTagBatchCheckpoint() {
        UserDefaults.standard.removeObject(forKey: tagBatchCheckpointKey)
    }

    func normalizeTags(_ s: String) -> String {
        TagBatchArchiveUpdater.normalizeTags(s)
    }

    func applyTagEdits(old: String, add: [String], remove: [String]) -> String {
        TagBatchArchiveUpdater.applyTagEdits(old: old, add: add, remove: remove)
    }
    func trimmedCheckpointEvents(_ events: [String]) -> [String] {
        Array(events.prefix(200))
    }
    func persistTagCheckpointIndexAndUI(nextIndex: Int, errorCount: Int) {
        guard let existing = loadTagBatchCheckpoint() else { return }
        var updated = existing
        updated.nextIndex = nextIndex
        updated.inProgress = true
        updated.paused = false
        updated.interrupted = false
        updated.errorCount = errorCount
        updated.lastProgressText = runState.progressText
        updated.lastCurrentArchive = runState.batchCurrentArchive
        updated.lastErrors = Array(runState.errors.prefix(50))
        updated.lastLiveEvents = trimmedCheckpointEvents(runState.batchLiveEvents)
        saveTagBatchCheckpoint(updated)
    }

    func persistTagCheckpointUI(
        inProgress: Bool,
        paused: Bool,
        errorCount: Int?,
        progressText: String?,
        currentArchive: String?
    ) {
        guard let existing = loadTagBatchCheckpoint() else { return }
        var updated = existing
        updated.inProgress = inProgress
        updated.paused = paused
        updated.interrupted = false
        if let errorCount { updated.errorCount = errorCount }
        updated.lastProgressText = progressText
        updated.lastCurrentArchive = currentArchive
        updated.lastErrors = Array(runState.errors.prefix(50))
        updated.lastLiveEvents = trimmedCheckpointEvents(runState.batchLiveEvents)
        saveTagBatchCheckpoint(updated)
    }
    func restoreTagUIFromCheckpointIfNeeded(_ checkpoint: TagBatchCheckpoint) {
        guard !runState.running && !runState.pluginRunning else { return }
        guard !restoredTagCheckpointUI else { return }

        // If the app was closed mid-run, treat as interrupted and surface context.
        if (checkpoint.inProgress ?? false) && !(checkpoint.paused ?? false) {
            if var updated = loadTagBatchCheckpoint() {
                updated.interrupted = true
                updated.lastProgressText = updated.lastProgressText ?? "Interrupted. Resume to continue."
                saveTagBatchCheckpoint(updated)
                resumableTagBatch = updated
            }
        }

        runState.progressText = checkpoint.lastProgressText ?? runState.progressText
        runState.batchCurrentArchive = checkpoint.lastCurrentArchive ?? runState.batchCurrentArchive
        runState.errors = checkpoint.lastErrors ?? runState.errors
        runState.batchLiveEvents = checkpoint.lastLiveEvents ?? runState.batchLiveEvents
        runState.liveEvents = (checkpoint.lastLiveEvents ?? []).map { event in
            guard event.hasPrefix("["), let closingBracket = event.firstIndex(of: "]") else {
                return "[TAG] \(event)"
            }
            let timestamp = event[...closingBracket]
            let message = event[event.index(after: closingBracket)...].drop(while: { $0.isWhitespace })
            return "\(timestamp) [TAG] \(message)"
        } + runState.liveEvents
        restoredTagCheckpointUI = true
    }
    func tagCheckpointBannerText(_ checkpoint: TagBatchCheckpoint) -> String {
        let state: String = {
            if checkpoint.interrupted ?? false { return "Interrupted" }
            if checkpoint.paused ?? false { return "Paused" }
            if checkpoint.inProgress ?? false { return "In progress" }
            return "Recoverable"
        }()
        return "\(state) tag batch found (\(checkpoint.arcids.count) archives)."
    }
}

enum TagBatchArchiveUpdater {
    enum Outcome: Equatable, Sendable {
        case cancelled
        case unchanged
        case updated(before: ArchiveMetadata, afterTags: String)
    }

    static func apply(
        profile: Profile,
        arcid: String,
        add: [String],
        remove: [String],
        archives: ArchiveLoader,
        isCancelled: @Sendable () async -> Bool = { false }
    ) async throws -> Outcome {
        let meta = try await archives.metadata(profile: profile, arcid: arcid, forceRefresh: true)
        if await isCancelled() { return .cancelled }
        let oldTags = meta.tags ?? ""
        let newTags = applyTagEdits(old: oldTags, add: add, remove: remove)
        if normalizeTags(oldTags) == normalizeTags(newTags) {
            return .unchanged
        }
        _ = try await archives.updateMetadata(
            profile: profile,
            arcid: arcid,
            title: meta.title ?? "",
            tags: newTags,
            summary: meta.summary ?? ""
        )
        return .updated(before: meta, afterTags: newTags)
    }

    static func normalizeTags(_ s: String) -> String {
        TagParsing.tokens(s).map { $0.lowercased() }.sorted().joined(separator: ",")
    }

    static func applyTagEdits(old: String, add: [String], remove: [String]) -> String {
        var items = TagParsing.tokens(old)
        var setLower = Set(items.map { $0.lowercased() })

        let removeLower = Set(remove.map { $0.lowercased() })
        if !removeLower.isEmpty {
            items.removeAll { removeLower.contains($0.lowercased()) }
            setLower = Set(items.map { $0.lowercased() })
        }

        for a in add {
            let key = a.lowercased()
            if setLower.insert(key).inserted {
                items.append(a)
            }
        }

        return items.joined(separator: ", ")
    }
}

struct TagBatchResumeState: Equatable {
    let startIndex: Int
    let initialDone: Int
    let initialErrors: [String]
    let initialErrorCount: Int

    init(checkpoint: TagBatchCheckpoint, existingErrors: [String]) {
        let clampedStart = min(max(0, checkpoint.nextIndex), max(0, checkpoint.arcids.count - 1))
        self.startIndex = clampedStart
        self.initialDone = clampedStart
        let restoredErrors = existingErrors.isEmpty ? (checkpoint.lastErrors ?? []) : existingErrors
        self.initialErrors = restoredErrors
        self.initialErrorCount = max(checkpoint.errorCount ?? 0, restoredErrors.count)
    }

    static func progressLine(forIndex index: Int, total: Int) -> String {
        "Processed \(index + 1)/\(total)…"
    }

    static func completionStatus(errorCount: Int) -> String {
        errorCount == 0 ? "Done." : "Done with \(errorCount) errors."
    }
}
