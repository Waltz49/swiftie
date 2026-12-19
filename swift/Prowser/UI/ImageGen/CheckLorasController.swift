import AppKit
import SwiftUI

@MainActor
enum CheckLorasController {
    fileprivate static func confirmCancelTestLoras(parentWindow: NSWindow) -> Bool {
        StyledMessageDialog.showConfirmRequiringMouseClick(
            title: "Cancel Test LoRAs?",
            message:
                "Test LoRAs will stop. Completed probes are kept; work in progress is discarded.",
            confirmTitle: "Continue cancellation",
            cancelTitle: "Keep Running",
            parentWindow: parentWindow
        )
    }

    static func present(
        from appState: AppState,
        launchSelection: CheckLorasLaunchSelection? = nil
    ) {
        if appState.workers.modelTasks.isBusy {
            StyledMessageDialog.showWarning(
                title: "Test LoRAs",
                message: "Wait for the current generation job to finish."
            )
            return
        }
        appState.checkLorasFlow.pendingLaunchSelection = launchSelection
        Task { await begin(from: appState) }
    }

    static func showPreviousReport(from appState: AppState) {
        guard let saved = CheckLorasPreviousReport.load(profilePaths: appState.config.profilePaths) else {
            StyledMessageDialog.showInformation(
                title: "Test LoRAs",
                message: "No saved Test LoRAs results yet. Run Test LoRAs first."
            )
            return
        }
        appState.checkLorasFlow.results = CheckLorasFlowState.ResultsPresentation(
            body: saved.body,
            cancelledBanner: saved.cancelledBanner
        )
        appState.syncAuxiliaryDialogs()
    }

    private static func begin(from appState: AppState) async {
        let bridge = appState.workers.lora
        guard bridge.pythonOpsAvailable else {
            StyledMessageDialog.showWarning(
                title: "Test LoRAs",
                message: "Image generation Python environment is not ready."
            )
            return
        }
        let prescanPanel = CancellableProgressPanelController(
            title: "Test LoRAs",
            labelText: "Scanning LoRA files…",
            maximum: 1,
            indeterminate: true,
            showsTimeRemainingEstimate: false,
            throttleProgressUpdates: false
        )
        prescanPanel.show()
        do {
            let prescan = try await bridge.checkLorasPrescan()
            prescanPanel.close()
            if prescan.installedModels.isEmpty {
                StyledMessageDialog.showWarning(
                    title: "Test LoRAs",
                    message:
                        "No installed base models were found to probe LoRAs against.\n\n"
                        + "Install at least one image-generation base model, then run Test LoRAs again."
                )
                return
            }
            var prescanForDialog = prescan
            if let launch = appState.checkLorasFlow.takeLaunchSelection() {
                let merged = prescan.savedOptions.applyingLaunchSelection(
                    launch,
                    choices: prescan.choices,
                    installedModelKeys: prescan.installedModels.map(\.modelKey)
                )
                prescanForDialog = CheckLorasPrescanResult(
                    choices: prescan.choices,
                    installedModels: prescan.installedModels,
                    savedOptions: merged
                )
            }
            appState.checkLorasFlow.optionsPrescan = prescanForDialog
            appState.presentCheckLorasOptionsDialog()
        } catch {
            prescanPanel.close()
            StyledMessageDialog.showWarning(
                title: "Test LoRAs",
                message: error.localizedDescription
            )
        }
    }

