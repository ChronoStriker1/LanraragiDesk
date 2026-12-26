import Foundation
import LanraragiKit
import XCTest
@testable import LanraragiDesk

final class BatchPreviewWorkflowTests: XCTestCase {
    func testPluginHelpNormalizesServerLineBreaks() {
        XCTAssertEqual(BatchView.pluginHelp("Adds a timestamp to your archive. <br> This plugin follows the server settings."), "Adds a timestamp to your archive.\nThis plugin follows the server settings.")
        XCTAssertEqual(BatchView.pluginHelp("true <BR />false<br/>default"), "true\nfalse\ndefault")
        XCTAssertEqual(BatchView.pluginHelp("1 < 3 and 5 > 4"), "1 < 3 and 5 > 4")
    }

    private enum TestError: Error {
        case workflowDidNotStart
    }

    func testPluginBatchPrimaryActionReplacesQueueOnlyWhilePaused() {
        let queue = PluginBatchPrimaryAction.select(pluginPaused: false)
        XCTAssertEqual(queue, .queue)
        XCTAssertEqual(queue.title(pluginRunning: false), "Queue Batch")
        XCTAssertEqual(queue.title(pluginRunning: true), "Queueing…")

        let resume = PluginBatchPrimaryAction.select(pluginPaused: true)
        XCTAssertEqual(resume, .resume)
        XCTAssertEqual(resume.title(pluginRunning: false), "Resume")
        XCTAssertEqual(resume.title(pluginRunning: true), "Resume")
    }

    func testPluginBatchResumePlanAppliesEditedDelayWithoutChangingCheckpointProgress() {
        let checkpoint = pluginCheckpoint(
            nextIndex: 2,
            delayText: "4",
            ok: 1,
            fail: 1,
            indeterminate: 0
        )
        let resumed = PluginBatchResumePlan(
            checkpoint: checkpoint,
            editedDelayText: "0.75"
        ).checkpoint

        XCTAssertEqual(resumed.pluginDelayText, "0.75")
        XCTAssertEqual(resumed.nextIndex, 2)
        XCTAssertEqual(resumed.arcids, checkpoint.arcids)
        XCTAssertEqual(resumed.selectedPluginID, checkpoint.selectedPluginID)
        XCTAssertEqual(resumed.pluginArgText, checkpoint.pluginArgText)
        XCTAssertEqual(resumed.pluginApplyModeRaw, checkpoint.pluginApplyModeRaw)
        XCTAssertEqual(resumed.inProgress, true)
        XCTAssertEqual(resumed.paused, false)
        XCTAssertEqual(resumed.interrupted, false)
        XCTAssertEqual(resumed.okCount, 1)
        XCTAssertEqual(resumed.failCount, 1)
        XCTAssertEqual(resumed.indeterminateCount, 0)
        XCTAssertEqual(resumed.lastRunStatus, "Resuming • Active delay 0.75s.")
    }

    func testPluginBatchDelayStatusUsesSanitizedEditedValue() {
        XCTAssertEqual(
            PluginBatchDelayPresentation.resumeText(delayText: " 1.25 "),
            "Resume will use a 1.25s delay between runs."
        )
        XCTAssertEqual(PluginBatchDelayPresentation.seconds(from: "-3"), 0)
        XCTAssertEqual(PluginBatchDelayPresentation.seconds(from: "not a number"), 0)
    }

    func testPluginBatchDelayFormattingAndSleepStepHandleHugeFiniteValuesWithoutTrapping() {
        let huge = PluginBatchDelayPresentation.seconds(from: "1e19")
        XCTAssertEqual(huge, 1e19)
        XCTAssertFalse(PluginBatchDelayPresentation.display(huge).isEmpty)
        XCTAssertTrue(PluginBatchDelayPresentation.resumeText(delayText: "1e19").hasPrefix("Resume will use a "))
        XCTAssertEqual(PluginBatchDelayPresentation.stepNanoseconds(remainingSeconds: huge), 200_000_000)
        XCTAssertEqual(PluginBatchDelayPresentation.stepNanoseconds(remainingSeconds: 0.05), 50_000_000)
    }

    @MainActor
    func testPauseBetweenPluginRunsStopsPromptlyWhenPauseRequested() async {
        let runState = BatchRunState.shared
        let priorCancel = runState.pluginCancelRequested
        let priorPause = runState.pluginPauseRequested
        let priorStatus = runState.pluginRunStatus
        defer {
            runState.pluginCancelRequested = priorCancel
            runState.pluginPauseRequested = priorPause
            runState.pluginRunStatus = priorStatus
        }

        runState.pluginCancelRequested = false
        runState.pluginPauseRequested = true
        runState.pluginRunStatus = "Pausing after current archive finishes…"

        let view = BatchView()
        let start = Date()
        let stopped = await view.pauseBetweenPluginRuns(
            seconds: 600,
            done: 1,
            total: 2,
            ok: 1,
            fail: 0,
            indeterminate: 0
        )

        XCTAssertTrue(stopped)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        XCTAssertEqual(runState.pluginRunStatus, "Pausing after current archive finishes…")
    }

