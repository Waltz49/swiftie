import AppKit
import SwiftUI

extension Notification.Name {
    static let prowserRaiseImageGenDialog = Notification.Name("prowser.raiseImageGenDialog")
    /// Open or front the SwiftUI ``imagegen-unified`` scene (works from jobs panel / sidebar).
    static let prowserPresentImageGenUnifiedWindow = Notification.Name("prowser.presentImageGenUnifiedWindow")
    /// ⌘← / ⌘→ cycle footer function when focus is outside the dialog (Python ``_handle_imagegen_unified_cmd_arrow``).
    static let prowserCycleImageGenFunction = Notification.Name("prowser.cycleImageGenFunction")
    /// ⌥← / ⌥→ step source when the app keyboard monitor forwards (dialog-local monitor is primary).
    static let prowserStepImageGenSource = Notification.Name("prowser.stepImageGenSource")
    /// ⌥/ toggle while the unified dialog is visible (Python ``start_active_imagegen_generation``).
    static let prowserDismissImageGenDialog = Notification.Name("prowser.dismissImageGenDialog")
}

@MainActor
struct ImageGenUnifiedDialog: View {
    static let windowIdentifier = SceneWindowChrome.imageGenUnifiedID

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var selectedFunction = "create"
    @State private var pluginsByFunction: [String: [[String: Any]]] = [:]
    @State private var values: [String: Any] = [:]
    @State private var selectedPluginID = ""
    @State private var isLoading = true
    @State private var errorMessage = ""
    @State private var closeOnGenerate = false
    @State private var submitNotice = ""
    @State private var visitedFunctions: Set<String> = []
    @State private var pluginSwitchGuard = false
    @State private var importedPluginSwitchID: String?
    /// Drops a plugin-settings load that lost the race with a newer selection.
    @State private var pluginSwitchToken = 0
    @State private var suppressCloseOnGeneratePersist = false
    @State private var loadGeneration = 0
    @State private var postOpenWorkGeneration = 0
    @State private var functionsWithFullAvailability: Set<String> = []
    /// Prevents duplicate persist/close when the user closes via the window button after ⌘W/Close.
    @State private var dismissing = false
    @State private var skipWorkingFileCleanupOnClose = false
    /// Frozen edit sources while the dialog is open (Python ``_edit_source_paths_override``).
    @State private var lockedEditSourcePaths: [String] = []
    @State private var lockedExpandSourcePath: String?
    @State private var lockedInfillSourcePath: String?
    @State private var infillHasPaint = false
    @State private var infillCanvasHolder = ImageGenInfillCanvasHolder()
    private let functions = ["edit", "create", "expand", "infill"]
    private let session = ImageGenSessionState()
    @State private var fluxContext = ImageGenFluxPromptSubmitContext()
    @State private var fluxRefineCoordinator = FluxPromptRefineCoordinator()

    private var usesPreviewSplitter: Bool {
        selectedFunction == "edit" || selectedFunction == "expand" || selectedFunction == "infill"
    }

    private var unifiedShellMinWidth: CGFloat {
        guard usesPreviewSplitter else { return 800 }
        return max(800, ImageGenPreviewSplitterLayout.minimumTotalWidth + 16)
    }