    static func executeRun(
        appState: AppState,
        prescan: CheckLorasPrescanResult,
        options: CheckLorasOptions
    ) async {
        let bridge = appState.workers.lora
        do {
            let preparing = CancellableProgressPanelController(
                title: "Test LoRAs — Preparing",
                labelText: "Building probe plan…",
                maximum: 1,
                indeterminate: true,
                showsTimeRemainingEstimate: false,
                throttleProgressUpdates: false
            )
            preparing.confirmBeforeCancel = {
                CheckLorasController.confirmCancelTestLoras(parentWindow: preparing.windowForNestedDialogs)
            }
            preparing.onCancel = {
                Task { try? await bridge.checkLorasCancel() }
            }
            preparing.show()

            let prepareResult = try await bridge.checkLorasPrepare(options: options)
            preparing.close()

            if prepareResult.cancelled || preparing.cancelRequested {
                StyledMessageDialog.showInformation(
                    title: "Test LoRAs — Cancelled",
                    message: "Test LoRAs was cancelled.\n\nNo probes were completed."
                )
                return
            }

            if !prepareResult.success {
                StyledMessageDialog.showWarning(
                    title: "Test LoRAs",
                    message: prepareResult.message ?? "Could not prepare Test LoRAs."
                )
                return
            }

            if prepareResult.nothingToProbe {
                StyledMessageDialog.showInformation(
                    title: "Test LoRAs",
                    message: prepareResult.message
                        ?? "Nothing to probe with the current options."
                )
                return
            }

            let baseProbePrompt = CheckLorasOptions.normalizedProbePrompt(
                options.probePrompt.isEmpty
                    ? appState.config.checkLorasOptionsFromSettings().probePrompt
                    : options.probePrompt
            )
            let progress = CancellableProgressPanelController(
                title: "Test LoRAs",
                labelText: "Starting…",
                maximum: 100,
                showsTimeRemainingEstimate: false,
                throttleProgressUpdates: false,
                accessoryButtonTitle: "Work directory",
                promptAccessoryText: baseProbePrompt
            )
            progress.confirmBeforeCancel = {
                CheckLorasController.confirmCancelTestLoras(parentWindow: progress.windowForNestedDialogs)
            }
            progress.onCancel = {
                Task { try? await bridge.checkLorasCancel() }
            }
            progress.onAccessory = {
                appState.openProfileTemporaryWorkDirectoryInThumbnailView()
            }
            progress.setAccessoryButtonEnabled(
                CheckLorasWorkDirectory.containsWorkImages(config: appState.config)
            )
            progress.show()

            var didShowProbeCnnEnvironmentWarning = false
            func maybeShowProbeCnnEnvironmentWarning(from stats: [String: Any]) {
                guard !didShowProbeCnnEnvironmentWarning else { return }
                let warning = (stats["probe_cnn_user_warning"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !warning.isEmpty else { return }
                didShowProbeCnnEnvironmentWarning = true
                StyledMessageDialog.showWarning(
                    title: "Test LoRAs — probe compare",
                    message: warning
                )
            }

            let runStart = Date()
            let gpuPhaseClock = GpuPhaseClock()
            let progressSnapshot = CheckLorasProgressSnapshot()

            func applyProgressUI(message: [String: Any]) {
                let stats = message["stats"] as? [String: Any] ?? [:]
                maybeShowProbeCnnEnvironmentWarning(from: stats)
                let phase = message["phase"] as? String ?? ""
                if phase == "probe" {
                    let effectivePrompt = (stats["probe_prompt"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !effectivePrompt.isEmpty {
                        progress.setPromptAccessoryText(effectivePrompt)
                    }
                }
                let gpuDone = (stats["gpu_probes_done"] as? NSNumber)?.intValue
                    ?? (stats["gpu_probes_done"] as? Int)
                    ?? 0
                gpuPhaseClock.noteGPURenderIfNeeded(gpuDone: gpuDone)
                let elapsed = Date().timeIntervalSince(runStart)
                let gpuElapsed = gpuPhaseClock.gpuPhaseElapsed()
                let eta = CheckLorasProgressFormatter.estimatedGPURemaining(
                    stats: stats,
                    gpuPhaseElapsed: gpuElapsed
                )
                let (done, total) = CheckLorasProgressFormatter.progressValue(message: message)
                let label = CheckLorasProgressFormatter.statusText(
                    message: message,
                    elapsed: elapsed,
                    eta: eta
                )
                progress.setMaximum(max(1, total))
                progress.update(value: done, label: label)
                NotificationCenter.default.post(name: .prowserLoraMapShouldReload, object: nil)
            }

            var progressRefreshTimer: Timer?
            let refreshTimer = Timer(timeInterval: 1.0, repeats: true) { _ in
                Task { @MainActor in
                    progress.setAccessoryButtonEnabled(
                        CheckLorasWorkDirectory.containsWorkImages(config: appState.config)
                    )
                    applyProgressUI(message: progressSnapshot.message)
                }
            }
            progressRefreshTimer = refreshTimer
            RunLoop.main.add(refreshTimer, forMode: .common)

            let runResult: CheckLorasRunResult
            do {
                runResult = try await bridge.checkLorasRun(options: options) { message in
                    Task { @MainActor in
                        progressSnapshot.set(message)
                        applyProgressUI(message: message)
                    }
                }
            } catch {
                progressRefreshTimer?.invalidate()
                progress.close()
                throw error
            }
            progressRefreshTimer?.invalidate()
            progress.close()

            if !didShowProbeCnnEnvironmentWarning, !runResult.probeCnnUserWarning.isEmpty {
                StyledMessageDialog.showWarning(
                    title: "Test LoRAs — probe compare",
                    message: runResult.probeCnnUserWarning
                )
            }

            NotificationCenter.default.post(name: .prowserLoraCatalogChanged, object: nil)

            let body = CheckLorasResultsDialog.resolvedBody(
                resultsText: runResult.resultsText,
                reportPaths: runResult.reportPaths
            )
            var banner: String?
            if runResult.cancelled {
                if runResult.probesDone == 0 {
                    StyledMessageDialog.showInformation(
                        title: "Test LoRAs — Cancelled",
                        message: "Test LoRAs was cancelled.\n\nNo probes were completed."
                    )
                    return
                }
                banner = "Test LoRAs was cancelled. Partial results from completed probes were saved."
            }

            CheckLorasPreviousReport.persist(
                profilePaths: appState.config.profilePaths,
                body: body,
                cancelledBanner: banner
            )
            appState.checkLorasFlow.results = CheckLorasFlowState.ResultsPresentation(
                body: body,
                cancelledBanner: banner
            )
            appState.syncAuxiliaryDialogs()
        } catch {
            StyledMessageDialog.showWarning(
                title: "Test LoRAs",
                message: error.localizedDescription
            )
        }
    }
}

/// Latest progress payload for 1 Hz elapsed refresh (timer + Python callbacks).
private final class CheckLorasProgressSnapshot: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String: Any] = [
        "phase": "probe",
        "stats": [:] as [String: Any],
    ]

    var message: [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func set(_ message: [String: Any]) {
        lock.lock()
        stored = message
        lock.unlock()
    }
}

/// Thread-safe GPU-phase start for Check LoRAs ETA (`@Sendable` progress callbacks).
private final class GpuPhaseClock: @unchecked Sendable {
    private let lock = NSLock()
    private var start: Date?

    func noteGPURenderIfNeeded(gpuDone: Int) {
        lock.lock()
        defer { lock.unlock() }
        if gpuDone > 0, start == nil {
            start = Date()
        }
    }

    func gpuPhaseElapsed() -> TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        guard let start else { return nil }
        return Date().timeIntervalSince(start)
    }
}
