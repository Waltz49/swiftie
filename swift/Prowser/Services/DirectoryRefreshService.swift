import Foundation

/// Efficient directory refresh on disk changes. Port of `refresh_manager.py`.
@MainActor
enum DirectoryRefreshService {
    static func shouldWatchDirectory(appState: AppState) -> Bool {
        if appState.specificFilesActive { return false }
        if appState.referenceGraphActive { return false }
        guard let directory = appState.fileData.currentDirectory else { return false }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        let displayed = appState.fileData.displayedImages
        if displayed.isEmpty { return true }
        let currentDir = URL(fileURLWithPath: directory).standardizedFileURL.path
        return displayed.allSatisfy { path in
            URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL.path == currentDir
        }
    }

    /// Refresh the displayed specific-files set (Python `_refresh_specific_files_list`).
    static func refreshSpecificFilesList(appState: AppState, force: Bool = false) {
        let displayed = appState.fileData.displayedImages
        guard !displayed.isEmpty else { return }

        let activePath = appState.fileData.currentImagePath
        let validFiles = displayed.filter { FileManager.default.fileExists(atPath: $0) }
        let deleted = Set(displayed).subtracting(validFiles)

        if validFiles.isEmpty {
            appState.fileData.setDisplayedImages([])
            appState.fileData.setCurrentImagePath(nil)
            appState.thumbnailGridHost?.clearThumbnails()
            return
        }

        if !deleted.isEmpty {
            applyRemovedFiles(
                appState: appState,
                removed: deleted,
                displayed: displayed,
                activePath: activePath
            )
        }

        let currentList = appState.fileData.displayedImages
        if let activePath, currentList.contains(activePath) {
            appState.fileData.setCurrentImagePath(activePath)
        } else if let first = currentList.first {
            appState.fileData.setCurrentImagePath(first)
        }

        if force {
            invalidateThumbnails(appState: appState, paths: currentList)
        } else {
            let modified = modifiedPaths(in: Set(currentList), metadataCache: appState.metadataCache)
            if !modified.isEmpty {
                invalidateThumbnails(appState: appState, paths: modified)
            }
        }

        appState.thumbnailGridHost?.startBackgroundThumbnailLoadingIfNeeded()
    }

