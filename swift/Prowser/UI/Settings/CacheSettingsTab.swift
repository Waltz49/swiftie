import SwiftUI

@MainActor
struct CacheSettingsTab: View {
    @Environment(AppState.self) private var appState
    @State private var totals = CacheManagementService.CacheTotals(
        thumbnails: 0,
        metadata: 0,
        imageRecognition: 0,
        searchModels: 0
    )
    @State private var statusMessage = ""
    @State private var sourceDirectories = ""
    @State private var backgroundEnabled = false
    @State private var gatherThumbnails = true
    @State private var extractFaces = false
    @State private var indexingAvailable = false
    @State private var faceIndexingAvailable = false
    @State private var isScrubbing = false

    var body: some View {
        SettingsTabScrollContainer {
            VStack() {
                Text("Caches").font(.title2)

                SettingsSection(title: "Cache Controls") {
                    HStack {
                        Text(totalsLabel)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Button { refreshTotals() } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .help("Refresh cache information")
                    }

                    HStack(spacing: 8) {
                        cacheButton("Clear Thumbs") { clearThumbnails() }
                        cacheButton("Clear Image Rec") { clearImageRecognition() }
                        if FaceRecognitionCapabilities.facesUIEnabled(launchOptions: appState.launchOptions) {
                            cacheButton("Clear Face") { clearFaceCache() }
                        }
                        cacheButton("Scrub", disabled: isScrubbing || CacheScrubRunner.isRunning) {
                            scrubCaches()
                        }
                    }
                    Button("Clear All") { clearAll() }
                        .buttonStyle(.bordered)
                    Button("Rescan Pref Strings") { rescanPreferenceStrings() }
                        .buttonStyle(.bordered)
                        .help("Rebuild the Preferences sidebar search index from dialog labels")
                    Text("This may temporarily slow down the application as caches are rebuilt.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                SettingsSection(title: "Background Processing") {
                    SettingsPreferencePanel {
                        SettingsPreferenceToggleRow(
                            title: "Gather thumbnails while idle",
                            subtitle: "While idle, cache thumbnails for favorites, recent folders, and the current directory.",
                            isOn: $gatherThumbnails
                        )
                        .help("Cache thumbnails for uncached images in favorites, recent folders, and the current directory.")
                        .onChange(of: gatherThumbnails) { _, on in
                            appState.backgroundImageRecognition.setGatherThumbnails(on)
                        }
                        SettingsPreferenceToggleRow(
                            title: "Gather CLIP and CNN image data while idle",
                            subtitle: "While idle, build CLIP and CNN feature caches for favorites, recent folders, and the current directory.",
                            isOn: $backgroundEnabled
                        )
                        .disabled(!indexingAvailable)
                        .help(
                            indexingAvailable
                                ? "Pre-compute CLIP and CNN features for similarity and text search. Idle thumbnail gathering finishes first; then CLIP/CNN and face run one batch at a time."
                                : "Install search models (⌘K / ⌘F or Settings → Models for Search) to enable idle CLIP/CNN collection."
                        )
                        .onChange(of: backgroundEnabled) { _, on in
                            appState.backgroundImageRecognition.setEnabled(on)
                        }
                        if FaceRecognitionCapabilities.facesUIEnabled(launchOptions: appState.launchOptions) {
                            VStack(alignment: .leading, spacing: 0) {
                                SettingsPreferenceToggleRow(
                                    title: "Gather face data while idle",
                                    subtitle: "While idle, extract and cache face encodings for favorites, recent folders, and the current directory.",
                                    isOn: $extractFaces
                                )
                                .disabled(!faceIndexingAvailable)
                                .help(
                                    faceIndexingAvailable
                                        ? "Pre-compute face encodings for known-person search. Idle thumbnail gathering finishes first; then face and CLIP/CNN run one batch at a time."
                                        : "Install face recognition models (Settings → Face Recognition) to enable idle face collection."
                                )
                                .onChange(of: extractFaces) { _, on in
                                    appState.backgroundImageRecognition.setExtractFaces(on)
                                }
                                if !faceIndexingAvailable {
                                    HStack(spacing: 0) {
                                        Text("Face Recognition libraries are not installed. ")
                                        Button("download") {
                                            downloadFaceModels()
                                        }
                                        .buttonStyle(.plain)
                                        .underline()
                                        .foregroundStyle(Color.accentColor)
                                        .font(.callout)
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, 20)
                                    .padding(.trailing, 20)
                                    .padding(.top, -4)
                                    .padding(.bottom, 10)
                                }
                            }
                        }
                    }
                    Text(backgroundProcessingStatusBarNote)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(SettingsDialogChrome.groupBoxTitle)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(footerNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }

                if appState.config.bool(forKey: "debug_mode") {
                    SettingsSection(title: "Source Directories") {
                        Text(sourceDirectories)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }

                if !statusMessage.isEmpty {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .onAppear {
            refreshTotals()
            loadSourceDirectories()
            reloadBackgroundSettings()
        }
        .onReceive(NotificationCenter.default.publisher(for: .imageRecognitionModelsInstalled)) { _ in
            reloadBackgroundSettings()
        }
        .onReceive(NotificationCenter.default.publisher(for: .faceModelsInstalled)) { _ in
            reloadBackgroundSettings()
        }
        .onChange(of: appState.backgroundImageRecognition.isProcessing) { _, _ in
            reloadIndexingAvailability()
        }
    }

    private func reloadBackgroundSettings() {
        reloadIndexingAvailability()
        backgroundEnabled = appState.config.bool(forKey: "background_clip_enabled", default: false)
        gatherThumbnails = appState.config.bool(forKey: "background_clip_gather_thumbnails", default: true)
        extractFaces = appState.config.bool(forKey: "background_clip_extract_faces", default: false)
    }

    private func reloadIndexingAvailability() {
        indexingAvailable = BackgroundImageRecognitionController.indexingAvailable(appState: appState)
        faceIndexingAvailable = FaceRecognitionCapabilities.faceFeaturesAvailable(
            profile: appState.config.profilePaths
        )
        appState.backgroundImageRecognition.applyEnabledFromSettings()
    }

    private var backgroundProcessingStatusBarNote: String {
        "Click the right side of the status bar to enable or disable background metadata extraction."
    }

    private var footerNote: String {
        "Idle thumbnail gathering finishes first; then CLIP, CNN, and faces run one batch at a time. May use battery."
    }

    private var totalsLabel: String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let thumbs = formatter.string(fromByteCount: totals.thumbnails)
        let meta = formatter.string(fromByteCount: totals.metadata)
        let ir = formatter.string(fromByteCount: totals.imageRecognition)
        let models = formatter.string(fromByteCount: totals.searchModels)
        let total = formatter.string(fromByteCount: totals.total)
        if totals.searchModels > 0 {
            return "Total \(total): \(thumbs) Thumbs, \(meta) Metadata, \(ir) Image Rec, \(models) Models"
        }
        return "Total \(total): \(thumbs) Thumbs, \(meta) Metadata, \(ir) Image Rec"
    }

    private func cacheButton(
        _ title: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(title, action: action)
            .buttonStyle(.bordered)
            .disabled(disabled)
    }

    private var preferencesWindow: NSWindow? {
        KeyboardHandlerController.visiblePreferencesWindow()
    }

    private func refreshTotals() {
        totals = CacheManagementService.cacheTotals(paths: appState.config.profilePaths)
        loadSourceDirectories()
    }

    private func loadSourceDirectories() {
        sourceDirectories = CacheManagementService.cacheSourceDirectories(paths: appState.config.profilePaths).joined(separator: "\n")
    }

    private func clearThumbnails() {
        guard confirm("Clear Thumbnail Cache", "This will clear only the thumbnail cache.") else { return }
        Task { @MainActor in
            await appState.backgroundImageRecognition.suspendAndWaitUntilBackgroundIdleStopped()
            defer {
                appState.backgroundImageRecognition.noteIdleScanScopeChanged()
                appState.backgroundImageRecognition.resumeBackgroundIdleProcessing()
            }
            let removed = CacheManagementService.clearThumbnailCache(paths: appState.config.profilePaths)
            appState.refreshThumbnailsAfterDiskCacheMutation()
            statusMessage = "Removed \(removed) cached thumbnails."
            refreshTotals()
        }
    }

    private func clearFaceCache() {
        guard confirm(
            "Clear Face Cache",
            "Clear cached face encodings (for Search for Known Person) and face sample thumbnails (Settings → Face Recognition tab)."
        ) else { return }
        Task { @MainActor in
            await appState.backgroundImageRecognition.suspendAndWaitUntilBackgroundIdleStopped()
            defer {
                appState.backgroundImageRecognition.noteIdleScanScopeChanged()
                appState.backgroundImageRecognition.resumeBackgroundIdleProcessing()
            }
            appState.faceCache.clearAll()
            statusMessage = "Cleared face cache and sample thumbnails."
            refreshTotals()
        }
    }

    private func downloadFaceModels() {
        Task {
            do {
                try await FaceModelDownloadService.ensureModelsInstalled(
                    profile: appState.config.profilePaths,
                    config: appState.config,
                    purpose: "Download is required for the Face Recognition settings tab."
                )
                reloadBackgroundSettings()
                statusMessage = "Face models installed."
            } catch ModelDownloadError.userDeclined {
                return
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    private func clearImageRecognition() {
        guard confirm(
            "Clear Image Recognition Cache",
            "This will clear all cached CNN and CLIP feature data. Downloaded search models are not removed. Features will be recalculated as needed, which may temporarily slow similarity searches."
        ) else { return }
        Task { @MainActor in
            await appState.backgroundImageRecognition.suspendAndWaitUntilBackgroundIdleStopped()
            defer {
                appState.backgroundImageRecognition.noteIdleScanScopeChanged()
                appState.backgroundImageRecognition.resumeBackgroundIdleProcessing()
            }
            do {
                let removed = try CacheManagementService.clearImageRecognitionCache(
                    paths: appState.config.profilePaths,
                    includeDownloadedModels: false
                )
                appState.imageRecognition.discardInMemoryFeatureCaches(config: appState.config)
                reloadIndexingAvailability()
                statusMessage = "Cleared image recognition cache (\(removed) entries)."
                refreshTotals()
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    private func scrubCaches() {
        guard !CacheScrubRunner.isRunning else { return }
        isScrubbing = true
        Task { @MainActor in
            defer { isScrubbing = false }
            if let result = await CacheScrubRunner.run(appState: appState) {
                statusMessage = result.statusMessage
                refreshTotals()
            }
        }
    }

    private func clearAll() {
        guard confirm(
            "Clear All Caches",
            "This will clear thumbnail, metadata, and image recognition feature caches. Downloaded search models are not removed. Caches will rebuild as needed, which may temporarily slow performance."
        ) else { return }
        Task { @MainActor in
            await appState.backgroundImageRecognition.suspendAndWaitUntilBackgroundIdleStopped()
            defer {
                appState.backgroundImageRecognition.noteIdleScanScopeChanged()
                appState.backgroundImageRecognition.resumeBackgroundIdleProcessing()
            }
            let removed = CacheManagementService.clearAllCaches(paths: appState.config.profilePaths)
            appState.refreshThumbnailsAfterDiskCacheMutation()
            appState.imageRecognition.discardInMemoryFeatureCaches(config: appState.config)
            reloadIndexingAvailability()
            statusMessage = "Cleared \(removed) cache entries."
            refreshTotals()
        }
    }

    private func rescanPreferenceStrings() {
        statusMessage = "Scanning preference labels…"
        Task { @MainActor in
            let metrics = await PreferencesStringIndex.shared.forceRescan(appState: appState)
            statusMessage = "Preference search index rebuilt (\(metrics.elapsedMs) ms)."
        }
    }

    private func confirm(_ title: String, _ message: String) -> Bool {
        StyledMessageDialog.showConfirm(
            title: title,
            message: message,
            confirmTitle: "Clear",
            cancelTitle: "Cancel",
            defaultCancel: true,
            parentWindow: preferencesWindow
        )
    }
}
