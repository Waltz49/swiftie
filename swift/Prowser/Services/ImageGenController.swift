import Foundation
import ImageIO

/// Swift port of `imagegen_plugins/image_gen_controller.py`.
/// UI refresh is driven by ``AppState/imageGenQueueChromeRevision`` (not Swift Observation).
@MainActor
final class ImageGenController {
    private let config: AppConfig
    private let modelTasks: MfluxGenerationTasks
    private let fluxPromptTasks: FluxPromptModelTasks
    private let foregroundTasks: FluxPromptModelTasks
    private let registry: ImageGenRegistry
    private weak var loraBridge: LoRABridge?

    /// AppState hook so demoted per-job held rows stay visible when ``jobs_show_held_jobs`` was off.
    var ensureHeldJobsVisibleInPanel: (() -> Void)?

    private(set) var queue: ImageGenQueueFile = ImageGenQueueFile()
    private(set) var activeJobID: String?
    private(set) var isProcessing = false
    private(set) var lastError = ""
    private(set) var progressMessage = ""
    private(set) var taskStatusHTML = ""
    private(set) var progressivePreviewPath: String?
    private(set) var showProgressiveImages = false
    private var progressiveBrowseOpened = false
    /// Python ``_progressive_list_sync_output_path`` — one directory rescan per output file.
    private var progressiveListSyncOutputPath: String = ""
    private var activeOutputPath: String?
    private(set) var holdJobQueue = false
    private(set) var queueRevision = 0
    private(set) var dialogBuildPauseCount = 0
    private(set) var activeStripView = ActiveJobStripStatusView()
    private(set) var skipSeriesCopyInFlight = false
    private(set) var cooldownSecondsRemaining = 0

    private var skipSeriesCopyRequested = false
    private var generationStartTime: Date?
    private var stepProgressStartTime: Date?
    private var stepProgressCompletedAt: Date?
    private var frozenElapsedSeconds: Double?
    private var generationStepTiming = JobGenerationStepTimingState()
    private var historicalAvgTotalSeconds: Double?
    private var generationTimingKey: GenerationTimingKey?
    private var liveStep = 0
    private var liveStepTotal = 0
    private var liveEstimateSeconds: Double?
    private var statusRefreshTask: Task<Void, Never>?
    private let queuePersistCoalescer = QueuePersistenceCoalescer()
    /// ``queueSnapshot()`` row count without mapping jobs (updated on queue structure edits).
    private var cachedQueueSnapshotCount = 0
    private(set) var lastQueueUIChangeKind: QueueUIChangeKind = .structure
    private var copiesTotal = 0
    private var copiesDone = 0
    private var copyBatchActive = false
    private var activeDisplayIndex = 0
    private var activeThumbnailPaths: [String] = []
    /// Last card-input thumbnails from ``buildQueueStatusView`` (matches Python ``_active_job_card_thumbnail_paths``).
    private var activeJobCardThumbnailPathsCache: [String] = []
    private var activePluginID = ""
    private var activeFunction = "create"
    private var activeJobNumber: Int?
    private var pendingValues: [String: Any] = [:]
    /// Settings frozen for the in-flight copy so EXIF survives a mid-run Update
    /// (Python ``_copy_cycle_values`` / ``_copy_cycle_plugin``).
    private var copyCycleValues: [String: Any] = [:]
    private var copyCyclePluginID = ""
    /// Prompt actually sent to the image worker (refined when applicable); used for EXIF only.
    private var copyCycleWorkerPrompt = ""
    /// Klein-edit aspect/screen-size pad temps from ``build_payload`` (Python ``_aspect_pad_temp_paths``).
    private var aspectPadTempPaths: [String] = []
    private var stepRunning: [String: Any]?
    private var stepPendingDoc: [String: Any]?
    /// Refined prompt for the in-flight copy only (Python ``_launch_refined_prompt``).
    private var launchRefinedPrompt = ""
    private var lastCompletedOutputPath = ""
    private var lastCompletedPrompt = ""
    private var lastCompletedValues: [String: Any] = [:]
    private var jobAIStageActive = false
    private var jobAICharsReceived = 0
    private var jobAILastProgressBucket = -1
    private var cooldownTask: Task<Void, Never>?
    private var cooldownDisplayTask: Task<Void, Never>?
    private var cooldownBeforeNextJob = false
    /// Last cooldown second shown in the strip (skip redundant 500ms timer polls).
    private var lastCooldownUISecond: Int?
    /// Visibility + row structure last pushed to the jobs pane. Live progress keeps this key.
    private var lastStripPublishKey = ""
    private var stripLiveSinks: [ObjectIdentifier: @MainActor (ActiveJobStripStatusView) -> Void] = [:]
    private var liveStatusTask: Task<Void, Never>?
    private var liveStatusTimer: Timer?
    private let liveStatusTimerTarget = LiveStripStatusTimerTarget()
    private var activeStatusView: QueueJobStatusView?
    private var lastResolvedLoraStatusLabel: String?
    private var quitAfterCurrentWorker = false
    private var deferredQuitWaitAllJobs = false
    private var queueAdvanceSuppressed = false
    private var exitQueuePersisted = false
    private var queuePersistSuppressed = false
    /// LM was reachable before pre-generation unload; keeps text-refinement toggle visible mid-batch.
    private var lmStudioAvailableBeforePreGenUnload = false
    private var lmStudioStartupProbeStarted = false
    private var startupQueueHold = false
    private var startupQueueReleaseToken = 0
    private var deferTryStartQueuedJobTask: Task<Void, Never>?
    private let gpuCleanupPollMs = 2_000
    private let launchGateTeardownPollMs = 50
    private let launchGateTeardownMaxAttempts = 40
    private let launchGateOrphanPollMs = 250
    private let launchGateOrphanMaxAttempts = 8
    private var copyBatchCancelled = false
    private var pendingCancelJobID = ""
    private var suppressTaskFailureUI = false
    /// Set when the user confirms quit during an active worker so a second ``applicationShouldTerminate`` can finish (Python ``_api_quit_in_progress``).
    private var terminateQuitConfirmed = false
    private let deferredQuitDialog = DeferredQuitDialog()

    var onDeferredQuitComplete: (() -> Void)?

    var suspendBackgroundIdleProcessing: (() -> Void)?
    /// Optional: await in-flight idle batch stop after suspend (wired from AppState).
    var waitUntilBackgroundIdleStopped: (() async -> Void)?
    var resumeBackgroundIdleProcessing: (() -> Void)?
    private var backgroundIdleSuspendedForGeneration = false

    fileprivate func syncBackgroundIdleSuspendForGeneration() {
        let busy = isProcessing || generationWorkerActive() || isRunning()
        if busy {
            if !backgroundIdleSuspendedForGeneration {
                backgroundIdleSuspendedForGeneration = true
                suspendBackgroundIdleProcessing?()
                // Drain any in-flight idle extract so it cannot overwrite thumbs/features
                // while generation outputs refresh caches.
                let wait = waitUntilBackgroundIdleStopped
                Task { @MainActor in
                    await wait?()
                }
            }
        } else if backgroundIdleSuspendedForGeneration {
            backgroundIdleSuspendedForGeneration = false
            resumeBackgroundIdleProcessing?()
        }
    }

    var isEnabled: Bool {
        guard BundleCapabilities.imageGenUIEnabled else { return false }
        if registry.isAvailable { return true }
        if MfluxToolchain.shared.isAvailable { return true }
        return FileManager.default.isExecutableFile(atPath: config.imagegenVenvPythonPath())
            && ImageGenPythonBundle.rootURL() != nil
    }

    /// Status-bar hint when ``isEnabled`` is false (menu uses the same gate).
    func unavailableStatusMessage() -> String {
        if !BundleCapabilities.imageGenUIEnabled {
            return "Image generation is not included in this build."
        }
        if ImageGenPythonBundle.rootURL() == nil {
            return "Image generation: bundled pipeline scripts are missing from the app."
        }
        if !MfluxToolchain.shared.isAvailable,
           !FileManager.default.isExecutableFile(atPath: config.imagegenVenvPythonPath()) {
            let detail = MfluxToolchain.shared.lastProbeError
            if !detail.isEmpty { return detail }
            return "Image generation: install the imagegen venv in Preferences → Image Generation."
        }
        return "Image generation is not available."
    }

    /// Port of Python ``can_skip_active_series_copy``: an in-flight ``generate`` copy may be
    /// ended early (single-copy jobs too — skipping the last copy finishes the job).
    /// Swift also allows skip during queued job AI prompt refinement (LM Studio stream only; no model unload).
    var canSkipActiveSeriesCopy: Bool {
        if skipSeriesCopyRequested { return false }
        guard cooldownSecondsRemaining == 0 else { return false }
        if jobAIStageActive, fluxPromptTasks.isBusy { return true }
        guard modelTasks.isBusy, modelTasks.activeKind == "generate" else { return false }
        return true
    }

    func activeJobRelationHeading(for path: String) -> String? {
        guard isEnabled, viewingPathMatchesActiveGeneration(path) else { return nil }
        if viewingPathIsActiveGenerationOutput(path) {
            return "Output of Active Job"
        }
        return "Input to Active Job"
    }

    func viewingPathMatchesActiveGeneration(_ path: String) -> Bool {
        guard isEnabled, !path.isEmpty else { return false }
        guard isProcessing || cooldownSecondsRemaining > 0 else { return false }
        let norm = associationPathKey(path)
        return pathsAssociatedWithActiveGeneration().contains(norm)
    }

    func viewingPathIsActiveGenerationOutput(_ path: String) -> Bool {
        guard let activeOutputPath, !activeOutputPath.isEmpty else { return false }
        guard isProcessing || cooldownSecondsRemaining > 0 else { return false }
        return associationPathKey(path) == associationPathKey(activeOutputPath)
    }

    /// MFLUX stepwise workers still write previews to the job output path; the UI must
    /// ignore those disk updates when intermediate images are off (Python gates browse refresh).
    func shouldSuppressGenerationOutputDiskUpdates(for path: String) -> Bool {
        guard !showProgressiveImages else { return false }
        return viewingPathIsActiveGenerationOutput(path)
    }

    /// Port of Python ``_progressive_images_supported_for_work``.
    func progressiveImagesSupportedForWork() -> Bool {
        if pipelineSupportsProgressiveImages(pluginID: activePluginID) {
            return true
        }
        for job in queue.jobs {
            if pipelineSupportsProgressiveImages(pluginID: job.pluginID) {
                return true
            }
        }
        return false
    }

    private func pipelineSupportsProgressiveImages(pluginID: String) -> Bool {
        guard !pluginID.isEmpty,
              let plugin = ImageGenPluginCatalog.plugin(pluginID: pluginID) else {
            return false
        }
        return ImageGenPipelineModes.mode(pipelineID: plugin.pipelineID)?.supportsProgressiveImages == true
    }

    var isDialogBuildPaused: Bool { dialogBuildPauseCount > 0 }

    var onImageGenerated: ((String) -> Void)?
    /// Called when a progressive step preview is written to disk (debounced by AppState).
    /// Second argument is true when browse should be entered (first preview or final step).
    var onProgressivePreview: ((String, Bool, Int, Int) -> Void)?
    var onQueueChanged: ((QueueUIChangeKind) -> Void)?
    /// Fired after async queue row status views (plugin payload) finish building.
    var onQueueStatusDetailsReady: (() -> Void)?

    /// In-place progress-strip updates (fill, elapsed, cooldown count). Does not refresh job cards.
    func setStripLiveSink(
        _ id: ObjectIdentifier,
        _ sink: (@MainActor (ActiveJobStripStatusView) -> Void)?
    ) {
        if let sink {
            stripLiveSinks[id] = sink
        } else {
            stripLiveSinks.removeValue(forKey: id)
        }
    }

    init(
        config: AppConfig,
        modelTasks: MfluxGenerationTasks,
        fluxPromptTasks: FluxPromptModelTasks,
        foregroundTasks: FluxPromptModelTasks,
        registry: ImageGenRegistry
    ) {
        self.config = config
        self.modelTasks = modelTasks
        self.fluxPromptTasks = fluxPromptTasks
        self.foregroundTasks = foregroundTasks
        self.registry = registry
        LoraTriggerPlacement.bind(config: config)
        let imagegen = config.rawSettings()["imagegen"] as? [String: Any] ?? [:]
        reloadToolbarSettings(from: imagegen)
        restorePersistedJobQueue()
        wireBridgeCallbacks()
    }

    func bind(loraBridge: LoRABridge) {
        self.loraBridge = loraBridge
    }

    private func snapshotSubmitValues(pluginID: String, values: [String: Any]) async throws -> [String: Any] {
        try await loraBridge?.ensureCatalogMigrated()
        return try await registry.normalizeValues(pluginID: pluginID, values: values, mode: "snapshot")
    }

    func beginImageGenDialogBuild() {
        dialogBuildPauseCount += 1
    }

    func endImageGenDialogBuild() {
        dialogBuildPauseCount = max(0, dialogBuildPauseCount - 1)
        if dialogBuildPauseCount == 0 {
            bumpQueueRevision()
        }
    }

    func reloadQueue() {
        restorePersistedJobQueue()
    }

    func reloadEnvironment() {
        MfluxToolchain.shared.bind(config: config)
        bumpQueueRevision()
    }

    func scheduleStartupQueueRelease(delayMs: Int = 6_000) {
        guard startupQueueHold, !holdJobQueue else { return }
        startupQueueReleaseToken += 1
        let token = startupQueueReleaseToken
        Task { @MainActor [weak self] in
            guard let self else { return }
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard token == self.startupQueueReleaseToken else { return }
            self.releaseStartupQueueHold()
            if let swiftRegistry = self.registry as? SwiftImageGenRegistry {
                swiftRegistry.prewarmDialogPluginLists()
            }
        }
    }

    func jobsPaneTitleSuffix() -> String {
        guard holdJobQueue else { return "" }
        if activeJobID != nil && (isProcessing || cooldownSecondsRemaining > 0) {
            return " - Quiesce"
        }
        return " - HOLD"
    }

    func reloadToolbarSettings(from imagegen: [String: Any]) {
        showProgressiveImages = ImageGenPipelineModes.showProgressiveImages(in: imagegen)
        let newHold = ImageGenPipelineModes.boolFromSettingsValue(imagegen["hold_job_queue"])
        if newHold {
            startupQueueReleaseToken += 1
            startupQueueHold = false
        }
        holdJobQueue = newHold
    }

    func setShowProgressiveImages(_ enabled: Bool) {
        guard showProgressiveImages != enabled else { return }
        showProgressiveImages = enabled
        mutateImagegen { $0["show_progressive_images"] = enabled }
        if enabled,
           isProcessing,
           let path = activeOutputPath,
           !path.isEmpty {
            progressiveBrowseOpened = false
            progressiveListSyncOutputPath = ""
            onProgressivePreview?(path, true, liveStep, liveStepTotal)
        }
        lastStripPublishKey = stripPublishKey()
        notifyQueueUIChange(.structure)
    }

    func resetProgressiveBrowseOpened() {
        progressiveBrowseOpened = false
        progressiveListSyncOutputPath = ""
    }

    func resetProgressiveListSyncOutputPath() {
        progressiveListSyncOutputPath = ""
    }

    func shouldEmitProgressiveListSync(for path: String) -> Bool {
        let norm = FileDataModel.normalizePath(path) ?? path
        let prior = FileDataModel.normalizePath(progressiveListSyncOutputPath) ?? progressiveListSyncOutputPath
        return prior != norm
    }

    func noteProgressiveListSyncOutputPath(_ path: String) {
        progressiveListSyncOutputPath = FileDataModel.normalizePath(path) ?? path
    }

    func noteProgressiveBrowseOpened() {
        progressiveBrowseOpened = true
    }

    var progressiveBrowseWasOpened: Bool { progressiveBrowseOpened }

    func setHoldJobQueue(_ enabled: Bool) {
        guard holdJobQueue != enabled else { return }
        holdJobQueue = enabled
        mutateImagegen { $0["hold_job_queue"] = enabled }
        if enabled {
            // A multi-copy job already between copies must leave the running slot now.
            _ = applyQueueHoldAfterCurrentCopy()
            scheduleUnloadImageModelForQueueHold()
        }
        if !enabled {
            startupQueueHold = false
            resumeAfterHoldReleased()
        }
        bumpQueueRevision()
    }

    func skipActiveSeriesCopy() {
        guard canSkipActiveSeriesCopy else { return }
        skipSeriesCopyInFlight = true
        skipSeriesCopyRequested = true
        bumpQueueRevision()
        // Python defers the worker cancel one tick so the toolbar shows "Skipping copy..." first.
        Task { @MainActor [weak self] in
            guard let self, self.skipSeriesCopyRequested else { return }
            if self.jobAIStageActive, self.fluxPromptTasks.isBusy {
                self.fluxPromptTasks.cancel()
                return
            }
            // Cooperative cancel keeps the warm Python worker when possible; escalate to kill if stuck in MLX.
            if self.modelTasks.isBusy, self.modelTasks.activeKind == "generate" {
                self.modelTasks.cancelForSeriesCopySkip()
            }
        }
    }