    static func checkAndRefreshIfChanged(appState: AppState) {
        guard !appState.isLoadingDirectory else { return }
        guard !appState.isDirectoryRefreshSuppressed else { return }
        if appState.specificFilesActive {
            refreshSpecificFilesList(appState: appState, force: false)
            return
        }
        guard let directory = appState.fileData.currentDirectory,
              FileManager.default.fileExists(atPath: directory) else { return }

        let extensions = appState.config.imageExtensions
        let filterPattern = appState.filterSettings.filterPattern
        let generation = appState.bumpDiskRefreshGeneration()
        Task { @MainActor in
            let scanned = await Task.detached(priority: .utility) {
                DirectoryScanner.scanDirectory(
                    at: directory,
                    extensions: extensions,
                    filterPattern: filterPattern
                )
            }.value
            guard generation == appState.diskRefreshGeneration else { return }
            guard appState.fileData.currentDirectory == directory else { return }

            let displayed = appState.fileData.displayedImages
            let diskSet = Set(scanned)
            let displayedSet = Set(displayed)
            let rawAdded = diskSet.subtracting(displayedSet)
            var removed = displayedSet.subtracting(diskSet)
            removed.subtract(filterOnlyRemovals(from: removed, appState: appState))
            let added = rawAdded

            if !appState.isFormattedListMode() {
                let staleOnDisk = displayed.filter { !FileManager.default.fileExists(atPath: $0) }
                if !staleOnDisk.isEmpty {
                    removeDisplayedFiles(
                        appState: appState,
                        removed: Set(staleOnDisk),
                        displayed: displayed
                    )
                    return
                }
            }

            if diskSet == displayedSet || (added.isEmpty && removed.isEmpty) {
                if ThumbnailLockOrdering.applyLockFirstOrderIfNeeded(appState: appState) {
                    return
                }
                refreshModifiedDisplayedImagesIfNeeded(appState: appState)
                return
            }

            let sortMode = SortMode(rawValue: appState.config.string(forKey: "sort_mode", default: "date")) ?? .date
            let hasLockedThumbnails = !PrsortIO.separateLockedUnlocked(displayed).locked.isEmpty
            if removed.isEmpty, !added.isEmpty, !hasLockedThumbnails,
               ImagePathSortingKernel.supportsIncrementalMerge(sortMode) {
                let metadataPath = appState.config.metadataCacheDirectory
                    .appendingPathComponent("metadata_cache.json").path
                let options = ImagePathSortingKernel.Options(
                    mode: sortMode,
                    reversed: appState.config.bool(forKey: "sort_reversed", default: false),
                    useExifDate: appState.config.useExifDate
                )
                let addedList = Array(added)
                let displayedCopy = displayed
                let merged = await Task.detached(priority: .utility) {
                    let metadata = MetadataCacheSnapshot.load(cacheFilePath: metadataPath)
                    let union = displayedCopy + addedList
                    let commentRanks = sortMode == .comments
                        ? ImagePathSortingKernel.backgroundCommentRanks(for: union)
                        : [:]
                    let existing = displayedCopy.filter { diskSet.contains($0) }
                    return ImagePathSortingKernel.mergeSorted(
                        existing: existing,
                        newPaths: addedList,
                        options: options,
                        metadata: metadata,
                        commentRanks: commentRanks
                    )
                }.value
                applyRefreshedDisplayedList(
                    appState: appState,
                    newList: merged,
                    duplicateHashGroups: nil,
                    preserveCurrent: appState.fileData.currentImagePath
                )
                return
            }

            efficientRefreshWithChanges(
                appState: appState,
                displayed: displayed,
                scanned: scanned,
                added: added,
                removed: removed
            )
        }
    }

    /// Paths still on disk but absent from a filtered scan (inserted for the active image).
    private static func filterOnlyRemovals(from removed: Set<String>, appState: AppState) -> Set<String> {
        guard !removed.isEmpty,
              let active = appState.fileData.currentImagePath else { return [] }
        let activeNorm = URL(fileURLWithPath: active).standardizedFileURL.path
        return removed.filter { path in
            guard FileManager.default.fileExists(atPath: path) else { return false }
            return URL(fileURLWithPath: path).standardizedFileURL.path == activeNorm
        }
    }

    private static func modifiedPaths(
        in paths: Set<String>,
        metadataCache: MetadataCacheService
    ) -> [String] {
        paths.filter { metadataCache.fileChangedOnDisk(path: $0) }
    }

    private static func efficientRefreshWithChanges(
        appState: AppState,
        displayed: [String],
        scanned: [String],
        added: Set<String>,
        removed: Set<String>
    ) {
        if !removed.isEmpty && added.isEmpty {
            if appState.fileData.currentViewMode == .browse {
                let preserved = appState.fileData.currentImagePath
                let newList = displayed.filter { !pathMatchesAny(in: removed, path: $0) }
                appState.fileData.setDisplayedImages(newList)
                if let preserved, newList.contains(preserved) {
                    appState.fileData.setCurrentImagePath(preserved)
                } else if let first = newList.first {
                    appState.fileData.setCurrentImagePath(first)
                }
                noteIdleBackgroundScanScopeChanged(appState: appState)
            } else {
                removeDisplayedFiles(appState: appState, removed: removed, displayed: displayed)
            }
            return
        }

        let diskSet = Set(scanned)
        let displayedSet = Set(displayed)
        let preserveCurrent = appState.fileData.currentImagePath
        let sortMode = SortMode(rawValue: appState.config.string(forKey: "sort_mode", default: "date")) ?? .date

        let order: DisplayOrderService.DisplayOrderResult
        if (sortMode == .custom || sortMode == .random), !displayed.isEmpty {
            let displayedFiltered = displayed.filter { diskSet.contains($0) }
            let newFiles = scanned.filter { added.contains($0) }
            let combined = displayedFiltered + newFiles
            order = DisplayOrderService.applyDisplayOrderWithContext(combined, appState: appState)
        } else {
            order = DisplayOrderService.applyDisplayOrderWithContext(scanned, appState: appState)
        }
        let newList = order.paths

        if Set(newList) == displayedSet, newList == displayed {
            return
        }

        applyRefreshedDisplayedList(
            appState: appState,
            newList: newList,
            duplicateHashGroups: order.duplicateHashGroups,
            preserveCurrent: preserveCurrent
        )
    }

