import Foundation

private enum LoRAServiceTiming {
    static let workerReadyTimeout: TimeInterval = 5
}

// Types shared with UI (formerly LoRABridge.swift).
struct LoRAChoice: Identifiable, Equatable {
    var presetID: String
    var label: String
    var id: String { presetID }
}

struct LoRAPluginChoices: Equatable {
    var unsupported: Bool
    var unsupportedLabel: String
    var stackMode: Bool
    var popupMode: Bool
    var choices: [LoRAChoice]
    var selectedIDs: [String]
    var scalesByID: [String: Double]
    var catalogScalesByID: [String: Double]
    var bestGuessByID: [String: Double]
    var emptySelectionHint: String?

    var selectableChoices: [LoRAChoice] {
        choices.filter { $0.presetID != "none" }
    }

    static func unsupported(label: String = "Not available") -> LoRAPluginChoices {
        LoRAPluginChoices(
            unsupported: true,
            unsupportedLabel: label,
            stackMode: true,
            popupMode: false,
            choices: [],
            selectedIDs: [],
            scalesByID: [:],
            catalogScalesByID: [:],
            bestGuessByID: [:],
            emptySelectionHint: nil
        )
    }
}

struct LoRASettingsModel: Identifiable, Equatable {
    var modelKey: String
    var displayName: String
    var availableInLabel: String
    var id: String { modelKey }
}

struct EnableCompatibleLorasResult {
    var newlyEnabledCount: Int
    var perModel: [(displayName: String, enabledCount: Int)]
}

struct LoRACatalogEntry: Identifiable, Equatable {
    var loraID: String
    var displayName: String
    var label: String
    var hostID: String
    var scale: Double
    var bestGuess: Double
    var triggerWord: String
    var comment: String
    var referencePrompt: String
    var repoID: String
    var filename: String
    var localPath: String
    var sourcePath: String
    var safetensorsOrigin: String
    var webPageURL: String
    var installed: Bool
    var lifecycle: String
    var statusLabel: String
    var hasRecoverySource: Bool
    var registered: Bool
    var probeStateForModel: String
    var id: String { loraID }