    /// Strip skip arrow (Python ``skip_copy_cooldown``): end the cooldown early and run the
    /// same elapsed handler the timer would (next copy, or next queued job after a job cooldown).
    func skipCopyCooldown() {
        guard cooldownSecondsRemaining > 0 else { return }
        // Port of Python ``_skip_copy_cooldown_deferred``: stop timer first, then elapsed handler.
        let afterJob = cooldownBeforeNextJob
        stopScheduledCooldown()
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.onCooldownElapsed(afterJob: afterJob) {
                if afterJob {
                    await self.startNextQueuedJobIfIdle()
                } else {
                    await self.promoteAndRunNextStep()
                }
            }
        }
    }

    // MARK: - Submission

    func enqueueGeneration(
        pluginID: String,
        function: String,
        values: [String: Any],
        copies: Int? = nil,
        queueAtHead: Bool = false
    ) async throws {
        let normalizedCopies = JobStepQueue.normalizeCopies(copies ?? values["copies"] ?? 1)
        var submitValues = values
        ImageGenPromptSentenceCase.flushPromptValues(&submitValues)
        ImageGenPromptTextEncoding.repairPromptDictionaryFields(&submitValues)
        submitValues["copies"] = normalizedCopies
        if function == "edit" {
            ImageGenEditCustomSizeSubmit.normalizeOptionalCustomSizeFields(&submitValues)
        }
        let dialogJobQueueFlags = ImageGenJobValuesSnapshot.jobQueueOnlyKeysPresent(in: submitValues)
        if !ImageGenJobValuesSnapshot.jobValuesSnapshotted(submitValues) {
            ImageGenJobValuesSnapshot.stripDialogLeakedJobQueueFlags(&submitValues)
        }
        submitValues = try await snapshotSubmitValues(pluginID: pluginID, values: submitValues)
        ImageGenJobValuesSnapshot.applyJobQueueOnlyKeys(values: &submitValues, from: dialogJobQueueFlags)
        applySeriesTextRefinementToSubmitValues(
            function: function,
            copies: normalizedCopies,
            values: &submitValues
        )
        var steps = try await registry.materializeSteps(pluginID: pluginID, values: submitValues, copies: normalizedCopies)
        let prompt = FluxPromptJob.effectiveJobPromptForTooltip(submitValues)
        steps = JobStepQueue.ensureStepsHavePrompt(steps, prompt: prompt, jobValues: submitValues)
        var job = ImageGenQueuedJob(
            pluginID: pluginID,
            function: function,
            values: submitValues,
            copiesTotal: normalizedCopies,
            statusHTML: "Queued",
            fullPrompt: prompt,
            steps: steps
        )
        job.jobNumber = ImageGenJobNumber.allocate(config: config)
        job.thumbnailPaths = JobCardThumbnailPaths.paths(
            pluginID: pluginID,
            values: submitValues,
            tempRoot: jobCardTempRoot
        )
        job.referencesInvalid = JobCardThumbnailPaths.referencesInvalid(pluginID: pluginID, values: submitValues)
        if queueAtHead {
            queue.jobs.insert(job, at: 0)
            if let activeJobID, !activeJobID.isEmpty {
                activeDisplayIndex = min(activeDisplayIndex + 1, queue.jobs.count)
                queue.activeDisplayIndex = activeDisplayIndex
            }
            await refreshQueuedJobStatus(at: 0)
            if !generationWorkerActive() {
                _ = yieldActiveIfSupersededByReorder()
            }
        } else {
            queue.jobs.append(job)
            let index = queue.jobs.count - 1
            await refreshQueuedJobStatus(at: index)
        }
        noteQueueStructureChanged()
        persistQueue()
        bumpQueueRevision()
        if !isProcessing, !holdJobQueue, !startupQueueHold, !queueAdvanceSuppressed {
            processNextIfIdle()
        }
    }

    func enqueueCreate(prompt: String, width: Int = 1024, height: Int = 1024) async throws {
        let plugins = try await registry.listPlugins(function: "create")
        guard let plugin = plugins.first(where: { ($0["available"] as? Bool) == true }) ?? plugins.first else {
            throw ImageGenError.unavailable
        }
        let pluginID = plugin["plugin_id"] as? String ?? "flux_schnell_play"
        var values = plugin["merged_defaults"] as? [String: Any] ?? [:]
        values["prompt"] = ImageGenPromptSentenceCase.normalized(
            prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        values["width"] = width
        values["height"] = height
        try await enqueueGeneration(pluginID: pluginID, function: "create", values: values, copies: 1)
    }

    // MARK: - Queue management

    func jobNumberForDisplay(jobID: String) -> Int? {
        let id = jobID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }
        if id == activeJobID {
            return resolvedActiveJobNumber()
        }
        return queue.jobs.first(where: { $0.jobID == id })?.jobNumber
    }

    private func resolvedActiveJobNumber() -> Int? {
        if let activeJobNumber { return activeJobNumber }
        if let activeJobID,
           let queued = queue.jobs.first(where: { $0.jobID == activeJobID })?.jobNumber {
            activeJobNumber = queued
            return queued
        }
        if let stepPendingDoc, let parsed = ImageGenJobNumber.parse(from: stepPendingDoc) {
            activeJobNumber = parsed
            return parsed
        }
        return nil
    }

    func queueSnapshot() -> [QueueRowSnapshot] {
        if activeJobID != nil,
           activeStatusView == nil || activeStatusView?.isEmpty == true {
            refreshActiveJobStatusViewSynchronously()
        }
        let activeNumber = resolvedActiveJobNumber()
        var pending = queue.jobs
            .filter { $0.jobID != activeJobID }
            .map { job in
                QueueRowSnapshot(
                    jobID: job.jobID,
                    isActive: false,
                    statusHTML: job.statusHTML,
                    statusView: presentationStatusView(for: job),
                    thumbnailPaths: cardThumbnailPaths(job.thumbnailPaths),
                    fullPrompt: job.fullPrompt,
                    referencesInvalid: job.referencesInvalid,
                    pluginUnavailable: job.pluginUnavailable,
                    statusLabel: job.statusLabel,
                    copiesTotal: job.copiesTotal,
                    jobNumber: job.jobNumber,
                    held: job.held,
                    inError: job.inError,
                    pluginID: job.pluginID,
                    function: job.function
                )
            }
        pending = orderSnapshotRowsUnheldBeforeHeld(pending)
        guard let activeJobID else { return pending }
        let activeRow = QueueRowSnapshot(
            jobID: activeJobID,
            isActive: true,
            statusHTML: taskStatusHTML.isEmpty ? progressMessage : taskStatusHTML,
            statusView: activeStatusView,
            thumbnailPaths: activeJobCardThumbnailPaths(),
            fullPrompt: effectiveDisplayFullPrompt(),
            referencesInvalid: false,
            pluginUnavailable: false,
            statusLabel: progressMessage,
            copiesTotal: copiesTotal,
            jobNumber: activeNumber,
            held: activeJobHeld(),
            inError: false,
            pluginID: activePluginID,
            function: activeFunction
        )
        let insertAt = max(0, min(activeDisplayIndex, pending.count))
        var rows = pending
        rows.insert(activeRow, at: insertAt)
        return rows
    }

    private func orderSnapshotRowsUnheldBeforeHeld(_ rows: [QueueRowSnapshot]) -> [QueueRowSnapshot] {
        let unheld = rows.filter { !$0.held }
        let held = rows.filter { $0.held }
        return unheld + held
    }

    /// Build queue card status from persisted job data before the sidebar paints cards.
    func prepareQueueRowsForSidebarDisplay() {
        for index in queue.jobs.indices {
            let job = queue.jobs[index]
            if job.statusView == nil || job.statusView?.isEmpty == true {
                refreshQueuedJobStatusSynchronously(at: index, bumpRevision: false)
            }
        }
        if activeJobID != nil, activeStatusView == nil || activeStatusView?.isEmpty == true {
            refreshActiveJobStatusViewSynchronously()
        }
    }

    /// True when the card can show plugin-built status rows (not the degraded placeholder).
    func isQueueRowStatusDetailReady(_ row: QueueRowSnapshot) -> Bool {
        if row.isActive {
            guard let activeStatusView, !activeStatusView.isEmpty else { return false }
            return true
        }
        guard let job = queue.jobs.first(where: { $0.jobID == row.jobID }) else { return false }
        guard let view = job.statusView, !view.isEmpty else { return false }
        return true
    }

    private func presentationStatusView(for job: ImageGenQueuedJob) -> QueueJobStatusView? {
        if let index = queue.jobs.firstIndex(where: { $0.jobID == job.jobID }),
           queue.jobs[index].statusView == nil || queue.jobs[index].statusView?.isEmpty == true {
            refreshQueuedJobStatusSynchronously(at: index, bumpRevision: false)
        }
        let current = queue.jobs.first(where: { $0.jobID == job.jobID }) ?? job
        if current.inError {
            return QueueJobStatusView.queueStatusViewWithErrorBanner(
                current.statusView,
                errorMessage: current.errorMessage
            )
        }
        return current.statusView
    }

    private func syncLoraStatusLabel(pluginID: String, values: [String: Any]) -> String? {
        guard let plugin = ImageGenPluginCatalog.plugin(pluginID: pluginID),
              plugin.loraHostID != nil else { return nil }
        return localLoraStatusLabel(plugin: plugin, values: values)
    }

    private func localLoraStatusLabel(
        plugin: ImageGenPluginDescriptor,
        values: [String: Any]
    ) -> String? {
        let loraIDs = ImageGenExifCommentFormatting.effectiveLoraIDsFromValues(
            values: values,
            pipelineID: plugin.pipelineID,
            loraHostID: plugin.loraHostID
        )
        let loraCatalogLC = loraIDs.isEmpty
            ? nil
            : LoRACatalogStore(paths: config.profilePaths).load()
        return ImageGenExifCommentFormatting.loraNameForExifFromValues(
            values: values,
            pipelineID: plugin.pipelineID,
            loraHostID: plugin.loraHostID,
            loraCatalogLC: loraCatalogLC
        )
    }

    private func buildPayloadForQueueStatusSync(
        pluginID: String,
        values: [String: Any],
        applyImageExit: Bool
    ) -> [String: Any] {
        guard let plugin = ImageGenPluginCatalog.plugin(pluginID: pluginID) else { return [:] }
        var runValues = values
        var applyExit = applyImageExit
        if applyImageExit {
            runValues = ImageGenMfluxPayloadBuilder.applyImagePromptRules(values: runValues, config: config)
            applyExit = false
        }
        return (
            try? ImageGenWorkerPayloadBuilder.build(
                plugin: plugin,
                values: runValues,
                outputPath: queueStatusPreviewOutputPath(),
                config: config,
                applyImageExit: applyExit
            )
        ) ?? [:]
    }

    private func notifyQueueStatusDetailsRevisionIfNeeded(bumpRevision: Bool) {
        if bumpRevision, dialogBuildPauseCount == 0 {
            queueRevision += 1
        }
        notifyQueueUIChange(.statusDetails)
    }

    /// Port of ``status_view_for_queue_row`` / ``refresh_queued_job_status`` on the main thread before painting.
    private func refreshQueuedJobStatusSynchronously(at index: Int, bumpRevision: Bool = true) {
        guard queue.jobs.indices.contains(index) else { return }
        let jobID = queue.jobs[index].jobID
        guard var job = queuedJob(byID: jobID) else { return }

        if job.pluginUnavailable || ImageGenPluginCatalog.plugin(pluginID: job.pluginID) == nil {
            let built = buildQueueStatusView(
                pluginID: job.pluginID,
                function: job.function,
                values: job.values,
                copiesTotal: job.copiesTotal,
                pluginUnavailable: true
            )
            let fp = QueueJobStatusRefresher.inputsFingerprint(
                pluginID: job.pluginID,
                function: job.function,
                values: job.values,
                copiesTotal: job.copiesTotal,
                pluginUnavailable: true,
                storedFullPrompt: job.fullPrompt,
                loraLabel: nil,
                hasFluxAI: false
            )
            QueueJobStatusRefresher.recordFingerprint(jobID: jobID, fingerprint: fp)
            applySynchronizedQueuedStatusRefresh(
                jobID: jobID,
                job: &job,
                built: built,
                bumpRevision: bumpRevision
            )
            return
        }

        let hasFluxAI = job.values[JobStepQueue.fluxPromptAIJobKey] as? [String: Any] != nil
        let applyImageExit = !hasFluxAI
        let skipImageExit = !job.fullPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let copiesForStatus = max(1, job.copiesTotal)
        let preLoraLabel = syncLoraStatusLabel(pluginID: job.pluginID, values: job.values)
        let preFingerprint = QueueJobStatusRefresher.inputsFingerprint(
            pluginID: job.pluginID,
            function: job.function,
            values: job.values,
            copiesTotal: copiesForStatus,
            pluginUnavailable: job.pluginUnavailable,
            storedFullPrompt: job.fullPrompt,
            loraLabel: preLoraLabel,
            hasFluxAI: hasFluxAI
        )
        if QueueJobStatusRefresher.shouldSkipStatusRebuild(
            jobID: jobID,
            fingerprint: preFingerprint,
            statusView: job.statusView
        ) {
            return
        }

        var payload: [String: Any] = [:]
        if skipImageExit {
            if hasFluxAI {
                payload["prompt"] = job.fullPrompt
            }
        } else {
            payload = buildPayloadForQueueStatusSync(
                pluginID: job.pluginID,
                values: job.values,
                applyImageExit: applyImageExit
            )
            if hasFluxAI, !job.fullPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                payload["prompt"] = job.fullPrompt
            }
        }

        if let hf = payload["hf_model_id"] {
            job.values["hf_model_id"] = hf
        }
        if !payload.isEmpty {
            ImageGenLoraWorkerPayloadEnrich.mergeLoraFields(from: payload, into: &job.values)
        }

        let exited = (payload["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !exited.isEmpty, !hasFluxAI {
            job.fullPrompt = AIPromptExitService.restoreLoremPlaceholdersForDialog(exited)
        } else {
            job.fullPrompt = JobStepQueue.resolvedFullPrompt(
                stored: job.fullPrompt,
                values: job.values,
                steps: job.steps,
                statusView: job.statusView
            )
        }

        job.values["copies"] = copiesForStatus
        let loraLabel = syncLoraStatusLabel(pluginID: job.pluginID, values: job.values)
        let built = buildQueueStatusView(
            pluginID: job.pluginID,
            function: job.function,
            values: job.values,
            copiesTotal: copiesForStatus,
            payload: payload.isEmpty ? nil : payload,
            withAI: hasFluxAI || job.values["series_prompt_refinement"] as? Bool == true,
            loraLabel: loraLabel
        )
        let postFingerprint = QueueJobStatusRefresher.inputsFingerprint(
            pluginID: job.pluginID,
            function: job.function,
            values: job.values,
            copiesTotal: copiesForStatus,
            pluginUnavailable: job.pluginUnavailable,
            storedFullPrompt: job.fullPrompt,
            loraLabel: loraLabel,
            hasFluxAI: hasFluxAI
        )
        QueueJobStatusRefresher.recordFingerprint(jobID: jobID, fingerprint: postFingerprint)
        applySynchronizedQueuedStatusRefresh(
            jobID: jobID,
            job: &job,
            built: built,
            bumpRevision: bumpRevision
        )
    }

    private func applySynchronizedQueuedStatusRefresh(
        jobID: String,
        job: inout ImageGenQueuedJob,
        built: QueueJobStatusBuildResult,
        bumpRevision: Bool
    ) {
        job.statusView = built.statusView
        job.thumbnailPaths = cardThumbnailPaths(built.thumbnailPaths)
        job.referencesInvalid = built.referencesInvalid
        guard let writeIndex = queue.jobs.firstIndex(where: { $0.jobID == jobID }) else {
            publishQueuedStatusOntoActiveJobIfNeeded(job)
            if bumpRevision { bumpQueueRevision() }
            return
        }
        queue.jobs[writeIndex] = job
        applyQueuedJobErrorBanner(at: writeIndex)
        publishQueuedStatusOntoActiveJobIfNeeded(queue.jobs[writeIndex])
        if bumpRevision { bumpQueueRevision() }
    }

    private func refreshActiveJobStatusViewSynchronously() {
        guard activeJobID != nil else { return }
        if jobAIStageActive { return }
        let timing = currentTimingForDisplay()
        let loraLabel = syncLoraStatusLabel(pluginID: activePluginID, values: pendingValues)
        lastResolvedLoraStatusLabel = loraLabel
        let withAITitle = pendingValues[JobStepQueue.fluxPromptAIJobKey] is [String: Any]
            || pendingValues["series_prompt_refinement"] as? Bool == true
        let built = buildQueueStatusView(
            pluginID: activePluginID,
            function: activeFunction,
            values: pendingValues,
            copiesTotal: copiesTotal,
            running: isProcessing,
            omitLiveStepsRow: true,
            withAI: withAITitle,
            step: liveStepTotal > 0 ? liveStep : nil,
            stepTotal: liveStepTotal > 0 ? liveStepTotal : nil,
            elapsedSeconds: timing.elapsed,
            estimateSeconds: timing.estimate,
            loraLabel: loraLabel
        )
        activeStatusView = built.statusView
        applyActiveJobCardThumbnailPaths(builtPaths: built.thumbnailPaths)
    }

    @discardableResult
    func moveJob(before beforeJobID: String?, jobID: String) -> Bool {
        if let beforeJobID, !beforeJobID.isEmpty, beforeJobID == jobID {
            return false
        }
        let rows = queueSnapshot()
        var targetDisplayRow = rows.count
        if let beforeJobID, !beforeJobID.isEmpty,
           let beforeIndex = rows.firstIndex(where: { $0.jobID == beforeJobID }) {
            targetDisplayRow = beforeIndex
        }
        return moveJob(toDisplayRow: targetDisplayRow, jobID: jobID)
    }

    /// Port of ``move_job_to_display_row`` (display insert index in ``queueSnapshot()`` order).
    @discardableResult
    func moveJob(toDisplayRow targetDisplayRow: Int, jobID: String) -> Bool {
        let trimmedID = jobID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return false }
        let rows = queueSnapshot()
        guard !rows.isEmpty else { return false }
        guard let fromRow = rows.firstIndex(where: { $0.jobID == trimmedID }) else { return false }
        let targetRow = max(0, min(targetDisplayRow, rows.count))
        if fromRow == targetRow { return false }

        var ids = rows.map(\.jobID)
        ids.remove(at: fromRow)
        let insertAt: Int
        if targetRow <= fromRow {
            insertAt = targetRow
        } else {
            insertAt = targetRow - 1
        }
        ids.insert(trimmedID, at: max(0, min(insertAt, ids.count)))

        var newQueue: [ImageGenQueuedJob] = []
        var newActiveIndex = 0
        for (idx, jid) in ids.enumerated() {
            if jid == activeJobID { newActiveIndex = idx }
            if let job = queue.jobs.first(where: { $0.jobID == jid }) {
                newQueue.append(job)
            } else if jid == activeJobID, let activeJob = buildActiveQueuedJob() {
                newQueue.append(activeJob)
            }
        }
        queue.jobs = newQueue.filter { $0.jobID != activeJobID }
        activeDisplayIndex = newActiveIndex
        queue.activeDisplayIndex = activeDisplayIndex
        noteQueueStructureChanged()
        flushPersistQueueNow()
        bumpQueueRevision()
        // Idle pipeline only; an in-flight copy finishes, then the new head runs.
        _ = yieldActiveIfSupersededByReorder()
        return true
    }

    func replaceQueuedJob(jobID: String, pluginID: String, function: String, values: [String: Any]) async throws {
        QueueJobStatusRefresher.clearFingerprint(jobID: jobID)
        guard let index = queue.jobs.firstIndex(where: { $0.jobID == jobID }) else { return }
        let copies = JobStepQueue.normalizeCopies(values["copies"] ?? 1)
        let priorValues = queue.jobs[index].values
        var submitValues = values
        submitValues["copies"] = copies
        if function == "edit" {
            ImageGenEditCustomSizeSubmit.normalizeOptionalCustomSizeFields(&submitValues)
        }
        let dialogJobQueueFlags = ImageGenJobValuesSnapshot.jobQueueOnlyKeysPresent(in: submitValues)
        submitValues = try await snapshotSubmitValues(pluginID: pluginID, values: submitValues)
        ImageGenJobValuesSnapshot.preserveJobQueueOnlyKeys(values: &submitValues, source: priorValues)
        ImageGenJobValuesSnapshot.applyJobQueueOnlyKeys(values: &submitValues, from: dialogJobQueueFlags)
        ImageGenJobValuesSnapshot.normalizeReplacedJobValues(&submitValues)
        applySeriesTextRefinementToSubmitValues(function: function, copies: copies, values: &submitValues)
        var steps = try await registry.materializeSteps(pluginID: pluginID, values: submitValues, copies: copies)
        JobStepQueue.stampSeriesCopiesOnSteps(&steps, copies: copies)
        queue.jobs[index].pluginID = pluginID
        queue.jobs[index].function = function
        queue.jobs[index].values = submitValues
        queue.jobs[index].copiesTotal = copies
        queue.jobs[index].steps = steps
        queue.jobs[index].fullPrompt = FluxPromptJob.effectiveJobPromptForTooltip(submitValues)
        queue.jobs[index].statusHTML = "Queued"
        queue.jobs[index].pluginUnavailable = false
        queue.jobs[index].inError = false
        queue.jobs[index].errorMessage = ""
        queue.jobs[index].thumbnailPaths = JobCardThumbnailPaths.paths(
            pluginID: pluginID,
            values: submitValues,
            tempRoot: jobCardTempRoot
        )
        queue.jobs[index].referencesInvalid = JobCardThumbnailPaths.referencesInvalid(
            pluginID: pluginID,
            values: submitValues
        )
        queue.jobs[index].statusView = nil
        await refreshQueuedJobStatus(at: index)
        clearQueueErrorDisplay()
        if activeJobID == jobID {
            resetActiveGenerationStateForQueueRetry()
        }
        persistQueue()
        bumpQueueRevision()
        if !isProcessing, !holdJobQueue, !startupQueueHold, !queueAdvanceSuppressed {
            processNextIfIdle()
        }
    }

    /// Clear jobs-pane error text after Replace/Update (stale ``lastError`` is not a start gate).
    private func clearQueueErrorDisplay() {
        lastError = ""
        if !isProcessing, activeJobID == nil {
            progressMessage = ""
            taskStatusHTML = ""
        }
    }

    /// Drop in-flight controller state for a queue row that failed to start (Python ``_clear_active_job_head_without_demote``).
    private func resetActiveGenerationStateForQueueRetry() {
        stopLiveStatusTimer()
        removeAspectPadTemps()
        clearCopyCycleExifSnapshot()
        activeJobID = nil
        activeJobNumber = nil
        isProcessing = false
        progressMessage = ""
        taskStatusHTML = ""
        activeStatusView = nil
        activeStripView = ActiveJobStripStatusView()
        resetActiveJobProgressTracking()
        generationStartTime = nil
        skipSeriesCopyInFlight = false
        progressivePreviewPath = nil
        activeOutputPath = nil
        progressiveBrowseOpened = false
        progressiveListSyncOutputPath = ""
        activeThumbnailPaths = []
        activeJobCardThumbnailPathsCache = []
        stepRunning = nil
        stepPendingDoc = nil
        copyBatchActive = false
        copiesTotal = 0
        copiesDone = 0
        jobAIStageActive = false
        activePluginID = ""
        activeFunction = "create"
        pendingValues = [:]
        copyBatchCancelled = false
        pendingCancelJobID = ""
        syncBackgroundIdleSuspendForGeneration()
    }

    /// Status-bar task dot (Python ``_update_status_bar_indicator``).
    func statusBarIndicatorKind() -> String? {
        guard isEnabled else { return nil }
        if modelTasks.workerStatusBarCleanup {
            return "cleanup"
        }
        if cooldownSecondsRemaining > 0 {
            return "cooldown"
        }
        if foregroundTasks.isBusy {
            return "caption"
        }
        if modelTasks.isBusy || jobAIStageActive || isProcessing {
            return "generate"
        }
        return nil
    }

    func updateActiveJobRemaining(
        jobID: String,
        pluginID: String,
        function: String,
        values: [String: Any]
    ) async throws {
        guard jobID == activeJobID else { return }
        let inProgress = isProcessing ? 1 : 0
        var remaining = JobStepQueue.normalizeCopies(values["copies"] ?? 1)
        if inProgress > 0 { remaining = max(1, remaining) }
        let copies = copiesDone + remaining
        var submitValues = values
        submitValues["copies"] = copies
        if function == "edit" {
            ImageGenEditCustomSizeSubmit.normalizeOptionalCustomSizeFields(&submitValues)
        }
        let dialogJobQueueFlags = ImageGenJobValuesSnapshot.jobQueueOnlyKeysPresent(in: submitValues)
        submitValues = try await snapshotSubmitValues(pluginID: pluginID, values: submitValues)
        ImageGenJobValuesSnapshot.preserveJobQueueOnlyKeys(values: &submitValues, source: pendingValues)
        ImageGenJobValuesSnapshot.applyJobQueueOnlyKeys(values: &submitValues, from: dialogJobQueueFlags)
        ImageGenJobValuesSnapshot.normalizeReplacedJobValues(&submitValues)
        applySeriesTextRefinementToSubmitValues(function: function, copies: copies, values: &submitValues)
        copiesTotal = copies
        if JobStepQueue.isSeriesContinuousCopies(copiesTotal) {
            copyBatchActive = true
        } else {
            copyBatchActive = copies > 1 || copiesDone > 0
        }
        activePluginID = pluginID
        activeFunction = function
        pendingValues = submitValues
        let future = max(0, copies - copiesDone - inProgress)
        let pendingSteps = try JobStepQueue.materializePendingStepsFromUpdate(
            pluginID: pluginID,
            templateValues: submitValues,
            count: future
        )
        if var doc = stepPendingDoc {
            doc["steps"] = pendingSteps
            if let display = doc["display"] as? [String: Any] {
                var displayCopy = display
                displayCopy["full_prompt"] = FluxPromptJob.effectiveJobPromptForTooltip(submitValues)
                doc["display"] = displayCopy
            }
            if JobStepQueue.pendingDocIsContinuous(doc, runningStep: stepRunning),
               let templateStep = pendingSteps.first {
                doc[JobStepQueue.continuousTemplateKey] = templateStep
            }
            stepPendingDoc = doc
        }
        if let index = queue.jobs.firstIndex(where: { $0.jobID == jobID }) {
            var jobSteps: [[String: Any]] = []
            if let running = stepRunning {
                jobSteps.append(running)
            }
            jobSteps.append(contentsOf: pendingSteps)
            if !jobSteps.isEmpty {
                queue.jobs[index].steps = jobSteps
            }
        }
        await syncActiveJobQueueRow(
            pluginID: pluginID,
            function: function,
            values: submitValues,
            copiesTotal: copies
        )
        await refreshActiveJobStatusView()
        persistStepState()
        persistQueue()
        bumpQueueRevision()
    }

    /// Pending queue row or the active job (Python ``job_record_for_row``).
    func jobForQueueEditor(jobID: String) -> ImageGenQueuedJob? {
        if jobID == activeJobID {
            return buildActiveQueuedJob()
        }
        return queue.jobs.first(where: { $0.jobID == jobID })
    }

    func copiesForJobEditor(jobID: String) -> Int? {
        if jobID == activeJobID {
            if JobStepQueue.isSeriesContinuousCopies(copiesTotal) {
                return JobStepQueue.seriesContinuousCopies
            }
            return max(1, copiesTotal - copiesDone)
        }
        guard let job = queue.jobs.first(where: { $0.jobID == jobID }) else { return nil }
        if JobStepQueue.isSeriesContinuousCopies(job.copiesTotal) {
            return JobStepQueue.seriesContinuousCopies
        }
        return max(1, job.copiesTotal)
    }

    func isQueuedJobReplaceable(jobID: String) -> Bool {
        jobID != activeJobID && queue.jobs.contains(where: { $0.jobID == jobID })
    }

    /// Pending batch copies that can still pick up updated settings (Python ``active_job_future_copies_updatable``).
    func activeJobFutureCopiesUpdatable() -> Int {
        guard activeJobID != nil, copyBatchActive else { return 0 }
        if JobStepQueue.isSeriesContinuousCopies(copiesTotal) {
            return 1
        }
        return JobStepQueue.pendingStepCount(stepPendingDoc)
    }

    func isActiveJobRemainingUpdatable(jobID: String) -> Bool {
        guard jobID == activeJobID else { return false }
        return activeJobFutureCopiesUpdatable() > 0
    }

    func queueReplaceJobStillExists(jobID: String) -> Bool {
        guard !jobID.isEmpty else { return false }
        if jobID == activeJobID { return true }
        return queue.jobs.contains(where: { $0.jobID == jobID })
    }

    func cancelJob(id: String) {
        if id == activeJobID {
            cancelActiveJob()
            return
        }
        queue.jobs.removeAll { $0.jobID == id }
        QueueJobStatusRefresher.clearFingerprint(jobID: id)
        noteQueueStructureChanged()
        persistQueue()
        bumpQueueRevision()
    }

    func cancelActiveJob() {
        guard isRunning() || activeJobID != nil else { return }
        copyBatchCancelled = true
        skipSeriesCopyRequested = false
        pendingCancelJobID = activeJobID ?? ""
        stopScheduledCooldown()
        if jobAIStageActive {
            fluxPromptTasks.cancel()
            clearJobAIStageFluxCallbacks()
            fluxPromptTasks.onFluxPromptReady = nil
            fluxPromptTasks.onJobFinished = nil
            jobAIStageActive = false
        }
        modelTasks.cancel(terminateWorker: true)
        finishCancelledBatchIfNeeded()
    }

    func removeJob(id: String) {
        cancelJob(id: id)
    }

    // MARK: - Series controls

    func rowIndex(forJobID jobID: String) -> Int? {
        let rows = queueSnapshot()
        return rows.firstIndex(where: { $0.jobID == jobID })
    }

    /// Python ``add_series_cycle_for_row`` / action bar + (targets selected row, not only active).
    func addSeriesCycle(forJobID jobID: String, delta: Int = 1) {
        Task { @MainActor in
            await addSeriesCycleAsync(jobID: jobID, delta: delta)
        }
    }

    func setSeriesContinuous(forJobID jobID: String) {
        Task { @MainActor in
            await setSeriesContinuousAsync(jobID: jobID)
        }
    }

    func subtractSeriesRemaining(forJobID jobID: String, removeAll: Bool = false) {
        Task { @MainActor in
            if removeAll {
                await clearSeriesRemainingAsync(jobID: jobID)
            } else if jobID == activeJobID {
                subtractActiveSeriesRemaining()
            } else {
                await adjustQueuedSeriesTotalAsync(jobID: jobID, delta: -1)
            }
        }
    }

    private func addSeriesCycleAsync(jobID: String, delta: Int) async {
        guard delta != 0 else { return }
        if jobID == activeJobID {
            if delta > 0 {
                addActiveSeriesCycle(delta: delta)
            } else {
                subtractActiveSeriesRemaining()
            }
            return
        }
        await adjustQueuedSeriesTotalAsync(jobID: jobID, delta: delta)
    }

    private func setSeriesContinuousAsync(jobID: String) async {
        if jobID == activeJobID {
            setActiveSeriesContinuous()
            return
        }
        guard let index = queue.jobs.firstIndex(where: { $0.jobID == jobID }) else { return }
        var job = queue.jobs[index]
        if job.pluginUnavailable || JobStepQueue.isSeriesContinuousCopies(job.copiesTotal) { return }
        do {
            var values = job.values
            values["copies"] = JobStepQueue.seriesContinuousCopies
            if job.steps.isEmpty {
                job.steps = try await registry.materializeSteps(
                    pluginID: job.pluginID,
                    values: values,
                    copies: JobStepQueue.seriesContinuousCopies
                )
            }
            job.values = values
            job.copiesTotal = JobStepQueue.seriesContinuousCopies
            queue.jobs[index] = job
            await refreshQueuedJobStatus(at: index)
            persistQueue()
            bumpQueueRevision()
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func clearSeriesRemainingAsync(jobID: String) async {
        if jobID == activeJobID {
            if clearActiveSeriesRemaining() {
                bumpQueueRevision()
            }
            return
        }
        guard let index = queue.jobs.firstIndex(where: { $0.jobID == jobID }) else { return }
        var job = queue.jobs[index]
        if !job.steps.isEmpty {
            job.steps = [job.steps[0]]
        }
        job.copiesTotal = 1
        job.values["copies"] = 1
        JobStepQueue.stampSeriesCopiesOnSteps(&job.steps, copies: 1)
        queue.jobs[index] = job
        await refreshQueuedJobStatus(at: index)
        persistQueue()
        bumpQueueRevision()
    }

    private func adjustQueuedSeriesTotalAsync(jobID: String, delta: Int) async {
        guard delta != 0,
              let index = queue.jobs.firstIndex(where: { $0.jobID == jobID }) else { return }
        var job = queue.jobs[index]
        if job.pluginUnavailable { return }
        do {
            if job.steps.isEmpty {
                job.steps = try await registry.materializeSteps(
                    pluginID: job.pluginID,
                    values: job.values,
                    copies: max(1, job.copiesTotal)
                )
            }
            if delta > 0 {
                if job.steps.count >= JobStepQueue.seriesContinuousCopies { return }
                let newTotal = min(JobStepQueue.seriesContinuousCopies, job.steps.count + delta)
                guard newTotal > job.steps.count else { return }
                let template = JobStepQueue.mergeStepIntoValues(job.steps[0])
                let extra = try JobStepQueue.materializePendingStepsFromUpdate(
                    pluginID: job.pluginID,
                    templateValues: template,
                    count: newTotal - job.steps.count
                )
                job.steps.append(contentsOf: extra)
            } else {
                if JobStepQueue.isSeriesContinuousCopies(job.copiesTotal) {
                    let newTotal = JobStepQueue.seriesContinuousCopies - 1
                    let template = JobStepQueue.mergeStepIntoValues(job.steps[0])
                    var values = template
                    values["copies"] = newTotal
                    job.steps = try await registry.materializeSteps(
                        pluginID: job.pluginID,
                        values: values,
                        copies: newTotal
                    )
                } else {
                    let remaining = max(0, job.steps.count - 1)
                    guard remaining > 0 else { return }
                    let newTotal = max(1, job.steps.count + delta)
                    guard newTotal != job.steps.count else { return }
                    job.steps = job.steps.prefix(newTotal).map { $0 }
                }
            }
            job.copiesTotal = job.steps.count
            job.values["copies"] = job.copiesTotal
            JobStepQueue.stampSeriesCopiesOnSteps(&job.steps, copies: job.copiesTotal)
            queue.jobs[index] = job
            await refreshQueuedJobStatus(at: index)
            persistQueue()
            bumpQueueRevision()
        } catch {
            lastError = error.localizedDescription
        }
    }

    @discardableResult
    private func clearActiveSeriesRemaining() -> Bool {
        guard activeSeriesRemainingAfter() > 0 else { return false }
        setActiveSeriesRemainingAfter(after: 0)
        return true
    }

    func addActiveSeriesCycle(delta: Int = 1) {
        _ = adjustActiveSeriesRemainingAfter(delta: delta)
    }

    func subtractActiveSeriesRemaining(delta: Int = 1, removeAll: Bool = false) {
        guard activeJobID != nil else { return }
        if removeAll {
            if activeSeriesRemainingAfter() <= 0 { return }
            setActiveSeriesRemainingAfter(after: 0)
            return
        }
        if JobStepQueue.isSeriesContinuousCopies(copiesTotal) {
            _ = leaveActiveContinuousSeries(targetTotal: JobStepQueue.seriesContinuousCopies - 1)
            return
        }
        _ = adjustActiveSeriesRemainingAfter(delta: -delta)
    }

    func setActiveSeriesContinuous() {
        guard activeJobID != nil else { return }
        if JobStepQueue.isSeriesContinuousCopies(copiesTotal) { return }
        let maxAfter = JobStepQueue.seriesContinuousCopies - copiesDone - 1
        setActiveSeriesRemainingAfter(after: max(0, maxAfter))
    }

    @discardableResult
    private func applySeriesTextRefinementToSubmitValues(
        function: String,
        copies: Int,
        values: inout [String: Any]
    ) -> Bool {
        let normalized = JobStepQueue.normalizeCopies(copies)
        if normalized <= 1 {
            values["series_prompt_refinement"] = false
            FluxPromptJob.clearSeriesChainFluxPromptAIJob(&values)
            return true
        }
        if values["series_prompt_refinement"] as? Bool == true {
            guard FluxPromptJob.ensureFluxPromptAIJobForSeries(
                function: function,
                values: &values,
                config: config
            ) else {
                values["series_prompt_refinement"] = false
                FluxPromptJob.clearSeriesChainFluxPromptAIJob(&values)
                return false
            }
        } else {
            values["series_prompt_refinement"] = false
            FluxPromptJob.clearSeriesChainFluxPromptAIJob(&values)
        }
        return true
    }

    private func rewriteStepsForSeriesRefinement(
        steps: [[String: Any]],
        function: String,
        image: Bool,
        text: Bool
    ) -> [[String: Any]]? {
        var result: [[String: Any]] = []
        for step in steps {
            var merged = JobStepQueue.mergeStepIntoValues(step)
            merged["series_refinement"] = image
            merged["series_prompt_refinement"] = text
            if text {
                guard FluxPromptJob.ensureFluxPromptAIJobForSeries(
                    function: function,
                    values: &merged,
                    config: config
                ) else {
                    return nil
                }
            } else {
                FluxPromptJob.clearSeriesChainFluxPromptAIJob(&merged)
            }
            let needsAI = JobStepQueue.hasFluxPromptAIJob(merged)
                || merged["series_prompt_refinement"] as? Bool == true
            let stepID = step["step_id"] as? String
            result.append(JobStepQueue.copyStep(from: merged, needsAI: needsAI, stepID: stepID))
        }
        return result
    }

    private func seriesRefinementTemplateStep(
        from values: [String: Any],
        function: String,
        image: Bool,
        text: Bool
    ) -> [String: Any]? {
        var merged = values
        merged["series_refinement"] = image
        merged["series_prompt_refinement"] = text
        if text {
            guard FluxPromptJob.ensureFluxPromptAIJobForSeries(
                function: function,
                values: &merged,
                config: config
            ) else {
                return nil
            }
        } else {
            FluxPromptJob.clearSeriesChainFluxPromptAIJob(&merged)
        }
        let needsAI = JobStepQueue.hasFluxPromptAIJob(merged)
            || merged["series_prompt_refinement"] as? Bool == true
        return JobStepQueue.copyStep(from: merged, needsAI: needsAI, stepID: nil)
    }

    /// Rewrites pending steps and/or the continuous template without mutating the caller's doc on failure.
    private func applySeriesRefinementToPendingDoc(
        doc: inout [String: Any],
        jobValues: [String: Any],
        function: String,
        image: Bool,
        text: Bool
    ) -> Bool {
        if let rawSteps = doc["steps"] as? [[String: Any]], !rawSteps.isEmpty {
            guard let rewritten = rewriteStepsForSeriesRefinement(
                steps: rawSteps,
                function: function,
                image: image,
                text: text
            ) else {
                return false
            }
            doc["steps"] = rewritten
            if doc[JobStepQueue.continuousTemplateKey] as? [String: Any] != nil,
               let first = rewritten.first {
                doc[JobStepQueue.continuousTemplateKey] = first
            }
            return true
        }
        if doc[JobStepQueue.continuousTemplateKey] as? [String: Any] != nil {
            guard let template = seriesRefinementTemplateStep(
                from: jobValues,
                function: function,
                image: image,
                text: text
            ) else {
                return false
            }
            doc[JobStepQueue.continuousTemplateKey] = template
        }
        return true
    }

    @discardableResult
    func setActiveSeriesRefinement(image: Bool, text: Bool) -> Bool {
        guard activeJobID != nil else { return false }
        guard activeSeriesRemainingAfter() > 0 || activeBatchContinuousMode() else { return false }

        var updatedPending = pendingValues
        updatedPending["series_refinement"] = image
        if text {
            guard FluxPromptJob.ensureFluxPromptAIJobForSeries(
                function: activeFunction,
                values: &updatedPending,
                config: config
            ) else {
                bumpQueueRevision()
                return false
            }
            updatedPending["series_prompt_refinement"] = true
            if copiesDone > 0 {
                let source = copyCycleValues.isEmpty ? updatedPending : copyCycleExifValues
                FluxPromptJobValues.syncFluxPromptAIUserPromptForNextCopy(
                    values: &updatedPending,
                    sourceValues: source
                )
            }
        } else {
            updatedPending["series_prompt_refinement"] = false
            FluxPromptJob.clearSeriesChainFluxPromptAIJob(&updatedPending)
        }

        if var doc = stepPendingDoc {
            guard applySeriesRefinementToPendingDoc(
                doc: &doc,
                jobValues: updatedPending,
                function: activeFunction,
                image: image,
                text: text
            ) else {
                bumpQueueRevision()
                return false
            }
            stepPendingDoc = doc
        }
        pendingValues = updatedPending

        if let step = stepRunning {
            var merged = JobStepQueue.mergeStepIntoValues(step)
            merged["series_refinement"] = image
            merged["series_prompt_refinement"] = text
            if text {
                _ = FluxPromptJob.ensureFluxPromptAIJobForSeries(
                    function: activeFunction,
                    values: &merged,
                    config: config
                )
            } else {
                FluxPromptJob.clearSeriesChainFluxPromptAIJob(&merged)
            }
            let needsAI = JobStepQueue.stepNeedsAI(step)
            let stepID = step["step_id"] as? String
            stepRunning = JobStepQueue.copyStep(from: merged, needsAI: needsAI, stepID: stepID)
        }

        if let jobID = activeJobID,
           let index = queue.jobs.firstIndex(where: { $0.jobID == jobID }) {
            queue.jobs[index].values = pendingValues
            if let steps = stepPendingDoc?["steps"] as? [[String: Any]], !steps.isEmpty {
                queue.jobs[index].steps = steps
            }
        }

        persistStepState()
        persistQueue()
        if jobAIStageActive {
            refreshJobAIStageStatusView(forceStripStructurePublish: true)
        } else {
            refreshActiveJobStatusViewSynchronously()
        }
        bumpQueueRevision()
        Task { await refreshActiveJobStatusView() }
        return true
    }

    @discardableResult
    func setSeriesRefinement(for jobID: String, image: Bool? = nil, text: Bool? = nil) -> Bool {
        if jobID == activeJobID {
            let img = image ?? (pendingValues["series_refinement"] as? Bool ?? false)
            let txt = text ?? (pendingValues["series_prompt_refinement"] as? Bool ?? false)
            return setActiveSeriesRefinement(image: img, text: txt)
        }
        guard let index = queue.jobs.firstIndex(where: { $0.jobID == jobID }) else { return false }
        var job = queue.jobs[index]
        let copies = job.copiesTotal
        guard seriesRemainingAfter(for: jobID) > 0
            || JobStepQueue.isSeriesContinuousCopies(copies) else {
            return false
        }

        let imageFlag = image ?? (job.values["series_refinement"] as? Bool ?? false)
        let textFlag = text ?? (job.values["series_prompt_refinement"] as? Bool ?? false)
        var values = job.values
        if let image {
            values["series_refinement"] = image
        }
        if let text {
            values["series_prompt_refinement"] = text
            if text {
                guard FluxPromptJob.ensureFluxPromptAIJobForSeries(
                    function: job.function,
                    values: &values,
                    config: config
                ) else {
                    bumpQueueRevision()
                    return false
                }
            } else {
                values["series_prompt_refinement"] = false
                FluxPromptJob.clearSeriesChainFluxPromptAIJob(&values)
            }
        }

        if !job.steps.isEmpty {
            guard let rewritten = rewriteStepsForSeriesRefinement(
                steps: job.steps,
                function: job.function,
                image: imageFlag,
                text: textFlag
            ) else {
                bumpQueueRevision()
                return false
            }
            job.steps = rewritten
        }
        job.values = values

        queue.jobs[index] = job
        persistQueue()
        bumpQueueRevision()
        let capturedID = jobID
        Task {
            guard let writeIndex = queue.jobs.firstIndex(where: { $0.jobID == capturedID }) else { return }
            await refreshQueuedJobStatus(at: writeIndex)
            persistQueue()
            bumpQueueRevision()
        }
        return true
    }

    func actionBarState(for jobID: String) -> JobQueueActionBarState {
        guard let row = queueSnapshot().first(where: { $0.jobID == jobID }) else {
            return .empty
        }
        let remaining = seriesRemainingAfter(for: jobID)
        var state = JobQueueActionBarState()
        state.hasRow = true
        state.canAddSeries = canAddSeriesCycle(for: jobID)
        state.canSubtractSeries = canSubtractSeriesCycle(for: jobID)
        let hasRemaining = remaining > 0 || (jobID == activeJobID && activeBatchContinuousMode())
        state.imageRefinementVisible = hasRemaining && row.copiesTotal > 1 && jobSupportsImageSeriesRefinement(jobID: jobID)
        state.textRefinementVisible = hasRemaining && row.copiesTotal > 1 && jobSupportsTextSeriesRefinement(jobID: jobID)
        state.imageRefinementChecked = seriesRefinementEnabled(for: jobID)
        state.textRefinementChecked = seriesPromptRefinementEnabled(for: jobID)
        return state
    }

    private func seriesRemainingAfter(for jobID: String) -> Int {
        if jobID == activeJobID {
            return activeSeriesRemainingAfter()
        }
        guard let job = queue.jobs.first(where: { $0.jobID == jobID }) else { return 0 }
        if !job.steps.isEmpty {
            return max(0, job.steps.count - 1)
        }
        return max(0, job.copiesTotal - 1)
    }

    private func canAddSeriesCycle(for jobID: String) -> Bool {
        if jobID == activeJobID {
            return canAddActiveSeriesCycle()
        }
        guard let job = queue.jobs.first(where: { $0.jobID == jobID }) else { return false }
        if job.pluginUnavailable { return false }
        return !JobStepQueue.isSeriesContinuousCopies(job.copiesTotal)
    }

    private func canSubtractSeriesCycle(for jobID: String) -> Bool {
        if jobID == activeJobID {
            return canSubtractActiveSeriesCycle()
        }
        guard let job = queue.jobs.first(where: { $0.jobID == jobID }) else { return false }
        if JobStepQueue.isSeriesContinuousCopies(job.copiesTotal) { return true }
        return seriesRemainingAfter(for: jobID) > 0
    }

    private func canAddActiveSeriesCycle() -> Bool {
        guard activeJobID != nil else { return false }
        if JobStepQueue.isSeriesContinuousCopies(copiesTotal) { return false }
        let maxAfter = JobStepQueue.seriesContinuousCopies - copiesDone - 1
        return activeSeriesRemainingAfter() < maxAfter
    }

    private func canSubtractActiveSeriesCycle() -> Bool {
        guard activeJobID != nil else { return false }
        if JobStepQueue.isSeriesContinuousCopies(copiesTotal) { return true }
        return activeSeriesRemainingAfter() > 0
    }

    /// Port of ``active_series_remaining_after`` (pending steps only).
    private func activeSeriesRemainingAfter() -> Int {
        guard activeJobID != nil else { return 0 }
        return JobStepQueue.pendingStepCount(stepPendingDoc)
    }

    private func seriesRefinementEnabled(for jobID: String) -> Bool {
        if jobID == activeJobID {
            return pendingValues["series_refinement"] as? Bool ?? false
        }
        return queue.jobs.first(where: { $0.jobID == jobID })?.values["series_refinement"] as? Bool ?? false
    }

    private func seriesPromptRefinementEnabled(for jobID: String) -> Bool {
        if jobID == activeJobID {
            return pendingValues["series_prompt_refinement"] as? Bool ?? false
        }
        return queue.jobs.first(where: { $0.jobID == jobID })?.values["series_prompt_refinement"] as? Bool ?? false
    }

    private func jobSupportsImageSeriesRefinement(jobID: String) -> Bool {
        let function: String
        if jobID == activeJobID {
            function = activeFunction
        } else if let job = queue.jobs.first(where: { $0.jobID == jobID }) {
            function = job.function
        } else {
            return false
        }
        switch function {
        case "create", "edit":
            return true
        default:
            return false
        }
    }

    private func jobSupportsTextSeriesRefinement(jobID: String) -> Bool {
        if seriesPromptRefinementEnabled(for: jobID) { return true }
        guard BundleCapabilities.lmStudioUIEnabled else { return false }
        let function: String
        if jobID == activeJobID {
            function = activeFunction
        } else if let job = queue.jobs.first(where: { $0.jobID == jobID }) {
            function = job.function
        } else {
            return false
        }
        guard FluxPromptJob.functionSupportsTextSeriesRefinement(function) else { return false }
        return LmStudioCaptionService.shared.isUIAvailable
            || fluxPromptTasks.isAvailable
            || foregroundTasks.isAvailable
            || lmStudioAvailableBeforePreGenUnload
    }

    private func scheduleLmStudioAvailabilityProbeIfNeeded() {
        guard BundleCapabilities.lmStudioUIEnabled else { return }
        guard !lmStudioStartupProbeStarted else { return }
        lmStudioStartupProbeStarted = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let before = self.lmStudioCaptionReachableForTextRefinement()
            let ok = await LmStudioCaptionService.shared.probeServicesIfNeeded(config: self.config)
            self.fluxPromptTasks.markAvailable(ok)
            self.foregroundTasks.markAvailable(ok)
            if !ok {
                self.lmStudioAvailableBeforePreGenUnload = false
            }
            if before != self.lmStudioCaptionReachableForTextRefinement() {
                self.bumpQueueRevision()
            }
        }
    }

    private func lmStudioCaptionReachableForTextRefinement() -> Bool {
        LmStudioCaptionService.shared.isUIAvailable
            || fluxPromptTasks.isAvailable
            || foregroundTasks.isAvailable
            || lmStudioAvailableBeforePreGenUnload
    }

    func jobsHeaderStatusText() -> String {
        let rows = queueSnapshot()
        // Include queued rows before the active display slot (reorder can place them ahead of the runner).
        let waiting = rows.filter { !$0.isActive && !$0.held }.count
        if waiting <= 0 { return "" }
        if holdJobQueue {
            return "=\(waiting) "
        }
        return "+\(waiting) "
    }

    func jobHeld(jobID: String) -> Bool {
        let id = jobID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return false }
        if id == activeJobID { return activeJobHeld() }
        return queue.jobs.first(where: { $0.jobID == id })?.held ?? false
    }

    func jobInError(jobID: String) -> Bool {
        let id = jobID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return false }
        return queue.jobs.first(where: { $0.jobID == id })?.inError ?? false
    }

    func canClickJobNumber(jobID: String) -> Bool {
        if jobInError(jobID: jobID) { return true }
        return canToggleJobHeld(jobID: jobID)
    }

    func canToggleJobHeld(jobID: String) -> Bool {
        let id = jobID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return false }
        if id != activeJobID {
            return queue.jobs.contains(where: { $0.jobID == id })
        }
        guard activeJobID != nil else { return false }
        if jobAIStageActive || modelTasks.isBusy || cooldownSecondsRemaining > 0 {
            return true
        }
        if isProcessing || copyBatchActive {
            return true
        }
        return true
    }

    @discardableResult
    func releaseJobFromError(jobID: String) -> Bool {
        let id = jobID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, let index = queue.jobs.firstIndex(where: { $0.jobID == id }) else { return false }
        guard queue.jobs[index].inError else { return false }
        queue.jobs[index].inError = false
        queue.jobs[index].errorMessage = ""
        queue.jobs[index].statusHTML = "Queued"
        bumpQueueRevision()
        Task {
            await refreshQueuedJobStatus(at: index)
            persistQueue()
            bumpQueueRevision()
            if activeJobID == nil, !holdJobQueue, !startupQueueHold, !queueAdvanceSuppressed {
                await startNextQueuedJobIfIdle()
            }
        }
        return true
    }

    @discardableResult
    func toggleJobHeld(jobID: String) -> Bool {
        let id = jobID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, canToggleJobHeld(jobID: id) else { return false }
        let newHeld = !jobHeld(jobID: id)
        if id == activeJobID {
            setActiveJobHeld(newHeld)
        } else if let index = queue.jobs.firstIndex(where: { $0.jobID == id }) {
            queue.jobs[index].held = newHeld
        } else {
            return false
        }
        persistQueue()
        bumpQueueRevision()
        if newHeld {
            ensureHeldJobsVisibleInQueuePanel()
        }
        if newHeld, id == activeJobID {
            if !generationWorkerActive() {
                _ = yieldActiveBatchIfNotNextToRun()
            }
        } else if !newHeld, !generationWorkerActive() {
            deferTryStartNextQueuedJob()
        }
        return true
    }

    private func activeJobHeld() -> Bool {
        JobStepQueue.parseHeldFromDoc(stepPendingDoc)
    }

    /// Port of ``ImageGenController._generation_worker_active``.
    private func generationWorkerActive() -> Bool {
        if jobAIStageActive { return true }
        if modelTasks.isBusy || fluxPromptTasks.isBusy || foregroundTasks.isBusy { return true }
        if modelTasks.workerNeedsCleanup { return true }
        if cooldownSecondsRemaining > 0 { return true }
        return false
    }

    private func jobIDNextInLine() -> String? {
        for row in queueSnapshot() {
            if row.held || row.inError { continue }
            return row.jobID
        }
        return nil
    }

    private func activeIsNextToRun() -> Bool {
        guard let activeJobID, !activeJobID.isEmpty else { return false }
        if activeJobHeld() { return false }
        return jobIDNextInLine() == activeJobID
    }

    /// Port of ``ImageGenController._yield_active_if_superseded_by_reorder``.
    @discardableResult
    private func yieldActiveIfSupersededByReorder() -> Bool {
        if activeIsNextToRun() { return false }
        if generationWorkerActive() { return false }
        return yieldActiveBatchIfNotNextToRun()
    }

    /// Port of ``ImageGenController._yield_active_batch_if_not_next_to_run``.
    @discardableResult
    private func yieldActiveBatchIfNotNextToRun() -> Bool {
        if activeIsNextToRun() { return false }
        if copyBatchCancelled {
            finishCopyBatch(cancelled: true)
            return true
        }
        if demoteActiveRemainingToQueue() {
            return true
        }
        if activeJobHeld(), requeueHeldActiveJobAtHead() {
            return true
        }
        if pendingBatchCopies() <= 0 {
            finishActiveJob(cancelled: false)
            return true
        }
        resetActiveGenerationStateForQueueRetry()
        if !queuePersistSuppressed {
            JobStepPersistence.saveActiveRunning(nil, config: config)
            JobStepPersistence.saveActivePending(nil, config: config)
            persistQueue()
        }
        bumpQueueRevision()
        Task { await startNextQueuedJobIfIdle() }
        return true
    }

    /// Port of ``ImageGenController._requeue_held_active_job_at_head``.
    @discardableResult
    private func requeueHeldActiveJobAtHead() -> Bool {
        let jobID = activeJobID ?? ""
        guard !jobID.isEmpty, !activePluginID.isEmpty, activeJobHeld() else { return false }

        let steps: [[String: Any]]
        let submitValues: [String: Any]
        let copies: Int
        if let collected = collectActiveRemainingStepsForRequeue() {
            steps = collected.steps
            submitValues = collected.values
            copies = collected.copies
        } else {
            var values = pendingValues
            let copiesNorm = JobStepQueue.normalizeCopies(values["copies"] ?? copiesTotal)
            values["copies"] = copiesNorm
            guard let materialized = try? JobStepQueue.materializeSteps(
                pluginID: activePluginID,
                templateValues: values,
                copiesTotal: copiesNorm
            ), !materialized.isEmpty else {
                return false
            }
            steps = materialized
            submitValues = values
            copies = copiesNorm
        }

        let fullPrompt = JobStepQueue.resolvedFullPrompt(
            stored: (stepPendingDoc?["display"] as? [String: Any])?["full_prompt"] as? String ?? "",
            values: submitValues,
            steps: steps,
            statusView: activeStatusView
        )
        let thumbs = activeThumbnailPaths.isEmpty
            ? (queue.jobs.first(where: { $0.jobID == jobID })?.thumbnailPaths ?? [])
            : activeThumbnailPaths
        let insertAt = max(0, min(activeDisplayIndex, queue.jobs.count))

        if let index = queue.jobs.firstIndex(where: { $0.jobID == jobID }) {
            queue.jobs[index].pluginID = activePluginID
            queue.jobs[index].function = activeFunction
            queue.jobs[index].pluginUnavailable = false
            queue.jobs[index].values = submitValues
            queue.jobs[index].copiesTotal = copies
            queue.jobs[index].steps = steps
            queue.jobs[index].fullPrompt = fullPrompt
            queue.jobs[index].thumbnailPaths = thumbs
            queue.jobs[index].held = true
            queue.jobs[index].inError = false
            queue.jobs[index].errorMessage = ""
            queue.jobs[index].statusHTML = "Queued"
            if let activeJobNumber {
                queue.jobs[index].jobNumber = activeJobNumber
            }
        } else {
            let job = ImageGenQueuedJob(
                jobID: jobID,
                pluginID: activePluginID,
                function: activeFunction,
                values: submitValues,
                copiesTotal: copies,
                statusHTML: "Queued",
                fullPrompt: fullPrompt,
                thumbnailPaths: thumbs,
                steps: steps,
                jobNumber: activeJobNumber,
                held: true
            )
            queue.jobs.insert(job, at: insertAt)
        }

        activeDisplayIndex = 0
        ensureHeldJobsVisibleInQueuePanel()
        // Must clear active state before callers run ``finishCopyBatch`` (e.g. skip-copy after per-job hold).
        finalizeRequeuedActiveJob()
        Task {
            guard let index = queue.jobs.firstIndex(where: { $0.jobID == jobID }) else { return }
            await refreshQueuedJobStatus(at: index)
            persistQueue()
            bumpQueueRevision()
        }
        return true
    }

    private func setActiveJobHeld(_ held: Bool) {
        guard let doc = stepPendingDoc else { return }
        stepPendingDoc = JobStepQueue.applyHeldToDoc(doc, held: held)
        if !queuePersistSuppressed {
            JobStepPersistence.saveActivePending(stepPendingDoc, config: config)
        }
    }

    // MARK: - Internal processing

    private func startNextQueuedJobIfIdle() async {
        if !isEnabled { return }
        if quitAfterCurrentWorker, !deferredQuitWaitAllJobs {
            maybeQuitAfterCurrentWorker()
            return
        }
        if modelTasks.isBusy {
            deferTryStartNextQueuedJob(delayMs: gpuCleanupPollMs)
            return
        }
        if activeJobID != nil { return }
        if holdJobQueue {
            if quitAfterCurrentWorker, deferredQuitWaitAllJobs {
                maybeQuitAfterCurrentWorker()
            }
            return
        }
        if startupQueueHold { return }
        if queueAdvanceSuppressed {
            if quitAfterCurrentWorker, deferredQuitWaitAllJobs {
                maybeQuitAfterCurrentWorker()
            }
            return
        }
        if modelTasks.workerNeedsCleanup {
            syncBackgroundIdleSuspendForGeneration()
            Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                await startNextQueuedJobIfIdle()
            }
            return
        }
        guard let nextID = jobIDNextInLine(),
              let index = queue.jobs.firstIndex(where: { $0.jobID == nextID }) else {
            if quitAfterCurrentWorker, deferredQuitWaitAllJobs, !isRunning() {
                maybeQuitAfterCurrentWorker()
            }
            return
        }
        let head = queue.jobs[index]
        if head.pluginUnavailable, isRunnableQueuedJob(head) {
            lastError =
                "The first queued job uses an unavailable model (\(head.pluginID)). "
                + "Edit or remove it to continue."
            return
        }
        if head.referencesInvalid, isRunnableQueuedJob(head) {
            lastError =
                "The first queued job has missing reference files. "
                + "Edit or remove it to continue."
            return
        }
        clearQueueErrorDisplay()
        var job = queue.jobs[index]
        if job.jobNumber == nil {
            job.jobNumber = ImageGenJobNumber.allocate(config: config)
            queue.jobs[index].jobNumber = job.jobNumber
        }
        activeJobNumber = job.jobNumber
        let resolvedPrompt = JobStepQueue.resolvedFullPrompt(
            stored: job.fullPrompt,
            values: job.values,
            steps: job.steps,
            statusView: job.statusView
        )
        if !resolvedPrompt.isEmpty {
            job.fullPrompt = resolvedPrompt
            if (job.values["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                job.values["prompt"] = resolvedPrompt
            }
            job.steps = JobStepQueue.ensureStepsHavePrompt(
                job.steps,
                prompt: resolvedPrompt,
                jobValues: job.values
            )
        }
        var steps = job.steps
        if steps.isEmpty, isEnabled {
            do {
                steps = try await registry.materializeSteps(
                    pluginID: job.pluginID,
                    values: job.values,
                    copies: job.copiesTotal
                )
                steps = JobStepQueue.ensureStepsHavePrompt(
                    steps,
                    prompt: resolvedPrompt,
                    jobValues: job.values
                )
            } catch {
                lastError = error.localizedDescription
                markQueuedJobFailed(at: index, message: error.localizedDescription)
                abortQueuedJobStart()
                return
            }
        }
        guard !steps.isEmpty else {
            markQueuedJobFailed(at: index, message: "No generation steps")
            abortQueuedJobStart()
            return
        }
        activeJobID = job.jobID
        activePluginID = job.pluginID
        activeFunction = job.function
        pendingValues = job.values
        copiesTotal = job.copiesTotal
        copiesDone = 0
        copyBatchActive = job.copiesTotal > 1
        let cardPaths = cardThumbnailPaths(job.thumbnailPaths)
        activeThumbnailPaths = cardPaths
        activeJobCardThumbnailPathsCache = cardPaths
        activeStatusView = job.statusView
        activeDisplayIndex = 0
        resetStepChainState()
        let continuous = JobStepQueue.isSeriesContinuousCopies(job.copiesTotal)
        let continuousTemplate = continuous && !steps.isEmpty ? steps[0] : nil
        stepPendingDoc = JobStepQueue.buildPendingJobDoc(
            jobID: job.jobID,
            pluginID: job.pluginID,
            function: job.function,
            steps: steps,
            fullPrompt: resolvedPrompt,
            thumbnailPaths: job.thumbnailPaths,
            continuousMode: continuous,
            continuousTemplate: continuousTemplate,
            jobNumber: job.jobNumber,
            held: job.held
        )
        // Publish only after status, thumbs, and prompt are installed. An earlier bump
        // painted this job id with the previous active card.
        bumpQueueRevision()
        persistQueue()
        persistStepState()
        await promoteAndRunNextStep()
    }

    private func promoteAndRunNextStep() async {
        if holdJobQueue {
            _ = demoteActiveRemainingToQueue()
            return
        }
        if yieldActiveBatchIfNotNextToRun() {
            return
        }
        guard var doc = stepPendingDoc else {
            finishOrAbortQueuedJobStart()
            return
        }
        appendContinuousPendingStepIfNeeded(&doc)
        guard var step = JobStepQueue.popNextStep(from: &doc) else {
            stepPendingDoc = doc
            finishOrAbortQueuedJobStart()
            return
        }
        stepPendingDoc = doc
        step = JobStepQueue.resolveStepBeforeRun(
            step: step,
            priorOutputPath: lastCompletedOutputPath,
            priorPrompt: lastCompletedPrompt,
            priorValues: lastCompletedValues.isEmpty ? nil : lastCompletedValues
        )
        if JobStepQueue.stepNeedsAI(step) {
            if !JobStepQueue.prepareStepAILaunch(&step) {
                handleStepFailure("Could not prepare AI prompt refinement for the job.")
                return
            }
        }
        stepRunning = step
        syncCopiesDoneDisplay()
        isProcessing = true
        syncBackgroundIdleSuspendForGeneration()
        generationStartTime = Date()
        liveStep = 0
        liveStepTotal = 0
        liveEstimateSeconds = nil
        progressMessage = "Starting…"
        taskStatusHTML = progressMessage
        persistStepState()
        startLiveStatusTimer()

        let displayPrompt = (stepPendingDoc?["display"] as? [String: Any])?["full_prompt"] as? String ?? ""
        let statusViewPrompt = JobStepQueue.promptFromStatusView(activeStatusView)
        let values = JobStepQueue.generationValues(
            from: step,
            jobValues: pendingValues,
            displayFullPrompt: displayPrompt,
            statusViewPrompt: statusViewPrompt
        )
        pendingValues = values
        await refreshActiveJobStatusView()
        rebuildActiveStripViewLocally()
        publishActiveStrip(preferLiveFields: false)

        if JobStepQueue.stepNeedsAI(step) {
            await runJobAIStage(values: values)
            return
        }
        await launchGeneration(values: values)
    }

    /// Job AI uses ``fluxPromptTasks`` (not dialog foreground). Probe before run — probe only ran from the image-gen dialog previously.
    private func ensureFluxPromptTasksReadyForJobAI() async -> Bool {
        if fluxPromptTasks.isAvailable { return true }
        await fluxPromptTasks.probe(config: config)
        let ready = fluxPromptTasks.isAvailable
        if ready {
            foregroundTasks.markAvailable(true)
            lmStudioAvailableBeforePreGenUnload = false
        }
        return ready
    }

    private func unloadImageModelsDuringAIRefinementEnabled() -> Bool {
        guard ImageGenExecutionBackend.from(config: config) == .optimized else { return false }
        return config.bool(forKey: "imagegen_unload_image_models_during_ai_refinement", default: false)
    }

    private func unloadImageModelsDuringAIRefinementIfEnabled() async {
        guard unloadImageModelsDuringAIRefinementEnabled() else { return }
        await modelTasks.awaitUnloadImageModel()
    }

    private func runJobAIStage(values: [String: Any]) async {
        await unloadImageModelsDuringAIRefinementIfEnabled()
        guard await ensureFluxPromptTasksReadyForJobAI() else {
            failJobAIStage(
                "LM Studio is not available for AI prompt refinement.\n\n"
                    + "Open LM Studio, load a text model, and enable the local API server."
            )
            return
        }
        guard values[JobStepQueue.fluxPromptAIJobKey] is [String: Any] else {
            failJobAIStage("Could not prepare AI prompt refinement for the job.")
            return
        }
        if fluxPromptTasks.isBusy {
            fluxPromptTasks.cancel()
        }
        jobAIStageActive = true
        syncBackgroundIdleSuspendForGeneration()
        startJobAIProgressTracking()
        progressMessage = "Refining prompt…"
        taskStatusHTML = progressMessage
        fluxPromptTasks.onFluxPromptChunk = { [weak self] chunk in
            self?.handleFluxPromptChunkForJobAI(chunk)
        }
        fluxPromptTasks.onFluxPromptRejectionRestarted = { [weak self] in
            guard let self else { return }
            self.startJobAIProgressTracking()
            self.progressMessage = "Refining prompt…"
            self.taskStatusHTML = self.progressMessage
            self.refreshJobAIStageStatusView(forceStripStructurePublish: true)
        }
        refreshJobAIStageStatusView(forceStripStructurePublish: true)
        do {
            let refined = try await startFluxPromptJob(values: values)
            clearJobAIStageFluxCallbacks()
            fluxPromptTasks.onFluxPromptReady = nil
            fluxPromptTasks.onJobFinished = nil
            launchRefinedPrompt = refined.trimmingCharacters(in: .whitespacesAndNewlines)
            jobAIStageActive = false
            syncBackgroundIdleSuspendForGeneration()
            resetActiveJobProgressTracking()
            await launchGeneration(values: values)
        } catch {
            clearJobAIStageFluxCallbacks()
            fluxPromptTasks.onFluxPromptReady = nil
            fluxPromptTasks.onJobFinished = nil
            let message = error.localizedDescription
            if message == "Cancelled" {
                failJobAIStage(message, cancelled: true)
                return
            }
            failJobAIStage(message)
        }
    }

    /// Port of ``ImageGenController._fail_job_ai_stage`` (reset strip/card progress + end or continue batch).
    private func failJobAIStage(_ message: String, cancelled: Bool = false) {
        jobAIStageActive = false
        syncBackgroundIdleSuspendForGeneration()
        resetActiveJobProgressTracking()
        clearJobAIStageFluxCallbacks()
        fluxPromptTasks.onFluxPromptReady = nil
        fluxPromptTasks.onJobFinished = nil
        if cancelled {
            if suppressTaskFailureUI || queuePersistSuppressed { return }
            if skipSeriesCopyRequested || shouldContinueAfterCopyAbort() {
                continueAfterAbortedStepSync()
                return
            }
            finishCancelledBatchIfNeeded()
            return
        }
        Task { await refreshActiveJobStatusView() }
        rebuildActiveStripViewLocally()
        publishActiveStrip(preferLiveFields: false)
        handleStepFailure(message)
    }

    private func clearJobAIStageFluxCallbacks() {
        fluxPromptTasks.onFluxPromptRejectionRestarted = nil
        fluxPromptTasks.onFluxPromptChunk = nil
    }

    private func resolvedFluxPromptJobImagePaths(values: [String: Any], meta: [String: Any]) -> [String] {
        let fromJob = FluxPromptJob.resolveRefineImagePathsForJob(
            function: activeFunction,
            values: values,
            config: config
        )
        let fromMeta = FluxPromptJob.normalizedExistingImagePaths(
            (meta["image_paths"] as? [String]) ?? []
        )
            .filter { !ImageGenInfillPathSemantics.isWorkingTempPath($0, tempRoot: jobCardTempRoot) }
        if ImageGenJobValuesSnapshot.jobValuesSnapshotted(values) {
            return fromJob.isEmpty ? fromMeta : fromJob
        }
        if !fromJob.isEmpty { return fromJob }
        if !fromMeta.isEmpty {
            let refreshed = ImageGenExifReferences.resolveSourceImagePaths(values)
                .filter { FileManager.default.isReadableFile(atPath: $0) }
            if !refreshed.isEmpty { return refreshed }
            return fromMeta
        }
        return fromJob
    }

    private func startFluxPromptJob(values: [String: Any]) async throws -> String {
        guard let meta = values[JobStepQueue.fluxPromptAIJobKey] as? [String: Any] else {
            throw ImageGenError.pipelineFailed("Could not prepare AI prompt refinement for the job.")
        }
        let systemPrompt = meta["system_prompt"] as? String ?? ""
        let userPrompt = meta["user_prompt"] as? String ?? values["prompt"] as? String ?? ""
        let imagePaths = resolvedFluxPromptJobImagePaths(values: values, meta: meta)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                var resumed = false
                var lastReadyText = ""
                func resumeOnce(with result: Result<String, Error>) {
                    guard !resumed else { return }
                    resumed = true
                    switch result {
                    case .success(let text):
                        continuation.resume(returning: text)
                    case .failure(let error):
                        continuation.resume(throwing: error)
                    }
                }
                fluxPromptTasks.onFluxPromptReady = { text in
                    lastReadyText = text
                }
                fluxPromptTasks.onJobFinished = { [self] kind, success, error in
                    guard kind == "flux_prompt" else { return }
                    if success {
                        let text = lastReadyText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if text.isEmpty {
                            resumeOnce(
                                with: .failure(
                                    ImageGenError.pipelineFailed(
                                        fluxPromptTasks.lastError.isEmpty
                                            ? "AI prompt job finished without a response."
                                            : fluxPromptTasks.lastError
                                    )
                                )
                            )
                        } else {
                            resumeOnce(with: .success(text))
                        }
                        return
                    }
                    if error == "Cancelled" {
                        resumeOnce(with: .failure(ImageGenError.pipelineFailed("Cancelled")))
                    } else {
                        resumeOnce(with: .failure(ImageGenError.pipelineFailed(error)))
                    }
                }
                do {
                    _ = try fluxPromptTasks.startFluxPromptJob(
                        systemPrompt: systemPrompt,
                        userPrompt: userPrompt,
                        imagePaths: imagePaths
                    )
                } catch {
                    resumeOnce(with: .failure(error))
                }
            }
        } onCancel: { [fluxPromptTasks] in
            Task { @MainActor in
                fluxPromptTasks.cancel()
            }
        }
    }

    func cancelFluxPromptRefine() {
        foregroundTasks.cancel()
        fluxPromptTasks.cancel()
    }

    /// Port of Python ``_defer_until_worker_cleanup`` / ``_launch_generation_job`` worker gate.
    private func ensureImageGenWorkerReadyForLaunch(workerWaitAttempts: Int) async -> Bool {
        let orphanSubprocess = await modelTasks.imageGenWorkerSubprocessNeedsCleanup()
        if orphanSubprocess {
            if workerWaitAttempts >= launchGateOrphanMaxAttempts {
                await modelTasks.forceTerminateImageGenWorker()
                return !(await modelTasks.imageGenWorkerSubprocessNeedsCleanup())
            }
            try? await Task.sleep(for: .milliseconds(launchGateOrphanPollMs))
            return await ensureImageGenWorkerReadyForLaunch(workerWaitAttempts: workerWaitAttempts + 1)
        }
        if modelTasks.workerNeedsCleanup {
            if workerWaitAttempts >= launchGateTeardownMaxAttempts {
                return false
            }
            try? await Task.sleep(for: .milliseconds(launchGateTeardownPollMs))
            return await ensureImageGenWorkerReadyForLaunch(workerWaitAttempts: workerWaitAttempts + 1)
        }
        return true
    }

    private func launchGeneration(
        values: [String: Any],
        workerWaitAttempts: Int = 0,
        launchRecoveryAttempted: Bool = false
    ) async {
        guard await ensureImageGenWorkerReadyForLaunch(workerWaitAttempts: workerWaitAttempts) else {
            if !launchRecoveryAttempted {
                await modelTasks.forceTerminateImageGenWorker()
                if await ensureImageGenWorkerReadyForLaunch(workerWaitAttempts: 0) {
                    await launchGeneration(
                        values: values,
                        workerWaitAttempts: 0,
                        launchRecoveryAttempted: true
                    )
                    return
                }
            }
            handleStepFailure(
                "The previous model is still releasing GPU memory. "
                    + "Wait a moment and try again."
            )
            return
        }
        let imagegen = config.rawSettings()["imagegen"] as? [String: Any] ?? [:]
        reloadToolbarSettings(from: imagegen)
        let ext = ImageGenDimLimits.outputExtension(from: config.rawSettings())
        let outputPath = ImageGenPathNaming.nextImageGenPath(config: config, ext: ext)
        activeOutputPath = outputPath
        progressiveBrowseOpened = false
        progressiveListSyncOutputPath = ""
        do {
            var generationValues = values
            let refined = launchRefinedPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !refined.isEmpty {
                generationValues["prompt"] = refined
            }
            var payload = try await registry.buildPayload(
                pluginID: activePluginID,
                values: generationValues,
                outputPath: outputPath,
                applyImageExit: true
            )
            if let plugin = ImageGenPluginCatalog.plugin(pluginID: activePluginID),
               ImageGenPipelineModes.mode(pipelineID: plugin.pipelineID)?.supportsProgressiveImages == true {
                payload["show_progressive_images"] = showProgressiveImages
            }
            // Python ``_launch_generation_job``: pop pad temps from the payload; keep canonical originals
            // on the worker payload so progressive EXIF can resolve References (Swift copy-cycle EXIF snapshot).
            if let padTemps = payload.removeValue(forKey: "_aspect_pad_temp_paths") as? [String], !padTemps.isEmpty {
                aspectPadTempPaths.append(contentsOf: padTemps)
            }
            let canonicalFromPayload = payload["_canonical_source_image_paths"] as? [String]
            var cycleValues = generationValues
            if let canonical = canonicalFromPayload?.filter({ FileManager.default.isReadableFile(atPath: $0) }),
               !canonical.isEmpty {
                cycleValues["_canonical_source_image_paths"] = canonical
                cycleValues["source_image_path"] = canonical[0]
                cycleValues["source_image_paths"] = canonical
            }
            if let steps = payload["steps"] as? Int {
                cycleValues["steps"] = steps
            } else if let steps = payload["steps"] as? NSNumber {
                cycleValues["steps"] = steps.intValue
            }
            ImageGenLoraWorkerPayloadEnrich.mergeLoraFields(from: payload, into: &cycleValues)
            copyCycleValues = cycleValues
            copyCycleWorkerPrompt = (payload["prompt"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            copyCyclePluginID = activePluginID
            if let canonical = cycleValues["_canonical_source_image_paths"] as? [String], !canonical.isEmpty {
                pendingValues["_canonical_source_image_paths"] = canonical
                pendingValues["source_image_path"] = canonical[0]
                pendingValues["source_image_paths"] = canonical
            }
            syncActiveGenerationReferencePaths(from: cycleValues)
            if stepRunning != nil {
                persistStepState()
            }
            progressMessage = "Generating…"
            taskStatusHTML = progressMessage
            liveStepTotal = intFromAny(payload["steps"]) ?? 0
            generationStartTime = Date()
            stepProgressStartTime = Date()
            launchRefinedPrompt = ""
            await refreshActiveJobStatusView()
            await refreshActiveStripView()
            if BundleCapabilities.lmStudioUIEnabled,
               config.bool(forKey: "imagegen_unload_lmstudio_models_before_generation", default: true) {
                let lmBusy = fluxPromptTasks.isBusy
                    || foregroundTasks.isBusy
                    || LmStudioCaptionService.shared.isCaptionInProgress
                    || ChatLMStudioActivity.predictionActive
                await LmStudioCaptionService.shared.unloadAllModelsBeforeImageGeneration(
                    config: config,
                    skipUnload: lmBusy
                )
                if !lmBusy {
                    let wasReachable = lmStudioCaptionReachableForTextRefinement()
                    fluxPromptTasks.markAvailable(false)
                    foregroundTasks.markAvailable(false)
                    if wasReachable {
                        lmStudioAvailableBeforePreGenUnload = true
                    }
                }
            }
            _ = try modelTasks.startGenerate(payload: payload)
            if let activeJobID {
                popQueuedJob(jobID: activeJobID)
            }
            bumpQueueRevision()
        } catch {
            handleStepFailure(error.localizedDescription)
        }
    }

    private func handleGenerateFinished(success: Bool, outputPath: String, error: String) {
        let skipCopy = skipSeriesCopyRequested
        let resolvedOutput = outputPath.isEmpty ? (activeOutputPath ?? "") : outputPath
        if skipCopy {
            // Python ``_continue_after_aborted_step``: drop the skipped copy's partial output,
            // then run the next pending step immediately (no inter-copy cooldown) or finish the job.
            removePartialOutput(at: resolvedOutput)
            skipSeriesCopyRequested = false
            continueAfterAbortedStepSync()
            return
        }

        if success, !resolvedOutput.isEmpty {
            if copyBatchCancelled {
                return
            }
            let exifPluginID = copyCycleExifPluginID
            let exifValues = copyCycleExifValues
            let workerResult = modelTasks.lastGenerateResult
            let exifElapsed = liveGenerationElapsedSeconds()
                ?? stepProgressStartTime.map { Date().timeIntervalSince($0) }
            let fallbackSourcePaths = exifFallbackSourcePaths(from: exifValues)
            onImageGenerated?(resolvedOutput)
            lastError = ""
            progressMessage = "Done"
            Task {
                if copyBatchCancelled { return }
                if let exifElapsed {
                    await recordGenerationTimingRun(values: exifValues, elapsedSeconds: exifElapsed)
                }
                guard !copyBatchCancelled else { return }
                await writeGenerationExif(
                    outputPath: resolvedOutput,
                    pluginID: exifPluginID,
                    values: exifValues,
                    workerResult: workerResult,
                    elapsedSeconds: exifElapsed,
                    fallbackSourcePaths: fallbackSourcePaths
                )
                removeAspectPadTemps()
                guard !copyBatchCancelled else { return }
                await completeSuccessfulGenerationUnit()
            }
            return
        } else {
            lastError = error
            if error == "Cancelled" {
                if suppressTaskFailureUI || queuePersistSuppressed {
                    return
                }
                // Worker cancel after the batch already cleared (e.g. skip-copy advanced the queue).
                if pendingCancelJobID.isEmpty, !copyBatchCancelled,
                   activeJobID == nil, stepRunning == nil, stepPendingDoc == nil {
                    return
                }
                let shouldContinue = shouldContinueAfterCopyAbort()
                if shouldContinue {
                    continueAfterAbortedStepSync()
                    return
                }
                let pendingCancel = pendingCancelJobID
                let activeID = activeJobID
                if !pendingCancel.isEmpty, let activeID, pendingCancel != activeID {
                    return
                }
                // Port of Python ``_on_generation_finished``: ignore cancel for a prior job after active cleared.
                if !pendingCancel.isEmpty, activeID == nil, !copyBatchCancelled {
                    return
                }
                let outputForRepair = resolvedOutput
                Task {
                    await repairCancelledOutputExifReferences(outputPath: outputForRepair)
                    finishCopyBatch(cancelled: true)
                }
                return
            }
            removePartialOutput(at: resolvedOutput)
            if !suppressTaskFailureUI {
                let message = error.isEmpty ? "Image generation failed." : String(error.prefix(4000))
                StyledMessageDialog.showCritical(title: "Generation failed", message: message)
            }
            let err = error.isEmpty ? "Image generation failed." : error
            if requeueFailedActiveJobAtHead(errorMessage: err) {
                return
            }
            finishCopyBatch(cancelled: false)
            return
        }
    }

    private func completeSuccessfulGenerationUnit() async {
        guard !copyBatchCancelled else { return }
        completeRunningStepAfterCopy(outputPath: activeOutputPath ?? "")
        // Match Python: deferred quit-after-current runs before series/hold demote clears the batch.
        if finishCurrentUnitAndMaybeQuit() {
            return
        }
        if seriesContinues() {
            syncNextCopyChainFromCompletedCycle(
                completedCopyValues: copyCycleExifValues,
                outputPath: activeOutputPath ?? ""
            )
            syncChainStateToPendingDoc()
            persistStepState()
        }
        if holdJobQueue {
            if seriesContinues() {
                _ = demoteActiveRemainingToQueue()
            } else {
                finishActiveJob(cancelled: false)
            }
            scheduleUnloadImageModelForQueueHold()
            return
        }
        if seriesContinues() {
            scheduleCopyCooldownThen { await self.promoteAndRunNextStep() }
        } else if activeJobID != nil {
            finishActiveJob(cancelled: false)
        } else {
            Task { await startNextQueuedJobIfIdle() }
        }
    }

    /// Port of ``ImageGenController._series_continues_after_copy_success``.
    private func seriesContinues() -> Bool {
        guard copyBatchActive, !copyBatchCancelled else { return false }
        if activeJobHeld() {
            _ = yieldActiveBatchIfNotNextToRun()
            return false
        }
        if JobStepQueue.isSeriesContinuousCopies(copiesTotal) { return true }
        if !activeBatchHasRemainingCopies() { return false }
        if yieldActiveBatchIfNotNextToRun() { return false }
        return true
    }

    /// Port of cancel/skip continue checks (`pending_step_count`, continuous, in-flight copy).
    private func activeBatchHasRemainingCopies() -> Bool {
        guard activeJobID != nil else { return false }
        if JobStepQueue.isSeriesContinuousCopies(copiesTotal) { return true }
        if JobStepQueue.pendingStepCount(stepPendingDoc) > 0 { return true }
        if stepRunning != nil, copiesTotal > 1, copiesDone < copiesTotal { return true }
        if copiesTotal > 1, copiesDone < copiesTotal { return true }
        return copyBatchActive && copiesTotal > 1 && copiesDone < copiesTotal
    }

    private func shouldContinueAfterCopyAbort() -> Bool {
        !copyBatchCancelled && activeBatchHasRemainingCopies()
    }

    /// Requeue remaining steps when abort handling would otherwise drop an in-progress multi-copy job.
    @discardableResult
    private func salvageActiveBatchRemainingToQueueIfNeeded() -> Bool {
        guard activeJobID != nil, activeBatchHasRemainingCopies() else { return false }
        if demoteActiveRemainingToQueue() { return true }
        if activeJobHeld(), requeueHeldActiveJobAtHead() { return true }
        return false
    }

    private func continueAfterAbortedStepSync() {
        stopScheduledCooldown()
        let perJobHeld = activeJobHeld()
        completeRunningStepAfterCopy()
        skipSeriesCopyInFlight = false
        skipSeriesCopyRequested = false
        resetActiveJobProgressTracking()
        if finishCurrentUnitAndMaybeQuit() {
            return
        }
        if holdJobQueue {
            let continues = seriesContinues()
            if continues {
                _ = demoteActiveRemainingToQueue()
            } else if !salvageActiveBatchRemainingToQueueIfNeeded() {
                finishCopyBatch(cancelled: false, skipUpcomingCooldown: true)
            }
            scheduleUnloadImageModelForQueueHold()
            return
        }
        if perJobHeld {
            let requeued = demoteActiveRemainingToQueue() || requeueHeldActiveJobAtHead()
            if !requeued {
                finishCopyBatch(cancelled: false, skipUpcomingCooldown: true)
            }
            return
        }
        let continues = seriesContinues()
        if continues {
            Task { await promoteAndRunNextStep() }
            return
        }
        let salvaged = salvageActiveBatchRemainingToQueueIfNeeded()
        if salvaged {
            return
        }
        finishCopyBatch(cancelled: false, skipUpcomingCooldown: true)
    }

    private func finishCancelledBatchIfNeeded() {
        guard copyBatchCancelled else { return }
        if modelTasks.isBusy || jobAIStageActive {
            return
        }
        finishCopyBatch(cancelled: true)
    }

    private func finishActiveJob(cancelled: Bool, skipUpcomingCooldown: Bool = false) {
        finishCopyBatch(cancelled: cancelled, skipUpcomingCooldown: skipUpcomingCooldown)
    }

    private func finishCopyBatch(cancelled: Bool = false, skipUpcomingCooldown: Bool = false) {
        guard activeJobID != nil || isProcessing || stepRunning != nil || stepPendingDoc != nil
            || copyBatchCancelled || jobAIStageActive else {
            return
        }
        let cancelledJobID = cancelled ? (activeJobID ?? pendingCancelJobID) : ""
        let skipQueueCooldown = cancelled || skipUpcomingCooldown
        stopScheduledCooldown()
        if cancelled, !cancelledJobID.isEmpty {
            removeCancelledJobFromQueue(jobID: cancelledJobID)
        }
        removeAspectPadTemps()
        cleanupInfillBatchAssets()
        clearCopyCycleExifSnapshot()
        activeJobID = nil
        activeJobNumber = nil
        isProcessing = false
        progressMessage = ""
        taskStatusHTML = ""
        stopLiveStatusTimer()
        activeStatusView = nil
        activeStripView = ActiveJobStripStatusView()
        resetActiveJobProgressTracking()
        generationStartTime = nil
        skipSeriesCopyInFlight = false
        progressivePreviewPath = nil
        activeOutputPath = nil
        progressiveBrowseOpened = false
        progressiveListSyncOutputPath = ""
        activeThumbnailPaths = []
        activeJobCardThumbnailPathsCache = []
        stepRunning = nil
        stepPendingDoc = nil
        copyBatchActive = false
        copiesTotal = 0
        copiesDone = 0
        jobAIStageActive = false
        copyBatchCancelled = false
        pendingCancelJobID = ""
        if !queuePersistSuppressed {
            JobStepPersistence.saveActiveRunning(nil, config: config)
            JobStepPersistence.saveActivePending(nil, config: config)
            persistQueue()
        }
        bumpQueueRevision()
        if !holdJobQueue, !queueAdvanceSuppressed, !startupQueueHold {
            if jobIDNextInLine() != nil, jobCooldownSeconds() > 0, !skipQueueCooldown {
                scheduleJobCooldownThen { await self.startNextQueuedJobIfIdle() }
            } else {
                Task { await startNextQueuedJobIfIdle() }
            }
        }
        maybeQuitAfterCurrentWorker()
        syncBackgroundIdleSuspendForGeneration()
    }

    private func removeCancelledJobFromQueue(jobID: String) {
        guard !jobID.isEmpty else { return }
        let before = queue.jobs.count
        queue.jobs.removeAll { $0.jobID == jobID }
        if queue.jobs.count != before {
            bumpQueueRevision()
        }
    }

    private func handleStepFailure(_ message: String) {
        if suppressTaskFailureUI || queuePersistSuppressed { return }
        lastError = message
        progressMessage = "Failed"
        taskStatusHTML = progressMessage
        if requeueFailedActiveJobAtHead(errorMessage: message) {
            return
        }
        if let jobID = activeJobID,
           let index = queue.jobs.firstIndex(where: { $0.jobID == jobID }) {
            markQueuedJobFailed(at: index, message: message)
        }
        finishOrAbortQueuedJobStart()
    }

    private func isRunnableQueuedJob(_ job: ImageGenQueuedJob) -> Bool {
        if job.held || job.inError { return false }
        return job.statusHTML == "Queued" || job.statusLabel == "Queued"
    }

    private func markQueuedJobFailed(at index: Int, message: String) {
        guard queue.jobs.indices.contains(index) else { return }
        let msg = message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Job failed."
            : message
        queue.jobs[index].statusHTML = "Queued"
        queue.jobs[index].held = false
        queue.jobs[index].inError = true
        queue.jobs[index].errorMessage = msg
        if message.contains("No MFLUX CLI mapping") {
            queue.jobs[index].pluginUnavailable = true
        }
        Task {
            await refreshQueuedJobStatus(at: index)
            persistQueue()
            bumpQueueRevision()
        }
    }

    /// Port of ``ImageGenController._demote_active_remaining_to_queue``.
    @discardableResult
    private func demoteActiveRemainingToQueue() -> Bool {
        guard !copyBatchCancelled else { return false }
        let jobID = activeJobID ?? ""
        guard !jobID.isEmpty, !activePluginID.isEmpty else { return false }
        let pendingCount = JobStepQueue.pendingStepCount(stepPendingDoc)
        let continuous = JobStepQueue.isSeriesContinuousCopies(copiesTotal)
            || JobStepQueue.pendingDocIsContinuous(stepPendingDoc, runningStep: stepRunning)
        if pendingCount <= 0, stepRunning == nil, !continuous { return false }
        guard let collected = collectActiveRemainingStepsForRequeue() else { return false }

        let (steps, submitValues, copies) = collected
        let storedPrompt = (stepPendingDoc?["display"] as? [String: Any])?["full_prompt"] as? String ?? ""
        let fullPrompt = JobStepQueue.resolvedFullPrompt(
            stored: storedPrompt,
            values: submitValues,
            steps: steps,
            statusView: activeStatusView
        )
        let thumbs = activeThumbnailPaths.isEmpty
            ? (queue.jobs.first(where: { $0.jobID == jobID })?.thumbnailPaths ?? [])
            : activeThumbnailPaths
        let built = buildQueueStatusView(
            pluginID: activePluginID,
            function: activeFunction,
            values: submitValues,
            copiesTotal: copies,
            running: false
        )
        let held = activeJobHeld()
        let insertAt = max(0, min(activeDisplayIndex, queue.jobs.count))

        if let index = queue.jobs.firstIndex(where: { $0.jobID == jobID }) {
            queue.jobs[index].pluginID = activePluginID
            queue.jobs[index].function = activeFunction
            queue.jobs[index].pluginUnavailable = false
            queue.jobs[index].values = submitValues
            queue.jobs[index].copiesTotal = copies
            queue.jobs[index].steps = steps
            queue.jobs[index].fullPrompt = fullPrompt
            queue.jobs[index].thumbnailPaths = thumbs
            queue.jobs[index].held = held
            queue.jobs[index].inError = false
            queue.jobs[index].errorMessage = ""
            queue.jobs[index].statusHTML = "Queued"
            queue.jobs[index].statusView = built.statusView
            if let activeJobNumber {
                queue.jobs[index].jobNumber = activeJobNumber
            }
        } else {
            let job = ImageGenQueuedJob(
                jobID: jobID,
                pluginID: activePluginID,
                function: activeFunction,
                values: submitValues,
                copiesTotal: copies,
                statusHTML: "Queued",
                fullPrompt: fullPrompt,
                thumbnailPaths: thumbs,
                steps: steps,
                statusView: built.statusView,
                jobNumber: activeJobNumber,
                held: held
            )
            queue.jobs.insert(job, at: insertAt)
        }

        activeDisplayIndex = 0
        if held {
            ensureHeldJobsVisibleInQueuePanel()
        }
        finalizeRequeuedActiveJob()
        Task {
            guard let index = queue.jobs.firstIndex(where: { $0.jobID == jobID }) else { return }
            await refreshQueuedJobStatus(at: index)
            persistQueue()
            bumpQueueRevision()
        }
        return true
    }

    /// After the in-flight copy of a held queue finishes, demote when idle between copies.
    @discardableResult
    private func applyQueueHoldAfterCurrentCopy() -> Bool {
        guard holdJobQueue else { return false }
        if quitAfterCurrentWorker, !deferredQuitWaitAllJobs { return false }
        let copyInFlight = stepRunning != nil || jobAIStageActive || fluxPromptTasks.isBusy || foregroundTasks.isBusy
        guard !copyInFlight else { return false }
        guard demoteActiveRemainingToQueue() else { return false }
        scheduleUnloadImageModelForQueueHold()
        return true
    }

    @discardableResult
    private func requeueFailedActiveJobAtHead(errorMessage: String) -> Bool {
        let jobID = activeJobID ?? ""
        guard !jobID.isEmpty, !activePluginID.isEmpty else { return false }
        let msg = errorMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Job failed."
            : errorMessage
        guard let collected = collectActiveRemainingStepsForRequeue() else { return false }

        let (steps, values, copies) = collected
        var submitValues = values
        submitValues["copies"] = copies
        let fullPrompt = JobStepQueue.resolvedFullPrompt(
            stored: (stepPendingDoc?["display"] as? [String: Any])?["full_prompt"] as? String ?? "",
            values: submitValues,
            steps: steps,
            statusView: activeStatusView
        )
        let thumbs = activeThumbnailPaths.isEmpty
            ? (queue.jobs.first(where: { $0.jobID == jobID })?.thumbnailPaths ?? [])
            : activeThumbnailPaths
        let insertAt = max(0, min(activeDisplayIndex, queue.jobs.count))

        if let index = queue.jobs.firstIndex(where: { $0.jobID == jobID }) {
            queue.jobs[index].pluginID = activePluginID
            queue.jobs[index].function = activeFunction
            queue.jobs[index].pluginUnavailable = false
            queue.jobs[index].values = submitValues
            queue.jobs[index].copiesTotal = copies
            queue.jobs[index].steps = steps
            queue.jobs[index].fullPrompt = fullPrompt
            queue.jobs[index].thumbnailPaths = thumbs
            queue.jobs[index].held = false
            queue.jobs[index].inError = true
            queue.jobs[index].errorMessage = msg
            queue.jobs[index].statusHTML = "Queued"
            if let activeJobNumber {
                queue.jobs[index].jobNumber = activeJobNumber
            }
            Task {
                await refreshQueuedJobStatus(at: index)
                finalizeRequeuedActiveJob()
            }
            return true
        }

        let job = ImageGenQueuedJob(
            jobID: jobID,
            pluginID: activePluginID,
            function: activeFunction,
            values: submitValues,
            copiesTotal: copies,
            statusHTML: "Queued",
            fullPrompt: fullPrompt,
            thumbnailPaths: thumbs,
            steps: steps,
            jobNumber: activeJobNumber,
            inError: true,
            errorMessage: msg
        )
        queue.jobs.insert(job, at: insertAt)
        Task {
            await refreshQueuedJobStatus(at: insertAt)
            finalizeRequeuedActiveJob()
        }
        return true
    }

    private func finalizeRequeuedActiveJob() {
        cooldownTask?.cancel()
        cooldownDisplayTask?.cancel()
        cooldownSecondsRemaining = 0
        removeAspectPadTemps()
        clearCopyCycleExifSnapshot()
        activeJobID = nil
        activeJobNumber = nil
        isProcessing = false
        progressMessage = ""
        taskStatusHTML = ""
        stopLiveStatusTimer()
        activeStatusView = nil
        activeStripView = ActiveJobStripStatusView()
        resetActiveJobProgressTracking()
        generationStartTime = nil
        skipSeriesCopyInFlight = false
        progressivePreviewPath = nil
        activeOutputPath = nil
        progressiveBrowseOpened = false
        progressiveListSyncOutputPath = ""
        activeThumbnailPaths = []
        activeJobCardThumbnailPathsCache = []
        stepRunning = nil
        stepPendingDoc = nil
        copyBatchActive = false
        copiesTotal = 0
        copiesDone = 0
        jobAIStageActive = false
        copyBatchCancelled = false
        pendingCancelJobID = ""
        activePluginID = ""
        activeFunction = "create"
        pendingValues = [:]
        if !queuePersistSuppressed {
            JobStepPersistence.saveActiveRunning(nil, config: config)
            JobStepPersistence.saveActivePending(nil, config: config)
            persistQueue()
        }
        bumpQueueRevision()
        if !holdJobQueue, !queueAdvanceSuppressed, !startupQueueHold {
            if jobIDNextInLine() != nil, jobCooldownSeconds() > 0 {
                scheduleJobCooldownThen { await self.startNextQueuedJobIfIdle() }
            } else {
                Task { await startNextQueuedJobIfIdle() }
            }
        }
        syncBackgroundIdleSuspendForGeneration()
    }

    private func collectActiveRemainingStepsForRequeue() -> (steps: [[String: Any]], values: [String: Any], copies: Int)? {
        guard !activePluginID.isEmpty else { return nil }
        let pendingCount = JobStepQueue.pendingStepCount(stepPendingDoc)
        let continuous = JobStepQueue.isSeriesContinuousCopies(copiesTotal)
            || JobStepQueue.pendingDocIsContinuous(stepPendingDoc, runningStep: stepRunning)
        if pendingCount <= 0, stepRunning == nil, !continuous { return nil }

        var steps: [[String: Any]] = []
        if let stepRunning {
            steps.append(stepRunning)
        }
        if let raw = stepPendingDoc?["steps"] as? [[String: Any]] {
            steps.append(contentsOf: raw)
        }
        if steps.isEmpty, continuous {
            var template = pendingValues
            template["copies"] = JobStepQueue.seriesContinuousCopies
            if let materialized = try? JobStepQueue.materializeSteps(
                pluginID: activePluginID,
                templateValues: template,
                copiesTotal: JobStepQueue.seriesContinuousCopies
            ), !materialized.isEmpty {
                steps = materialized
            } else if let templateStep = stepPendingDoc?[JobStepQueue.continuousTemplateKey] as? [String: Any] {
                let merged = JobStepQueue.mergeStepIntoValues(templateStep)
                let needsAI = JobStepQueue.stepNeedsAI(templateStep)
                    || JobStepQueue.hasFluxPromptAIJob(merged)
                    || merged["series_prompt_refinement"] as? Bool == true
                steps = [JobStepQueue.copyStep(from: merged, needsAI: needsAI)]
            } else {
                let needsAI = JobStepQueue.hasFluxPromptAIJob(template)
                    || template["series_prompt_refinement"] as? Bool == true
                steps = [JobStepQueue.copyStep(from: template, needsAI: needsAI)]
            }
        }
        guard !steps.isEmpty else { return nil }

        let copies: Int
        if continuous {
            copies = JobStepQueue.seriesContinuousCopies
        } else {
            copies = steps.count
        }
        JobStepQueue.stampSeriesCopiesOnSteps(&steps, copies: copies)
        var values = JobStepQueue.mergeStepIntoValues(steps[0])
        values["copies"] = copies
        return (steps, values, copies)
    }

    private func collectActiveRemainingStepsForDemote() -> (steps: [[String: Any]], values: [String: Any], copies: Int)? {
        collectActiveRemainingStepsForRequeue()
    }

    private func finishOrAbortQueuedJobStart() {
        if let activeJobID, queuedJob(byID: activeJobID) != nil {
            abortQueuedJobStart()
        } else {
            finishActiveJob(cancelled: false)
        }
    }

    private func queuedJob(byID jobID: String) -> ImageGenQueuedJob? {
        queue.jobs.first { $0.jobID == jobID }
    }

    @discardableResult
    private func popQueuedJob(jobID: String) -> Bool {
        guard let index = queue.jobs.firstIndex(where: { $0.jobID == jobID }) else { return false }
        queue.jobs.remove(at: index)
        QueueJobStatusRefresher.clearFingerprint(jobID: jobID)
        noteQueueStructureChanged()
        persistQueue()
        bumpQueueRevision()
        return true
    }

    /// Reset after a queued job failed to start; queue row stays in place (Python ``_abort_queued_job_start``).
    private func abortQueuedJobStart() {
        resetActiveGenerationStateForQueueRetry()
        if !queuePersistSuppressed {
            JobStepPersistence.saveActiveRunning(nil, config: config)
            JobStepPersistence.saveActivePending(nil, config: config)
            persistQueue()
        }
        bumpQueueRevision()
        deferTryStartNextQueuedJob(delayMs: gpuCleanupPollMs)
    }

    private func processNextIfIdle() {
        Task { await startNextQueuedJobIfIdle() }
    }

    /// Port of ``ImageGenController._defer_try_start_next_queued_job``.
    private func deferTryStartNextQueuedJob(delayMs: Int = 0) {
        if holdJobQueue || startupQueueHold { return }
        if queueAdvanceSuppressed {
            if quitAfterCurrentWorker, deferredQuitWaitAllJobs {
                Task { @MainActor in
                    maybeQuitAfterCurrentWorker()
                }
            }
            return
        }
        if queue.jobs.isEmpty, !(quitAfterCurrentWorker && deferredQuitWaitAllJobs) { return }
        if activeJobID != nil { return }
        deferTryStartQueuedJobTask?.cancel()
        deferTryStartQueuedJobTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !Task.isCancelled else { return }
            await self.startNextQueuedJobIfIdle()
        }
    }

    /// Port of ``ImageGenController._resume_active_job_after_hold``.
    private func resumeActiveJobAfterHold() {
        if holdJobQueue || queueAdvanceSuppressed { return }
        guard let activeJobID, !activeJobID.isEmpty else {
            deferTryStartNextQueuedJob()
            return
        }
        if generationWorkerActive() {
            let pollMs = gpuCleanupPollMs
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(pollMs))
                self?.resumeActiveJobAfterHold()
            }
            return
        }
        if copyBatchActive, !copyBatchCancelled,
           pendingBatchCopies() > 0 || stepRunning != nil || jobAIStageActive {
            if stepRunning == nil, pendingBatchCopies() > 0 {
                resumeRestoredActiveJobIfIdle()
                return
            }
            if let step = stepRunning, JobStepQueue.stepNeedsAI(step) {
                let displayPrompt = (stepPendingDoc?["display"] as? [String: Any])?["full_prompt"] as? String ?? ""
                let statusViewPrompt = JobStepQueue.promptFromStatusView(activeStatusView)
                let values = JobStepQueue.generationValues(
                    from: step,
                    jobValues: pendingValues,
                    displayFullPrompt: displayPrompt,
                    statusViewPrompt: statusViewPrompt
                )
                pendingValues = values
                Task { await runJobAIStage(values: values) }
                return
            }
            if stepRunning != nil {
                resumeRestoredActiveJobIfIdle()
                return
            }
            scheduleCopyCooldownThen { await self.promoteAndRunNextStep() }
            return
        }
        resumeRestoredActiveJobIfIdle()
    }

    private func isMultistepSeriesJob() -> Bool {
        copyBatchActive && copiesTotal > 1
    }

    private func copyCooldownSeconds() -> Int {
        guard isMultistepSeriesJob() else { return 0 }
        return ImageGenDimLimits.appInterCopyCooldownSeconds(settings: config.rawSettings())
    }

    private func jobCooldownSeconds() -> Int {
        ImageGenDimLimits.appJobCooldownSeconds(settings: config.rawSettings())
    }

    private func stopScheduledCooldown() {
        cooldownTask?.cancel()
        cooldownTask = nil
        cooldownDisplayTask?.cancel()
        cooldownDisplayTask = nil
        cooldownSecondsRemaining = 0
        // Python ``_stop_copy_cooldown_timer`` does not clear ``_cooldown_before_next_job``.
        lastCooldownUISecond = nil
    }

    private func scheduleCopyCooldownThen(_ action: @escaping () async -> Void) {
        cooldownBeforeNextJob = false
        scheduleCooldownTimer(seconds: copyCooldownSeconds(), action: action)
    }

    private func scheduleJobCooldownThen(_ action: @escaping () async -> Void) {
        cooldownBeforeNextJob = true
        scheduleCooldownTimer(seconds: jobCooldownSeconds(), action: action)
    }

    private func scheduleCooldownTimer(seconds: Int, action: @escaping () async -> Void) {
        stopScheduledCooldown()
        enterCopyCooldownAfterSuccess()
        let ms = max(0, seconds * 1000)
        cooldownSecondsRemaining = max(0, seconds)
        lastCooldownUISecond = nil
        Task { await refreshActiveStripView(force: true) }
        cooldownDisplayTask = Task {
            while cooldownSecondsRemaining > 0, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                cooldownSecondsRemaining = max(0, cooldownSecondsRemaining - 1)
                await refreshActiveStripView()
            }
        }
        cooldownTask = Task {
            if ms > 0 {
                try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
            }
            guard !Task.isCancelled else { return }
            await onCooldownElapsed(action)
        }
        syncBackgroundIdleSuspendForGeneration()
    }

    /// Port of Python ``_on_copy_cooldown_elapsed`` (shared by the timer and ``skipCopyCooldown``).
    private func onCooldownElapsed(afterJob afterJobOverride: Bool? = nil, _ action: () async -> Void) async {
        let afterJob = afterJobOverride ?? cooldownBeforeNextJob
        cooldownSecondsRemaining = 0
        cooldownBeforeNextJob = false
        lastCooldownUISecond = nil
        syncBackgroundIdleSuspendForGeneration()
        if afterJob {
            if quitAfterCurrentWorker, !deferredQuitWaitAllJobs {
                await refreshActiveStripView(force: true)
                maybeQuitAfterCurrentWorker()
                return
            }
            if holdJobQueue || queueAdvanceSuppressed || startupQueueHold {
                await refreshActiveStripView(force: true)
                return
            }
            await action()
            rebuildActiveStripViewLocally()
            notifyQueueUIChange(.structure)
            return
        }
        if quitAfterCurrentWorker, !deferredQuitWaitAllJobs {
            finishCopyBatch(cancelled: false)
            maybeQuitAfterCurrentWorker()
            return
        }
        if copyBatchCancelled {
            finishCopyBatch(cancelled: true)
            return
        }
        if pendingBatchCopies() <= 0 {
            finishActiveJob(cancelled: false)
            return
        }
        if holdJobQueue {
            if seriesContinues() {
                _ = demoteActiveRemainingToQueue()
            } else {
                finishActiveJob(cancelled: false)
            }
            scheduleUnloadImageModelForQueueHold()
            return
        }
        if yieldActiveBatchIfNotNextToRun() {
            return
        }
        await action()
        rebuildActiveStripViewLocally()
        notifyQueueUIChange(.structure)
    }

    /// Port of ``ImageGenController._activate_continuous_series_pending_doc``.
    private func activateContinuousSeriesPendingDoc(
        _ doc: inout [String: Any],
        templateStep: [String: Any]? = nil
    ) {
        let template: [String: Any]?
        if let templateStep {
            template = templateStep
        } else if let steps = doc["steps"] as? [[String: Any]], let first = steps.first {
            template = first
        } else if let stepRunning {
            template = stepRunning
        } else {
            template = nil
        }
        guard let template else { return }
        doc[JobStepQueue.continuousModeKey] = true
        doc[JobStepQueue.continuousTemplateKey] = template
    }

    /// Port of ``ImageGenController._append_continuous_pending_step`` (before ``_promote_next_step_to_running``).
    private func appendContinuousPendingStepIfNeeded(_ doc: inout [String: Any]) {
        guard activeBatchContinuousMode() else { return }
        guard JobStepQueue.pendingStepCount(doc) <= 0 else { return }
        guard let template = doc[JobStepQueue.continuousTemplateKey] as? [String: Any] else { return }
        doc = JobStepQueue.appendContinuousStep(to: doc, templateStep: template)
        syncBatchCountersFromSteps()
    }

    /// Port of ``ImageGenController._active_batch_continuous_mode``.
    private func activeBatchContinuousMode() -> Bool {
        guard JobStepQueue.isSeriesContinuousCopies(copiesTotal) else { return false }
        guard let doc = stepPendingDoc else { return false }
        if doc[JobStepQueue.continuousModeKey] as? Bool == true { return true }
        return doc[JobStepQueue.continuousTemplateKey] as? [String: Any] != nil
    }

    /// Port of ``ImageGenController._deactivate_continuous_series_pending_doc``.
    private func deactivateContinuousSeriesPendingDoc() {
        guard var doc = stepPendingDoc else { return }
        doc.removeValue(forKey: JobStepQueue.continuousModeKey)
        doc.removeValue(forKey: JobStepQueue.continuousTemplateKey)
        stepPendingDoc = doc
    }

    private func stepsDoneCount() -> Int {
        max(0, stepPendingDoc?["steps_done"] as? Int ?? 0)
    }

    /// Port of ``ImageGenController._adjust_active_series_remaining_after``.
    @discardableResult
    private func adjustActiveSeriesRemainingAfter(delta: Int) -> Bool {
        guard activeJobID != nil, delta != 0 else { return false }
        let maxAfter = JobStepQueue.seriesContinuousCopies - copiesDone - 1
        let after = activeSeriesRemainingAfter()
        let newAfter = max(0, min(maxAfter, after + delta))
        guard newAfter != after else { return false }
        setActiveSeriesRemainingAfter(after: newAfter)
        return true
    }

    /// Port of ``ImageGenController._set_active_series_remaining_after``.
    private func setActiveSeriesRemainingAfter(after: Int) {
        guard activeJobID != nil else { return }
        let maxAfter = JobStepQueue.seriesContinuousCopies - copiesDone - 1
        let clampedAfter = max(0, min(maxAfter, after))
        guard var doc = stepPendingDoc else { return }
        let current = JobStepQueue.pendingStepCount(doc)
        let delta = clampedAfter - current
        do {
            if delta > 0 {
                let template = pendingValues
                for _ in 0..<delta {
                    let newSteps = try JobStepQueue.materializePendingStepsFromUpdate(
                        pluginID: activePluginID,
                        templateValues: template,
                        count: 1
                    )
                    if let step = newSteps.first {
                        doc = JobStepQueue.appendPendingStep(doc: doc, step: step)
                    }
                }
            } else if delta < 0 {
                let raw = doc["steps"] as? [[String: Any]] ?? []
                let trimmed = raw.prefix(clampedAfter).map { $0 }
                doc = JobStepQueue.replacePendingSteps(doc, steps: trimmed)
            }
            stepPendingDoc = doc
        } catch {
            lastError = error.localizedDescription
            return
        }
        let running = stepRunning != nil ? 1 : 0
        let stepsDone = stepsDoneCount()
        var newTotal = stepsDone + running + clampedAfter
        if JobStepQueue.isSeriesContinuousCopies(newTotal) {
            newTotal = JobStepQueue.seriesContinuousCopies
            if var pendingDoc = stepPendingDoc {
                activateContinuousSeriesPendingDoc(&pendingDoc)
                stepPendingDoc = pendingDoc
            }
        } else {
            deactivateContinuousSeriesPendingDoc()
        }
        copiesTotal = newTotal
        pendingValues["copies"] = newTotal
        syncCopiesDoneDisplay()
        copyBatchActive = newTotal > 1 || stepsDone > 0
        stampActiveRunningStepCopies(newTotal)
        syncPendingValuesFromRunningStep()
        syncBatchCountersFromSteps()
        if let jobID = activeJobID,
           let index = queue.jobs.firstIndex(where: { $0.jobID == jobID }) {
            queue.jobs[index].copiesTotal = copiesTotal
            queue.jobs[index].values["copies"] = copiesTotal
            if let steps = stepPendingDoc?["steps"] as? [[String: Any]] {
                queue.jobs[index].steps = steps
            }
        }
        persistStepState()
        persistQueue()
        let pluginID = activePluginID
        let function = activeFunction
        let values = pendingValues
        let total = copiesTotal
        Task {
            await syncActiveJobQueueRow(
                pluginID: pluginID,
                function: function,
                values: values,
                copiesTotal: total
            )
            await refreshActiveJobStatusView()
        }
        bumpQueueRevision()
    }

    /// Port of ``ImageGenController._sync_batch_counters_from_steps``.
    private func syncBatchCountersFromSteps() {
        guard activeJobID != nil else { return }
        let pending = JobStepQueue.pendingStepCount(stepPendingDoc)
        let running = stepRunning != nil ? 1 : 0
        if activeBatchContinuousMode() {
            let fromValues = intFromAny(pendingValues["copies"]) ?? JobStepQueue.seriesContinuousCopies
            copiesTotal = JobStepQueue.isSeriesContinuousCopies(fromValues)
                ? JobStepQueue.seriesContinuousCopies
                : max(1, fromValues)
            pendingValues["copies"] = copiesTotal
            copyBatchActive = true
            syncCopiesDoneDisplay()
            return
        }
        if JobStepQueue.isSeriesContinuousCopies(copiesTotal) {
            deactivateContinuousSeriesPendingDoc()
        }
        let stepsDone = stepsDoneCount()
        let total = max(1, stepsDone + pending + running)
        copiesTotal = total
        pendingValues["copies"] = total
        copyBatchActive = copiesTotal > 1 || stepsDone > 0
    }

    /// Port of ``ImageGenController._sync_pending_values_from_running_step``.
    private func syncPendingValuesFromRunningStep() {
        guard var step = stepRunning else { return }
        var values = JobStepQueue.mergeStepIntoValues(step)
        values["copies"] = copiesTotal
        var inner = JobStepQueue.stepValues(step)
        inner["copies"] = copiesTotal
        step["values"] = inner
        stepRunning = step
        pendingValues = values
    }

    private func stampActiveRunningStepCopies(_ copies: Int) {
        guard var step = stepRunning else { return }
        var values = JobStepQueue.stepValues(step)
        values["copies"] = copies
        step["values"] = values
        stepRunning = step
    }

    private func trimPendingSteps(count: Int) {
        guard var doc = stepPendingDoc, count > 0 else { return }
        var steps = doc["steps"] as? [[String: Any]] ?? []
        if count >= steps.count {
            steps = []
        } else {
            steps = Array(steps.dropLast(count))
        }
        doc["steps"] = steps
        stepPendingDoc = doc
    }

    /// Port of ``ImageGenController._leave_active_continuous_series``.
    @discardableResult
    private func leaveActiveContinuousSeries(targetTotal: Int) -> Bool {
        guard activeJobID != nil else { return false }
        guard JobStepQueue.isSeriesContinuousCopies(copiesTotal) else { return false }
        let target = max(1, min(JobStepQueue.seriesContinuousCopies - 1, targetTotal))
        if var doc = stepPendingDoc {
            doc.removeValue(forKey: JobStepQueue.continuousModeKey)
            doc.removeValue(forKey: JobStepQueue.continuousTemplateKey)
            stepPendingDoc = doc
        }
        var templateValues = pendingValues
        templateValues["copies"] = target
        let running = stepRunning != nil ? 1 : 0
        copiesDone = 0
        if var doc = stepPendingDoc {
            doc["steps_done"] = 0
            stepPendingDoc = doc
        }
        let pendingNeeded = max(0, target - running)
        do {
            try rewriteActivePendingSteps(templateValues: templateValues, count: pendingNeeded)
        } catch {
            lastError = error.localizedDescription
            return false
        }
        copiesTotal = target
        copiesDone = 0
        pendingValues["copies"] = target
        copyBatchActive = target > 1 || running > 0
        stampActiveRunningStepCopies(target)
        syncPendingValuesFromRunningStep()
        syncBatchCountersFromSteps()
        if let jobID = activeJobID,
           let index = queue.jobs.firstIndex(where: { $0.jobID == jobID }) {
            queue.jobs[index].copiesTotal = target
            queue.jobs[index].values["copies"] = target
            if let steps = stepPendingDoc?["steps"] as? [[String: Any]] {
                queue.jobs[index].steps = steps
            }
        }
        syncCopiesDoneDisplay()
        persistStepState()
        persistQueue()
        let pluginID = activePluginID
        let function = activeFunction
        let values = pendingValues
        Task {
            await syncActiveJobQueueRow(
                pluginID: pluginID,
                function: function,
                values: values,
                copiesTotal: target
            )
            await refreshActiveJobStatusView()
        }
        bumpQueueRevision()
        return true
    }

    /// Port of ``ImageGenController._rewrite_active_pending_steps``.
    private func rewriteActivePendingSteps(templateValues: [String: Any], count: Int) throws {
        let steps = try JobStepQueue.materializePendingStepsFromUpdate(
            pluginID: activePluginID,
            templateValues: templateValues,
            count: count
        )
        var doc = stepPendingDoc
        if doc == nil, let jobID = activeJobID {
            doc = JobStepQueue.buildPendingJobDoc(
                jobID: jobID,
                pluginID: activePluginID,
                function: activeFunction,
                steps: [],
                fullPrompt: FluxPromptJob.effectiveJobPromptForTooltip(templateValues),
                thumbnailPaths: activeThumbnailPaths,
                stepsDone: copiesDone,
                jobNumber: resolvedActiveJobNumber(),
                held: activeJobHeld()
            )
        }
        guard var doc else { return }
        doc["steps"] = steps
        doc["steps_done"] = copiesDone
        var display = doc["display"] as? [String: Any] ?? [:]
        display["full_prompt"] = FluxPromptJob.effectiveJobPromptForTooltip(templateValues)
        let thumbs = JobCardThumbnailPaths.paths(
            pluginID: activePluginID,
            values: templateValues,
            tempRoot: jobCardTempRoot
        )
        if !thumbs.isEmpty {
            display["thumbnail_paths"] = thumbs
            let cardPaths = cardThumbnailPaths(thumbs)
            activeThumbnailPaths = cardPaths
            activeJobCardThumbnailPathsCache = cardPaths
        }
        doc["display"] = display
        stepPendingDoc = doc
        if JobStepQueue.isSeriesContinuousCopies(templateValues["copies"] as? Int ?? 0) {
            activateContinuousSeriesPendingDoc(&doc)
            stepPendingDoc = doc
        }
        syncChainStateToPendingDoc()
    }

    private func clearPendingSteps() {
        guard var doc = stepPendingDoc else { return }
        doc["steps"] = []
        stepPendingDoc = doc
    }

    private func buildActiveQueuedJob() -> ImageGenQueuedJob? {
        guard let activeJobID else { return nil }
        return ImageGenQueuedJob(
            jobID: activeJobID,
            pluginID: activePluginID,
            function: activeFunction,
            values: pendingValues,
            copiesTotal: copiesTotal,
            statusHTML: taskStatusHTML,
            fullPrompt: effectiveDisplayFullPrompt(),
            thumbnailPaths: activeThumbnailPaths,
            steps: stepPendingDoc?["steps"] as? [[String: Any]] ?? [],
            jobNumber: resolvedActiveJobNumber(),
            held: activeJobHeld()
        )
    }

    private func schedulePersistQueue() {
        if queuePersistSuppressed { return }
        queue.activeDisplayIndex = activeDisplayIndex
        queuePersistCoalescer.schedule(file: queue, config: config)
    }

    private func flushPersistQueueNow() {
        if queuePersistSuppressed { return }
        queue.activeDisplayIndex = activeDisplayIndex
        queuePersistCoalescer.flushNow(file: queue, config: config)
    }

    private func persistQueue() {
        schedulePersistQueue()
    }

    private func persistStepState() {
        if queuePersistSuppressed { return }
        queuePersistCoalescer.cancelPending()
        let docs = JobStepQueue.activeJobStepDocsForPersist(
            jobID: activeJobID ?? "",
            pluginID: activePluginID,
            function: activeFunction,
            runningStep: stepRunning,
            pendingDoc: stepPendingDoc,
            outputPath: activeOutputPath ?? "",
            fullPrompt: effectiveDisplayFullPrompt(),
            thumbnailPaths: activeThumbnailPaths,
            jobNumber: resolvedActiveJobNumber(),
            held: activeJobHeld()
        )
        JobStepPersistence.persistStepJobFiles(
            running: docs.running,
            pending: docs.pending,
            queue: queueWithActiveDisplayIndex(),
            config: config
        )
    }

    private func bumpQueueRevision() {
        if dialogBuildPauseCount == 0 {
            queueRevision += 1
        }
        notifyQueueUIChange(.structure)
    }

    private func noteQueueStructureChanged() {
        cachedQueueSnapshotCount = queue.jobs.count
    }

    /// Sidebar card paint is gated until status views exist; live strip ticks must retry pane sync until then.
    private func queuePaneNeedsStatusDetailCatchUp() -> Bool {
        if activeJobID != nil {
            if activeStatusView == nil || activeStatusView?.isEmpty == true {
                return true
            }
        }
        for job in queue.jobs where job.statusView == nil || job.statusView?.isEmpty == true {
            return true
        }
        return false
    }

    private func notifyQueueUIChange(_ kind: QueueUIChangeKind) {
        lastQueueUIChangeKind = kind
        switch kind {
        case .liveProgress:
            // Strip sinks run in ``publishActiveStrip`` before this is called.
            if queuePaneNeedsStatusDetailCatchUp() {
                lastQueueUIChangeKind = .statusDetails
                onQueueChanged?(.statusDetails)
            }
            return
        case .statusDetails, .structure:
            if kind == .structure {
                lastStripPublishKey = stripPublishKey()
            }
            onQueueChanged?(kind)
        }
    }

    /// Progress ticks redraw the bars in place. Show, hide, or a row-structure change
    /// refreshes the jobs pane so its height can follow the strip.
    private func publishActiveStrip(preferLiveFields: Bool) {
        let key = stripPublishKey()
        if preferLiveFields, key == lastStripPublishKey {
            let strip = activeStripView
            for sink in stripLiveSinks.values {
                sink(strip)
            }
            notifyQueueUIChange(.liveProgress)
            return
        }
        lastStripPublishKey = key
        notifyQueueUIChange(.structure)
    }

    private func stripPublishKey() -> String {
        let visible = paneShowsGenerationProgress()
        return "\(visible)|\(activeStripView.structureKey())"
    }

    /// Port of ``ImageGenController.task_status_display_needs_refresh``.
    private func stripDisplayNeedsRefresh() -> Bool {
        guard cooldownSecondsRemaining > 0 else { return true }
        return cooldownSecondsRemaining != lastCooldownUISecond
    }

    private func markStripDisplayRefreshed() {
        if cooldownSecondsRemaining > 0 {
            lastCooldownUISecond = cooldownSecondsRemaining
        } else {
            lastCooldownUISecond = nil
        }
    }

    private func rebuildActiveStripViewLocally(includeQueueJobsRow: Bool = false) {
        guard paneShowsGenerationProgress() else {
            activeStripView = ActiveJobStripStatusView()
            return
        }
        let timing = currentTimingForDisplay()
        let elapsed = timing.elapsed ?? wallClockElapsedSeconds(inCooldown: cooldownSecondsRemaining > 0) ?? 0
        var strip = ActiveJobStripBuilder.build(
            elapsedSeconds: elapsed,
            estimateSeconds: timing.estimate,
            step: liveStep,
            stepTotal: liveStepTotal,
            stepsLabel: jobAIStageActive ? "AI:" : "Steps:",
            cooldownRemaining: cooldownSecondsRemaining,
            completedSeries: copiesDone,
            totalSeries: copiesTotal > 1 ? copiesTotal : nil,
            totalQueueJobs: includeQueueJobsRow ? cachedQueueSnapshotCount : nil
        )
        strip.progressTooltipText = activeStripProgressTooltipText()
        activeStripView = strip
    }

    private func activeStripProgressTooltipText() -> String {
        let pluginID = copyCycleExifPluginID.isEmpty ? activePluginID : copyCycleExifPluginID
        let plugin = ImageGenPluginCatalog.plugin(pluginID: pluginID)
        let values = copyCycleValues.isEmpty ? pendingValues : copyCycleExifValues
        return JobGenerationTooltipText.make(
            plugin: plugin,
            values: values,
            fullPrompt: resolvedActiveWorkerPrompt(values: values),
            loraLabel: lastResolvedLoraStatusLabel
        )
    }

    func jobCardHoverTooltip(for row: QueueRowSnapshot, displayedPrompt: String?) -> String {
        let plugin = ImageGenPluginCatalog.plugin(pluginID: row.pluginID)
        let values = jobCardHoverValues(for: row)
        let fullPrompt = jobCardHoverFullPrompt(for: row)
        let loraLabel = row.isActive
            ? lastResolvedLoraStatusLabel
            : JobGenerationTooltipText.resolvedLoraStatusCombined(from: row.statusView)
        let loraCatalogLC = LoRACatalogStore(paths: config.profilePaths).load()
        return JobGenerationTooltipText.make(
            plugin: plugin,
            values: values,
            fullPrompt: fullPrompt,
            displayedPrompt: displayedPrompt,
            loraLabel: loraLabel,
            loraCatalogLC: loraCatalogLC
        )
    }

    private func jobCardHoverValues(for row: QueueRowSnapshot) -> [String: Any] {
        if row.isActive {
            return copyCycleValues.isEmpty ? pendingValues : copyCycleExifValues
        }
        return queuedJob(byID: row.jobID)?.values ?? [:]
    }

    private func resolvedActiveWorkerPrompt(values: [String: Any]) -> String {
        JobCardHoverFullPrompt.activeWorkerPrompt(
            workerPrompt: copyCycleWorkerPrompt,
            refinedPrompt: launchRefinedPrompt,
            valuesPrompt: FluxPromptJobValues.effectiveJobPromptForTooltip(values),
            displayFullPrompt: effectiveDisplayFullPrompt()
        )
    }

    /// Settings → job card hover tooltip full prompt (resolved on hover).
    func jobCardHoverFullPrompt(for row: QueueRowSnapshot) -> String {
        switch JobCardHoverPromptMode.from(config: config) {
        case .original:
            return JobCardHoverFullPrompt.original(
                rowFullPrompt: row.fullPrompt,
                jobValues: queuedJob(byID: row.jobID)?.values
            )
        case .modified:
            if row.isActive {
                let values = copyCycleValues.isEmpty ? pendingValues : copyCycleExifValues
                return resolvedActiveWorkerPrompt(values: values)
            }
            guard let job = queuedJob(byID: row.jobID) else {
                return row.fullPrompt
            }
            let base = FluxPromptJobValues.effectiveJobPromptForTooltip(job.values)
            guard !base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
            let modified = ImageGenMfluxPayloadBuilder.applyImageAIExitForRun(
                prompt: ImageGenPromptSentenceCase.normalized(base),
                config: config
            )
            return AIPromptExitService.restoreLoremPlaceholdersForDialog(modified)
        }
    }

    func refreshJobCardTooltipPreference() {
        bumpQueueRevision()
    }

    /// Rebuild queued and active job-card prompts from the current trigger placement.
    func refreshJobCardsForTriggerPlacement() {
        var changed = false
        let jobIDs = queue.jobs.map(\.jobID)
        for jobID in jobIDs {
            guard let index = queue.jobs.firstIndex(where: { $0.jobID == jobID }) else { continue }
            let before = queue.jobs[index].statusView?.fingerprint() ?? ""
            refreshQueuedJobStatusSynchronously(at: index, bumpRevision: false)
            guard let afterIndex = queue.jobs.firstIndex(where: { $0.jobID == jobID }) else { continue }
            if (queue.jobs[afterIndex].statusView?.fingerprint() ?? "") != before {
                changed = true
            }
        }
        let beforeActive = activeStatusView?.fingerprint() ?? ""
        refreshActiveJobStatusViewSynchronously()
        if (activeStatusView?.fingerprint() ?? "") != beforeActive {
            changed = true
        }
        if changed {
            bumpQueueRevision()
        }
    }

    private func wireBridgeCallbacks() {
        modelTasks.onPreparedRunPayload = { [weak self] payload in
            guard let self, let seed = self.intFromAny(payload["resolved_seed"]) else { return }
            self.noteCopyCycleUsedSeed(seed)
        }
        modelTasks.onJobProcessingStarted = { [weak self] kind in
            guard let self else { return }
            if kind == "generate" {
                self.progressMessage = "Generating…"
                self.taskStatusHTML = self.progressMessage
                Task { await self.beginGenerationProgressTracking(values: self.copyCycleExifValues) }
                self.rebuildActiveStripViewLocally()
                self.publishActiveStrip(preferLiveFields: false)
                self.onQueueChanged?(.structure)
            }
        }
        modelTasks.onProgress = { [weak self] message in
            guard let self else { return }
            if (message["phase"] as? String) == "loading_model" {
                self.progressMessage = "Loading model…"
                self.taskStatusHTML = self.progressMessage
            }
            if let step = self.intFromAny(message["step"]) {
                self.updateLiveStepProgress(step: step, stepTotal: message["step_total"])
            } else if let total = self.intFromAny(message["step_total"])
                        ?? self.intFromAny(message["total_steps"]) {
                self.liveStepTotal = total
            }
            if let seed = self.intFromAny(message["seed"]) {
                self.noteCopyCycleUsedSeed(seed)
            }
            if let path = self.progressMessagePath(from: message),
               self.showProgressiveImages {
                self.progressivePreviewPath = path
                let step = self.intFromAny(message["step"]) ?? -1
                let stepTotal = self.intFromAny(message["step_total"]) ?? self.liveStepTotal
                if step != 0 {
                    let isFinal = step > 0 && stepTotal > 0 && step >= stepTotal
                    if !isFinal {
                        // SD15/SDXL overwrite the same output PNG each step; stamp EXIF as soon as the
                        // preview lands (Python ``_refresh_progressive_image``), not only on debounced browse flush.
                        Task { await self.writeProgressivePreviewExifIfNeeded(at: path) }
                    }
                    let forceEnterBrowse = isFinal || !self.progressiveBrowseOpened
                    self.onProgressivePreview?(path, forceEnterBrowse, step, stepTotal)
                }
            }
            _ = self.snapshotLiveTiming(inCooldown: self.cooldownSecondsRemaining > 0)
            self.rebuildActiveStripViewLocally()
            self.publishActiveStrip(preferLiveFields: true)
        }
        modelTasks.onGenerateFinished = { [weak self] success, outputPath, error in
            self?.handleGenerateFinished(success: success, outputPath: outputPath, error: error)
            self?.scheduleUnloadImageModelForQueueHold()
        }
    }

    private func unloadModelsWhenQueueHeldEnabled() -> Bool {
        config.bool(forKey: "imagegen_unload_models_when_queue_held", default: false)
    }

    private func scheduleUnloadImageModelForQueueHold() {
        guard holdJobQueue, unloadModelsWhenQueueHeldEnabled() else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000)
            self?.maybeUnloadImageModelForQueueHold()
        }
    }

    private func maybeUnloadImageModelForQueueHold() {
        guard holdJobQueue, unloadModelsWhenQueueHeldEnabled() else { return }
        if jobAIStageActive || modelTasks.isBusy || fluxPromptTasks.isBusy || foregroundTasks.isBusy || cooldownSecondsRemaining > 0 {
            return
        }
        _ = modelTasks.unloadImageModel()
    }

    private func mutateImagegen(_ mutate: (inout [String: Any]) -> Void) {
        var imagegen = config.rawSettings()["imagegen"] as? [String: Any] ?? [:]
        mutate(&imagegen)
        config.updateSetting("imagegen", value: imagegen)
    }

    private func resetLiveQueueProgress() {
        liveStep = 0
        liveStepTotal = 0
        liveEstimateSeconds = nil
        generationStepTiming.reset()
        generationTimingKey = nil
        historicalAvgTotalSeconds = nil
        stepProgressCompletedAt = nil
    }

    private func resetActiveJobProgressTracking() {
        resetLiveQueueProgress()
        stepProgressStartTime = nil
        frozenElapsedSeconds = nil
        jobAICharsReceived = 0
        jobAILastProgressBucket = -1
    }

    private func startJobAIProgressTracking() {
        resetActiveJobProgressTracking()
        stepProgressStartTime = Date()
        liveStep = 0
        liveStepTotal = AIRefineProgress.progressTotal
    }

    private func handleFluxPromptChunkForJobAI(_ chunk: String) {
        guard jobAIStageActive else { return }
        jobAICharsReceived += chunk.count
        let rawStep = AIRefineProgress.stepFromChars(charsReceived: jobAICharsReceived)
        let bucket = AIRefineProgress.bucket(step: rawStep)
        guard bucket > jobAILastProgressBucket else { return }
        jobAILastProgressBucket = bucket
        if liveStepTotal > 0 {
            liveStep = AIRefineProgress.displayStep(step: rawStep)
        }
        _ = snapshotLiveTiming(inCooldown: cooldownSecondsRemaining > 0)
        refreshJobAIStageStatusView()
    }

    /// Port of ``ImageGenController._refresh_job_ai_stage_status_html``; job card shows AI rows + strip gets ``AI:`` progress.
    private func refreshJobAIStageStatusView(forceStripStructurePublish: Bool = false) {
        guard jobAIStageActive, activeJobID != nil else { return }
        let timing = currentTimingForDisplay()
        let step: Int? = liveStepTotal > 0 ? liveStep : nil
        let stepTotal: Int? = liveStepTotal > 0 ? liveStepTotal : nil
        let built = buildQueueStatusView(
            pluginID: activePluginID,
            function: activeFunction,
            values: pendingValues,
            copiesTotal: copiesTotal,
            running: isProcessing,
            aiStageActive: true,
            step: step,
            stepTotal: stepTotal,
            elapsedSeconds: timing.elapsed,
            estimateSeconds: timing.estimate
        )
        activeStatusView = built.statusView
        applyActiveJobCardThumbnailPaths(builtPaths: built.thumbnailPaths)
        rebuildActiveStripViewLocally()
        let preferLive = !forceStripStructurePublish
        publishActiveStrip(preferLiveFields: preferLive)
        if !preferLive, dialogBuildPauseCount == 0 {
            queueRevision += 1
        }
        if preferLive {
            notifyQueueUIChange(.statusDetails)
        }
    }

    private func beginGenerationProgressTracking(values: [String: Any]) async {
        // Port of ``ImageGenController._on_job_processing_started`` (generate): drop AI-refine
        // progress (100 pseudo-steps) before reading inference steps from copy-cycle values.
        resetLiveQueueProgress()
        let now = Date()
        stepProgressStartTime = now
        generationStartTime = now
        liveEstimateSeconds = nil
        generationStepTiming.reset()
        stepProgressCompletedAt = nil
        liveStepTotal = intFromAny(values["steps"]) ?? 0
        guard !activePluginID.isEmpty else { return }
        let timing = GenerationTimingKeyBuilder.build(
            pluginID: activePluginID,
            values: values,
            dataDirectory: config.dataDirectory
        )
        generationTimingKey = timing.key
        historicalAvgTotalSeconds = timing.averageSeconds
        _ = snapshotLiveTiming(inCooldown: cooldownSecondsRemaining > 0)
        rebuildActiveStripViewLocally()
        publishActiveStrip(preferLiveFields: true)
    }

    private func updateLiveStepProgress(step: Int, stepTotal: Any?) {
        guard !jobAIStageActive else { return }
        let total = intFromAny(stepTotal) ?? liveStepTotal
        let previousStep = liveStep
        if step > previousStep {
            generationStepTiming.recordStepAdvance(from: previousStep, to: step)
        }
        liveStep = step
        liveStepTotal = total
        if step >= total, total > 0, stepProgressCompletedAt == nil {
            stepProgressCompletedAt = Date()
        }
        if step > 0 {
            progressMessage = "Step \(step)"
            taskStatusHTML = progressMessage
        } else if total > 0 {
            progressMessage = "Loading model…"
            taskStatusHTML = progressMessage
        }
    }

    private func liveGenerationElapsedSeconds() -> Double? {
        guard let start = stepProgressStartTime else { return nil }
        if let completed = stepProgressCompletedAt {
            return completed.timeIntervalSince(start)
        }
        return Date().timeIntervalSince(start)
    }

    private func wallClockElapsedSeconds(inCooldown: Bool) -> Double? {
        guard let start = stepProgressStartTime ?? generationStartTime else { return nil }
        if inCooldown, let frozen = frozenElapsedSeconds {
            return frozen
        }
        return Date().timeIntervalSince(start)
    }

    @discardableResult
    private func snapshotLiveTiming(inCooldown: Bool = false) -> (elapsed: Double?, estimate: Double?) {
        if inCooldown {
            if let frozen = frozenElapsedSeconds {
                liveEstimateSeconds = nil
                return (frozen, nil)
            }
            return (nil, nil)
        }
        guard let elapsed = liveGenerationElapsedSeconds() else {
            return (nil, nil)
        }
        var estimate: Double?
        if liveStepTotal > 0, !jobAIStageActive {
            estimate = JobGenerationTimeEstimate.remainingSeconds(
                elapsed: elapsed,
                completedStep: liveStep,
                totalSteps: liveStepTotal,
                historicalAvgTotalSeconds: historicalAvgTotalSeconds,
                firstStepDuration: generationStepTiming.firstStepDuration,
                interStepDurations: generationStepTiming.interStepDurations,
                partialStepElapsed: liveStep >= 2 ? generationStepTiming.partialStepElapsed() : nil
            )
        }
        liveEstimateSeconds = estimate
        return (elapsed, estimate)
    }

    private func elapsedSeconds() -> Double? {
        let inCooldown = cooldownSecondsRemaining > 0
        let (elapsed, _) = snapshotLiveTiming(inCooldown: inCooldown)
        if let elapsed { return elapsed }
        return wallClockElapsedSeconds(inCooldown: inCooldown)
    }

    private func currentTimingForDisplay() -> (elapsed: Double?, estimate: Double?) {
        let inCooldown = cooldownSecondsRemaining > 0
        let snapshot = snapshotLiveTiming(inCooldown: inCooldown)
        if snapshot.elapsed != nil {
            return snapshot
        }
        let elapsed = wallClockElapsedSeconds(inCooldown: inCooldown)
        return (elapsed, inCooldown ? nil : liveEstimateSeconds)
    }

    private func recordGenerationTimingRun(values: [String: Any], elapsedSeconds: Double) async {
        guard elapsedSeconds > 0 else { return }
        let timingKey = GenerationTimingKeyBuilder.build(
            pluginID: activePluginID,
            values: values,
            dataDirectory: config.dataDirectory
        ).key ?? generationTimingKey
        if let key = timingKey {
            GenerationTimingStats.recordRun(
                key: key,
                elapsedSeconds: elapsedSeconds,
                dataDirectory: config.dataDirectory
            )
        } else if let key = generationTimingKey {
            GenerationTimingStats.recordRun(
                key: key,
                elapsedSeconds: elapsedSeconds,
                dataDirectory: config.dataDirectory
            )
        }
    }

    private func enterCopyCooldownAfterSuccess() {
        let finalElapsed = liveGenerationElapsedSeconds()
            ?? stepProgressStartTime.map { Date().timeIntervalSince($0) }
        frozenElapsedSeconds = finalElapsed
        stepProgressStartTime = nil
        resetLiveQueueProgress()
    }

    /// Port of ``ImageGenController._active_job_card_thumbnail_paths``.
    private func activeJobCardThumbnailPaths() -> [String] {
        let cached = cardThumbnailPaths(activeJobCardThumbnailPathsCache)
        if !cached.isEmpty { return cached }
        if activeJobID != nil, let plugin = ImageGenPluginCatalog.plugin(pluginID: activePluginID) {
            let paths = cardThumbnailPaths(
                JobCardThumbnailPaths.paths(
                    pluginID: plugin.pluginID,
                    values: valuesForActiveJobCardPaths(),
                    tempRoot: jobCardTempRoot
                )
            )
            if !paths.isEmpty { return paths }
        }
        return cardThumbnailPaths(activeThumbnailPaths)
    }

    /// Step/worker values may drop ``_canonical_source_image_paths`` while the queued job still has it.
    private func valuesForActiveJobCardPaths() -> [String: Any] {
        var values = pendingValues
        let pendingCanonical = values["_canonical_source_image_paths"] as? [String]
        if pendingCanonical?.isEmpty != false,
           let jobID = activeJobID,
           let job = queue.jobs.first(where: { $0.jobID == jobID }),
           let stored = job.values["_canonical_source_image_paths"] as? [String],
           !stored.isEmpty {
            values["_canonical_source_image_paths"] = stored
        }
        return values
    }

    private func applyActiveJobCardThumbnailPaths(builtPaths: [String]) {
        let fresh = cardThumbnailPaths(builtPaths)
        if !fresh.isEmpty {
            activeThumbnailPaths = fresh
            activeJobCardThumbnailPathsCache = fresh
            return
        }
        if activeJobID != nil, let plugin = ImageGenPluginCatalog.plugin(pluginID: activePluginID) {
            let computed = cardThumbnailPaths(
                JobCardThumbnailPaths.paths(
                    pluginID: plugin.pluginID,
                    values: valuesForActiveJobCardPaths(),
                    tempRoot: jobCardTempRoot
                )
            )
            if !computed.isEmpty {
                activeThumbnailPaths = computed
                activeJobCardThumbnailPathsCache = computed
                return
            }
        }
        let preserved = cardThumbnailPaths(activeThumbnailPaths)
        if !preserved.isEmpty {
            activeJobCardThumbnailPathsCache = preserved
        }
    }

    private func cardThumbnailPaths(_ paths: [String]) -> [String] {
        let excluded = generationOutputPathsExcludedFromCard()
        return paths.filter { path in
            let norm = normalizedImagePath(path)
            return !norm.isEmpty
                && FileManager.default.fileExists(atPath: norm)
                && !excluded.contains(norm)
        }
    }

    private func generationOutputPathsExcludedFromCard() -> Set<String> {
        var excluded = Set<String>()
        if let path = progressivePreviewPath, !path.isEmpty {
            excluded.insert(normalizedImagePath(path))
        }
        if let path = activeOutputPath, !path.isEmpty {
            excluded.insert(normalizedImagePath(path))
        }
        if let running = JobStepPersistence.loadActiveRunning(config: config),
           let output = running["output_path"] as? String, !output.isEmpty {
            excluded.insert(normalizedImagePath(output))
        }
        return excluded
    }

    private func normalizedImagePath(_ path: String) -> String {
        (path as NSString).standardizingPath
    }

    /// Same path identity as ``InformationPaneView`` / ``fileData.currentImagePath`` comparisons.
    private func associationPathKey(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return URL(fileURLWithPath: trimmed).standardizedFileURL.path
    }

    /// Values that reflect the in-flight worker (canonical sources), not stale queue-card thumbs.
    private func valuesForActiveGenerationAssociation() -> [String: Any] {
        if !copyCycleValues.isEmpty {
            return copyCycleValues
        }
        return valuesForActiveJobCardPaths()
    }

    private func fluxPromptAIReferenceImagePaths(in values: [String: Any]) -> [String] {
        guard let meta = values[JobStepQueue.fluxPromptAIJobKey] as? [String: Any],
              let raw = meta["image_paths"] as? [String] else { return [] }
        return raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// Port of Python ``_task_reference_paths`` / launch-time ``display_paths`` for the info panel.
    private func resolvedActiveGenerationReferencePaths() -> [String] {
        let paths = resolvedActiveGenerationReferencePathsFromValues(valuesForActiveGenerationAssociation())
        if paths.isEmpty { return [] }
        return cardThumbnailPaths(paths)
    }

    /// Keep card/input associations aligned when the worker resolves canonical originals.
    private func syncActiveGenerationReferencePaths(from values: [String: Any]) {
        let paths = resolvedActiveGenerationReferencePathsFromValues(values)
        guard !paths.isEmpty else { return }
        let cardPaths = paths.map { associationPathKey($0) }.filter { !$0.isEmpty }
        activeThumbnailPaths = cardPaths
        activeJobCardThumbnailPathsCache = cardPaths
    }

    private func resolvedActiveGenerationReferencePathsFromValues(_ values: [String: Any]) -> [String] {
        let aiRefs = fluxPromptAIReferenceImagePaths(in: values)
        let display = ImageGenExifReferences.sourcePathsForGenerationExif(
            values: values,
            extraPaths: aiRefs,
            tempRoot: jobCardTempRoot
        )
        if !display.isEmpty { return display }
        guard !activePluginID.isEmpty else { return [] }
        return JobCardThumbnailPaths.paths(
            pluginID: activePluginID,
            values: values,
            tempRoot: jobCardTempRoot
        )
    }

    private func pathsAssociatedWithActiveGeneration() -> Set<String> {
        var paths = Set<String>()
        if let activeOutputPath, !activeOutputPath.isEmpty {
            paths.insert(associationPathKey(activeOutputPath))
        }
        if let progressivePreviewPath, !progressivePreviewPath.isEmpty {
            paths.insert(associationPathKey(progressivePreviewPath))
        }
        for path in resolvedActiveGenerationReferencePaths() where !path.isEmpty {
            paths.insert(associationPathKey(path))
        }
        return paths
    }

    private func refreshAllQueuedJobStatusViews() async {
        for index in queue.jobs.indices {
            await refreshQueuedJobStatus(at: index)
        }
        await refreshActiveJobStatusView()
        flushPersistQueueNow()
        bumpQueueRevision()
        onQueueStatusDetailsReady?()
    }

    private func queueStatusPreviewOutputPath() -> String {
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("prowser_imagegen")
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return (dir as NSString).appendingPathComponent(".__imagegen_queue_preview__.png")
    }

    /// Port of ``refresh_queued_job_status`` in ``model_task_queue.py``.
    private func refreshQueuedJobStatus(at index: Int) async {
        guard queue.jobs.indices.contains(index) else { return }
        let jobID = queue.jobs[index].jobID
        guard var job = queuedJob(byID: jobID) else { return }

        if job.pluginUnavailable || ImageGenPluginCatalog.plugin(pluginID: job.pluginID) == nil {
            let built = buildQueueStatusView(
                pluginID: job.pluginID,
                function: job.function,
                values: job.values,
                copiesTotal: job.copiesTotal,
                pluginUnavailable: true
            )
            job.statusView = built.statusView
            job.thumbnailPaths = cardThumbnailPaths(built.thumbnailPaths)
            job.fullPrompt = built.fullPrompt
            job.referencesInvalid = built.referencesInvalid
            let fp = QueueJobStatusRefresher.inputsFingerprint(
                pluginID: job.pluginID,
                function: job.function,
                values: job.values,
                copiesTotal: job.copiesTotal,
                pluginUnavailable: true,
                storedFullPrompt: job.fullPrompt,
                loraLabel: nil,
                hasFluxAI: false
            )
            QueueJobStatusRefresher.recordFingerprint(jobID: jobID, fingerprint: fp)
            guard let writeIndex = queue.jobs.firstIndex(where: { $0.jobID == jobID }) else {
                publishQueuedStatusOntoActiveJobIfNeeded(job)
                notifyQueueStatusDetailsRevisionIfNeeded(bumpRevision: true)
                return
            }
            queue.jobs[writeIndex] = job
            applyQueuedJobErrorBanner(at: writeIndex)
            publishQueuedStatusOntoActiveJobIfNeeded(queue.jobs[writeIndex])
            notifyQueueStatusDetailsRevisionIfNeeded(bumpRevision: true)
            return
        }

        let hasFluxAI = job.values[JobStepQueue.fluxPromptAIJobKey] as? [String: Any] != nil
        let applyImageExit = !hasFluxAI
        let copiesForStatus = max(1, job.copiesTotal)
        let preLoraLabel = await resolvedLoraStatusLabel(pluginID: job.pluginID, values: job.values)
        let preFingerprint = QueueJobStatusRefresher.inputsFingerprint(
            pluginID: job.pluginID,
            function: job.function,
            values: job.values,
            copiesTotal: copiesForStatus,
            pluginUnavailable: job.pluginUnavailable,
            storedFullPrompt: job.fullPrompt,
            loraLabel: preLoraLabel,
            hasFluxAI: hasFluxAI
        )
        if QueueJobStatusRefresher.shouldSkipStatusRebuild(
            jobID: jobID,
            fingerprint: preFingerprint,
            statusView: job.statusView
        ) {
            return
        }

        var payload: [String: Any] = [:]
        do {
            payload = try await registry.buildPayload(
                pluginID: job.pluginID,
                values: job.values,
                outputPath: queueStatusPreviewOutputPath(),
                applyImageExit: applyImageExit
            )
        } catch {
            payload = [:]
        }

        if hasFluxAI, !job.fullPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["prompt"] = job.fullPrompt
        }

        if let hf = payload["hf_model_id"] {
            job.values["hf_model_id"] = hf
        }
        if !payload.isEmpty {
            ImageGenLoraWorkerPayloadEnrich.mergeLoraFields(from: payload, into: &job.values)
        }

        let exited = (payload["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !exited.isEmpty, !hasFluxAI {
            job.fullPrompt = AIPromptExitService.restoreLoremPlaceholdersForDialog(exited)
        } else {
            job.fullPrompt = JobStepQueue.resolvedFullPrompt(
                stored: job.fullPrompt,
                values: job.values,
                steps: job.steps,
                statusView: job.statusView
            )
        }

        job.values["copies"] = copiesForStatus
        let loraLabel = await resolvedLoraStatusLabel(pluginID: job.pluginID, values: job.values)
        let built = buildQueueStatusView(
            pluginID: job.pluginID,
            function: job.function,
            values: job.values,
            copiesTotal: copiesForStatus,
            payload: payload.isEmpty ? nil : payload,
            withAI: hasFluxAI || job.values["series_prompt_refinement"] as? Bool == true,
            loraLabel: loraLabel
        )
        job.statusView = built.statusView
        job.thumbnailPaths = cardThumbnailPaths(built.thumbnailPaths)
        job.referencesInvalid = built.referencesInvalid
        let postFingerprint = QueueJobStatusRefresher.inputsFingerprint(
            pluginID: job.pluginID,
            function: job.function,
            values: job.values,
            copiesTotal: copiesForStatus,
            pluginUnavailable: job.pluginUnavailable,
            storedFullPrompt: job.fullPrompt,
            loraLabel: loraLabel,
            hasFluxAI: hasFluxAI
        )
        QueueJobStatusRefresher.recordFingerprint(jobID: jobID, fingerprint: postFingerprint)
        guard let writeIndex = queue.jobs.firstIndex(where: { $0.jobID == jobID }) else {
            publishQueuedStatusOntoActiveJobIfNeeded(job)
            notifyQueueStatusDetailsRevisionIfNeeded(bumpRevision: true)
            return
        }
        queue.jobs[writeIndex] = job
        applyQueuedJobErrorBanner(at: writeIndex)
        publishQueuedStatusOntoActiveJobIfNeeded(queue.jobs[writeIndex])
        notifyQueueStatusDetailsRevisionIfNeeded(bumpRevision: true)
    }

    /// Port of ``_sync_active_job_queue_row`` (active job still has a queue row until the worker pops it).
    private func syncActiveJobQueueRow(
        pluginID: String,
        function: String,
        values: [String: Any],
        copiesTotal: Int
    ) async {
        guard let jobID = activeJobID,
              let index = queue.jobs.firstIndex(where: { $0.jobID == jobID }) else { return }
        queue.jobs[index].pluginID = pluginID
        queue.jobs[index].function = function
        queue.jobs[index].pluginUnavailable = false
        var queueValues = values
        FluxPromptJob.preserveOriginalPromptInAIJobValues(&queueValues)
        queue.jobs[index].values = queueValues
        queue.jobs[index].copiesTotal = copiesTotal
        queue.jobs[index].fullPrompt = JobStepQueue.resolvedFullPrompt(
            stored: queue.jobs[index].fullPrompt,
            values: values,
            steps: queue.jobs[index].steps,
            statusView: queue.jobs[index].statusView
        )
        if let steps = stepPendingDoc?["steps"] as? [[String: Any]] {
            queue.jobs[index].steps = steps
        }
        let thumbs = JobCardThumbnailPaths.paths(
            pluginID: pluginID,
            values: values,
            tempRoot: jobCardTempRoot
        )
        queue.jobs[index].thumbnailPaths = thumbs
        queue.jobs[index].statusView = nil
        queue.jobs[index].referencesInvalid = JobCardThumbnailPaths.referencesInvalid(
            pluginID: pluginID,
            values: values
        )
        await refreshQueuedJobStatus(at: index)
    }

    /// The visible active row reads ``activeStatusView``, not the queued copy.
    private func publishQueuedStatusOntoActiveJobIfNeeded(_ job: ImageGenQueuedJob) {
        guard activeJobID == job.jobID else { return }
        if jobAIStageActive { return }
        activeStatusView = job.statusView
        applyActiveJobCardThumbnailPaths(builtPaths: job.thumbnailPaths)
    }

    private func applyQueuedJobErrorBanner(at index: Int) {
        guard queue.jobs.indices.contains(index) else { return }
        if queue.jobs[index].inError {
            queue.jobs[index].statusView = QueueJobStatusView.queueStatusViewWithErrorBanner(
                queue.jobs[index].statusView,
                errorMessage: queue.jobs[index].errorMessage
            )
        }
    }

    func refreshActiveJobStatusView() async {
        guard activeJobID != nil else { return }
        // Job card keeps pre-refinement rows; progress strip shows AI stage.
        if jobAIStageActive { return }
        let timing = currentTimingForDisplay()
        let loraLabel = await resolvedLoraStatusLabel(pluginID: activePluginID, values: pendingValues)
        lastResolvedLoraStatusLabel = loraLabel
        let withAITitle = pendingValues[JobStepQueue.fluxPromptAIJobKey] is [String: Any]
            || pendingValues["series_prompt_refinement"] as? Bool == true
        let built = buildQueueStatusView(
            pluginID: activePluginID,
            function: activeFunction,
            values: pendingValues,
            copiesTotal: copiesTotal,
            running: isProcessing,
            omitLiveStepsRow: true,
            withAI: withAITitle,
            step: liveStepTotal > 0 ? liveStep : nil,
            stepTotal: liveStepTotal > 0 ? liveStepTotal : nil,
            elapsedSeconds: timing.elapsed,
            estimateSeconds: timing.estimate,
            loraLabel: loraLabel
        )
        activeStatusView = built.statusView
        applyActiveJobCardThumbnailPaths(builtPaths: built.thumbnailPaths)
        if isProcessing || cooldownSecondsRemaining > 0 {
            activeStripView.progressTooltipText = activeStripProgressTooltipText()
            publishActiveStrip(preferLiveFields: true)
        }
    }

    private func buildQueueStatusView(
        pluginID: String,
        function: String,
        values: [String: Any],
        copiesTotal: Int,
        payload: [String: Any]? = nil,
        pluginUnavailable: Bool = false,
        running: Bool = false,
        omitLiveStepsRow: Bool = false,
        withAI: Bool = false,
        aiStageActive: Bool = false,
        step: Int? = nil,
        stepTotal: Int? = nil,
        elapsedSeconds: Double? = nil,
        estimateSeconds: Double? = nil,
        loraLabel: String? = nil
    ) -> QueueJobStatusBuildResult {
        QueueJobStatusBuilder.build(
            pluginID: pluginID,
            function: function,
            values: values,
            copiesTotal: copiesTotal,
            payload: payload,
            pluginUnavailable: pluginUnavailable,
            running: running,
            omitLiveStepsRow: omitLiveStepsRow,
            withAI: withAI,
            aiStageActive: aiStageActive,
            step: step,
            stepTotal: stepTotal,
            elapsedSeconds: elapsedSeconds,
            estimateSeconds: estimateSeconds,
            loraLabel: loraLabel,
            settings: config.rawSettings(),
            tempRoot: config.temporaryFilesDirectory.path
        )
    }

    private var jobCardTempRoot: String {
        config.temporaryFilesDirectory.path
    }

    private func resolvedLoraStatusLabel(pluginID: String, values: [String: Any]) async -> String? {
        guard let plugin = ImageGenPluginCatalog.plugin(pluginID: pluginID),
              plugin.loraHostID != nil else { return nil }
        if let bridge = loraBridge, bridge.isAvailable {
            if let text = try? await bridge.exifLabelFromValues(pluginID: pluginID, values: values),
               !text.isEmpty {
                return text
            }
        }
        return localLoraStatusLabel(plugin: plugin, values: values)
    }

    private func resolvedLoraExifLabel(pluginID: String, values: [String: Any]) async -> String? {
        await resolvedLoraStatusLabel(pluginID: pluginID, values: values)
    }

    /// Python ``_copy_cycle_exif_values`` / ``_copy_cycle_exif_plugin`` (per-copy worker prompt for EXIF only).
    private var copyCycleExifValues: [String: Any] {
        var base = copyCycleValues.isEmpty ? pendingValues : copyCycleValues
        let worker = copyCycleWorkerPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !worker.isEmpty {
            base["prompt"] = worker
        }
        return base
    }

    private var copyCycleExifPluginID: String {
        copyCyclePluginID.isEmpty ? activePluginID : copyCyclePluginID
    }

    private func clearCopyCycleExifSnapshot() {
        copyCycleValues = [:]
        copyCyclePluginID = ""
        copyCycleWorkerPrompt = ""
    }

    /// Actual seed for this run (``ImageGenMfluxPrep`` / stepwise filenames) for progressive EXIF.
    private func noteCopyCycleUsedSeed(_ seed: Int) {
        copyCycleValues["seed"] = seed
        copyCycleValues["resolved_seed"] = seed
        copyCycleValues["random_seed"] = false
    }

    private func progressiveExifSupplementalWorkerResult() -> [String: Any] {
        var out = modelTasks.lastGenerateResult
        if let seed = intFromAny(copyCycleValues["resolved_seed"]) ?? intFromAny(copyCycleValues["seed"]) {
            out["seed"] = seed
        }
        return out
    }

    /// Python ``_cleanup_infill_batch_assets``.
    private func cleanupInfillBatchAssets() {
        guard let plugin = ImageGenPluginCatalog.plugin(pluginID: activePluginID),
              plugin.pipelineID == "mflux_fill_infill" else { return }
        InfillExportService.removePersistedBatch(values: pendingValues)
    }

    private func removeAspectPadTemps() {
        guard !aspectPadTempPaths.isEmpty else { return }
        ImageGenEditAspectPad.removeEditAspectPadTemps(aspectPadTempPaths)
        aspectPadTempPaths = []
    }

    private func exifFallbackSourcePaths(from values: [String: Any]) -> [String] {
        if let canonical = values["_canonical_source_image_paths"] as? [String], !canonical.isEmpty {
            return canonical.filter { FileManager.default.isReadableFile(atPath: $0) }
        }
        if let sources = values["source_image_paths"] as? [String], !sources.isEmpty {
            return sources.filter { FileManager.default.isReadableFile(atPath: $0) }
        }
        return activeThumbnailPaths.filter { FileManager.default.isReadableFile(atPath: $0) }
    }

    private func removePartialOutput(at outputPath: String) {
        guard !outputPath.isEmpty else { return }
        ProwserTempFiles.cleanupCancelledGenerationOutputArtifacts(outputPath: outputPath)
    }

    private func repairCancelledOutputExifReferences(outputPath: String) async {
        guard !outputPath.isEmpty,
              FileManager.default.fileExists(atPath: outputPath),
              !copyCycleExifPluginID.isEmpty else { return }
        let values = copyCycleExifValues
        let fallback = exifFallbackSourcePaths(from: values)
        _ = try? await ImageGenGenerationExifService.repairCancelledOutputExifReferences(
            pluginID: copyCycleExifPluginID,
            outputPath: outputPath,
            values: values,
            fallbackSourcePaths: fallback,
            tempRoot: config.temporaryFilesDirectory.path
        )
    }

    /// Port of Python progressive preview EXIF before browse refresh.
    func writeProgressivePreviewExifIfNeeded(
        at path: String,
        completedStep: Int? = nil,
        totalSteps: Int? = nil
    ) async {
        guard showProgressiveImages,
              !path.isEmpty,
              !copyCycleExifPluginID.isEmpty else { return }
        var ready = false
        for _ in 0..<40 {
            if progressivePreviewRasterIsComplete(path) {
                ready = true
                break
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        guard ready else { return }
        // Match Python ``_refresh_progressive_image``: use live step counters at write time.
        let step = liveStep > 0 ? liveStep : (completedStep ?? 0)
        let total = liveStepTotal > 0 ? liveStepTotal : (totalSteps ?? 0)
        guard step > 0, total > 0, step < total else { return }
        let values = copyCycleExifValues
        let elapsed = liveGenerationElapsedSeconds()
        let fallback = exifFallbackSourcePaths(from: values)
        let loraLabel = await resolvedLoraExifLabel(pluginID: copyCycleExifPluginID, values: values)
        do {
            _ = try await ImageGenGenerationExifService.makeReadableUserCommentBeforeBrowse(
                pluginID: copyCycleExifPluginID,
                outputPath: path,
                values: values,
                elapsedSeconds: elapsed,
                completedStep: step,
                totalSteps: total,
                fallbackSourcePaths: fallback,
                tempRoot: config.temporaryFilesDirectory.path,
                lora: loraLabel,
                supplementalWorkerResult: progressiveExifSupplementalWorkerResult()
            )
        } catch {
            print("DEBUG writeProgressivePreviewExifIfNeeded: failed for \(path): \(error)")
        }
    }

    /// Port of Python ``_progressive_image_readable`` (skip truncated/incomplete raster files).
    private func progressivePreviewRasterIsComplete(_ path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        let rasterExts = ["png", "webp", "jpg", "jpeg", "tif", "tiff"]
        guard rasterExts.contains(ext) else { return true }
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else {
            return false
        }
        return CGImageSourceGetStatus(source) == .statusComplete
    }

    private func writeGenerationExif(
        outputPath: String,
        pluginID: String,
        values: [String: Any],
        workerResult: [String: Any],
        elapsedSeconds: Double?,
        fallbackSourcePaths: [String]
    ) async {
        guard FileManager.default.fileExists(atPath: outputPath) else { return }
        do {
            try await writeGenerationExifFallback(
                outputPath: outputPath,
                pluginID: pluginID,
                values: values,
                workerResult: workerResult,
                elapsedSeconds: elapsedSeconds,
                fallbackSourcePaths: fallbackSourcePaths
            )
        } catch {
            print("DEBUG writeGenerationExif: failed for \(outputPath): \(error)")
        }
    }

    private func writeGenerationExifFallback(
        outputPath: String,
        pluginID: String,
        values: [String: Any],
        workerResult: [String: Any],
        elapsedSeconds: Double?,
        fallbackSourcePaths: [String] = []
    ) async throws {
        var comment: String
        if !pluginID.isEmpty {
            let loraLabel = await resolvedLoraExifLabel(pluginID: pluginID, values: values)
            let formatted = ImageGenGenerationExifService.formatGenerationExifComment(
                pluginID: pluginID,
                values: values,
                workerResult: workerResult,
                elapsedSeconds: elapsedSeconds,
                lora: loraLabel
            )
            comment = formatted.isEmpty ? (values["prompt"] as? String ?? "") : formatted
        } else if let prompt = values["prompt"] as? String {
            comment = prompt
        } else {
            comment = ""
        }
        let tempRoot = config.temporaryFilesDirectory.path
        comment = ImageGenGenerationExifService.injectReferences(
            baseComment: comment,
            pluginID: pluginID,
            values: values,
            outputPath: outputPath,
            fallbackSourcePaths: fallbackSourcePaths,
            tempRoot: tempRoot
        )
        try await ExifService.writeUserComment(path: outputPath, text: comment)
    }

    fileprivate func startLiveStatusTimer() {
        liveStatusTask?.cancel()
        liveStatusTask = nil
        liveStatusTimer?.invalidate()
        liveStatusTimerTarget.controller = self
        let timer = Timer(
            timeInterval: 0.5,
            target: liveStatusTimerTarget,
            selector: #selector(LiveStripStatusTimerTarget.tick(_:)),
            userInfo: nil,
            repeats: true
        )
        RunLoop.main.add(timer, forMode: .common)
        liveStatusTimer = timer
    }

    fileprivate func stopLiveStatusTimer() {
        liveStatusTask?.cancel()
        liveStatusTask = nil
        liveStatusTimer?.invalidate()
        liveStatusTimer = nil
        liveStatusTimerTarget.controller = nil
    }

    // MARK: - Quit / shutdown

    func isJobAIStageActive() -> Bool {
        jobAIStageActive
    }

    func isRunning() -> Bool {
        if generationWorkerActive() {
            return true
        }
        if copyBatchActive, !copyBatchCancelled {
            return true
        }
        return isProcessing
    }

    /// Port of Python ``pane_shows_generation_progress`` (active-job strip visibility).
    func paneShowsGenerationProgress() -> Bool {
        isRunning()
    }

    /// Port of Python ``ImageGenController._quit_interrupts_active_worker`` (model + foreground workers only).
    func quitInterruptsActiveWorker() -> Bool {
        modelTasks.isBusy || fluxPromptTasks.isBusy || foregroundTasks.isBusy
    }

    /// Python ``ActiveJobStripWidget.refresh(force=True)`` before the quit ``QMessageBox`` runs.
    func prepareQuitConfirmationStrip() {
        if paneShowsGenerationProgress() {
            rebuildActiveStripViewLocally()
        } else {
            activeStripView = ActiveJobStripStatusView()
        }
        publishActiveStrip(preferLiveFields: true)
    }

    /// Quit confirmation accessory: live steps/elapsed while the worker runs; clear when quit no longer blocks.
    func refreshQuitConfirmationStripLive() {
        if quitInterruptsActiveWorker() {
            refreshActiveStripDisplay()
        } else {
            activeStripView = ActiveJobStripStatusView()
            publishActiveStrip(preferLiveFields: true)
        }
    }

    func resetTerminateQuitConfirmation() {
        terminateQuitConfirmed = false
    }

    func hasPendingWork() -> Bool {
        !queue.jobs.isEmpty || isRunning() || activeJobID != nil
    }

    /// Gen Prompt skips the pending-work dialog and runs foreground refinement when the queue cannot advance.
    func fluxPromptRefineShouldBypassPendingWorkDialog() -> Bool {
        if holdJobQueue { return true }
        let rows = queueSnapshot()
        return !rows.isEmpty && rows.allSatisfy(\.held)
    }

    /// Return true when terminate may proceed without showing a dialog.
    func quitGateAllowsImmediateTerminate() -> Bool {
        if terminateQuitConfirmed {
            return true
        }
        if quitAfterCurrentWorker {
            if quitInterruptsActiveWorker() {
                return false
            }
            if deferredQuitWaitAllJobs, !deferredQuitPipelineIdle() {
                return false
            }
            return true
        }
        return !quitInterruptsActiveWorker()
    }

    func prepareForShutdown() {
        terminateQuitConfirmed = true
        quitAfterCurrentWorker = false
        deferredQuitWaitAllJobs = false
        dismissDeferredQuitDialog()
        suppressTaskFailureUI = true
        queueAdvanceSuppressed = true
        persistJobQueueForExit()
        abortActiveGenerationForShutdown()
        if foregroundTasks.isBusy {
            foregroundTasks.cancel()
        }
    }

    func cleanup() {
        dismissDeferredQuitDialog()
        quitAfterCurrentWorker = false
        deferredQuitWaitAllJobs = false
        startupQueueHold = false
        startupQueueReleaseToken += 1
        queueAdvanceSuppressed = true
        suppressTaskFailureUI = true
        persistJobQueueForExit()
        copyBatchCancelled = true
        cooldownTask?.cancel()
        cooldownDisplayTask?.cancel()
        deferTryStartQueuedJobTask?.cancel()
        deferTryStartQueuedJobTask = nil
        cooldownSecondsRemaining = 0
        queue.jobs.removeAll()
        QueueJobStatusRefresher.clearAllFingerprints()
        activeJobID = nil
        clearActiveGenerationState()
        noteQueueStructureChanged()
        bumpQueueRevision()
    }

    func deferredQuitStatusMessage() -> String {
        if deferredQuitWaitAllJobs {
            return "Prowser will shut down after all queued jobs finish."
        }
        if copyBatchActive {
            return "Prowser will shut down after the current copy completes.\nExisting jobs will be requeued on the next startup."
        }
        return "Prowser will shut down after the current task completes."
    }

    func deferredQuitToggleButtonLabel() -> String {
        deferredQuitWaitAllJobs ? "Quit after current copy" : "Wait for all"
    }

    func deferredQuitShowWaitForAllOption() -> Bool {
        deferredQuitHasMoreWorkAfterCurrent() && !deferredQuitWorkIncludesContinuous()
    }

    func toggleDeferredQuitMode() {
        if deferredQuitWaitAllJobs {
            setDeferredQuitAfterCurrentCopy()
        } else {
            setDeferredQuitWaitAllJobs()
        }
    }

    func cancelDeferredQuit() {
        quitAfterCurrentWorker = false
        deferredQuitWaitAllJobs = false
        queueAdvanceSuppressed = false
        dismissDeferredQuitDialog()
    }

    func beginQuitAfterCurrentWorker() {
        quitAfterCurrentWorker = true
        deferredQuitWaitAllJobs = false
        queueAdvanceSuppressed = true
        persistJobQueueForExit()
        presentDeferredQuitDialogIfNeeded()
        tryCompleteDeferredQuitAfterCurrentCopy()
    }

    private func setDeferredQuitWaitAllJobs() {
        deferredQuitWaitAllJobs = true
        queueAdvanceSuppressed = false
        exitQueuePersisted = false
        setQueuePersistSuppressed(false)
        if holdJobQueue {
            setHoldJobQueue(false)
        }
        refreshDeferredQuitDialog()
        resumeDeferredQuitQueueAdvance()
    }

    private func setDeferredQuitAfterCurrentCopy() {
        deferredQuitWaitAllJobs = false
        queueAdvanceSuppressed = true
        persistJobQueueForExit()
        refreshDeferredQuitDialog()
        tryCompleteDeferredQuitAfterCurrentCopy()
    }

    private weak var deferredQuitAppState: AppState?

    func setDeferredQuitAppState(_ appState: AppState) {
        deferredQuitAppState = appState
    }

    private func tryCompleteDeferredQuitAfterCurrentCopy() {
        guard quitAfterCurrentWorker else { return }
        if deferredQuitWaitAllJobs { return }
        if jobAIStageActive || modelTasks.isBusy || fluxPromptTasks.isBusy || foregroundTasks.isBusy || cooldownSecondsRemaining > 0 {
            presentDeferredQuitDialogIfNeeded()
            return
        }
        if copyBatchActive {
            finishCopyBatch(cancelled: false)
        }
        maybeQuitAfterCurrentWorker()
    }

    private var windowForDeferredQuit = false

    private func maybeQuitAfterCurrentWorker() {
        guard quitAfterCurrentWorker else { return }
        if jobAIStageActive { return }
        if modelTasks.isBusy || fluxPromptTasks.isBusy || foregroundTasks.isBusy {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 100_000_000)
                maybeQuitAfterCurrentWorker()
            }
            return
        }
        if deferredQuitWaitAllJobs, !deferredQuitPipelineIdle() {
            return
        }
        quitAfterCurrentWorker = false
        deferredQuitWaitAllJobs = false
        dismissDeferredQuitDialog()
        onDeferredQuitComplete?()
    }

    private func deferredQuitPipelineIdle() -> Bool {
        if jobAIStageActive { return false }
        if modelTasks.isBusy || fluxPromptTasks.isBusy || foregroundTasks.isBusy { return false }
        if cooldownSecondsRemaining > 0 { return false }
        if isRunning() { return false }
        if let activeJobID, !activeJobID.isEmpty, !activeJobHeld() {
            return false
        }
        if jobIDNextInLine() != nil, !holdJobQueue {
            return false
        }
        return true
    }

    private func deferredQuitHasMoreWorkAfterCurrent() -> Bool {
        if !queue.jobs.isEmpty { return true }
        return pendingBatchCopies() > 1
    }

    /// Python ``ImageGenController._refresh_deferred_quit_dialog``.
    private func refreshDeferredQuitDialog() {
        if !deferredQuitShowWaitForAllOption(), deferredQuitWaitAllJobs {
            deferredQuitWaitAllJobs = false
            queueAdvanceSuppressed = true
        }
        guard windowForDeferredQuit else { return }
        deferredQuitDialog.refresh(imageGen: self)
    }

    private func presentDeferredQuitDialogIfNeeded() {
        guard quitAfterCurrentWorker else { return }
        guard let appState = deferredQuitAppState else { return }
        let workerActive = jobAIStageActive || modelTasks.isBusy || fluxPromptTasks.isBusy
            || foregroundTasks.isBusy || cooldownSecondsRemaining > 0
        let hasDeferredWork = copyBatchActive || deferredQuitHasMoreWorkAfterCurrent()
        guard workerActive || hasDeferredWork || deferredQuitWaitAllJobs else { return }
        if !windowForDeferredQuit {
            deferredQuitDialog.show(imageGen: self, appState: appState)
            windowForDeferredQuit = true
        } else {
            refreshDeferredQuitDialog()
        }
    }

    private func deferredQuitWorkIncludesContinuous() -> Bool {
        if JobStepQueue.pendingDocIsContinuous(stepPendingDoc, runningStep: stepRunning) {
            return true
        }
        if copyBatchActive, JobStepQueue.isSeriesContinuousCopies(copiesTotal) {
            return true
        }
        return queue.jobs.contains { JobStepQueue.isSeriesContinuousCopies($0.copiesTotal) }
    }

    /// Python ``ImageGenController._pending_batch_copies``.
    private func pendingBatchCopies() -> Int {
        guard copyBatchActive, activeJobID != nil else { return 0 }
        if JobStepQueue.isSeriesContinuousCopies(copiesTotal) { return 1 }
        return JobStepQueue.pendingStepCount(stepPendingDoc)
    }

    @discardableResult
    private func finishCurrentUnitAndMaybeQuit() -> Bool {
        guard quitAfterCurrentWorker, !deferredQuitWaitAllJobs else { return false }
        syncChainStateToPendingDoc()
        let remaining = JobStepQueue.pendingStepCount(stepPendingDoc)
        if remaining > 0 {
            JobStepPersistence.saveActivePending(stepPendingDoc, config: config)
            JobStepPersistence.saveActiveRunning(nil, config: config)
        } else {
            JobStepPersistence.saveActivePending(nil, config: config)
            JobStepPersistence.saveActiveRunning(nil, config: config)
        }
        finishCopyBatch(cancelled: false)
        maybeQuitAfterCurrentWorker()
        return true
    }

    private func dismissDeferredQuitDialog() {
        windowForDeferredQuit = false
        deferredQuitDialog.dismiss()
        deferredQuitAppState = nil
    }

    private func prependRunningStepToPending() {
        guard let running = stepRunning else { return }
        var doc = stepPendingDoc
        if doc == nil, let activeJobID {
            doc = JobStepQueue.buildPendingJobDoc(
                jobID: activeJobID,
                pluginID: activePluginID,
                function: activeFunction,
                steps: [],
                fullPrompt: effectiveDisplayFullPrompt(),
                thumbnailPaths: activeThumbnailPaths,
                stepsDone: copiesDone
            )
        }
        guard var doc else { return }
        syncChainStateToPendingDoc()
        doc = stepPendingDoc ?? doc
        stepPendingDoc = JobStepQueue.prependPendingStep(doc: doc, step: running)
        stepRunning = nil
        if !queuePersistSuppressed {
            JobStepPersistence.saveActiveRunning(nil, config: config)
        }
    }

    private func persistJobQueueForExit() {
        if exitQueuePersisted { return }
        // Keep an interrupted copy in the running document. Startup restores that exact
        // step and launches it again, including when it is the job's final copy.
        syncChainStateToPendingDoc()
        let docs = JobStepQueue.activeJobStepDocsForPersist(
            jobID: activeJobID ?? "",
            pluginID: activePluginID,
            function: activeFunction,
            runningStep: stepRunning,
            pendingDoc: stepPendingDoc,
            outputPath: activeOutputPath ?? "",
            fullPrompt: effectiveDisplayFullPrompt(),
            thumbnailPaths: activeThumbnailPaths,
            jobNumber: resolvedActiveJobNumber(),
            held: activeJobHeld()
        )
        JobStepPersistence.persistStepJobFiles(
            running: docs.running,
            pending: docs.pending,
            queue: queueWithActiveDisplayIndex(),
            config: config
        )
        exitQueuePersisted = true
        setQueuePersistSuppressed(true)
    }

    private func setQueuePersistSuppressed(_ suppressed: Bool) {
        guard suppressed != queuePersistSuppressed else { return }
        queuePersistSuppressed = suppressed
        if suppressed {
            queuePersistCoalescer.cancelPending()
            queuePersistCoalescer.incrementSuppress()
        } else {
            queuePersistCoalescer.decrementSuppress()
        }
    }

    private func queueWithActiveDisplayIndex() -> ImageGenQueueFile {
        var file = queue
        file.activeDisplayIndex = activeDisplayIndex
        return file
    }

    private func effectiveDisplayFullPrompt(stored: String = "") -> String {
        let steps = stepPendingDoc?["steps"] as? [[String: Any]] ?? []
        return JobStepQueue.resolvedFullPrompt(
            stored: stored,
            values: pendingValues,
            steps: steps,
            statusView: activeStatusView
        )
    }

    private func syncChainStateToPendingDoc() {
        guard stepPendingDoc != nil else { return }
        let prior = lastCompletedValues.isEmpty ? nil : lastCompletedValues
        stepPendingDoc = JobStepQueue.syncChainStateToPendingDoc(
            stepPendingDoc,
            outputPath: lastCompletedOutputPath,
            prompt: lastCompletedPrompt,
            priorValues: prior
        )
    }

    /// Port of ``ImageGenController._complete_running_step_after_copy``.
    private func syncNextCopyChainFromCompletedCycle(
        completedCopyValues: [String: Any],
        outputPath: String
    ) {
        let trimmedPath = outputPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPath.isEmpty, FileManager.default.isReadableFile(atPath: trimmedPath) {
            lastCompletedOutputPath = trimmedPath
        }
        let prompt = (completedCopyValues["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !prompt.isEmpty {
            lastCompletedPrompt = prompt
        }
        lastCompletedValues = completedCopyValues
        clearCopyCycleExifSnapshot()
    }

    private func resetStepChainState() {
        lastCompletedOutputPath = ""
        lastCompletedPrompt = ""
        lastCompletedValues = [:]
        launchRefinedPrompt = ""
    }

    private func completeRunningStepAfterCopy(outputPath: String = "") {
        let trimmedPath = outputPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let completedSuccessfulCopy = !trimmedPath.isEmpty && !copyCycleValues.isEmpty
        if completedSuccessfulCopy {
            lastCompletedValues = copyCycleExifValues
            lastCompletedPrompt = (copyCycleExifValues["prompt"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let step = stepRunning {
            let completed = JobStepQueue.mergeStepIntoValues(step)
            lastCompletedValues = completed
            lastCompletedPrompt = (completed["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !trimmedPath.isEmpty, FileManager.default.isReadableFile(atPath: trimmedPath) {
            lastCompletedOutputPath = trimmedPath
        }
        stepRunning = nil
        JobStepPersistence.saveActiveRunning(nil, config: config)
        if var doc = stepPendingDoc {
            let done = (doc["steps_done"] as? Int) ?? 0
            doc["steps_done"] = done + 1
            stepPendingDoc = doc
        }
        syncCopiesDoneDisplay()
        syncChainStateToPendingDoc()
        persistStepState()
    }

    /// Port of ``ImageGenController._sync_copies_done_display``.
    private func syncCopiesDoneDisplay() {
        if activeBatchContinuousMode() {
            copiesDone = 0
        } else if let doc = stepPendingDoc {
            copiesDone = max(0, doc["steps_done"] as? Int ?? 0)
        }
    }

    private func intFromAny(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    /// Non-empty preview path from worker progress (file may not be visible yet; AppState retries on flush).
    private func progressMessagePath(from message: [String: Any]) -> String? {
        let keys = ["path", "preview_path", "progressive_output_path"]
        for key in keys {
            guard let raw = message[key] as? String else { continue }
            let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { continue }
            return path
        }
        return nil
    }

    private func abortActiveGenerationForShutdown() {
        if !isRunning(), !isProcessing {
            clearActiveGenerationState()
            return
        }
        copyBatchCancelled = true
        if stepRunning != nil {
            prependRunningStepToPending()
        }
        cooldownTask?.cancel()
        cooldownDisplayTask?.cancel()
        cooldownSecondsRemaining = 0
        if jobAIStageActive {
            fluxPromptTasks.cancel()
            clearJobAIStageFluxCallbacks()
            fluxPromptTasks.onFluxPromptReady = nil
            fluxPromptTasks.onJobFinished = nil
            jobAIStageActive = false
        }
        modelTasks.shutdown()
        clearActiveGenerationState()
    }

    private func clearActiveGenerationState() {
        activeJobID = nil
        activeJobNumber = nil
        isProcessing = false
        progressMessage = ""
        taskStatusHTML = ""
        stopLiveStatusTimer()
        activeStatusView = nil
        activeStripView = ActiveJobStripStatusView()
        resetActiveJobProgressTracking()
        generationStartTime = nil
        skipSeriesCopyInFlight = false
        progressivePreviewPath = nil
        activeOutputPath = nil
        activeThumbnailPaths = []
        activeJobCardThumbnailPathsCache = []
        stepRunning = nil
        stepPendingDoc = nil
        if jobAIStageActive {
            clearJobAIStageFluxCallbacks()
        }
        jobAIStageActive = false
        copyBatchActive = false
        copiesTotal = 0
        copiesDone = 0
        if !queuePersistSuppressed {
            JobStepPersistence.saveActiveRunning(nil, config: config)
            JobStepPersistence.saveActivePending(nil, config: config)
        }
        syncBackgroundIdleSuspendForGeneration()
    }

    private func restorePersistedJobQueue() {
        queue = JobStepPersistence.loadQueue(config: config)
        var knownNumbers = queue.jobs.compactMap(\.jobNumber)
        if let activeJobNumber {
            knownNumbers.append(activeJobNumber)
        }
        ImageGenJobNumber.reconcile(knownNumbers: knownNumbers, config: config)
        activeDisplayIndex = queue.activeDisplayIndex
        let hasActive = restoreActiveJobFromStepFiles()
        for index in queue.jobs.indices {
            refreshQueuedJobStatusSynchronously(at: index, bumpRevision: false)
        }
        refreshActiveJobStatusViewSynchronously()
        if (!queue.jobs.isEmpty || hasActive), !holdJobQueue {
            startupQueueHold = true
        }
        noteQueueStructureChanged()
        bumpQueueRevision()
        scheduleLmStudioAvailabilityProbeIfNeeded()
    }

    @discardableResult
    private func restoreActiveJobFromStepFiles() -> Bool {
        let runningDoc = JobStepPersistence.loadActiveRunning(config: config)
        let pendingDoc = JobStepPersistence.loadActivePending(config: config)
        guard runningDoc != nil || pendingDoc != nil else { return false }
        let source = runningDoc ?? pendingDoc
        guard let source else { return false }
        let pluginID = source["plugin_id"] as? String ?? ""
        let function = source["function"] as? String ?? ""
        let jobID = source["job_id"] as? String ?? ""
        guard !pluginID.isEmpty, !function.isEmpty, !jobID.isEmpty else { return false }

        var restoredJobNumber = ImageGenJobNumber.parse(from: pendingDoc ?? [:])
        if restoredJobNumber == nil, let runningDoc {
            restoredJobNumber = ImageGenJobNumber.parse(from: runningDoc)
        }
        if restoredJobNumber == nil {
            restoredJobNumber = queue.jobs.first(where: { $0.jobID == jobID })?.jobNumber
        }
        activeJobNumber = restoredJobNumber

        activeJobID = jobID
        activeDisplayIndex = max(0, min(activeDisplayIndex, queue.jobs.count))
        activePluginID = pluginID
        activeFunction = function
        stepPendingDoc = pendingDoc
        copiesDone = 0
        if let pendingDoc {
            if let display = pendingDoc["display"] as? [String: Any],
               let thumbs = display["thumbnail_paths"] as? [String] {
                activeThumbnailPaths = thumbs.filter { FileManager.default.fileExists(atPath: $0) }
            }
            syncCopiesDoneDisplay()
        }
        if activeThumbnailPaths.isEmpty,
           let steps = pendingDoc?["steps"] as? [[String: Any]],
           let first = steps.first {
            pendingValues = JobStepQueue.mergeStepIntoValues(first)
        }
        if let runningDoc, let step = runningDoc["step"] as? [String: Any] {
            stepRunning = step
            pendingValues = JobStepQueue.mergeStepIntoValues(step)
        } else if let pendingDoc,
                  let steps = pendingDoc["steps"] as? [[String: Any]],
                  let first = steps.first {
            var values = JobStepQueue.mergeStepIntoValues(first)
            let pendingCount = steps.count
            values["copies"] = max(1, copiesDone + pendingCount)
            pendingValues = values
        }
        let pendingCount = JobStepQueue.pendingStepCount(stepPendingDoc)
        let runningCount = stepRunning != nil ? 1 : 0
        if JobStepQueue.pendingDocIsContinuous(stepPendingDoc, runningStep: stepRunning) {
            copiesTotal = JobStepQueue.seriesContinuousCopies
            pendingValues["copies"] = JobStepQueue.seriesContinuousCopies
            copyBatchActive = true
        } else {
            let copies = pendingValues["copies"] as? Int ?? Int("\(pendingValues["copies"] ?? "")") ?? 0
            if JobStepQueue.isSeriesContinuousCopies(copies) {
                copiesTotal = JobStepQueue.seriesContinuousCopies
                pendingValues["copies"] = JobStepQueue.seriesContinuousCopies
            } else {
                copiesTotal = max(1, copiesDone + pendingCount + runningCount)
            }
            copyBatchActive = copiesTotal > 1 || copiesDone > 0
        }
        copyBatchCancelled = false
        let chain = JobStepQueue.restoreChainStateFromPendingDoc(stepPendingDoc)
        lastCompletedOutputPath = chain.outputPath
        lastCompletedPrompt = chain.prompt
        lastCompletedValues = chain.values
        return true
    }

    private func releaseStartupQueueHold() {
        guard startupQueueHold else { return }
        startupQueueHold = false
        guard !holdJobQueue else { return }
        if activeJobID != nil, !generationWorkerActive() {
            resumeRestoredActiveJobIfIdle()
            return
        }
        deferTryStartNextQueuedJob()
    }

    private func resumeRestoredActiveJobIfIdle() {
        guard !holdJobQueue, !startupQueueHold else { return }
        guard activeJobID != nil, !generationWorkerActive() else {
            deferTryStartNextQueuedJob()
            return
        }
        if let step = stepRunning {
            let displayPrompt = (stepPendingDoc?["display"] as? [String: Any])?["full_prompt"] as? String ?? ""
            let statusViewPrompt = JobStepQueue.promptFromStatusView(activeStatusView)
            let values = JobStepQueue.generationValues(
                from: step,
                jobValues: pendingValues,
                displayFullPrompt: displayPrompt,
                statusViewPrompt: statusViewPrompt
            )
            pendingValues = values
            isProcessing = true
            syncBackgroundIdleSuspendForGeneration()
            generationStartTime = Date()
            startLiveStatusTimer()
            rebuildActiveStripViewLocally()
            bumpQueueRevision()
            if JobStepQueue.stepNeedsAI(step) {
                Task { await runJobAIStage(values: values) }
            } else {
                Task { await launchGeneration(values: values) }
            }
            return
        }
        Task { await promoteAndRunNextStep() }
    }

    private func resumeAfterHoldReleased() {
        if queueAdvanceSuppressed { return }
        // Running jobs are not in ``queue.jobs``; do not demote on hold release (Python ``_resume_after_hold_released``).
        if let activeJobID, !activeJobID.isEmpty {
            Task { @MainActor in
                resumeActiveJobAfterHold()
            }
            return
        }
        if !generationWorkerActive() {
            Task { await startNextQueuedJobIfIdle() }
        } else {
            deferTryStartNextQueuedJob(delayMs: gpuCleanupPollMs)
        }
    }

    private func resumeDeferredQuitQueueAdvance() {
        guard quitAfterCurrentWorker, deferredQuitWaitAllJobs else { return }
        if holdJobQueue { return }
        if copyBatchActive, !copyBatchCancelled, pendingBatchCopies() > 0, !modelTasks.isBusy, cooldownSecondsRemaining == 0 {
            Task { await promoteAndRunNextStep() }
            return
        }
        if !isRunning() {
            processNextIfIdle()
        }
    }

    func refreshActiveStripDisplay(includeQueueJobsRow: Bool = false, force: Bool = false) {
        guard isEnabled, paneShowsGenerationProgress() else {
            activeStripView = ActiveJobStripStatusView()
            lastCooldownUISecond = nil
            publishActiveStrip(preferLiveFields: true)
            return
        }
        if !force, !stripDisplayNeedsRefresh() {
            return
        }
        if jobAIStageActive {
            _ = snapshotLiveTiming(inCooldown: cooldownSecondsRemaining > 0)
        }
        rebuildActiveStripViewLocally(includeQueueJobsRow: includeQueueJobsRow)
        markStripDisplayRefreshed()
        publishActiveStrip(preferLiveFields: true)
    }

    func refreshActiveStripView(includeQueueJobsRow: Bool = false, force: Bool = false) async {
        refreshActiveStripDisplay(includeQueueJobsRow: includeQueueJobsRow, force: force)
    }

    private func ensureHeldJobsVisibleInQueuePanel() {
        if !config.bool(forKey: "jobs_show_held_jobs", default: true) {
            config.updateSetting("jobs_show_held_jobs", value: true)
        }
        ensureHeldJobsVisibleInPanel?()
    }
}

/// Fires on ``RunLoop.Mode.common`` so elapsed/cooldown ticks continue during modal styled dialogs.
@MainActor
private final class LiveStripStatusTimerTarget: NSObject {
    weak var controller: ImageGenController?

    @objc nonisolated func tick(_ timer: Timer) {
        MainActor.assumeIsolated {
            guard let controller else {
                timer.invalidate()
                return
            }
            // Keep idle-extract suspend aligned with worker cleanup / cooldown while the strip timer runs.
            controller.syncBackgroundIdleSuspendForGeneration()
            guard controller.paneShowsGenerationProgress() else {
                controller.stopLiveStatusTimer()
                return
            }
            controller.refreshActiveStripDisplay()
        }
    }
}

enum ImageGenError: LocalizedError {
    case emptyPrompt
    case unavailable
    case pipelineFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptyPrompt: return "Prompt is required."
        case .unavailable: return "Image generation is not available."
        case .pipelineFailed(let message): return message
        }
    }
}