    private static func applyRefreshedDisplayedList(
        appState: AppState,
        newList: [String],
        duplicateHashGroups: DuplicateHashService.HashGroups?,
        preserveCurrent: String?
    ) {
        let displayed = appState.fileData.displayedImages
        let displayedSet = Set(displayed)
        if Set(newList) == displayedSet, newList == displayed {
            return
        }

        appState.fileData.setDisplayedImages(newList)
        if let preserveCurrent, newList.contains(preserveCurrent) {
            appState.fileData.setCurrentImagePath(preserveCurrent)
        } else if let first = newList.first {
            appState.fileData.setCurrentImagePath(first)
        }

        let sortMode = SortMode(rawValue: appState.config.string(forKey: "sort_mode", default: "date")) ?? .date
        if sortMode == .duplicates {
            appState.duplicateSections = DuplicateHashService.duplicateSections(
                forDisplayedPaths: newList,
                sortHashGroups: duplicateHashGroups
            )
            appState.exifDateSections = []
        }

        noteIdleBackgroundScanScopeChanged(appState: appState)

        if appState.fileData.currentViewMode != .browse {
            appState.thumbnailGridHost?.startBackgroundThumbnailLoadingIfNeeded()
        }
    }

    /// Restored trash undo: re-list files and refresh thumbs (Python `add_thumbnails_for_files`).
    static func integrateRestoredFiles(
        appState: AppState,
        restored: [(path: String, originalPath: String, originalIndex: Int?)]
    ) {
        guard !restored.isEmpty else { return }

        var pathsToInvalidate: [String] = []
        var toInsert: [(path: String, index: Int?)] = []

        for item in restored {
            guard let normalized = FileDataModel.normalizePath(item.path) else { continue }
            appState.clearDeletedPlaceholders(for: [item.originalPath, normalized])
            guard restoredPathBelongsInCurrentView(normalized, appState: appState) else { continue }

            let displayed = appState.fileData.displayedImages
            if FileDataModel.indexOfPath(normalized, in: displayed) != nil {
                pathsToInvalidate.append(normalized)
            } else {
                toInsert.append((normalized, item.originalIndex))
            }
        }

        if !pathsToInvalidate.isEmpty {
            invalidateThumbnails(appState: appState, paths: pathsToInvalidate)
            appState.thumbnailGridHost?.startBackgroundThumbnailLoadingIfNeeded()
        }

        guard !toInsert.isEmpty else { return }

        var current = appState.fileData.displayedImages
        for item in toInsert {
            guard FileDataModel.indexOfPath(item.path, in: current) == nil else { continue }
            if let index = item.index, index >= 0, index <= current.count {
                current.insert(item.path, at: index)
            } else {
                current.append(item.path)
            }
        }
        let ordered = DisplayOrderService.applyDisplayOrder(current, appState: appState)
        appState.fileData.setDisplayedImages(ordered)
        appState.thumbnailGridHost?.startBackgroundThumbnailLoadingIfNeeded()
    }

