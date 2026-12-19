import AppKit
import Foundation

/// File tree directory context menu actions. Port of `file_tree_handler.py` tree menu handlers.
@MainActor
final class FileTreeOperationsService {
    private weak var appState: AppState?

    func bind(_ appState: AppState) {
        self.appState = appState
    }

    func showAllImages(in directory: String) {
        guard let appState else { return }
        if FileTreePathRestrictions.isRootOrSystemVolume(directory) {
            showRestrictedAlert(directory: directory)
            return
        }

        let excluded = PathExclusions.excludedPaths(config: appState.config)
        let showHidden = appState.config.bool(forKey: "show_hidden_directories", default: false)
        let maxDepth = appState.config.int(forKey: "search_depth", default: 4)
        let filterPattern = appState.filterSettings.filterPattern
        let images = DirectoryScanner.scanDirectoryRecursive(
            at: directory,
            extensions: appState.config.imageExtensions,
            filterPattern: filterPattern,
            maxDepth: maxDepth,
            excludedPaths: excluded,
            includeHidden: showHidden
        )

        Task { @MainActor in
            await self.presentShowAllImages(
                directory: directory,
                images: images,
                filterPattern: filterPattern,
                appState: appState
            )
        }
    }

    private func presentShowAllImages(
        directory: String,
        images: [String],
        filterPattern: String,
        appState: AppState
    ) async {
        if images.count > 100 {
            let cancelled = await CachePrepopulatorService.prepopulateCache(
                appState: appState,
                suppressSuccessMessages: true,
                imagePaths: images,
                directoryOverride: directory
            )
            if cancelled { return }
        }

        guard !images.isEmpty else {
            let message = filterPattern == "*"
                ? "No images found in \(directory) and its subdirectories."
                : "No images matching filter \"\(filterPattern)\" found in \(directory) and its subdirectories."
            showAlert("No Images Found", informative: message)
            return
        }

        appState.directoryHistory.saveCurrent(
            fileData: appState.fileData,
            config: appState.config,
            selection: appState.selection
        )
        appState.clearBrowseReturnState()
        if appState.fileData.currentViewMode == .browse {
            appState.closeBrowseView()
        }
        let baseDirectory = URL(fileURLWithPath: images[0]).deletingLastPathComponent().path
        appState.setSpecificFilesActive(true)
        appState.fileData.setCurrentDirectory(baseDirectory)
        appState.fileData.setDisplayedImages(images)
        appState.fileData.setCurrentIndex(0)
        appState.fileData.setCurrentImagePath(images[0])
        let status = filterPattern == "*"
            ? "Showing \(images.count) images from \(directory)"
            : "Showing \(images.count) images matching \"\(filterPattern)\" from \(directory)"
        appState.status.show(status)
    }

    func findDuplicateImages(in directory: String) {
        guard let appState else { return }
        Task { @MainActor in
            await DuplicateFinderService.findRecursive(
                appState: appState,
                overrideRootDirectory: directory
            )
        }
    }

    func findSimilarImages(in directory: String) {
        guard let appState else { return }
        Task { @MainActor in
            await SimilarImageFilesService.findInDirectory(appState: appState, directoryPath: directory)
        }
    }

    func clearCache(for directory: String) {
        guard let appState else { return }
        if FileTreePathRestrictions.isRootOrSystemVolume(directory) {
            showRestrictedAlert(directory: directory)
            return
        }

        let images = DirectoryScanner.scanDirectory(
            at: directory,
            extensions: appState.config.imageExtensions,
            filterPattern: "*"
        )
        Task { @MainActor in
            // Stop idle extract fully before deleting disk cache; then force a fresh path/data scan.
            await appState.backgroundImageRecognition.suspendAndWaitUntilBackgroundIdleStopped()
            defer {
                appState.backgroundImageRecognition.noteIdleScanScopeChanged()
                appState.backgroundImageRecognition.resumeBackgroundIdleProcessing()
            }
            await appState.thumbnailCache.resetAfterDiskCacheMutation()
            let removed = await appState.thumbnailCache.removeDiskThumbnails(for: images)
            if !images.isEmpty {
                DirectoryRefreshService.invalidateThumbnails(
                    appState: appState,
                    paths: images,
                    diskAlreadyRemoved: true
                )
            }
            appState.status.show(
                "Cleared cache for \(removed) thumbnail\(removed == 1 ? "" : "s") in \((directory as NSString).lastPathComponent)"
            )
        }
    }

    private func showRestrictedAlert(directory: String) {
        StyledMessageDialog.showWarning(
            title: "Action Not Available",
            message: FileTreePathRestrictions.restrictedActionMessage(for: directory)
        )
    }

    private func showAlert(_ title: String, informative: String) {
        StyledMessageDialog.showWarning(title: title, message: informative)
    }
}
