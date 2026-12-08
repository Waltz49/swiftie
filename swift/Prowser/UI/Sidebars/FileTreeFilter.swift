import Foundation

/// Bundle/system package extensions hidden from the tree (`thumbnails/thumbnail_constants.py` `EXCLUDED_EXTENSIONS`).
enum FileTreeExcludedExtensions {
    private static let extensions: Set<String> = [
        ".app", ".pxd", ".framework", ".bundle", ".plugin", ".component",
        ".pkg", ".egg", ".pages", ".whl", ".ipa", ".apk", ".deb", ".rpm",
    ]

    static func shouldExcludeDirectory(named name: String) -> Bool {
        let lower = name.lowercased()
        return extensions.contains { lower.hasSuffix($0) }
    }

    /// Package-like dirs stay hidden unless on/necessary for navigation priority paths (Python filter order).
    static func shouldOmitPackageDirectoryFromTree(at path: String, priorityPaths: Set<String> = []) -> Bool {
        let name = (path as NSString).lastPathComponent
        guard shouldExcludeDirectory(named: name) else { return false }
        let pathNorm = URL(fileURLWithPath: path).standardizedFileURL.path
        if priorityPaths.contains(pathNorm) { return false }
        for priority in priorityPaths {
            let priorityNorm = URL(fileURLWithPath: priority).standardizedFileURL.path
            if priorityNorm.hasPrefix(pathNorm + "/") { return false }
        }
        return true
    }
}

/// Directory visibility for the file tree (port of `CustomFileSystemFilter`).
@MainActor
enum FileTreeFilter {
    private static var cache: [String: Bool] = [:]
    private static var cacheKey = ""
    private static var onUpdateHandler: ((Set<String>) -> Void)?
    private static var debounceTask: Task<Void, Never>?
    private static var pendingDiscoveryPaths: Set<String> = []
    private static var expandedDirectoryPaths: Set<String> = []
    /// Outline is in the sidebar hierarchy (thumbnail/list); independent of T-pane collapse.
    private static var fileTreePaneMounted = true
    private static var expandableChildCache: [String: Bool] = [:]
    /// While ⌘↩ expand is running, `priority_paths` may list parents not yet deep-checked.
    private static var expandPriorityBypassActive = false

    static func setExpandPriorityBypassActive(_ active: Bool) {
        expandPriorityBypassActive = active
    }

    static func setUpdateHandler(_ handler: @escaping (Set<String>) -> Void) {
        onUpdateHandler = handler
    }

    static func setExpandedDirectoryPaths(_ paths: Set<String>) {
        expandedDirectoryPaths = paths
    }

    static func setFileTreePaneMounted(_ mounted: Bool) {
        fileTreePaneMounted = mounted
    }

    static func noteDirectoryDiscoveryResult(at path: String, hasImages: Bool) {
        let normalized = standardizedPath(path)
        cache[normalized] = hasImages
    }

    /// Directories that must stay visible while navigating (Python `priority_paths`).
    private static var priorityPaths: Set<String> = []

    /// Drop shallow visibility cache only (keep background discovery results).
    static func clearShallowCache() {
        cache.removeAll()
    }

    /// Filter visibility and expandable-child caches; keeps deep discovery and navigation priority.
    static func invalidateShallowFilterCache() {
        clearShallowCache()
        invalidateExpandableChildCache()
        pendingDiscoveryPaths.removeAll()
        debounceTask?.cancel()
        debounceTask = nil
    }

    /// Deep discovery results and navigation priority (expensive; avoid on listing-only glob changes).
    static func invalidateDiscoveryAndPriority() {
        cacheKey = ""
        expandPriorityBypassActive = false
        priorityPaths.removeAll()
        FileTreeImageDiscovery.shared.invalidate()
    }

    static func invalidateCache() {
        invalidateShallowFilterCache()
        invalidateDiscoveryAndPriority()
    }

    static func invalidateExpandableChildCache(path: String? = nil) {
        if let path {
            expandableChildCache.removeValue(forKey: standardizedPath(path))
        } else {
            expandableChildCache.removeAll()
        }
    }