    private static func restoredPathBelongsInCurrentView(_ path: String, appState: AppState) -> Bool {
        guard let directory = appState.fileData.currentDirectory,
              FileDataModel.pathIsInDirectory(file: path, directory: directory) else { return false }
        let basename = (path as NSString).lastPathComponent
        return DirectoryScanner.matchesGlob(basename, pattern: appState.filterSettings.filterPattern)
    }

    /// Remove deleted paths from the displayed list and advance the active image (Python `remove_thumbnails_for_files`).
    static func applyRemovedFiles(
        appState: AppState,
        removed: Set<String>,
        displayed: [String],
        activePath: String?
    ) {
        guard !removed.isEmpty else { return }
        if appState.isFormattedListMode() {
            let placeholders = removed.filter { displayed.contains($0) }
            if !placeholders.isEmpty {
                appState.addDeletedPlaceholders(Set(placeholders))
            }
            advanceActiveAfterDeletion(
                appState: appState,
                original: displayed,
                removed: removed,
                activePath: activePath
            )
        } else {
            removeDisplayedFiles(
                appState: appState,
                removed: removed,
                displayed: displayed,
                activePath: activePath
            )
        }
        appState.syncBrowseReturnStashFromDisplayedImages()
    }

    private static func advanceActiveAfterDeletion(
        appState: AppState,
        original: [String],
        removed: Set<String>,
        activePath: String?
    ) {
        let priorActivePath = activePath ?? appState.fileData.currentImagePath
        if let priorActivePath, !pathMatchesAny(in: removed, path: priorActivePath) {
            appState.fileData.setCurrentImagePath(priorActivePath)
        } else if let next = nextImageAfterDeletion(
            original: original,
            removed: removed,
            activePath: priorActivePath
        ) {
            appState.fileData.setCurrentImagePath(next)
        } else if let first = original.first {
            appState.fileData.setCurrentImagePath(first)
        }
    }

    private static func removeDisplayedFiles(
        appState: AppState,
        removed: Set<String>,
        displayed: [String],
        activePath: String? = nil
    ) {
        let priorActivePath = activePath ?? appState.fileData.currentImagePath
        let newList = displayed.filter { !pathMatchesAny(in: removed, path: $0) }
        appState.fileData.setDisplayedImages(newList)

        if let priorActivePath, newList.contains(priorActivePath), !pathMatchesAny(in: removed, path: priorActivePath) {
            appState.fileData.setCurrentImagePath(priorActivePath)
        } else {
            let next = nextImageAfterDeletion(
                original: displayed,
                removed: removed,
                activePath: priorActivePath
            )
            if let next {
                appState.fileData.setCurrentImagePath(next)
            } else if let first = newList.first {
                appState.fileData.setCurrentImagePath(first)
            } else {
                appState.fileData.setCurrentImagePath(nil)
            }
        }

        invalidateThumbnails(appState: appState, paths: Array(removed))

        let sortMode = SortMode(rawValue: appState.config.string(forKey: "sort_mode", default: "date")) ?? .date
        if sortMode == .duplicates {
            let displayed = appState.fileData.displayedImages
            let order = DisplayOrderService.applyDisplayOrderWithContext(displayed, appState: appState)
            appState.fileData.setDisplayedImages(order.paths)
            appState.duplicateSections = DuplicateHashService.duplicateSections(
                forDisplayedPaths: order.paths,
                sortHashGroups: order.duplicateHashGroups
            )
            appState.exifDateSections = []
        }
        noteIdleBackgroundScanScopeChanged(appState: appState)
    }

    private static func pathMatchesAny(in candidates: Set<String>, path: String) -> Bool {
        if candidates.contains(path) { return true }
        return candidates.contains { FileDataModel.pathsReferToSameFile(path, $0) }
    }