    func testTagBatchResumeStateCarriesPriorErrorsAndProgress() {
        let arcids = (0..<100).map { "arc-\($0)" }
        let checkpoint = TagBatchCheckpoint(
            profileID: UUID(),
            profileBaseURL: "https://example.test",
            arcids: arcids,
            nextIndex: 50,
            addTagsText: "tag:c",
            removeTagsText: "",
            inProgress: true,
            paused: true,
            interrupted: false,
            errorCount: 3,
            lastProgressText: "Paused. Processed 50/100 with 3 errors.",
            lastCurrentArchive: nil,
            lastErrors: ["arc-1: HTTP 500", "arc-2: HTTP 500", "arc-3: HTTP 500"],
            lastLiveEvents: []
        )

        let state = TagBatchResumeState(checkpoint: checkpoint, existingErrors: [])

        XCTAssertEqual(state.startIndex, 50)
        XCTAssertEqual(state.initialDone, 50)
        XCTAssertEqual(state.initialErrors, ["arc-1: HTTP 500", "arc-2: HTTP 500", "arc-3: HTTP 500"])
        XCTAssertEqual(state.initialErrorCount, 3)
        XCTAssertEqual(TagBatchResumeState.progressLine(forIndex: 50, total: 100), "Processed 51/100…")
        XCTAssertEqual(TagBatchResumeState.completionStatus(errorCount: state.initialErrorCount), "Done with 3 errors.")
        XCTAssertEqual(TagBatchResumeState.completionStatus(errorCount: 0), "Done.")
    }

    func testSuccessfulPreviewThenQueueQueuesExactlyOnce() throws {
        var workflow = BatchPreviewWorkflow()
        let run = try startedRun(workflow.begin(id: UUID()))

        XCTAssertEqual(workflow.complete(run, outcome: .succeeded), .queueBatch)
        XCTAssertEqual(workflow.complete(run, outcome: .succeeded), .ignored)
        XCTAssertNil(workflow.activeRun)
    }

    func testFailedPreviewDoesNotQueue() throws {
        var workflow = BatchPreviewWorkflow()
        let run = try startedRun(workflow.begin(id: UUID()))

        XCTAssertEqual(workflow.complete(run, outcome: .failed), .failed)
        XCTAssertNil(workflow.activeRun)
    }

    func testCancellationStaysOwnedUntilTaskFinishesAndDoesNotQueue() throws {
        var workflow = BatchPreviewWorkflow()
        let run = try startedRun(workflow.begin(id: UUID()))

        XCTAssertTrue(workflow.requestCancellation())
        XCTAssertTrue(workflow.owns(run))
        XCTAssertFalse(workflow.acceptsUpdates(from: run))
        XCTAssertEqual(workflow.begin(id: UUID()), .alreadyRunning)
        XCTAssertEqual(workflow.complete(run, outcome: .succeeded), .cancelled)
        XCTAssertNil(workflow.activeRun)
    }

    func testTaskCancellationDoesNotQueueWithoutExplicitRequest() throws {
        var workflow = BatchPreviewWorkflow()
        let run = try startedRun(workflow.begin(id: UUID()))

        XCTAssertEqual(workflow.complete(run, outcome: .cancelled), .cancelled)
    }

    func testPluginBatchLaunchValidationAllowsUnchangedIdleLaunch() {
        let launch = launchFixture()

        XCTAssertEqual(evaluate(launch), .allowed)
    }

    func testPluginBatchLaunchValidationRejectsEitherBusyState() {
        let launch = launchFixture()

        XCTAssertEqual(evaluate(launch, running: true), .busy)
        XCTAssertEqual(evaluate(launch, pluginRunning: true), .busy)
    }

    func testPluginBatchLaunchValidationRejectsEveryChangedSetting() {
        let launch = launchFixture()
        let otherProfile = Profile(name: "Other", baseURL: URL(string: "https://other.example")!)

        XCTAssertEqual(evaluate(launch, selectedProfile: otherProfile), .settingsChanged)
        XCTAssertEqual(evaluate(launch, selectedPluginID: "different"), .settingsChanged)
        XCTAssertEqual(evaluate(launch, selectedArcids: ["other"]), .settingsChanged)
        XCTAssertEqual(evaluate(launch, pluginArgText: "different"), .settingsChanged)
        XCTAssertEqual(evaluate(launch, pluginDelayText: "different"), .settingsChanged)
        XCTAssertEqual(evaluate(launch, pluginApplyMode: .replaceWithPluginData), .settingsChanged)
    }