    static func standardizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// Package-like dirs (`.bundle`, `.app`, …) omitted unless needed for tree highlight / priority navigation.
    static func shouldOmitPackageDirectoryFromTree(at path: String) -> Bool {
        FileTreeExcludedExtensions.shouldOmitPackageDirectoryFromTree(at: path, priorityPaths: priorityPaths)
    }

    /// True when thumbnails can list files from more than one folder (`highlight_current_file` exception).
    private static func followsActiveImageDirectoryInTree(appState: AppState) -> Bool {
        appState.specificFilesActive || appState.referenceGraphActive
    }

    /// Directory the tree should track for navigation/filter paths.
    /// Prefer `currentDirectory` (set synchronously in `load_directory`) over the image path,
    /// which can lag during async thumbnail loads (Python `highlight_current_directory`).
    static func highlightDirectory(appState: AppState) -> String? {
        if followsActiveImageDirectoryInTree(appState: appState),
           let path = appState.fileData.currentImagePath {
            let dir = URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL.path
            if !dir.isEmpty { return standardizedPath(dir) }
        }
        if let current = appState.fileData.currentDirectory {
            return standardizedPath(current)
        }
        if let path = appState.fileData.currentImagePath {
            let dir = URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL.path
            if !dir.isEmpty { return standardizedPath(dir) }
        }
        return nil
    }

    /// Directory row for tree expand/select while following the active image (Python `highlight_current_file`).
    static func directoryForTreeImageHighlight(appState: AppState) -> String? {
        if followsActiveImageDirectoryInTree(appState: appState),
           let path = appState.fileData.currentImagePath {
            let imageDir = URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL.path
            if !imageDir.isEmpty { return standardizedPath(imageDir) }
        }
        if let path = appState.fileData.currentImagePath {
            let imageDir = URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL.path
            if !imageDir.isEmpty {
                let normalizedImageDir = standardizedPath(imageDir)
                if let current = appState.fileData.currentDirectory {
                    let normalizedCurrent = standardizedPath(current)
                    if normalizedImageDir != normalizedCurrent {
                        return normalizedCurrent
                    }
                }
                return normalizedImageDir
            }
        }
        return highlightDirectory(appState: appState)
    }

    /// Keep a directory and its ancestors visible in filtered tree modes.
    static func addPriorityPath(_ path: String) {
        var current = standardizedPath(path)
        while true {
            priorityPaths.insert(current)
            let parent = URL(fileURLWithPath: current).deletingLastPathComponent().standardizedFileURL.path
            if parent == current { break }
            current = parent
        }
    }

    /// Replace navigation priority paths (avoids unbounded growth when browsing many folders).
    static func setPriorityNavigationDirectory(_ path: String) {
        priorityPaths.removeAll()
        addPriorityPath(path)
    }