    private static func nextImageAfterDeletion(
        original: [String],
        removed: Set<String>,
        activePath: String?
    ) -> String? {
        guard let activePath else {
            return original.first { !pathMatchesAny(in: removed, path: $0) }
        }
        if let index = original.firstIndex(of: activePath) {
            for candidate in original[(index + 1)...] where !pathMatchesAny(in: removed, path: candidate) {
                return candidate
            }
            for candidate in original[..<index].reversed() where !pathMatchesAny(in: removed, path: candidate) {
                return candidate
            }
        }
        return original.first { !pathMatchesAny(in: removed, path: $0) }
    }

    /// Invalidate idle background scan state when displayed paths or file content change.
    private static func noteIdleBackgroundScanScopeChanged(appState: AppState) {
        appState.backgroundImageRecognition.noteIdleScanScopeChanged()
    }

    /// Reload caches and on-screen pixels for one file already in the current view (Python ``refresh_modified_file_if_displayed``).
    @discardableResult
    static func refreshDisplayedFileIfListed(appState: AppState, path: String) -> Bool {
        guard let normalized = FileDataModel.normalizePath(path),
              FileManager.default.fileExists(atPath: normalized),
              let listed = appState.fileData.displayedImages.first(where: {
                  FileDataModel.pathsReferToSameFile($0, normalized)
              }) else {
            return false
        }
        invalidateThumbnails(appState: appState, paths: [listed])
        return true
    }

    /// Drop thumbnail / preview / browse caches for displayed files whose bytes changed on disk.
    static func refreshModifiedDisplayedImagesIfNeeded(appState: AppState) {
        let displayed = appState.fileData.displayedImages
        guard !displayed.isEmpty else { return }

        let pathsToCheck: [String]
        if displayed.count < 500 {
            pathsToCheck = displayed
        } else if let current = appState.fileData.currentImagePath {
            pathsToCheck = [current]
        } else {
            return
        }

        let modified = pathsToCheck.filter { path in
            FileManager.default.fileExists(atPath: path)
                && appState.metadataCache.fileChangedOnDisk(path: path)
        }
        guard !modified.isEmpty else { return }
        invalidateThumbnails(appState: appState, paths: modified)
    }

    /// True when ⌘R can refresh thumbnails only (listing matches disk and no stale paths/placeholders).
    static func manualRefreshCanUseLightPresentation(
        candidateList: [String],
        currentDisplayed: [String],
        diskPaths: [String],
        deletedPlaceholderPaths: Set<String>
    ) -> Bool {
        let diskSet = Set(diskPaths)
        let hasStalePaths = currentDisplayed.contains { !FileManager.default.fileExists(atPath: $0) }
        let diskMembershipChanged = diskSet != Set(currentDisplayed)
        let hasOrphanedPlaceholders = deletedPlaceholderPaths.contains {
            !FileManager.default.fileExists(atPath: $0)
        }
        return candidateList == currentDisplayed
            && !hasStalePaths
            && !diskMembershipChanged
            && !hasOrphanedPlaceholders
    }

    /// Light refresh when directory listing is unchanged (⌘R) — skip directory rescan; rebuild
    /// grid pixmaps from memory/disk cache or source files.
    static func refreshThumbnailPresentation(appState: AppState) {
        refreshModifiedDisplayedImagesIfNeeded(appState: appState)
        reconcileThumbnailGridListing(appState: appState)
        appState.thumbnailInvalidationGeneration += 1
        appState.listViewHost?.thumbnailRefreshToken = appState.thumbnailInvalidationGeneration
        if appState.fileData.currentViewMode == .thumbnail {
            let paths = appState.fileData.displayedImages
            appState.thumbnailGridHost?.clearThumbnails()
            Task { await appState.thumbnailCache.invalidateMemory(for: paths) }
            appState.thumbnailGridHost?.refreshVisibleThumbnailsAfterBrowseExit()
        } else {
            appState.thumbnailGridHost?.startBackgroundThumbnailLoadingIfNeeded()
            appState.thumbnailGridHost?.setNeedsDisplay(appState.thumbnailGridHost?.bounds ?? .zero)
        }
    }