    static func fromEntry(
        _ entry: LoRAEntry,
        modelKey: String,
        lc: [String: Any],
        draftByModel: [String: LoRAModelDraftSlice]? = nil,
        precomputedWeights: URL? = nil
    ) -> LoRACatalogEntry {
        let weights = precomputedWeights ?? LoRAPathResolver.fastLocalWeightsPath(loraID: entry.loraID, entry: entry)
        let lifecycle = LoRACatalog.lifecycleState(
            loraID: entry.loraID,
            modelKey: modelKey,
            lc: lc,
            draftByModel: draftByModel,
            installed: weights != nil
        )
        let trigger = (entry.triggerWord ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var label = LoRACatalog.baseDisplayName(entry: entry, modelKey: modelKey)
        if LoRAModelRegistry.isCrossFamily(entry: entry, modelKey: modelKey) {
            label += " *"
        }
        if !trigger.isEmpty {
            let maxLen = 30
            let shown = trigger.count > maxLen ? String(trigger.prefix(maxLen - 3)) + "..." : trigger
            label = "\(label) - Trigger: \(shown)"
        }
        let origin = (entry.safetensorsOrigin ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let webPage = (entry.webPageURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let legacySource = (entry.sourcePath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hasRecovery = !origin.isEmpty
            || !webPage.isEmpty
            || !legacySource.isEmpty
            || !entry.repoID.isEmpty
        return LoRACatalogEntry(
            loraID: entry.loraID,
            displayName: entry.displayName,
            label: label,
            hostID: entry.hostID,
            scale: entry.scale,
            bestGuess: entry.bestGuess,
            triggerWord: trigger,
            comment: entry.comment ?? "",
            referencePrompt: entry.referencePrompt ?? "",
            repoID: entry.repoID,
            filename: entry.filename,
            localPath: weights?.path ?? entry.localPath ?? "",
            sourcePath: entry.sourcePath ?? "",
            safetensorsOrigin: origin,
            webPageURL: webPage,
            installed: weights != nil,
            lifecycle: lifecycle,
            statusLabel: statusLabel(for: lifecycle),
            hasRecoverySource: hasRecovery,
            registered: true,
            probeStateForModel: LoRACatalog.probeStateForModel(entry: entry, modelKey: modelKey, lc: lc)
        )
    }

    private static func statusLabel(for lifecycle: String) -> String {
        switch lifecycle {
        case "active": return "active"
        case "installed": return "installed"
        case "uninstalled": return "uninstalled"
        case "deleted": return "deleted"
        default: return lifecycle
        }
    }
}

struct LoRARemovalInfo: Equatable {
    var displayName: String
    var sharedModelLabels: [String]
}

enum LoRADeleteMode: String {
    case unregister
    case deleteWeights = "delete_weights"
}

struct CheckLorasInstalledModel: Equatable, Identifiable {
    var modelKey: String
    var displayName: String
    var id: String { modelKey }
}

struct CheckLorasProbeChoice: Equatable, Identifiable {
    var key: String
    var label: String
    var displayName: String
    var fromDownloads: Bool
    /// Absolute weights path when provided by prescan (for selection key aliasing).
    var weightsPath: String
    var id: String { key }

    static func fromDictionary(_ dict: [String: Any]) -> CheckLorasProbeChoice? {
        guard let key = dict["key"] as? String, !key.isEmpty else { return nil }
        return CheckLorasProbeChoice(
            key: key,
            label: dict["label"] as? String ?? key,
            displayName: dict["display_name"] as? String ?? dict["label"] as? String ?? key,
            fromDownloads: dict["from_downloads"] as? Bool ?? false,
            weightsPath: dict["weights_path"] as? String ?? ""
        )
    }
}

struct CheckLorasOptions: Equatable {
    static let defaultProbePrompt = "A woman riding a bicycle on a path."

    static func normalizedProbePrompt(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? defaultProbePrompt : trimmed
    }

    static let modelScopeAll = "all"
    static let modelScopeSelected = "selected"
    static let loraScopeAll = "all"
    static let loraScopeSelected = "selected"
    static let registrationIgnorePrevious = "ignore_previous"
    static let registrationSkipRegistered = "skip_registered"
    static let registrationOnlyRegistered = "only_registered"

    var modelScope: String
    var selectedModelKeys: [String]
    var loraScope: String
    var selectedLoraKeys: [String]
    var registrationMode: String
    var probePrompt: String
    var skipUnchanged: Bool
    var checkCrossFamilies: Bool
    var removeDownloadsAfterImport: Bool

    static func fromDictionary(_ dict: [String: Any]) -> CheckLorasOptions {
        var loraScope = dict["lora_scope"] as? String ?? loraScopeAll
        let selectedLoraKeys = dict["selected_lora_keys"] as? [String] ?? []
        if loraScope == loraScopeSelected && selectedLoraKeys.isEmpty {
            loraScope = loraScopeAll
        }
        return CheckLorasOptions(
            modelScope: dict["model_scope"] as? String ?? modelScopeAll,
            selectedModelKeys: dict["selected_model_keys"] as? [String] ?? [],
            loraScope: loraScope,
            selectedLoraKeys: selectedLoraKeys,
            registrationMode: dict["registration_mode"] as? String ?? registrationIgnorePrevious,
            probePrompt: normalizedProbePrompt(dict["probe_prompt"] as? String ?? ""),
            skipUnchanged: dict["skip_unchanged"] as? Bool ?? true,
            checkCrossFamilies: dict["check_cross_families"] as? Bool ?? true,
            removeDownloadsAfterImport: dict["remove_downloads_after_import"] as? Bool ?? false
        )
    }

    func bridgeDictionary() -> [String: Any] {
        [
            "model_scope": modelScope,
            "selected_model_keys": selectedModelKeys,
            "lora_scope": loraScope,
            "selected_lora_keys": selectedLoraKeys,
            "registration_mode": registrationMode,
            "probe_prompt": Self.normalizedProbePrompt(probePrompt),
            "skip_unchanged": skipUnchanged,
            "check_cross_families": checkCrossFamilies,
            "remove_downloads_after_import": removeDownloadsAfterImport,
        ]
    }

    /// Probe plan keys for on-disk weights paths (``path:<standardized>``), matching prescan choices.
    static func selectedLoraKeys(forWeightPaths paths: [String]) -> [String] {
        paths.map { path in
            "path:\((path as NSString).standardizingPath)"
        }
    }

    /// Applies a one-shot launch selection while keeping persisted registration/probe options.
    func applyingLaunchSelection(
        _ selection: CheckLorasLaunchSelection,
        choices: [CheckLorasProbeChoice],
        installedModelKeys: [String]
    ) -> CheckLorasOptions {
        var merged = self
        let standardized = (selection.weightsPath as NSString).standardizingPath
        let pathAliases: Set<String> = [
            selection.weightsPath,
            standardized,
            "path:\(selection.weightsPath)",
            "path:\(standardized)",
        ]
        let matchedKey = choices.first { choice in
            if pathAliases.contains(choice.key) { return true }
            let weights = choice.weightsPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !weights.isEmpty else { return false }
            let stdWeights = (weights as NSString).standardizingPath
            return pathAliases.contains(weights)
                || pathAliases.contains(stdWeights)
                || pathAliases.contains("path:\(weights)")
                || pathAliases.contains("path:\(stdWeights)")
        }?.key ?? "path:\(standardized)"

        if installedModelKeys.contains(selection.modelKey) {
            merged.modelScope = Self.modelScopeSelected
            merged.selectedModelKeys = [selection.modelKey]
        }
        merged.loraScope = Self.loraScopeSelected
        merged.selectedLoraKeys = [matchedKey]
        merged.probePrompt = Self.normalizedProbePrompt(selection.probePrompt)
        return merged
    }
}

/// Transient Test LoRAs scope after LoRA add/edit (not written until the user runs Test LoRAs).
struct CheckLorasLaunchSelection: Equatable {
    var modelKey: String
    var weightsPath: String
    var probePrompt: String
}

struct CheckLorasPrescanResult: Equatable {
    var choices: [CheckLorasProbeChoice]
    var installedModels: [CheckLorasInstalledModel]
    var savedOptions: CheckLorasOptions
}

struct CheckLorasPrepareResult: Equatable {
    var success: Bool
    var cancelled: Bool
    var nothingToProbe: Bool
    var message: String?
}

struct CheckLorasRunResult: Equatable {
    var cancelled: Bool
    var probesDone: Int
    var resultsText: String
    var reportPaths: [String]
    /// Set when cross-family probes fail because CNN compare could not run in the imagegen venv.
    var probeCnnUserWarning: String
}

/// Native LoRA catalog + settings; Python subprocess only for import / Check LoRAs probes.
@MainActor
final class LoRAService {
    private weak var config: AppConfig?
    private var catalogStore: LoRACatalogStore?
    private let opsWorker = PythonNDJSONWorker(module: "imagegen_plugins.lora_ops_worker")

    init(config: AppConfig?) {
        self.config = config
        if let config {
            catalogStore = LoRACatalogStore(paths: config.profilePaths)
        }
    }

    func bind(config: AppConfig) {
        self.config = config
        catalogStore = LoRACatalogStore(paths: config.profilePaths)
    }

    var isAvailable: Bool {
        guard BundleCapabilities.imageGenUIEnabled else { return false }
        return config != nil
    }

    var pythonOpsAvailable: Bool {
        guard let config else { return false }
        return ImageGenPythonBundle.rootURL() != nil
            && ImageGenPluginAvailability.venvPythonReady(config: config)
    }

    static let workerReadyTimeout: TimeInterval = LoRAServiceTiming.workerReadyTimeout

    func waitUntilAvailable(timeout: TimeInterval = LoRAServiceTiming.workerReadyTimeout) async -> Bool {
        if isAvailable { return true }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if isAvailable { return true }
        }
        return isAvailable
    }

    func shutdown() {
        Task { await opsWorker.shutdown() }
    }

    private func store() throws -> LoRACatalogStore {
        guard let catalogStore else { throw BridgeError.workerMessage("LoRA catalog is not configured.") }
        return catalogStore
    }

    private var didAttemptPythonCatalogMigration = false

    /// Runs Python ``migrate_lora_catalog`` once when the on-disk file predates disk-first schema.
    func ensureCatalogMigrated() async throws {
        let store = try store()
        let lc = store.load()
        guard LoRACatalogSettings.needsPythonDiskFirstMigration(lc) else { return }
        guard pythonOpsAvailable else { return }
        guard !didAttemptPythonCatalogMigration else { return }
        didAttemptPythonCatalogMigration = true
        _ = try await opsRequest(["command": "migrate_catalog"])
        store.invalidateCache()
    }

    private func loadCatalog() async throws -> [String: Any] {
        try await ensureCatalogMigrated()
        return try store().load()
    }

    private func ensureOpsWorker() async throws {
        guard pythonOpsAvailable, let config else { throw BridgeError.pythonUnavailable }
        guard let env = PythonLocator.resolve(profilePath: nil, config: config) else {
            throw BridgeError.pythonUnavailable
        }
        await opsWorker.bind(environment: env)
    }

    private func opsRequest(
        _ command: [String: Any],
        awaitFinalResult: Bool = false,
        onProgress: PythonNDJSONWorker.ProgressHandler? = nil
    ) async throws -> [String: Any] {
        try await ensureOpsWorker()
        return try await opsWorker.send(command, awaitFinalResult: awaitFinalResult, onProgress: onProgress)
    }

    func settingsModels() async throws -> [LoRASettingsModel] {
        return LoRAModelRegistry.modelsForSettings().map {
            LoRASettingsModel(
                modelKey: $0.modelKey,
                displayName: $0.displayName.split(separator: "/").last.map(String.init) ?? $0.displayName,
                availableInLabel: LoRAModelRegistry.availableInLabel(modelKey: $0.modelKey)
            )
        }
    }

    func settingsEntries(
        modelKey: String,
        hideUninstalled: Bool,
        draftByModel: [String: LoRAModelDraftSlice]
    ) async throws -> (
        entries: [LoRACatalogEntry],
        discoveredEntries: [LoRACatalogEntry],
        enabledIDs: [String],
        deletedIDs: [String],
        catalog: [String: Any]
    ) {
        let lc = try await loadCatalog()
        let slice = modelSlice(modelKey: modelKey, lc: lc, draftByModel: draftByModel)
        return await Task.detached(priority: .userInitiated) {
            let settingsEntries = LoRACatalog.settingsEntries(lc: lc, modelKey: modelKey, draftByModel: draftByModel)
            var weightsByID: [String: URL] = [:]
            for entry in settingsEntries {
                if weightsByID[entry.loraID] == nil,
                   let url = LoRAPathResolver.fastLocalWeightsPath(loraID: entry.loraID, entry: entry) {
                    weightsByID[entry.loraID] = url
                }
            }
            let entries = settingsEntries
                .map {
                    LoRACatalogEntry.fromEntry(
                        $0,
                        modelKey: modelKey,
                        lc: lc,
                        draftByModel: draftByModel,
                        precomputedWeights: weightsByID[$0.loraID]
                    )
                }
                .filter { !hideUninstalled || $0.lifecycle != "uninstalled" }
            return (entries, [], slice.enabledIDs, slice.deletedIDs, lc)
        }.value
    }

    func settingsDownloadedEntries(
        savedEntries: [LoRACatalogEntry],
        catalog: [String: Any]? = nil
    ) async throws -> [LoRACatalogEntry] {
        let lc: [String: Any]
        if let catalog {
            lc = catalog
        } else {
            lc = try await loadCatalog()
        }
        return await Task.detached(priority: .utility) {
            Self.discoverDiskEntries(lc: lc, savedPaths: savedEntries)
        }.value
    }

    private func modelSlice(
        modelKey: String,
        lc: [String: Any],
        draftByModel: [String: LoRAModelDraftSlice]
    ) -> LoRACatalogSettings.ModelSlice {
        if let draft = draftByModel[modelKey] {
            return LoRACatalogSettings.ModelSlice(
                enabledIDs: draft.enabledIDs,
                deletedIDs: draft.deletedIDs
            )
        }
        return LoRACatalogSettings.modelState(lc: lc, modelKey: modelKey)
    }

    func saveCatalogState(modelKey: String, byModel: [String: LoRAModelDraftSlice]) async throws {
        let store = try store()
        LoRACatalogPersistence.saveCatalogState(byModel: byModel, store: store)
        if !modelKey.isEmpty, let config {
            config.setImagegenLoraModelKey(modelKey)
        }
    }

    /// Enable every probe-pass LoRA on each Settings → LoRA base model (Create-menu checkboxes).
    func enableCompatibleLorasForAllModels() async throws -> EnableCompatibleLorasResult {
        let store = try store()
        let lc = store.load()
        var byModel: [String: LoRAModelDraftSlice] = [:]
        var newlyEnabled = 0
        var perModel: [(displayName: String, enabledCount: Int)] = []
        for model in LoRAModelRegistry.modelsForSettings() {
            let modelKey = model.modelKey
            let slice = LoRACatalogSettings.modelState(lc: lc, modelKey: modelKey)
            let deleted = Set(slice.deletedIDs)
            let compatible = LoRACatalog.enableableLoraIDsForSettingsModel(lc: lc, modelKey: modelKey)
                .filter { !deleted.contains($0) }
            let previous = Set(slice.enabledIDs)
            newlyEnabled += Set(compatible).subtracting(previous).count
            byModel[modelKey] = LoRAModelDraftSlice(
                enabledIDs: compatible,
                deletedIDs: slice.deletedIDs
            )
            let label = model.displayName.split(separator: "/").last.map(String.init) ?? model.displayName
            perModel.append((displayName: label, enabledCount: compatible.count))
        }
        LoRACatalogPersistence.saveCatalogState(byModel: byModel, store: store)
        return EnableCompatibleLorasResult(newlyEnabledCount: newlyEnabled, perModel: perModel)
    }

    func choicesForPlugin(pluginID: String, values: [String: Any]) async throws -> LoRAPluginChoices {
        guard let plugin = ImageGenPluginCatalog.plugin(pluginID: pluginID) else {
            return LoRAPluginChoices.unsupported(label: "LoRA not supported")
        }
        guard plugin.loraHostID != nil else {
            return LoRAPluginChoices.unsupported(label: "LoRA not supported with this model")
        }
        let lc = try await loadCatalog()
        let pairs = LoRACatalog.choicesForPlugin(plugin: plugin, lc: lc)
        let choices = pairs.map { LoRAChoice(presetID: $0.id, label: $0.label) }
        let selected = LoRAJobSnapshot.effectiveLoraIDs(from: values, pipelineID: plugin.pipelineID)
        let scales = Self.doubleMap(from: values["mflux_lora_scales_by_id"])
        var catalogScales: [String: Double] = [:]
        var bestGuess: [String: Double] = [:]
        for choice in choices where choice.presetID != "none" {
            if let entry = LoRACatalog.getEntry(loraID: choice.presetID, lc: lc) {
                catalogScales[choice.presetID] = entry.scale
                bestGuess[choice.presetID] = entry.bestGuess
            }
        }
        let selectable = choices.filter { $0.presetID != "none" }
        let hostID = plugin.loraHostID
        let stackMode = hostID != nil && hostID != LoRAHostRegistry.sd15
        let popupMode = hostID != nil
        return LoRAPluginChoices(
            unsupported: false,
            unsupportedLabel: "",
            stackMode: stackMode,
            popupMode: popupMode,
            choices: choices,
            selectedIDs: selected,
            scalesByID: scales,
            catalogScalesByID: catalogScales,
            bestGuessByID: bestGuess,
            emptySelectionHint: selectable.isEmpty
                ? "No LoRAs in the Create menu. Add LoRA files and run Test LoRAs in Settings → LoRA."
                : nil
        )
    }

    func selectedDisplayText(pluginID: String, selectedIDs: [String], scalesByID: [String: Double]) async throws -> String {
        let lc = try await loadCatalog()
        let names: [String] = selectedIDs.compactMap { id in
            guard id != "none", let entry = LoRACatalog.getEntry(loraID: id, lc: lc) else { return nil }
            let scale = scalesByID[id] ?? entry.scale
            return "\(entry.displayName) (\(scale))"
        }
        return names.joined(separator: " + ")
    }

    func updateEntryScales(pluginID: String, scalesByID: [String: Double]) async throws {
        let store = try store()
        var lc = try await loadCatalog()
        var overrides = LoRACatalogSettings.entryOverrides(from: lc)
        for (lid, scale) in scalesByID {
            var slice = overrides[lid] ?? [:]
            slice["scale"] = scale
            overrides[lid] = slice
        }
        lc[LoRACatalogSettings.entryOverridesKey] = overrides
        store.save(lc)
    }

    func exifLabelFromValues(pluginID: String, values: [String: Any]) async throws -> String? {
        guard let plugin = ImageGenPluginCatalog.plugin(pluginID: pluginID) else { return nil }
        let ids = LoRAJobSnapshot.effectiveLoraIDs(from: values, pipelineID: plugin.pipelineID)
        if ids.isEmpty {
            return ImageGenExifCommentFormatting.loraNameForExifFromValues(
                values: values,
                pipelineID: plugin.pipelineID,
                loraHostID: plugin.loraHostID
            )
        }
        let lc = try await loadCatalog()
        var labels: [String] = []
        for (index, loraID) in ids.enumerated() {
            let name = LoRACatalog.getEntry(loraID: loraID, lc: lc)?.displayName ?? loraID
            let scale = ImageGenExifCommentFormatting.loraScaleForExif(
                values: values,
                presetID: loraID,
                index: index
            )
            labels.append("\(name) [\(ImageGenExifCommentFormatting.formatExifLoraWeight(scale))]")
        }
        if labels.isEmpty { return nil }
        if labels.count == 1 { return labels[0] }
        return labels.joined(separator: " + ")
    }

    func matchExif(pluginID: String, exifLoraName: String) async throws -> [String: Any]? {
        guard let plugin = ImageGenPluginCatalog.plugin(pluginID: pluginID) else { return nil }
        let lc = try await loadCatalog()
        let (ids, scales) = LoRAExifMatch.match(loraText: exifLoraName, plugin: plugin, lc: lc)
        if ids.isEmpty { return nil }
        var out: [String: Any] = ["ids": ids]
        if !scales.isEmpty { out["scales_by_id"] = scales }
        return out
    }

    func getEntry(loraID: String, modelKey: String) async throws -> LoRACatalogEntry? {
        let lc = try await loadCatalog()
        guard let entry = LoRACatalog.getEntry(loraID: loraID, lc: lc) else { return nil }
        return LoRACatalogEntry.fromEntry(entry, modelKey: modelKey, lc: lc)
    }

    func validateSource(path: String, modelKey: String) async throws -> [String: Any] {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ["valid": false, "error": "Choose a .safetensors file."]
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            return ["valid": false, "error": "File is not readable."]
        }
        guard url.pathExtension.lowercased() == "safetensors" else {
            return ["valid": false, "error": "Expected a .safetensors file."]
        }

        let lc = try await loadCatalog()
        let hostID = LoRAModelRegistry.hostID(forModelKey: modelKey) ?? ""
        let users = LoRAUserEntries.entries(from: lc)

        var out: [String: Any] = [
            "valid": true,
            "display_path": url.path,
            "path": url.path,
        ]

        if let existing = LoRAUserEntries.findUserLoraForSource(path: url, hostID: hostID, entries: users) {
            out["reusing"] = true
            out["reuse_lora_id"] = existing.loraID
            out["display_name"] = existing.displayName
            out["trigger_word"] = existing.triggerWord ?? ""
            out["best_guess"] = existing.bestGuess
            out["comment"] = existing.comment ?? ""
            out["reference_prompt"] = existing.referencePrompt ?? ""
            out["safetensors_origin"] = existing.safetensorsOrigin ?? ""
            out["web_page_url"] = existing.webPageURL ?? ""
            return out
        }

        out["reusing"] = false
        out["display_name"] = LoRAUserEntries.displayName(from: url)
        // Do not guess trigger from filename; only embedded safetensors metadata when present.
        if let trigger = LoRASafetensorsMetadata.triggerWord(fromFile: url.path),
           !trigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            out["trigger_word"] = trigger
        }
        let provenance = LoRAFileProvenance.provenanceSuggestions(for: url.path)
        if let origin = provenance.safetensorsOrigin {
            out["safetensors_origin"] = origin
        }
        if let page = provenance.webPageURL {
            out["web_page_url"] = page
        }
        return out
    }

    func saveMetadata(
        loraID: String,
        displayName: String,
        triggerWord: String,
        bestGuess: Double,
        comment: String,
        referencePrompt: String,
        repoID: String,
        filename: String,
        sourcePath: String,
        safetensorsOrigin: String,
        webPageURL: String
    ) async throws {
        var tw = triggerWord
        var c = comment
        var r = referencePrompt
        ImageGenPromptSentenceCase.flushLoraMetadataStrings(
            triggerWord: &tw,
            comment: &c,
            referencePrompt: &r
        )
        let originNorm = LoRAURLValidation.normalizedHTTPURL(safetensorsOrigin)
        let webNorm = LoRAURLValidation.normalizedHTTPURL(webPageURL)
        if !safetensorsOrigin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, originNorm == nil {
            throw BridgeError.workerMessage("Safetensors origin must be a valid http or https URL.")
        }
        if !webPageURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, webNorm == nil {
            throw BridgeError.workerMessage("Web page must be a valid http or https URL.")
        }
        let store = try store()
        var lc = try await loadCatalog()
        guard let raw = (lc[LoRACatalogSettings.userEntriesKey] as? [String: Any])?[loraID] as? [String: Any],
              var entry = LoRAEntry.fromDictionary(raw) else {
            throw BridgeError.workerMessage("LoRA \"\(loraID)\" was not found.")
        }
        entry.displayName = displayName
        entry.triggerWord = tw.isEmpty ? nil : tw
        entry.bestGuess = bestGuess
        entry.comment = c.isEmpty ? nil : c
        entry.referencePrompt = r.isEmpty ? nil : r
        entry.safetensorsOrigin = originNorm
        entry.webPageURL = webNorm
        if !repoID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            entry.repoID = repoID
        }
        if !filename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            entry.filename = filename
        }
        try applyLoRALocationField(sourcePath, to: &entry)
        var users = lc[LoRACatalogSettings.userEntriesKey] as? [String: Any] ?? [:]
        var merged = LoRAEntry.mergedUserEntryDictionary(entry: entry, preserving: raw)
        // Optional fields omitted from `toDictionary()` when nil; persist clears like Python updates.
        merged["trigger_word"] = tw
        merged["comment"] = c
        merged["reference_prompt"] = r
        merged["safetensors_origin"] = originNorm ?? ""
        merged["web_page_url"] = webNorm ?? ""
        if let local = entry.localPath, !local.isEmpty {
            merged["local_path"] = local
        } else if sourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged["local_path"] = ""
        }
        if let source = entry.sourcePath, !source.isEmpty {
            merged["source_path"] = source
        } else if sourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged["source_path"] = ""
        }
        if !entry.filename.isEmpty {
            merged["filename"] = entry.filename
        }
        users[loraID] = merged
        lc[LoRACatalogSettings.userEntriesKey] = users
        store.save(lc)
    }

    private func applyLoRALocationField(_ location: String, to entry: inout LoRAEntry) throws {
        let trimmed = location.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            entry.sourcePath = nil
            entry.localPath = nil
            return
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            entry.sourcePath = trimmed
            return
        }
        let expanded = SettingsPathValidation.expandedPath(trimmed)
        guard !expanded.isEmpty else {
            throw BridgeError.workerMessage("Enter a valid path to .safetensors weights.")
        }
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        guard LoRAPathResolver.weightsFileIsValid(url) else {
            throw BridgeError.workerMessage("LoRA weights file was not found or is not a valid .safetensors file.")
        }
        entry.localPath = url.path
        entry.sourcePath = url.path
        let leaf = url.lastPathComponent
        if !leaf.isEmpty {
            entry.filename = leaf
        }
    }

    func importLora(
        payload: [String: Any],
        onProgress: @escaping @Sendable (String, Int, Int) -> Void
    ) async throws -> [String: Any] {
        var cmd = payload
        ImageGenPromptSentenceCase.flushLoraImportPayload(&cmd)
        cmd["command"] = "import_lora"
        let result = try await opsRequest(cmd, awaitFinalResult: true) { message in
            let activity = message["activity"] as? String ?? ""
            let step = (message["step"] as? NSNumber)?.intValue ?? 0
            let maximum = (message["maximum"] as? NSNumber)?.intValue ?? 1
            onProgress(activity, step, maximum)
        }
        catalogStore?.invalidateCache()
        return result
    }

    func cancelImport() async throws {
        _ = try await opsRequest(["command": "cancel_import"])
    }

    func install(loraID: String, modelKey: String) async throws {
        _ = modelKey
        let store = try store()
        guard let config else { throw BridgeError.workerMessage("LoRA catalog is not configured.") }
        try await LoRAInstallService.install(loraID: loraID, store: store, config: config)
    }

    func loraRemovalInfo(loraID: String) async throws -> LoRARemovalInfo {
        let result = try await opsRequest([
            "command": "lora_removal_info",
            "lora_id": loraID,
        ])
        return LoRARemovalInfo(
            displayName: result["display_name"] as? String ?? loraID,
            sharedModelLabels: result["shared_model_labels"] as? [String] ?? []
        )
    }

    func diskModelSlice(modelKey: String) async throws -> LoRAModelDraftSlice {
        let lc = try await loadCatalog()
        let slice = LoRACatalogSettings.modelState(lc: lc, modelKey: modelKey)
        return LoRAModelDraftSlice(enabledIDs: slice.enabledIDs, deletedIDs: slice.deletedIDs)
    }

    func delete(loraID: String, modelKey: String, mode: LoRADeleteMode) async throws {
        let store = try store()
        var lc = try await loadCatalog()
        switch mode {
        case .unregister:
            if LoRAEntry.isUserLoraID(loraID) {
                LoRACatalogSettings.purgeUserLoraSettings(loraID: loraID, in: &lc)
            } else {
                LoRACatalogSettings.hideCatalogLoraFromModel(loraID: loraID, modelKey: modelKey, in: &lc)
            }
        case .deleteWeights:
            if LoRAEntry.isUserLoraID(loraID),
               let entry = LoRACatalog.getEntry(loraID: loraID, lc: lc),
               let path = entry.localPath
            {
                try? FileManager.default.removeItem(atPath: (path as NSString).expandingTildeInPath)
            }
            if LoRAEntry.isUserLoraID(loraID) {
                LoRACatalogSettings.purgeUserLoraSettings(loraID: loraID, in: &lc)
            } else {
                LoRACatalogSettings.hideCatalogLoraFromModel(loraID: loraID, modelKey: modelKey, in: &lc)
            }
        }
        store.save(lc)
    }

    func findChoices() async throws -> [[String: Any]] {
        let store = try store()
        let lc = store.load()
        let profilePaths = config?.profilePaths ?? ProfilePaths(profilePath: nil)
        let choices = await Task.detached(priority: .userInitiated) {
            LoRAFindChoicesDiscovery.discover(lc: lc, profilePaths: profilePaths)
        }.value
        return LoRAFindChoicesDiscovery.bridgeDictionaries(from: choices)
    }

    func findOrigin(loraID: String) async throws -> [String: Any] {
        try await opsRequest(["command": "find_origin", "lora_id": loraID], awaitFinalResult: true)
    }

    func saveUserPreset() async throws {}
    func applyUserPreset() async throws {}
    func restoreRecommendations(modelKey: String) async throws { _ = modelKey }

    func checkLorasPrescan() async throws -> CheckLorasPrescanResult {
        let result = try await opsRequest(["command": "check_loras_prescan"])
        let choices = (result["choices"] as? [[String: Any]] ?? []).compactMap(CheckLorasProbeChoice.fromDictionary)
        let installed = (result["installed_models"] as? [[String: Any]] ?? []).compactMap { dict -> CheckLorasInstalledModel? in
            guard let key = dict["model_key"] as? String else { return nil }
            return CheckLorasInstalledModel(modelKey: key, displayName: dict["display_name"] as? String ?? key)
        }
        let saved = CheckLorasOptions.fromDictionary(result["saved_options"] as? [String: Any] ?? [:])
        return CheckLorasPrescanResult(
            choices: Self.checkLorasOptionsSortedChoices(choices),
            installedModels: Self.checkLorasOptionsSortedModels(installed),
            savedOptions: saved
        )
    }

    private static func checkLorasOptionsSortedChoices(_ choices: [CheckLorasProbeChoice]) -> [CheckLorasProbeChoice] {
        choices.sorted {
            $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending
        }
    }

    private static func checkLorasOptionsSortedModels(_ models: [CheckLorasInstalledModel]) -> [CheckLorasInstalledModel] {
        models.sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }

    func checkLorasPrepare(options: CheckLorasOptions) async throws -> CheckLorasPrepareResult {
        let result = try await opsRequest(
            ["command": "check_loras_prepare", "options": options.bridgeDictionary()],
            awaitFinalResult: true
        )
        return CheckLorasPrepareResult(
            success: result["success"] as? Bool ?? false,
            cancelled: result["cancelled"] as? Bool ?? false,
            nothingToProbe: result["nothing_to_probe"] as? Bool ?? false,
            message: result["message"] as? String
        )
    }

    func checkLorasRun(
        options: CheckLorasOptions,
        onProgress: @escaping @Sendable ([String: Any]) -> Void
    ) async throws -> CheckLorasRunResult {
        let result = try await opsRequest(
            ["command": "check_loras_run", "options": options.bridgeDictionary()],
            awaitFinalResult: true,
            onProgress: onProgress
        )
        catalogStore?.invalidateCache()
        return CheckLorasRunResult(
            cancelled: result["cancelled"] as? Bool ?? false,
            probesDone: (result["probes_done"] as? NSNumber)?.intValue ?? 0,
            resultsText: result["results_text"] as? String ?? "",
            reportPaths: result["report_paths"] as? [String] ?? [],
            probeCnnUserWarning: (result["probe_cnn_user_warning"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    func checkLorasCancel() async throws {
        try await ensureOpsWorker()
        try await opsWorker.writeCommand(["command": "check_loras_cancel"])
    }

    func checkLorasProbeHistoryCount() async throws -> Int {
        let result = try await opsRequest([
            "command": "check_loras_clear_probe_history",
            "dry_run": true,
        ])
        return (result["count_before"] as? NSNumber)?.intValue ?? 0
    }

    func checkLorasClearProbeHistory() async throws -> Int {
        let result = try await opsRequest(["command": "check_loras_clear_probe_history"])
        catalogStore?.invalidateCache()
        return (result["removed"] as? NSNumber)?.intValue ?? 0
    }

    private nonisolated static func discoverDiskEntries(
        lc: [String: Any],
        savedPaths: [LoRACatalogEntry]
    ) -> [LoRACatalogEntry] {
        var registered = LoRAWeightsIdentity.registeredWeightPaths(lc: lc)
        for entry in savedPaths {
            let path = entry.localPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { continue }
            registered.insert(URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path)
        }
        let orphans = LoRAFindChoicesDiscovery.downloadsOrphanChoices(registeredPaths: registered)
        return orphans.map { choice in
            let path = choice.weightsPath
            let name = choice.displayName
            let fileName = URL(fileURLWithPath: path).lastPathComponent
            return LoRACatalogEntry(
                loraID: choice.key,
                displayName: name,
                label: name,
                hostID: "",
                scale: 1,
                bestGuess: 1,
                triggerWord: choice.triggerWord,
                comment: "",
                referencePrompt: "",
                repoID: "",
                filename: fileName,
                localPath: path,
                sourcePath: path,
                safetensorsOrigin: "",
                webPageURL: "",
                installed: true,
                lifecycle: "discovered",
                statusLabel: "Needs setup",
                hasRecoverySource: false,
                registered: false,
                probeStateForModel: "unknown"
            )
        }
    }

    private static func doubleMap(from raw: Any?) -> [String: Double] {
        guard let dict = raw as? [String: Any] else { return [:] }
        var out: [String: Double] = [:]
        for (key, value) in dict {
            if let n = value as? NSNumber { out[key] = n.doubleValue }
            else if let d = value as? Double { out[key] = d }
        }
        return out
    }
}

/// Back-compat alias while call sites migrate.
typealias LoRABridge = LoRAService
