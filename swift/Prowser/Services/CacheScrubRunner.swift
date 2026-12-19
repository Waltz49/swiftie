import Foundation

/// Single-flight cache scrub with a non-cancellable progress panel.
/// Used by Settings → Caches and by idle auto-scrub after background extracts finish.
@MainActor
enum CacheScrubRunner {
    private(set) static var isRunning = false

    struct Result: Sendable {
        var thumbnailsRemoved: Int
        var imageRecognitionRemoved: Int
        var bytesReclaimed: Int64

        var statusMessage: String {
            let reclaimed = ByteCountFormatter.string(fromByteCount: bytesReclaimed, countStyle: .file)
            return "Scrubbed \(thumbnailsRemoved) thumbnails, \(imageRecognitionRemoved) image-rec entries. Reclaimed \(reclaimed)."
        }
    }

    /// Runs scrub while suspending background idle extract. Returns `nil` if another scrub is already running.
    @discardableResult
    static func run(appState: AppState) async -> Result? {
        guard !isRunning else { return nil }
        isRunning = true

        let progress = ProgressPanelController(
            title: "Scrubbing",
            labelText: "Stopping background extracts…",
            maximum: 100,
            showsTimeRemainingEstimate: false
        )
        progress.show()

        defer {
            progress.close()
            isRunning = false
        }

        await appState.backgroundImageRecognition.suspendAndWaitUntilBackgroundIdleStopped()
        defer {
            appState.backgroundImageRecognition.noteIdleScanScopeChanged()
            appState.backgroundImageRecognition.resumeBackgroundIdleProcessing()
        }

        progress.update(value: 5, label: "Preparing…")
        progress.refresh()

        let paths = Array(
            Set(appState.metadataCache.allCachedPaths() + appState.fileData.displayedImages)
        )
        var cacheKeyForPath: [String: String] = [:]
        let pathCount = max(1, paths.count)
        for (index, path) in paths.enumerated() {
            cacheKeyForPath[path] = await appState.thumbnailCache.cacheKey(for: path)
            let value = 5 + Int(45.0 * Double(index + 1) / Double(pathCount))
            progress.update(
                value: value,
                label: "Preparing thumbnail keys… (\(index + 1)/\(paths.count))"
            )
        }

        progress.update(value: 55, label: "Scrubbing thumbnail and image recognition caches…")
        progress.refresh()

        let targetSize = CacheManagementService.scrubTargetThumbnailPixelSize(config: appState.config)
        let scrubResult = CacheManagementService.scrubCaches(
            paths: appState.config.profilePaths,
            cacheKeyForPath: cacheKeyForPath,
            targetThumbnailPixelSize: targetSize
        )

        progress.update(value: 95, label: "Updating cache information…")
        progress.refresh()

        if scrubResult.thumbnailsRemoved > 0 {
            appState.refreshThumbnailsAfterDiskCacheMutation()
        }

        progress.update(value: 100, label: "Scrubbing complete.")
        progress.refresh()

        return Result(
            thumbnailsRemoved: scrubResult.thumbnailsRemoved,
            imageRecognitionRemoved: scrubResult.imageRecognitionRemoved,
            bytesReclaimed: scrubResult.bytesReclaimed
        )
    }
}