    static func scheduleDebouncedUpdate(discoveredPath: String) {
        pendingDiscoveryPaths.insert(discoveredPath)
        debounceTask?.cancel()
        debounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            let paths = pendingDiscoveryPaths
            pendingDiscoveryPaths.removeAll()
            guard !paths.isEmpty else { return }
            onUpdateHandler?(paths)
        }
    }

    /// Immediate child directories on disk (same exclusions as `FileTreeNode` loading).
    static func immediateChildDirectoryPaths(at path: String, appState: AppState) -> [String] {
        let showHidden = appState.config.bool(forKey: "show_hidden_directories", default: false)
        let excluded = PathExclusions.excludedPaths(config: appState.config)
        let url = URL(fileURLWithPath: path)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: showHidden ? [] : [.skipsHiddenFiles]
        ) else {
            return []
        }
        return entries
            .filter { !PathExclusions.isExcluded($0.path, excluded: excluded) }
            .filter { !shouldOmitPackageDirectoryFromTree(at: $0.path) }
            .compactMap { entry -> String? in
                let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                guard isDir else { return nil }
                return entry.standardizedFileURL.path
            }
    }

    /// Immediate-directory image probe; matches `DirectoryScanner` (always skips UF_HIDDEN files).
    private static func quickCheckMatchingImages(
        at path: String,
        mode: String,
        pattern: String,
        imageExtensions: [String]
    ) -> Bool {
        if mode == "all" { return false }
        let normalizedExtensions = Set(imageExtensions.map { DirectoryScanner.normalizeExtensionToken($0) })
        guard !normalizedExtensions.isEmpty else { return false }
        let url = URL(fileURLWithPath: path)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.isRegularFileKey, .isHiddenKey])
            guard values?.isRegularFile == true else {
                continue
            }
            if FileTreeImageFileFilter.isHiddenImageFile(isHidden: values?.isHidden) { continue }
            let ext = DirectoryScanner.normalizeExtensionToken(entry.pathExtension)
            guard normalizedExtensions.contains(ext) else { continue }
            let name = entry.lastPathComponent
            if mode == "images" { return true }
            if mode == "use_filter", DirectoryScanner.matchesGlob(name, pattern: pattern) {
                return true
            }
        }
        return false
    }

    private static func discoveryChecksAllowed(path: String, appState: AppState) -> Bool {
        guard fileTreePaneMounted else { return false }
        let norm = standardizedPath(path)
        if priorityPaths.contains(norm) { return true }
        for priority in priorityPaths {
            let pn = standardizedPath(priority)
            if norm.hasPrefix(pn + "/") || pn.hasPrefix(norm + "/") { return true }
        }
        for expanded in expandedDirectoryPaths {
            let expandedNorm = standardizedPath(expanded)
            if norm == expandedNorm || norm.hasPrefix(expandedNorm + "/") {
                return true
            }
            if expandedNorm.hasPrefix(norm + "/") { return true }
        }
        for directory in navigationDirectories(appState: appState) {
            let nav = standardizedPath(directory)
            if norm == nav || norm.hasPrefix(nav + "/") || nav.hasPrefix(norm + "/") {
                return true
            }
        }
        return false
    }

    private static func deepCheckPriority(for path: String) -> Int {
        let norm = standardizedPath(path)
        for priority in priorityPaths {
            let pn = standardizedPath(priority)
            if norm == pn { return 0 }
            if norm.hasPrefix(pn + "/") || pn.hasPrefix(norm + "/") { return 1 }
        }
        for expanded in expandedDirectoryPaths {
            let en = standardizedPath(expanded)
            if norm == en || norm.hasPrefix(en + "/") || en.hasPrefix(norm + "/") { return 1 }
            let parent = URL(fileURLWithPath: norm).deletingLastPathComponent().standardizedFileURL.path
            let expandedParent = URL(fileURLWithPath: en).deletingLastPathComponent().standardizedFileURL.path
            if parent == expandedParent { return 1 }
        }
        return 2
    }

    private static func isEnabledRootDirectory(_ path: String, appState: AppState) -> Bool {
        let norm = standardizedPath(path)
        for root in appState.config.rootDirectoriesForFileTree() {
            let rootNorm = AppConfig.standardizedRootDirectoryPath(root)
            if norm == rootNorm { return true }
        }
        return false
    }

    private static func directoryContainsImagesForFilter(
        at path: String,
        mode: String,
        pattern: String,
        appState: AppState
    ) -> Bool {
        if mode == "all" { return true }

        if let cached = FileTreeImageDiscovery.shared.cachedResult(path: path, appState: appState) {
            return cached
        }

        let extensions = appState.config.imageExtensions
        if quickCheckMatchingImages(
            at: path,
            mode: mode,
            pattern: pattern,
            imageExtensions: extensions
        ) {
            noteDirectoryDiscoveryResult(at: path, hasImages: true)
            return true
        }

        if discoveryChecksAllowed(path: path, appState: appState) {
            let priority = deepCheckPriority(for: path)
            FileTreeImageDiscovery.shared.scheduleCheck(path: path, appState: appState, priority: priority) { discoveredPath, hasImages in
                let normalized = standardizedPath(discoveredPath)
                if cache[normalized] == hasImages { return }
                noteDirectoryDiscoveryResult(at: discoveredPath, hasImages: hasImages)
                scheduleDebouncedUpdate(discoveredPath: discoveredPath)
            }
        }
        if isEnabledRootDirectory(path, appState: appState) { return true }
        return false
    }

    /// Disclosure triangle: any non-excluded child directory exists (filter applied when children load).
    static func hasExpandableChildDirectory(at path: String, appState: AppState) -> Bool {
        let normalized = standardizedPath(path)
        if let cached = expandableChildCache[normalized] {
            return cached
        }
        let result = !immediateChildDirectoryPaths(at: path, appState: appState).isEmpty
        expandableChildCache[normalized] = result
        return result
    }

    static func shouldShowDirectory(at path: String, appState: AppState, rootPaths: [String]) -> Bool {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        let normalizedRoots = rootPaths.map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL.path
        }
        if normalizedRoots.contains(normalized) {
            return true
        }

        let mode = appState.filterSettings.filteredTree
        if mode == "all" { return true }

        // Keep ancestors of the highlighted image directory visible (Python priority_paths).
        if isOnNavigationPath(normalized, appState: appState) {
            return true
        }

        let pattern = mode == "use_filter" ? appState.filterSettings.filterPattern : "*"
        let includeHidden = appState.config.bool(forKey: "show_hidden_directories", default: false)
        let key = "\(mode)|\(pattern)|hidden:\(includeHidden)"
        if key != cacheKey {
            cache.removeAll()
            cacheKey = key
            FileTreeImageDiscovery.shared.invalidate()
        }
        if let cached = cache[normalized] {
            return cached
        }

        let result = directoryContainsImagesForFilter(
            at: normalized,
            mode: mode,
            pattern: pattern,
            appState: appState
        )
        cache[normalized] = result
        return result
    }

    /// Current thumbnail directory and its ancestors (not stale `priority_paths` from earlier tree clicks).
    private static func isOnNavigationPath(_ path: String, appState: AppState) -> Bool {
        let pathNorm = standardizedPath(path)
        // Python `priority_paths`: keep ancestors of the highlighted path visible in filtered modes.
        for priority in priorityPaths {
            if priority == pathNorm || priority.hasPrefix(pathNorm + "/") {
                return true
            }
        }
        guard let highlight = highlightDirectory(appState: appState) else { return false }
        let highlightNorm = standardizedPath(highlight)
        if pathNorm == highlightNorm { return true }
        return highlightNorm.hasPrefix(pathNorm + "/")
    }

    /// Hidden directory entries skipped by `skipsHiddenFiles` but needed to reach the highlight path.
    static func requiredNavigationChildPaths(under parentPath: String, appState: AppState) -> [String] {
        guard !appState.config.bool(forKey: "show_hidden_directories", default: false) else { return [] }
        let parentNorm = standardizedPath(parentPath)
        var firstComponents: Set<String> = []
        func collectRouteSegment(to target: String) {
            let targetNorm = standardizedPath(target)
            guard targetNorm.hasPrefix(parentNorm + "/") else { return }
            var rel = String(targetNorm.dropFirst(parentNorm.count))
            if rel.hasPrefix("/") { rel.removeFirst() }
            guard let first = rel.split(separator: "/").first, !first.isEmpty else { return }
            firstComponents.insert(String(first))
        }
        for priority in priorityPaths { collectRouteSegment(to: priority) }
        if let highlight = highlightDirectory(appState: appState) {
            collectRouteSegment(to: highlight)
        }
        return firstComponents.map { parentNorm + "/" + $0 }
    }

    private static func navigationDirectories(appState: AppState) -> [String] {
        var directories: [String] = []
        if let highlight = highlightDirectory(appState: appState) {
            directories.append(highlight)
        }
        if let current = appState.fileData.currentDirectory {
            let normalized = standardizedPath(current)
            if !directories.contains(normalized) {
                directories.append(normalized)
            }
        }
        return directories
    }
}