    @MainActor
    func testPluginBatchPreviewMergesPluginPatchIntoExistingMetadata() {
        let view = BatchView()
        let patch = PluginMetadataPatch(title: "New Title", tags: "artist:New", summary: nil)

        let pluginOnly = view.previewMetadata(
            originalTitle: "Old Title",
            originalTags: "language:English",
            originalSummary: "Old Summary",
            pluginPatch: patch,
            mode: .mergeWithExisting
        )

        XCTAssertEqual(pluginOnly.title, "New Title")
        XCTAssertEqual(pluginOnly.tags, "language:English, artist:New")
        XCTAssertEqual(pluginOnly.summary, "Old Summary")
    }

    func testQueuedMetadataPatchUsesSelectedBatchApplyMode() {
        let patch = PluginMetadataPatch(
            title: "Plugin title",
            tags: "artist:New, LANGUAGE:english, Artist:new",
            summary: "Plugin summary"
        )

        let merged = QueuedPluginPatchApplier.merge(
            patch,
            currentTitle: "Old title",
            currentTags: "artist:Old, language:English, ARTIST:old",
            currentSummary: "Old summary",
            mode: .mergeWithExisting
        )
        let replaced = QueuedPluginPatchApplier.merge(
            patch,
            currentTitle: "Old title",
            currentTags: "artist:Old, language:English, ARTIST:old",
            currentSummary: "Old summary",
            mode: .replaceWithPluginData
        )

        XCTAssertEqual(merged.title, "Plugin title")
        XCTAssertEqual(merged.tags, "artist:Old, language:English, artist:New")
        XCTAssertEqual(merged.summary, "Plugin summary")
        XCTAssertEqual(replaced.title, "Plugin title")
        XCTAssertEqual(replaced.tags, "artist:New, LANGUAGE:english")
        XCTAssertEqual(replaced.summary, "Plugin summary")
    }

    private func startedRun(
        _ result: BatchPreviewWorkflow.BeginResult
    ) throws -> BatchPreviewWorkflow.Run {
        guard case .started(let run) = result else {
            XCTFail("Expected workflow to start")
            throw TestError.workflowDidNotStart
        }
        return run
    }

    private func launchFixture() -> PluginBatchLaunch {
        PluginBatchLaunch(
            profile: Profile(name: "Test", baseURL: URL(string: "https://example.test")!),
            pluginID: "plugin",
            arcids: ["a", "b"],
            pluginArgText: "argument",
            pluginDelayText: "2",
            pluginApplyMode: .mergeWithExisting
        )
    }

    private func pluginCheckpoint(
        nextIndex: Int,
        delayText: String,
        ok: Int,
        fail: Int,
        indeterminate: Int
    ) -> PluginBatchCheckpoint {
        PluginBatchCheckpoint(
            profileID: UUID(),
            profileBaseURL: "https://example.test",
            arcids: ["a", "b", "c", "d"],
            nextIndex: nextIndex,
            selectedPluginID: "plugin",
            pluginArgText: "argument",
            pluginDelayText: delayText,
            pluginApplyModeRaw: PluginApplyMode.mergeWithExisting.rawValue,
            inProgress: true,
            paused: true,
            interrupted: false,
            okCount: ok,
            failCount: fail,
            indeterminateCount: indeterminate,
            lastRunStatus: "Paused",
            lastCurrentArchive: "b",
            lastLiveEvents: ["Processed b"]
        )
    }

    private func evaluate(
        _ launch: PluginBatchLaunch,
        running: Bool = false,
        pluginRunning: Bool = false,
        selectedProfile: Profile? = nil,
        selectedPluginID: String? = nil,
        selectedArcids: [String]? = nil,
        pluginArgText: String? = nil,
        pluginDelayText: String? = nil,
        pluginApplyMode: PluginApplyMode? = nil
    ) -> PluginBatchLaunchDecision {
        PluginBatchLaunchDecision.evaluate(
            launch: launch,
            running: running,
            pluginRunning: pluginRunning,
            selectedProfile: selectedProfile ?? launch.profile,
            selectedPluginID: selectedPluginID ?? launch.pluginID,
            selectedArcids: selectedArcids ?? launch.arcids,
            pluginArgText: pluginArgText ?? launch.pluginArgText,
            pluginDelayText: pluginDelayText ?? launch.pluginDelayText,
            pluginApplyMode: pluginApplyMode ?? launch.pluginApplyMode
        )
    }
}