    var body: some View {
        let _ = appState.imageGenQueueChromeRevision
        return VStack(alignment: .leading, spacing: 8) {
            if isLoading {
                ProgressView("Loading…")
                    .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                ZStack(alignment: .topTrailing) {
                    ImageGenPanelShell(
                        function: selectedFunction,
                        values: $values,
                        plugins: pluginsByFunction[selectedFunction] ?? [],
                        selectedPluginID: $selectedPluginID,
                        sourcePaths: selectedFunction == "edit" ? lockedEditSourcePaths : [],
                        sourcePath: panelSourcePath,
                        onValuesChanged: clearSubmitNotice,
                        onPluginImported: { prepareImportedPluginSelection($0) },
                        onEditSourcePathsChanged: selectedFunction == "edit" ? { paths in
                            lockedEditSourcePaths = paths
                            appState.imageGenDialogRequest.editSourcePaths = paths
                        } : nil,
                        onSingleSourcePathChanged: { path in
                            adoptLockedSingleSourcePath(path)
                        },
                        compactSliderTracks: true,
                        infillCanvasHolder: infillCanvasHolder,
                        infillMaskPNGData: session.infillMaskPNGData(),
                        onInfillMaskPNGDataChanged: { data in
                            session.setInfillMaskPNGData(data)
                            clearSubmitNotice()
                        },
                        onInfillHasPaintChanged: { hasPaint in
                            infillHasPaint = hasPaint
                            clearSubmitNotice()
                        },
                        onInfillPixelmatorDocPathChanged: { path in
                            session.setInfillPixelmatorDocPath(path)
                            if let path, !path.isEmpty {
                                values["pixelmator_doc_path"] = path
                                values["pixelmator_doc_name"] = (path as NSString).lastPathComponent
                            }
                            clearSubmitNotice()
                        },
                        onInfillPixelmatorExportChanged: { meta in
                            adoptInfillPixelmatorExportMeta(meta)
                            clearSubmitNotice()
                        },
                        fluxContext: fluxContext,
                        fluxRefineCoordinator: fluxRefineCoordinator,
                        activeBrowsePath: activeImagePath,
                        onQueueJobWithAI: {
                            Task { await submit(replace: false, forceFluxAIJob: true) }
                        },
                        editingQueueJob: replaceJobID != nil
                    )
                    if showReplaceUpdate, let row = editingQueueJobRow, let jobNumber = row.jobNumber {
                        ImageGenJobNumberBadgeView(
                            jobNumber: jobNumber,
                            isActive: row.isActive,
                            held: row.held,
                            inError: row.inError,
                            fontSize: 20
                        )
                        .padding(.top, 4)
                        .padding(.trailing, 4)
                        .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .onChange(of: selectedPluginID) { oldValue, newValue in
                    if importedPluginSwitchID == newValue {
                        importedPluginSwitchID = nil
                        return
                    }
                    guard !pluginSwitchGuard, !isLoading, !oldValue.isEmpty, oldValue != newValue else { return }
                    pluginSwitchToken += 1
                    let token = pluginSwitchToken
                    Task { await switchPlugin(from: oldValue, to: newValue, token: token) }
                }
            }
            if !submitNotice.isEmpty {
                Text(submitNotice).font(.caption).foregroundStyle(.secondary)
            }
            if !errorMessage.isEmpty {
                Text(errorMessage).font(.caption).foregroundStyle(.red)
            }
            footer
        }
        .padding(.leading, 4)
        .padding(.trailing, 4)
        .padding(.top, 2)
        .padding(.bottom, 4)
        .frame(minWidth: unifiedShellMinWidth, minHeight: 600)
        .background(
            ImageGenDialogKeyHandler(
                windowIdentifier: Self.windowIdentifier,
                onCommandLeft: { cycleFunction(delta: -1) },
                onCommandRight: { cycleFunction(delta: 1) },
                onCommandReturn: {
                    ImageGenPromptSentenceCase.commitAllPendingFieldEdits()
                    Task { await primarySubmit() }
                },
                onCommandOptionReturn: {
                    ImageGenPromptSentenceCase.commitAllPendingFieldEdits()
                    Task { await submitGenerateAtQueueHead() }
                    return true
                },
                onCommandW: { performClose() },
                onEscape: { performClose() },
                onOptionSlash: { performClose() },
                onOptionReturn: {
                    fluxContext.promptText = normalizedDialogPromptText()
                    if fluxRefineCoordinator.genShortcutActive(context: fluxContext) {
                        fluxRefineCoordinator.requestGenPrompt(
                            appState: appState,
                            context: fluxContext,
                            values: $values,
                            onValuesChanged: clearSubmitNotice,
                            queueJobWithAI: { Task { await submit(replace: false, forceFluxAIJob: true) } }
                        )
                        return true
                    }
                    return false
                },
                onShiftOptionReturn: {
                    if fluxRefineCoordinator.undoShortcutActive(context: fluxContext) {
                        fluxRefineCoordinator.undoRefine(values: $values, onValuesChanged: clearSubmitNotice)
                        return true
                    }
                    return false
                },
                onOptionLeft: { handleSourceNavKeyboard(delta: -1) },
                onOptionRight: { handleSourceNavKeyboard(delta: 1) },
                onBracketKey: { keyCode in handleInfillBrushBracketKey(keyCode) }
            )
        )
        .persistedDialogGeometry(
            DialogGeometryKey.imageGenDialog,
            defaultWidth: 880,
            defaultHeight: 560,
            minWidth: unifiedShellMinWidth,
            minHeight: 600,
            nestedInImageGen: true,
            windowIdentifier: ImageGenUnifiedDialog.windowIdentifier,
            windowTitle: titleText
        )
        .task(id: appState.imageGenDialogReloadToken) {
            await loadDialog()
        }
        .onChange(of: appState.imageGenDialogApplyToken) { _, _ in
            Task { await applyOpenRequest() }
        }
        .onChange(of: appState.imageGenQueueChromeRevision) { _, _ in
            refreshQueueReplaceChromeFromJobCard()
        }
        .onReceive(NotificationCenter.default.publisher(for: .prowserRaiseImageGenDialog)) { _ in
            raiseWindow()
        }
        .onReceive(NotificationCenter.default.publisher(for: .prowserDismissImageGenDialog)) { _ in
            performClose()
        }
        .onReceive(NotificationCenter.default.publisher(for: .prowserCycleImageGenFunction)) { note in
            let delta = (note.userInfo?[AnyHashable("delta")] as? NSNumber)?.intValue ?? 0
            guard delta == -1 || delta == 1 else { return }
            cycleFunction(delta: delta)
        }
        .onReceive(NotificationCenter.default.publisher(for: .prowserStepImageGenSource)) { note in
            let delta = (note.userInfo?[AnyHashable("delta")] as? NSNumber)?.intValue ?? 0
            guard delta == -1 || delta == 1 else { return }
            _ = handleSourceNavKeyboard(delta: delta)
        }
        .background {
            CopyFeedbackWindowInstaller()
        }
        .background {
            SceneWindowLifecycleBridge(windowIdentifier: Self.windowIdentifier) {
                performClose()
            }
        }
        .imageGenPromptSentenceCaseClickAwayCommit()
    }

    private var titleText: String {
        switch selectedFunction {
        case "create": return "Create an image from text"
        case "edit": return "Edit image with AI"
        case "expand": return "Expand image"
        case "infill": return "Infill / paint"
        default: return "Image generation"
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            ImageGenFunctionSwitcher(
                selectedFunction: $selectedFunction,
                availableFunctions: functions.filter { !(pluginsByFunction[$0] ?? []).isEmpty }
            )
            .onChange(of: selectedFunction) { oldValue, newValue in
                guard oldValue != newValue else { return }
                Task {
                    let ok = await switchFunction(from: oldValue, to: newValue)
                    if !ok { selectedFunction = oldValue }
                }
            }

            Spacer()

            Toggle("Close dialog on generate", isOn: $closeOnGenerate)
                .toggleStyle(.checkbox)
                .font(.caption)
                .help(
                    "When checked, close this dialog after a job is submitted successfully. "
                    + "When unchecked, keep the dialog open and show a brief confirmation."
                )
                .onChange(of: closeOnGenerate) { _, enabled in
                    guard !suppressCloseOnGeneratePersist else { return }
                    ImageGenPersistence.setCloseDialogOnGenerate(enabled, config: appState.config)
                }

            Spacer()

            DialogButtonRow(
                footerActionButtons,
                allowReturnActivatesDefault: false,
                useSwiftUIDefaultActionShortcut: false,
                layout: .inline
            )
        }
    }

    private var footerActionButtons: [DialogButton] {
        var buttons: [DialogButton] = []
        buttons.append(
            DialogButton("Close", help: "Close this dialog (⌘W).") {
                performClose()
            }
        )
        if showReplaceUpdate {
            buttons.append(
                DialogButton(replaceUpdateLabel, id: "replace", help: replaceUpdateHelp) {
                    Task { await submit(replace: true) }
                }
            )
        }
        buttons.append(
            DialogButton(
                primaryLabel,
                id: "primary",
                isDefault: true,
                help: generateActionHelp
            ) {
                let atHead = NSEvent.modifierFlags
                    .intersection(.deviceIndependentFlagsMask)
                    .contains(.option)
                Task { await submit(replace: false, queueAtHead: atHead) }
            }
        )
        return buttons
    }

    private var request: ImageGenDialogRequest {
        appState.imageGenDialogRequest
    }

    private var replaceJobID: String? { request.replaceJobID }

    private var editingQueueJobRow: QueueRowSnapshot? {
        guard let replaceJobID else { return nil }
        return appState.imageGen.queueSnapshot().first { $0.jobID == replaceJobID }
    }

    private var showReplaceUpdate: Bool {
        guard let replaceJobID else { return false }
        return appState.imageGen.isQueuedJobReplaceable(jobID: replaceJobID)
            || appState.imageGen.isActiveJobRemainingUpdatable(jobID: replaceJobID)
    }

    private var replaceUpdateLabel: String {
        guard let replaceJobID else { return "Update ⌘↩" }
        let base = appState.imageGen.isActiveJobRemainingUpdatable(jobID: replaceJobID) ? "Update" : "Replace"
        return "\(base) ⌘↩"
    }

    private var replaceUpdateHelp: String {
        guard let replaceJobID else {
            return "Update this queued job with the current settings (does not add a new job)."
        }
        if appState.imageGen.isActiveJobRemainingUpdatable(jobID: replaceJobID) {
            return "Update this job with the current settings "
                + "(does not affect the copy in progress). "
                + "Copies is the number of images still to run, including the in-flight copy."
        }
        return "Update this queued job with the current settings (does not add a new job)."
    }

    private var primaryLabel: String {
        showReplaceUpdate ? "Generate" : "Generate ⌘↩"
    }

    private var generateActionHelp: String {
        let base = "Start making the image\nwith these settings.\nAlso saves settings to the EXIF user comment."
        return base + "\n⌥-click or ⌥⌘↩ to queue next."
    }

    private var activeImagePath: String? {
        appState.fileData.currentImagePath
    }

    private var panelSourcePath: String? {
        if selectedFunction == "edit" {
            return values["source_image_path"] as? String ?? lockedEditSourcePaths.first
        }
        if selectedFunction == "expand" {
            return lockedExpandSourcePath
                ?? ImageGenFunctionPrerequisites.normalizedExistingFile(values["source_image_path"] as? String)
        }
        if selectedFunction == "infill" {
            return lockedInfillSourcePath
                ?? ImageGenFunctionPrerequisites.normalizedExistingFile(values["source_image_path"] as? String)
        }
        return activeImagePath
    }

    private func activeImagePathsForEditOpen() -> [String] {
        let active = ImageGenEditSourcePaths.activeImagePathsForEdit(appState: appState)
        if !active.isEmpty { return active }
        if let path = activeImagePath {
            return ImageGenEditSourcePaths.normalizedPaths([path])
        }
        return []
    }

    /// Edit sources when opening the unified dialog (Python: override, session, else active — not persisted plugin fields).
    private func resolveEditSourcePathsForOpen(from request: ImageGenDialogRequest) -> [String] {
        if !request.editSourcePaths.isEmpty {
            return ImageGenEditSourcePaths.normalizedPaths(request.editSourcePaths)
        }
        if request.primeSourceFromActiveImage {
            return activeImagePathsForEditOpen()
        }
        if request.openWithLastSettings {
            let cached = appState.imageGenLastEditSourcePaths
            if !cached.isEmpty { return cached }
        }
        if !lockedEditSourcePaths.isEmpty {
            return lockedEditSourcePaths
        }
        return activeImagePathsForEditOpen()
    }

    /// Snapshot edit sources when opening or switching to edit; ignore live thumbnail selection afterward.
    private func bootstrapEditSourcePaths(from request: ImageGenDialogRequest, force: Bool = false) {
        guard selectedFunction == "edit" else { return }
        if force || lockedEditSourcePaths.isEmpty {
            lockedEditSourcePaths = resolveEditSourcePathsForOpen(from: request)
        }

        guard !lockedEditSourcePaths.isEmpty else { return }
        appState.imageGenDialogRequest.editSourcePaths = lockedEditSourcePaths
        values["source_image_paths"] = lockedEditSourcePaths
        values["source_image_path"] = lockedEditSourcePaths[0]
    }

    private func loadDialog() async {
        dismissing = false
        skipWorkingFileCleanupOnClose = false
        loadGeneration += 1
        postOpenWorkGeneration += 1
        functionsWithFullAvailability = []
        let generation = loadGeneration
        let pendingRequest = request
        let pendingAutoGenerate = pendingRequest.autoGenerate
        closeOnGenerate = ImageGenPersistence.closeDialogOnGenerate(config: appState.config)
        selectedFunction = pendingRequest.function.isEmpty
            ? session.lastFunction(config: appState.config)
            : pendingRequest.function
        if pendingRequest.replaceJobID == nil {
            session.reset()
            lockedInfillSourcePath = nil
            lockedExpandSourcePath = nil
            infillHasPaint = false
        }
        isLoading = true
        errorMessage = ""
        appState.imageGen.beginImageGenDialogBuild()
        do {
            if let replaceJobID = pendingRequest.replaceJobID,
               let job = appState.imageGen.jobForQueueEditor(jobID: replaceJobID) {
                try await ensurePluginsLoaded(function: job.function, availability: .fast)
                selectedFunction = job.function
                selectedPluginID = job.pluginID
                values = job.values
                values["prompt"] = ImageGenDialogPromptPersistence.primeEditorPrompt(
                    jobValues: values,
                    fullPrompt: job.fullPrompt
                )
                ImageGenEditCustomSizeSubmit.normalizeOptionalCustomSizeFields(&values)
                syncLockedSourcePathsFromJobValues(values)
                visitedFunctions.insert(selectedFunction)
            } else {
                let targetFunction = selectedFunction
                try await ensurePluginsLoaded(function: targetFunction, availability: .fast)
                if pendingRequest.isPlainLastSettingsOpen {
                    lockedEditSourcePaths = appState.imageGenLastEditSourcePaths
                } else {
                    lockedEditSourcePaths = ImageGenEditSourcePaths.normalizedPaths(pendingRequest.editSourcePaths)
                }
                await switchFunction(from: "", to: targetFunction, pluginsAlreadyLoaded: true)
                bootstrapEditSourcePaths(
                    from: pendingRequest,
                    force: pendingRequest.primeSourceFromActiveImage
                )
                if targetFunction == "infill", pendingRequest.function == "infill", !pendingRequest.isPlainLastSettingsOpen {
                    refreshInfillFromMenuRequest()
                } else if targetFunction == "infill" {
                    bootstrapSingleSourcePath(
                        function: "infill",
                        pendingRequest: pendingRequest
                    )
                } else if targetFunction == "expand" {
                    bootstrapSingleSourcePath(
                        function: "expand",
                        pendingRequest: pendingRequest
                    )
                }
                if let prompt = pendingRequest.initialPrompt {
                    values["prompt"] = prompt.isEmpty
                        ? ""
                        : (ExifService.initialPromptFromUserComment(prompt) ?? prompt)
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        appState.imageGen.endImageGenDialogBuild()
        isLoading = false
        await Task.yield()
        guard generation == loadGeneration else { return }
        if pendingRequest.replaceJobID != nil {
            adoptQueueJobEditorBaseline()
        }
        schedulePostOpenWork(
            generation: generation,
            pendingRequest: pendingRequest,
            pendingAutoGenerate: pendingAutoGenerate
        )
    }

    private func applyOpenRequest() async {
        let pendingRequest = request
        if pendingRequest.replaceJobID != nil {
            await loadDialog()
            return
        }
        let targetFunction = pendingRequest.function.isEmpty
            ? session.lastFunction(config: appState.config)
            : pendingRequest.function
        do {
            try await ensurePluginsLoaded(function: targetFunction, availability: .fast)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        if pendingRequest.isPlainLastSettingsOpen, targetFunction == selectedFunction {
            presentImageGenUnifiedDialogWindowIfNeeded()
            return
        }
        lockedEditSourcePaths = ImageGenEditSourcePaths.normalizedPaths(pendingRequest.editSourcePaths)
        if targetFunction != selectedFunction {
            let previous = selectedFunction
            guard await switchFunction(from: previous, to: targetFunction) else { return }
            bootstrapEditSourcePaths(
                from: pendingRequest,
                force: pendingRequest.primeSourceFromActiveImage
            )
            if targetFunction == "infill" {
                if pendingRequest.primeSourceFromActiveImage {
                    refreshInfillFromMenuRequest()
                } else {
                    bootstrapSingleSourcePath(function: "infill", pendingRequest: pendingRequest)
                }
            } else if targetFunction == "expand" {
                bootstrapSingleSourcePath(function: "expand", pendingRequest: pendingRequest)
            }
            if let prompt = pendingRequest.initialPrompt {
                values["prompt"] = prompt.isEmpty
                    ? ""
                    : (ExifService.initialPromptFromUserComment(prompt) ?? prompt)
            }
        } else {
            bootstrapEditSourcePaths(
                from: pendingRequest,
                force: pendingRequest.primeSourceFromActiveImage
            )
            if targetFunction == "infill" {
                if pendingRequest.primeSourceFromActiveImage {
                    refreshInfillFromMenuRequest()
                } else if !pendingRequest.isPlainLastSettingsOpen {
                    refreshInfillFromMenuRequest()
                } else {
                    bootstrapSingleSourcePath(function: "infill", pendingRequest: pendingRequest)
                }
            } else if targetFunction == "expand", pendingRequest.primeSourceFromActiveImage {
                bootstrapSingleSourcePath(function: "expand", pendingRequest: pendingRequest)
            }
            if let prompt = pendingRequest.initialPrompt {
                values["prompt"] = prompt.isEmpty
                    ? ""
                    : (ExifService.initialPromptFromUserComment(prompt) ?? prompt)
            }
        }
        let generation = loadGeneration
        schedulePostOpenWork(
            generation: generation,
            pendingRequest: pendingRequest,
            pendingAutoGenerate: pendingRequest.autoGenerate
        )
    }

    private func presentImageGenUnifiedDialogWindowIfNeeded() {
        if SceneWindowChrome.bringImageGenUnifiedWindowToFront() {
            raiseWindow()
        }
    }

    private func savedDialogValues(function: String) -> [String: Any]? {
        let saved = ImageGenPersistence.loadDialogSettings(function: function, config: appState.config)
        return saved.isEmpty ? nil : saved
    }

    private func ensurePluginsLoaded(
        function: String,
        availability: ImageGenPluginListAvailability
    ) async throws {
        if availability == .fast,
           let existing = pluginsByFunction[function], !existing.isEmpty {
            return
        }
        if availability == .full, functionsWithFullAvailability.contains(function) {
            return
        }
        let plugins = try await appState.workers.imageGenRegistry.listPlugins(
            function: function,
            savedValues: savedDialogValues(function: function),
            availability: availability
        )
        pluginsByFunction[function] = plugins
        if availability == .full {
            functionsWithFullAvailability.insert(function)
        }
    }

    private func refreshPluginAvailability(function: String, generation: Int) async {
        guard generation == loadGeneration else { return }
        do {
            try await ensurePluginsLoaded(function: function, availability: .full)
        } catch {
            // Keep fast availability lists if full probes fail.
        }
    }

    private func prefetchOtherFunctionsFast(
        excluding: String,
        generation: Int,
        workToken: Int
    ) async {
        for function in functions where function != excluding {
            guard workToken == postOpenWorkGeneration, generation == loadGeneration else { return }
            if pluginsByFunction[function]?.isEmpty != false {
                try? await ensurePluginsLoaded(function: function, availability: .fast)
            }
            await Task.yield()
        }
    }

    private func schedulePostOpenWork(
        generation: Int,
        pendingRequest: ImageGenDialogRequest,
        pendingAutoGenerate: Bool
    ) {
        postOpenWorkGeneration += 1
        let workToken = postOpenWorkGeneration
        Task { @MainActor in
            await Task.yield()
            guard workToken == postOpenWorkGeneration else { return }
            guard generation == loadGeneration else { return }
            if pendingRequest.autoImportEXIF, pendingRequest.replaceJobID == nil {
                await applyAutoImportEXIF()
            }
            guard workToken == postOpenWorkGeneration, generation == loadGeneration else { return }
            if pendingAutoGenerate, errorMessage.isEmpty, pendingRequest.replaceJobID == nil {
                appState.imageGenDialogRequest.autoGenerate = false
                scheduleAutoGenerate()
            }
            guard workToken == postOpenWorkGeneration, generation == loadGeneration else { return }
            await probeFluxPromptServices()
            guard workToken == postOpenWorkGeneration, generation == loadGeneration else { return }
            let fullFunction = selectedFunction
            await refreshPluginAvailability(function: fullFunction, generation: generation)
            guard workToken == postOpenWorkGeneration else { return }
            await prefetchOtherFunctionsFast(
                excluding: fullFunction,
                generation: generation,
                workToken: workToken
            )
        }
    }

    /// Match Python ``ImageGenUnifiedDialog._schedule_auto_generate`` (next event-loop turn).
    private func scheduleAutoGenerate() {
        suppressCloseOnGeneratePersist = true
        closeOnGenerate = true
        suppressCloseOnGeneratePersist = false
        let generation = loadGeneration
        Task { @MainActor in
            await Task.yield()
            guard generation == loadGeneration else { return }
            guard errorMessage.isEmpty, replaceJobID == nil else { return }
            guard !selectedPluginID.isEmpty else { return }
            let prompt = (values["prompt"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prompt.isEmpty else { return }
            await submit(replace: false)
        }
    }

    @discardableResult
    private func switchFunction(
        from oldFunction: String,
        to newFunction: String,
        pluginsAlreadyLoaded: Bool = false
    ) async -> Bool {
        if !pluginsAlreadyLoaded, pluginsByFunction[newFunction]?.isEmpty != false {
            do {
                try await ensurePluginsLoaded(function: newFunction, availability: .fast)
            } catch {
                errorMessage = error.localizedDescription
                return false
            }
        }
        if !oldFunction.isEmpty, oldFunction != newFunction {
            clearSubmitNotice()
        }
        let sessionValues = session.values(for: newFunction)
        let persistedPath = sessionValues["source_image_path"] as? String
            ?? values["source_image_path"] as? String
        if !ImageGenFunctionPrerequisites.validate(
            function: newFunction,
            appState: appState,
            editSourcePaths: lockedEditSourcePaths,
            persistedSourcePath: persistedPath
        ) {
            return false
        }

        if !oldFunction.isEmpty {
            persistCurrentFunction(oldFunction)
            session.setValues(values, for: oldFunction)
            session.setPluginID(selectedPluginID, for: oldFunction)
            if oldFunction == "infill" {
                session.setInfillMaskPNGData(infillCanvasHolder.canvas?.maskPNGData())
            }
        }

        selectedFunction = newFunction
        session.saveLastFunction(newFunction, config: appState.config)
        visitedFunctions.insert(newFunction)

        let plugins = pluginsByFunction[newFunction] ?? []
        let pluginIDs = plugins.compactMap { $0["plugin_id"] as? String }
        pluginSwitchGuard = true
        if let savedID = session.pluginID(for: newFunction),
           pluginIDs.contains(savedID) {
            selectedPluginID = savedID
        } else if let activeID = ImageGenPersistence.loadActivePluginID(
            function: newFunction,
            availablePluginIDs: pluginIDs,
            config: appState.config
        ) {
            selectedPluginID = activeID
        } else if let first = plugins.first {
            selectedPluginID = first["plugin_id"] as? String ?? ""
        }
        pluginSwitchGuard = false

        if !sessionValues.isEmpty {
            values = sessionValues
        } else {
            let persisted = ImageGenPersistence.loadPluginDialogSettings(
                function: newFunction,
                pluginID: selectedPluginID,
                config: appState.config
            )
            if !persisted.isEmpty {
                values = persisted
            } else if let plugin = plugins.first(where: { ($0["plugin_id"] as? String) == selectedPluginID }),
                      let defaults = plugin["merged_defaults"] as? [String: Any] {
                values = defaults
            }
        }

        if let prompt = request.initialPrompt, !prompt.isEmpty,
           (values["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            values["prompt"] = ExifService.initialPromptFromUserComment(prompt) ?? prompt
        }

        if newFunction == "edit" {
            bootstrapEditSourcePaths(from: request)
        } else if oldFunction == "edit", !lockedEditSourcePaths.isEmpty {
            values["source_image_paths"] = lockedEditSourcePaths
            values["source_image_path"] = values["source_image_path"] as? String ?? lockedEditSourcePaths[0]
        }

        if newFunction == "expand" {
            bootstrapSingleSourcePath(function: "expand", pendingRequest: request)
        } else if newFunction == "infill" {
            let resetPaint = request.primeSourceFromActiveImage
                || (oldFunction.isEmpty && !request.openWithLastSettings)
                || (request.function == "infill" && oldFunction != "infill" && !request.isPlainLastSettingsOpen)
            if resetPaint {
                refreshInfillFromMenuRequest()
            } else {
                bootstrapSingleSourcePath(function: "infill", pendingRequest: request)
                restoreInfillSessionFromJobOrMask()
            }
        }

        // Initial bootstrap uses `schedulePostOpenWork` for `.full`; only user-driven switches need this.
        if !oldFunction.isEmpty, !functionsWithFullAvailability.contains(newFunction) {
            let generation = loadGeneration
            Task { @MainActor in
                await Task.yield()
                await refreshPluginAvailability(function: newFunction, generation: generation)
            }
        }
        return true
    }

    private func adoptLockedSingleSourcePath(_ path: String) {
        let normalized = (path as NSString).standardizingPath
        switch selectedFunction {
        case "edit":
            lockedEditSourcePaths = [normalized]
            appState.imageGenDialogRequest.editSourcePaths = lockedEditSourcePaths
            values["source_image_path"] = normalized
            values["source_image_paths"] = [normalized]
        case "expand":
            lockedExpandSourcePath = normalized
            values["source_image_path"] = normalized
            values["source_image_paths"] = [normalized]
        case "infill":
            if lockedInfillSourcePath != normalized {
                clearInfillDialogWorkingExportState()
            }
            lockedInfillSourcePath = normalized
            values["source_image_path"] = normalized
            values["source_image_paths"] = [normalized]
        default:
            return
        }
        clearSubmitNotice()
    }

    /// Drop paint/Pixelmator export paths tied to a previous infill source (dialog-only batch dirs).
    private func clearInfillDialogWorkingExportState() {
        InfillExportService.removePersistedBatch(values: values)
        values.removeValue(forKey: "pixelmator_base_path")
        values.removeValue(forKey: "pixelmator_mask_path")
        values.removeValue(forKey: "pixelmator_doc_path")
        values.removeValue(forKey: "pixelmator_doc_name")
        values.removeValue(forKey: "_pixelmator_batch_dir")
        session.setInfillPixelmatorDocPath(nil)
    }

    private func adoptInfillPixelmatorExportMeta(_ meta: [String: Any]) {
        for key in [
            "pixelmator_base_path",
            "pixelmator_mask_path",
            "pixelmator_doc_path",
            "pixelmator_doc_name",
            "_pixelmator_batch_dir",
        ] {
            if let value = meta[key] as? String, !value.isEmpty {
                values[key] = value
            }
        }
        if let doc = values["pixelmator_doc_path"] as? String, !doc.isEmpty {
            session.setInfillPixelmatorDocPath(doc)
        }
    }

    private func refreshInfillFromMenuRequest() {
        var primeRequest = request
        primeRequest.primeSourceFromActiveImage = true
        bootstrapSingleSourcePath(function: "infill", pendingRequest: primeRequest)
        session.setInfillMaskPNGData(nil)
        session.setInfillPixelmatorDocPath(nil)
        infillHasPaint = false
        infillCanvasHolder.canvas = nil
        values.removeValue(forKey: "pixelmator_base_path")
        values.removeValue(forKey: "pixelmator_mask_path")
        values.removeValue(forKey: "pixelmator_doc_path")
        values.removeValue(forKey: "pixelmator_doc_name")
        values.removeValue(forKey: "_pixelmator_batch_dir")
    }

    private func bootstrapSingleSourcePath(function: String, pendingRequest: ImageGenDialogRequest) {
        let locked = function == "expand" ? lockedExpandSourcePath : lockedInfillSourcePath
        let restored = pendingRequest.openWithLastSettings
            ? appState.imageGenLastDialogSource(for: function)
            : nil
        let input = ImageGenSingleSourceBootstrap.Input(
            forceFromActive: pendingRequest.primeSourceFromActiveImage,
            lockedPath: locked,
            valuePath: values["source_image_path"] as? String,
            restoredLastDialogPath: restored,
            activePath: ImageGenFunctionPrerequisites.activeImagePathForExpandOrInfill(appState: appState)
        )
        guard let path = ImageGenSingleSourceBootstrap.resolve(input).path else { return }
        if function == "expand" {
            lockedExpandSourcePath = path
        } else {
            lockedInfillSourcePath = path
        }
        values["source_image_path"] = path
        values["source_image_paths"] = [path]
    }

    /// True when Python would install ``ImageGenSourceNavRow`` / source key filter for this mode.
    private func sourceNavKeyboardActive() -> Bool {
        switch selectedFunction {
        case "edit":
            return lockedEditSourcePaths.count == 1
        case "expand":
            return panelSourcePath != nil
        case "infill":
            guard let path = panelSourcePath else { return false }
            let tempRoot = appState.config.temporaryFilesDirectory.path
            return !ImageGenInfillPathSemantics.isWorkingTempPath(path, tempRoot: tempRoot)
        default:
            return false
        }
    }

    /// ⌥← / ⌥→ — consume when source nav applies (Python ``_SourceNavKeyFilter`` always eats Alt+arrows).
    private func handleSourceNavKeyboard(delta: Int) -> Bool {
        guard sourceNavKeyboardActive() else { return false }
        _ = stepSourceImage(delta: delta)
        return true
    }

    private func stepSourceImage(delta: Int) -> Bool {
        guard selectedFunction == "edit" || selectedFunction == "expand" || selectedFunction == "infill" else {
            return false
        }
        if selectedFunction == "edit" {
            guard lockedEditSourcePaths.count == 1 else { return false }
        }
        if selectedFunction == "infill", let path = panelSourcePath {
            let tempRoot = appState.config.temporaryFilesDirectory.path
            if ImageGenInfillPathSemantics.isWorkingTempPath(path, tempRoot: tempRoot) {
                return false
            }
        }
        guard let path = panelSourcePath else { return false }
        let images = appState.fileData.displayedImages
        guard !images.isEmpty else { return false }
        guard let index = ImageGenDisplayedImageNavigation.indexInDisplayedList(path: path, images: images) else {
            return false
        }
        let wrap = appState.config.bool(forKey: "wrap_around", default: true)
        guard let nextIndex = ImageGenDisplayedImageNavigation.adjacentIndex(
            from: index,
            delta: delta,
            count: images.count,
            wrapAround: wrap
        ) else {
            return false
        }
        adoptLockedSingleSourcePath(images[nextIndex])
        return true
    }

    private func switchPlugin(from oldPluginID: String, to newPluginID: String, token: Int) async {
        guard token == pluginSwitchToken, selectedPluginID == newPluginID else { return }
        let preservedPrompt = values["prompt"] as? String ?? ""
        let loaded = ImageGenPersistence.switchPluginPreservingPrompt(
            function: selectedFunction,
            outgoingPluginID: oldPluginID,
            outgoingValues: values,
            incomingPluginID: newPluginID,
            preservedPrompt: preservedPrompt,
            editingQueueJob: replaceJobID != nil,
            config: appState.config
        )
        values = loaded
        if selectedFunction == "edit", !lockedEditSourcePaths.isEmpty {
            // Sources belong to the dialog session, not to the incoming plugin's saved settings.
            values["source_image_paths"] = lockedEditSourcePaths
            values["source_image_path"] = lockedEditSourcePaths[0]
        }
        await removeLorasInapplicableToSelectedPlugin(newPluginID)
        guard token == pluginSwitchToken, selectedPluginID == newPluginID else { return }
        session.setValues(values, for: selectedFunction)
        session.setPluginID(newPluginID, for: selectedFunction)
    }

    private func removeLorasInapplicableToSelectedPlugin(_ pluginID: String) async {
        let function = selectedFunction
        guard let plugin = (pluginsByFunction[function] ?? []).first(where: {
            ($0["plugin_id"] as? String) == pluginID
        }) else { return }

        let hostID = plugin["lora_host_id"] as? String ?? ""
        let stackMode = !hostID.isEmpty && hostID != LoRAHostRegistry.sd15
        let validIDs: Set<String>
        if hostID.isEmpty {
            validIDs = []
        } else {
            do {
                let choices = try await appState.workers.lora.choicesForPlugin(
                    pluginID: pluginID,
                    values: values
                )
                guard selectedFunction == function, selectedPluginID == pluginID else { return }
                validIDs = Set(choices.selectableChoices.map(\.presetID))
            } catch {
                guard selectedFunction == function, selectedPluginID == pluginID else { return }
                let retained = Set(LoRAJobSnapshot.effectiveLoraIDs(from: values))
                let changed = LoRAJobSnapshot.retainApplicableLoras(
                    in: &values,
                    validIDs: retained,
                    stackMode: stackMode
                )
                guard changed, replaceJobID == nil else { return }
                ImageGenPersistence.savePluginDialogSettings(
                    function: function,
                    pluginID: pluginID,
                    values: values,
                    config: appState.config
                )
                return
            }
        }

        guard selectedFunction == function, selectedPluginID == pluginID else { return }
        let changed = LoRAJobSnapshot.retainApplicableLoras(
            in: &values,
            validIDs: validIDs,
            stackMode: stackMode
        )
        guard changed, replaceJobID == nil else { return }
        ImageGenPersistence.savePluginDialogSettings(
            function: function,
            pluginID: pluginID,
            values: values,
            config: appState.config
        )
    }

    /// Python `auto_import_available` → panel `import_available` / Import Rest.
    private func applyAutoImportEXIF() async {
        guard let result = await ImageGenExifImport.applyImportRest(
            function: selectedFunction,
            sourcePath: panelSourcePath,
            values: values,
            selectedPluginID: selectedPluginID,
            plugins: pluginsByFunction[selectedFunction] ?? [],
            appState: appState,
            existingSourcePaths: lockedEditSourcePaths
        ) else {
            return
        }
        values = result.values
        if let pluginID = result.selectedPluginID {
            prepareImportedPluginSelection(pluginID)
            selectedPluginID = pluginID
        }
        if let sourcePaths = result.sourcePaths, !sourcePaths.isEmpty {
            lockedEditSourcePaths = sourcePaths
            appState.imageGenDialogRequest.editSourcePaths = sourcePaths
            values["source_image_paths"] = sourcePaths
            values["source_image_path"] = sourcePaths[0]
        }
    }

    private func prepareImportedPluginSelection(_ pluginID: String) {
        pluginSwitchToken += 1
        guard pluginID != selectedPluginID else { return }
        importedPluginSwitchID = pluginID
    }

    private func persistCurrentFunction(_ function: String) {
        guard !selectedPluginID.isEmpty else { return }
        ImageGenPersistence.savePluginDialogSettings(
            function: function,
            pluginID: selectedPluginID,
            values: values,
            config: appState.config
        )
    }

    private func persistVisitedFunctions(excluding excludedFunction: String? = nil) {
        session.setValues(values, for: selectedFunction)
        session.setPluginID(selectedPluginID, for: selectedFunction)
        var sessions: [String: (values: [String: Any], pluginID: String)] = [:]
        for function in visitedFunctions where function != excludedFunction {
            let pluginID = function == selectedFunction
                ? selectedPluginID
                : (session.pluginID(for: function) ?? "")
            guard !pluginID.isEmpty else { continue }
            let functionValues = function == selectedFunction
                ? values
                : session.values(for: function)
            sessions[function] = (functionValues, pluginID)
        }
        ImageGenPersistence.saveDialogSessions(sessions, config: appState.config)
    }

    /// Port of Python ``_after_successful_submit`` / ``_on_close`` (disk + in-memory last sources).
    private func persistDialogSessionOnClose() {
        syncLockedSourcePathsFromCurrentValues()
        session.saveLastFunction(selectedFunction, config: appState.config)
        persistVisitedFunctions()
        appState.setImageGenLastDialogSource(lockedExpandSourcePath, for: "expand")
        appState.setImageGenLastDialogSource(lockedInfillSourcePath, for: "infill")
        appState.setImageGenLastEditSourcePaths(lockedEditSourcePaths)
    }

    private func syncLockedSourcePathsFromCurrentValues() {
        if selectedFunction == "expand",
           let path = panelSourcePath ?? ImageGenFunctionPrerequisites.normalizedExistingFile(
               values["source_image_path"] as? String
           ) {
            lockedExpandSourcePath = path
        }
        if selectedFunction == "infill" {
            let tempRoot = appState.config.temporaryFilesDirectory.path
            if let path = ImageGenInfillLibrarySource.resolveCanonicalReference(
                extraCandidates: infillDialogLibrarySourceCandidates(),
                values: values,
                tempRoot: tempRoot
            ) {
                lockedInfillSourcePath = path
            }
        }
        if selectedFunction == "edit" {
            var rawPaths = values["source_image_paths"] as? [String] ?? []
            if rawPaths.isEmpty, let single = values["source_image_path"] as? String {
                rawPaths = [single]
            }
            let paths = ImageGenEditSourcePaths.normalizedPaths(
                rawPaths.isEmpty ? lockedEditSourcePaths : rawPaths
            )
            if !paths.isEmpty {
                lockedEditSourcePaths = paths
            }
        }
    }

    private func cycleFunction(delta: Int) {
        guard let index = functions.firstIndex(of: selectedFunction) else { return }
        let next = functions[(index + delta + functions.count) % functions.count]
        let previous = selectedFunction
        Task {
            _ = await switchFunction(from: previous, to: next)
        }
    }

    /// Keep queue-job editor ``values`` aligned with the payload just written to the queue (AI meta is job-owned).
    private func adoptSubmittedFluxPromptAIJobIntoEditorValues(from submitValues: [String: Any]) {
        let key = JobStepQueue.fluxPromptAIJobKey
        if let meta = submitValues[key] {
            values[key] = meta
        } else {
            values.removeValue(forKey: key)
        }
        values["flux_prompt_job_with_generate"] = fluxContext.jobCheckbox
    }

    /// Queue-job load and Replace/Update: normalize editor chrome after job values load (Python ``_after_successful_submit`` for replace).
    private func adoptQueueJobEditorBaseline() {
        ImageGenJobValuesSnapshot.normalizeReplacedJobValues(&values)
        syncLockedSourcePathsFromJobValues(values)
        if selectedFunction == "infill" {
            restoreInfillMaskFromJobValues(values)
        }
        FluxPromptJob.restoreFluxPromptAIJobIntoEditor(values: &values, context: fluxContext)
        FluxPromptJob.syncJobCheckboxFromValues(values: values, context: fluxContext)
        fluxContext.sectionExpanded = ImageGenPersistence.fluxPromptSectionExpandedOnDialogOpen(
            jobAIInBatch: fluxContext.jobCheckbox,
            config: appState.config
        )
        fluxRefineCoordinator.clearRefineUndoState()
    }

    private func syncLockedSourcePathsFromJobValues(_ jobValues: [String: Any]) {
        let tempRoot = appState.config.temporaryFilesDirectory.path
        if selectedFunction == "edit" {
            let paths = ImageGenJobDialogRestore.editSourcePaths(from: jobValues, tempRoot: tempRoot)
            lockedEditSourcePaths = ImageGenEditSourcePaths.normalizedPaths(paths)
            appState.imageGenDialogRequest.editSourcePaths = lockedEditSourcePaths
            if !lockedEditSourcePaths.isEmpty {
                values["source_image_paths"] = lockedEditSourcePaths
                values["source_image_path"] = lockedEditSourcePaths[0]
            }
        }
        if selectedFunction == "expand" {
            let expandPaths = ImageGenJobDialogRestore.editSourcePaths(from: jobValues, tempRoot: tempRoot)
            if let path = expandPaths.first {
                lockedExpandSourcePath = path
                values["source_image_path"] = path
                values["source_image_paths"] = [path]
            }
        }
        if selectedFunction == "infill",
           let path = ImageGenJobDialogRestore.infillSourcePath(from: jobValues, tempRoot: tempRoot) {
            lockedInfillSourcePath = path
            values["source_image_path"] = path
            values["source_image_paths"] = [path]
        }
    }

    /// Python ``ImageGenUnifiedDialog._on_queue_replace_job_state_changed`` (visibility + copies mirror).
    private func refreshQueueReplaceChromeFromJobCard() {
        guard let jobID = replaceJobID else { return }
        if !showReplaceUpdate, !appState.imageGen.queueReplaceJobStillExists(jobID: jobID) {
            appState.imageGenDialogRequest.replaceJobID = nil
            return
        }
        guard let copies = appState.imageGen.copiesForJobEditor(jobID: jobID) else { return }
        let current = JobStepQueue.normalizeCopies(values["copies"] ?? 1)
        if current != copies {
            values["copies"] = copies
        }
    }

    private func performClose() {
        guard !dismissing else { return }
        appState.imageGen.cancelFluxPromptRefine()
        fluxRefineCoordinator.teardown(appState: appState)
        dismissing = true
        persistDialogSessionOnClose()
        closeDialog()
    }

    private func probeFluxPromptServices() async {
        guard BundleCapabilities.lmStudioUIEnabled else {
            fluxContext.lmStudioMounted = false
            return
        }
        let ok = await LmStudioCaptionService.shared.probeServicesIfNeeded(config: appState.config)
        appState.workers.fluxPromptTasks.markAvailable(ok)
        appState.workers.foregroundModelTasks.markAvailable(ok)
        fluxContext.lmStudioMounted = ok
    }

    private func closeDialog() {
        cleanupDialogWorkingFilesUnlessSkipped()
        appState.closeImageGenUnifiedDialog()
        dismiss()
    }

    private func cleanupDialogWorkingFilesUnlessSkipped() {
        guard !skipWorkingFileCleanupOnClose else { return }
        let debug = appState.config.bool(forKey: "debug_mode", default: false)
        InfillExportService.cleanupDialogWorkingFiles(
            values: values,
            tempRoot: appState.config.temporaryFilesDirectory,
            debugMode: debug
        )
    }

    private func handleInfillBrushBracketKey(_ keyCode: Int) -> Bool {
        guard selectedFunction == "infill", let canvas = infillCanvasHolder.canvas else { return false }
        let step = 4
        if keyCode == 33 {
            canvas.adjustBrushRadius(delta: -step)
        } else if keyCode == 30 {
            canvas.adjustBrushRadius(delta: step)
        } else {
            return false
        }
        canvas.revealBrushCursorForKeyboardAdjust()
        return true
    }

    private func raiseWindow() {
        DispatchQueue.main.async {
            guard let window = NSApp.windows.first(where: {
                $0.identifier?.rawValue == Self.windowIdentifier
            }) else { return }
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func primarySubmit() async {
        if showReplaceUpdate {
            await submit(replace: true)
        } else {
            await submit(replace: false)
        }
    }

    /// Python ``ImageGenUnifiedDialog._submit_generate_at_queue_head`` (⌥⌘↩).
    private func submitGenerateAtQueueHead() async {
        await submit(replace: false, queueAtHead: true)
    }

    private func resolvedSubmitSourcePath(for function: String) -> String? {
        let locked: String?
        switch function {
        case "expand":
            locked = lockedExpandSourcePath
        case "infill":
            locked = lockedInfillSourcePath
        default:
            locked = nil
        }
        if let locked, let path = ImageGenFunctionPrerequisites.normalizedExistingFile(locked) {
            return path
        }
        return ImageGenFunctionPrerequisites.normalizedExistingFile(values["source_image_path"] as? String)
    }

    private func infillDialogLibrarySourceCandidates() -> [String] {
        [lockedInfillSourcePath, appState.imageGenLastDialogSource(for: "infill"), activeImagePath]
            .compactMap { $0 }
    }

    private func prepareInfillSubmitExports(submitValues: inout [String: Any]) throws -> [String: Any]? {
        guard let canvas = infillCanvasHolder.canvas, canvas.hasPaintMask(), let mask = canvas.maskCGImage() else {
            StyledMessageDialog.showWarning(
                title: "Infill",
                message: "Paint a mask over the region to infill before running."
            )
            return nil
        }
        guard let source = resolvedSubmitSourcePath(for: "infill") else {
            StyledMessageDialog.showWarning(title: "Infill", message: "Infill requires an active source image.")
            return nil
        }
        let pluginMax = (pluginsByFunction["infill"] ?? [])
            .first { ($0["plugin_id"] as? String) == selectedPluginID }?["max_generation_dimension"] as? Int ?? 1024
        let maxSide = ImageGenDimLimits.effectiveMaxGenerationDimension(
            pluginMax: pluginMax,
            settings: appState.config.rawSettings()
        )
        InfillExportService.removePersistedBatch(values: submitValues)
        var exportMeta = try InfillExportService.persistPaintInfillExports(
            sourcePath: source,
            mask: mask,
            maxSide: maxSide,
            tempRoot: appState.config.temporaryFilesDirectory
        )
        if let doc = session.infillPixelmatorDocPath()?.trimmingCharacters(in: .whitespacesAndNewlines),
           !doc.isEmpty {
            let exportSource = URL(
                fileURLWithPath: exportMeta["pixelmator_doc_path"] as? String ?? ""
            ).standardizedFileURL.path
            let normalizedDoc = URL(fileURLWithPath: doc).standardizedFileURL.path
            if normalizedDoc != exportSource {
                exportMeta["pixelmator_doc_path"] = normalizedDoc
                exportMeta["pixelmator_doc_name"] = (normalizedDoc as NSString).lastPathComponent
            }
        }
        session.setInfillMaskPNGData(canvas.maskPNGData())
        return exportMeta
    }

    private func prepareRunValues(forceFluxAIJob: Bool) -> [String: Any]? {
        var submitValues = prepareSubmitValues(values)
        ImageGenPromptTextEncoding.repairPromptDictionaryFields(&submitValues)
        syncNormalizedPromptFieldsFromSubmit(into: &values, submitValues: submitValues)
        fluxContext.lmStudioMounted = BundleCapabilities.lmStudioUIEnabled
            && (
                appState.workers.foregroundModelTasks.isAvailable
                    || LmStudioCaptionService.shared.isUIAvailable
            )
        // ``fluxContext`` owns the Job AI toggle at submit; do not overwrite from stale ``values``.
        values["flux_prompt_job_with_generate"] = fluxContext.jobCheckbox
        fluxContext.promptText = submitValues["prompt"] as? String ?? ""
        fluxContext.taskKind = selectedFunction
        fluxContext.sourcePaths = selectedFunction == "edit"
            ? lockedEditSourcePaths
            : (panelSourcePath.map { [$0] } ?? [])
        fluxContext.activeBrowsePath = activeImagePath

        let prompt = (submitValues["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if prompt.isEmpty,
           !FluxPromptJob.allowEmptyPromptForFluxAIJob(context: fluxContext, force: forceFluxAIJob) {
            errorMessage = "Enter image prompt before generating an image."
            return nil
        }
        if !FluxPromptJob.applyFluxPromptJobToPrepareRunValues(
            context: fluxContext,
            config: appState.config,
            values: &submitValues,
            force: forceFluxAIJob
        ) {
            errorMessage = "Could not attach AI prompt data to the job."
            return nil
        }
        let copies = JobStepQueue.normalizeCopies(submitValues["copies"] ?? 1)
        if !FluxPromptJob.applyCopiesRandomSeedIfRequired(
            values: &submitValues,
            copyCount: copies,
            context: fluxContext
        ) {
            return nil
        }
        // Python ``sync_random_seed_setting`` / ``sync_copies_setting`` on the dialog values binding.
        if let randomSeed = submitValues["random_seed"] as? Bool {
            values["random_seed"] = randomSeed
        }
        let resolvedCopies = JobStepQueue.normalizeCopies(submitValues["copies"] ?? copies)
        if resolvedCopies != JobStepQueue.normalizeCopies(values["copies"] ?? 1) {
            values["copies"] = resolvedCopies
        }
        // Image exit runs at worker ``buildPayload`` time (per copy) so ``[L]`` can expand to new ``{{…}}`` each copy.
        ImageGenJobValuesSnapshot.applyJobQueueOnlyKeys(values: &submitValues, from: values)
        return submitValues
    }

    private func syncNormalizedPromptFieldsFromSubmit(
        into values: inout [String: Any],
        submitValues: [String: Any]
    ) {
        for key in ["prompt", "negative_prompt"] {
            if let text = submitValues[key] as? String {
                values[key] = text
            }
        }
    }

    private func normalizedDialogPromptText() -> String {
        ImageGenPromptSentenceCase.normalized(values["prompt"] as? String ?? "")
    }

    private func prepareSubmitValues(_ input: [String: Any]) -> [String: Any] {
        var out = input
        ImageGenPromptSentenceCase.flushPromptValues(&out)
        let randomSeed = out["random_seed"].map { ImageGenPipelineModes.boolFromSettingsValue($0) } ?? true
        if randomSeed {
            let seed = Int.random(in: 0...(2_147_483_647))
            out["seed"] = seed
        }
        switch selectedFunction {
        case "create":
            out.removeValue(forKey: "source_image_path")
            out.removeValue(forKey: "source_image_paths")
            out.removeValue(forKey: "_canonical_source_image_paths")
            out.removeValue(forKey: "use_custom_size")
        case "expand", "infill":
            out.removeValue(forKey: "use_custom_size")
            if let path = resolvedSubmitSourcePath(for: selectedFunction) {
                out["source_image_path"] = path
                out["source_image_paths"] = [path]
                if selectedFunction == "expand" {
                    out["_canonical_source_image_paths"] = [path]
                } else {
                    out.removeValue(forKey: "_canonical_source_image_paths")
                }
            }
        case "edit":
            // Python ``ImageGenEditDialog.collect_values``: the panel's source list is authoritative
            // (a plugin switch reloads that plugin's saved settings, which carry no sources).
            if !lockedEditSourcePaths.isEmpty {
                out["source_image_paths"] = lockedEditSourcePaths
                out["source_image_path"] = lockedEditSourcePaths[0]
                out["_canonical_source_image_paths"] = lockedEditSourcePaths
            }
            ImageGenEditCustomSizeSubmit.normalizeOptionalCustomSizeFields(&out)
        default:
            break
        }
        return out
    }

    private func restoreInfillSessionFromJobOrMask() {
        if let doc = values["pixelmator_doc_path"] as? String, !doc.isEmpty {
            session.setInfillPixelmatorDocPath(doc)
        }
        if session.infillMaskPNGData() == nil,
           let maskPath = values["pixelmator_mask_path"] as? String,
           FileManager.default.isReadableFile(atPath: maskPath),
           let paint = ImageGenInfillMath.pixelmatorMaskFileToPaintMask(maskPath) {
            let rep = NSBitmapImageRep(cgImage: paint)
            if let data = rep.representation(using: .png, properties: [:]) {
                session.setInfillMaskPNGData(data)
            }
        }
    }

    private func restoreInfillMaskFromJobValues(_ jobValues: [String: Any]) {
        if let doc = jobValues["pixelmator_doc_path"] as? String, !doc.isEmpty {
            session.setInfillPixelmatorDocPath(doc)
        }
        if let maskPath = jobValues["pixelmator_mask_path"] as? String,
           FileManager.default.isReadableFile(atPath: maskPath),
           let paint = ImageGenInfillMath.pixelmatorMaskFileToPaintMask(maskPath) {
            let rep = NSBitmapImageRep(cgImage: paint)
            if let data = rep.representation(using: .png, properties: [:]) {
                session.setInfillMaskPNGData(data)
            }
        }
    }

    private func clearSubmitNotice() {
        guard !submitNotice.isEmpty else { return }
        submitNotice = ""
    }

    private func submit(replace: Bool, forceFluxAIJob: Bool = false, queueAtHead: Bool = false) async {
        ImageGenPromptSentenceCase.commitAllPendingFieldEdits()
        errorMessage = ""
        if let plugin = (pluginsByFunction[selectedFunction] ?? []).first(where: {
            ($0["plugin_id"] as? String) == selectedPluginID
        }),
           plugin["available"] as? Bool == false {
            let reason = (plugin["unavailable_reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            errorMessage = reason?.isEmpty == false
                ? reason!
                : "The selected model is not available."
            return
        }
        guard var submitValues = prepareRunValues(forceFluxAIJob: forceFluxAIJob) else { return }
        let copies = JobStepQueue.normalizeCopies(submitValues["copies"] ?? 1)
        submitValues["copies"] = copies
        if selectedFunction == "infill" {
            do {
                guard let exportMeta = try prepareInfillSubmitExports(submitValues: &submitValues) else {
                    return
                }
                submitValues.merge(exportMeta) { _, new in new }
                let tempRoot = appState.config.temporaryFilesDirectory.path
                if let canonical = ImageGenInfillLibrarySource.resolveCanonicalReference(
                    extraCandidates: infillDialogLibrarySourceCandidates(),
                    values: submitValues,
                    tempRoot: tempRoot
                ) {
                    submitValues["_canonical_source_image_paths"] = [canonical]
                }
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
        do {
            if replace, let replaceJobID {
                if appState.imageGen.isActiveJobRemainingUpdatable(jobID: replaceJobID) {
                    try await appState.imageGen.updateActiveJobRemaining(
                        jobID: replaceJobID,
                        pluginID: selectedPluginID,
                        function: selectedFunction,
                        values: submitValues
                    )
                    submitNotice = "Job updated."
                } else {
                    try await appState.imageGen.replaceQueuedJob(
                        jobID: replaceJobID,
                        pluginID: selectedPluginID,
                        function: selectedFunction,
                        values: submitValues
                    )
                    submitNotice = "Job replaced."
                }
            } else {
                try await appState.imageGen.enqueueGeneration(
                    pluginID: selectedPluginID,
                    function: selectedFunction,
                    values: submitValues,
                    copies: copies,
                    queueAtHead: queueAtHead
                )
                let notice = ImageGenSubmitNotice.text(for: selectedFunction)
                submitNotice = notice
                appState.status.show(notice)
                appState.ensureJobsSurfaceVisible()
                if !appState.imageGen.isProcessing,
                   !appState.imageGen.queue.jobs.isEmpty,
                   !appState.imageGen.lastError.isEmpty {
                    errorMessage = appState.imageGen.lastError
                }
            }
            let dialogPrompt = values["prompt"] as? String ?? ""
            let dialogNegative = values["negative_prompt"] as? String
            let persistValues = ImageGenDialogPromptPersistence.valuesForDialogSave(
                submitValues: submitValues,
                dialogPrompt: dialogPrompt,
                negativePrompt: dialogNegative
            )
            for (key, val) in persistValues where key != "prompt" && key != "negative_prompt" {
                values[key] = val
            }
            if replace {
                adoptSubmittedFluxPromptAIJobIntoEditorValues(from: submitValues)
                adoptQueueJobEditorBaseline()
            }
            session.setValues(values, for: selectedFunction)
            session.setPluginID(selectedPluginID, for: selectedFunction)
            ImageGenPersistence.savePluginDialogSettings(
                function: selectedFunction,
                pluginID: selectedPluginID,
                values: persistValues,
                config: appState.config
            )
            persistDialogSessionOnClose()
            if closeOnGenerate {
                dismissing = true
                skipWorkingFileCleanupOnClose = true
                closeDialog()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