    /// Grid can lag `displayedImages` when the loading canvas suppresses path sync; repair without a full rescan.
    static func reconcileThumbnailGridListing(appState: AppState) {
        guard appState.fileData.currentViewMode == .thumbnail else { return }
        guard !appState.showThumbnailDirectoryLoadingCanvas else { return }
        if appState.shouldSuppressStaleThumbnailGrid, !appState.displayedImagesMatchCurrentDirectory() {
            return
        }
        let displayed = appState.fileData.displayedImages
        guard let grid = appState.thumbnailGridHost, grid.imagePaths != displayed else { return }
        grid.reconcileDisplayedPathsIfNeeded(displayed)
    }

    /// Update model + selection paths after on-disk renames.
    /// Does **not** preserve grid pixmaps: remapping them across mass renames caused wrong icons.
    /// Callers that need a resorted listing should follow with ``reloadListingAfterRename``.
    static func applyImagePathRenames(appState: AppState, renameMap: [String: String]) {
        var changes: [String: String] = [:]
        for (old, new) in renameMap where old != new {
            guard let nOld = FileDataModel.normalizePath(old),
                  let nNew = FileDataModel.normalizePath(new),
                  nOld != nNew else { continue }
            changes[nOld] = nNew
        }
        guard !changes.isEmpty else { return }

        func mapPath(_ path: String) -> String {
            if let normalized = FileDataModel.normalizePath(path), let mapped = changes[normalized] {
                return mapped
            }
            if let mapped = changes[path] { return mapped }
            for (old, new) in changes where FileDataModel.pathsReferToSameFile(path, old) {
                return new
            }
            return path
        }

        ThumbnailFilenameOverlayCache.shared.removeEntries(
            forPaths: Set(changes.keys).union(changes.values)
        )
        let cachePaths = Array(Set(changes.keys).union(changes.values))
        Task { await appState.thumbnailCache.invalidateMemory(for: cachePaths) }

        let displayed = appState.fileData.displayedImages
        let remappedDisplayed = displayed.map(mapPath)
        if remappedDisplayed != displayed {
            appState.fileData.setDisplayedImages(remappedDisplayed)
        }

        if let active = appState.fileData.currentImagePath {
            let mapped = mapPath(active)
            if mapped != active {
                appState.fileData.setCurrentImagePath(mapped)
            }
        }

        let mappedSelection = Set(appState.selection.selectedFiles.map(mapPath))
        if mappedSelection != appState.selection.selectedFiles {
            appState.selection.selectedFiles = mappedSelection
        }

        appState.previewPaneCache.invalidateIfPresent(in: Set(changes.keys))

        // Drop in-memory icons for renamed paths so cells cannot keep a neighbor's pixmap.
        appState.thumbnailGridHost?.invalidateThumbnails(for: cachePaths)
        appState.thumbnailGridHost?.startBackgroundThumbnailLoadingIfNeeded()
    }

    /// Synchronous post-rename listing: scan + current display sort + replace grid icons.
    /// Avoids ``refreshDirectory``'s async task / light-path, which left remapped name-sort
    /// folders looking unchanged until restart.
    static func reloadListingAfterRename(appState: AppState, directory: String) {
        let pattern = appState.filterSettings.filterPattern
        let scanned = DirectoryScanner.scanDirectory(
            at: directory,
            extensions: appState.config.imageExtensions,
            filterPattern: pattern
        )
        let ordered = DisplayOrderService.applyDisplayOrder(
            scanned,
            appState: appState,
            trustPreSortedFromDirectoryLoad: false
        )
        NSLog(
            "[RenamePrefix] reloadListingAfterRename dir=%@ scanned=%d ordered=%d priorDisplayed=%d",
            directory, scanned.count, ordered.count, appState.fileData.displayedImages.count
        )
        appState.thumbnailGridHost?.clearThumbnails()
        appState.fileData.setDisplayedImages(ordered)
        appState.thumbnailGridHost?.refreshVisibleThumbnailsAfterBrowseExit()
    }

    /// After browse exit, drop trashed paths from the model and sync grid paths (Python ``close_browse_view_action``).
    static func reconcileThumbnailGridAfterBrowseExit(appState: AppState) {
        guard appState.fileData.currentViewMode == .thumbnail else { return }
        if !appState.isFormattedListMode() {
            let displayed = appState.fileData.displayedImages
            let removed = Set(displayed.filter { !FileManager.default.fileExists(atPath: $0) })
            if !removed.isEmpty {
                applyRemovedFiles(
                    appState: appState,
                    removed: removed,
                    displayed: displayed,
                    activePath: appState.fileData.currentImagePath
                )
            }
        }
        reconcileThumbnailGridListing(appState: appState)
        appState.thumbnailGridHost?.refreshVisibleThumbnailsAfterBrowseExit()
    }

    static func invalidateThumbnails(
        appState: AppState,
        paths: [String],
        diskAlreadyRemoved: Bool = false,
        refreshDiskSnapshots: Bool? = nil
    ) {
        let paths = paths.filter {
            !appState.imageGen.shouldSuppressGenerationOutputDiskUpdates(for: $0)
        }
        guard !paths.isEmpty else { return }
        for path in paths {
            appState.metadataCache.invalidate(path: path)
        }
        appState.previewPaneCache.invalidateIfPresent(in: Set(paths))
        appState.backgroundImageRecognition.noteThumbnailDiskCacheInvalidated()
        appState.thumbnailInvalidationGeneration += 1
        appState.eventBus.emit(.thumbnailsInvalidated, payload: .strings(paths))

        let shouldRefreshSnapshots = refreshDiskSnapshots ?? (!diskAlreadyRemoved || paths.count <= 48)
        // Default: skip re-statting every source file after a large tree cache clear (`diskAlreadyRemoved` + many paths).

        let cache = appState.thumbnailCache
        let pathsCopy = paths
        let skipDiskRemoval = diskAlreadyRemoved
        Task { @MainActor in
            if !skipDiskRemoval {
                // Stop idle thumb gather before deleting disk keys so it cannot rewrite them mid-clear.
                await appState.backgroundImageRecognition.suspendAndWaitUntilBackgroundIdleStopped()
                defer { appState.backgroundImageRecognition.resumeBackgroundIdleProcessing() }
                _ = await cache.removeDiskThumbnails(for: pathsCopy)
            } else {
                await cache.invalidateMemory(for: pathsCopy)
            }
            guard shouldRefreshSnapshots else {
                await MainActor.run {
                    refreshPreviewAndBrowseIfCurrentImageChanged(appState: appState, paths: pathsCopy)
                }
                return
            }
            let snapshots = await Task.detached(priority: .utility) {
                pathsCopy.compactMap { path -> (String, TimeInterval, Int64)? in
                    guard let snap = MetadataCacheService.readDiskSnapshot(path: path) else { return nil }
                    return (path, snap.mtime, snap.size)
                }
            }.value
            await MainActor.run {
                refreshPreviewAndBrowseIfCurrentImageChanged(appState: appState, paths: pathsCopy)
            }
            var start = 0
            while start < snapshots.count {
                let end = min(start + 250, snapshots.count)
                let slice = snapshots[start..<end]
                await MainActor.run {
                    for item in slice {
                        appState.metadataCache.applyDiskSnapshot(path: item.0, mtime: item.1, size: item.2)
                    }
                }
                start = end
                if start < snapshots.count {
                    await Task.yield()
                }
            }
        }
    }

    private static func refreshPreviewAndBrowseIfCurrentImageChanged(appState: AppState, paths: [String]) {
        guard let current = appState.fileData.currentImagePath else { return }
        guard paths.contains(current)
            || paths.contains(where: { FileDataModel.pathsReferToSameFile($0, current) }) else { return }
        appState.previewPaneContentRevision += 1
        appState.reloadBrowseImageIfCurrent(path: current)
    }

}
