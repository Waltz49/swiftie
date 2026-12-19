import Foundation

/// First folder with default image extensions for a new profile (no saved directory).
enum StartupImageDirectoryDiscovery {
    private static let homeChildPriority = ["Pictures", "Downloads", "Desktop"]

    struct Options: Sendable {
        let homeDirectory: String
        let extensions: [String]
        let maxDepth: Int
        let excludedPaths: [String]
        let includeHidden: Bool
        let followSymlinks: Bool
        let enabledRootPaths: Set<String>
    }

    /// BFS from `~` through subdirectories (same depth rules as file-tree image discovery / `search_depth`).
    nonisolated static func firstDirectoryContainingImages(options: Options) -> String? {
        let normalizedExtensions = Set(options.extensions.map { DirectoryScanner.normalizeExtensionToken($0) })
        guard !normalizedExtensions.isEmpty else { return nil }

        let home = URL(fileURLWithPath: options.homeDirectory).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: home.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }

        var queue: [(URL, Int)] = [(home, 0)]
        var head = 0

        while head < queue.count {
            let (dirURL, depth) = queue[head]
            head += 1
            let dirPath = dirURL.standardizedFileURL.path

            if DirectoryScanner.isExcludedPath(dirPath, excluded: options.excludedPaths) { continue }
            if shouldSkipDirectoryPath(dirPath) { continue }
            if depth > options.maxDepth { continue }

            if directoryHasMatchingImage(
                at: dirURL,
                extensions: normalizedExtensions,
                excludedPaths: options.excludedPaths,
                includeHidden: options.includeHidden
            ) {
                return dirPath
            }

            guard depth < options.maxDepth else { continue }

            let subdirs = childDirectories(
                of: dirURL,
                options: options
            )
            let ordered: [URL]
            if dirURL.standardizedFileURL.path == home.path {
                ordered = prioritizeHomeChildren(subdirs)
            } else {
                ordered = subdirs.sorted { $0.path.localizedCaseInsensitiveCompare($1.path) == .orderedAscending }
            }
            for child in ordered {
                queue.append((child, depth + 1))
            }
        }

        return nil
    }

    nonisolated private static func prioritizeHomeChildren(_ subdirs: [URL]) -> [URL] {
        guard !subdirs.isEmpty else { return [] }
        var byName: [String: URL] = [:]
        for url in subdirs {
            byName[url.lastPathComponent] = url
        }
        var ordered: [URL] = []
        ordered.reserveCapacity(subdirs.count)
        for name in homeChildPriority {
            if let url = byName.removeValue(forKey: name) {
                ordered.append(url)
            }
        }
        let rest = byName.values.sorted {
            $0.path.localizedCaseInsensitiveCompare($1.path) == .orderedAscending
        }
        ordered.append(contentsOf: rest)
        return ordered
    }

    nonisolated private static func childDirectories(of dirURL: URL, options: Options) -> [URL] {
        let enumerationOptions: FileManager.DirectoryEnumerationOptions =
            options.includeHidden ? [] : [.skipsHiddenFiles]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey],
            options: enumerationOptions
        ) else { return [] }

        var subdirs: [URL] = []
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey])
            if values?.isSymbolicLink == true {
                let linkPath = entry.standardizedFileURL.path
                if !options.followSymlinks, !options.enabledRootPaths.contains(linkPath) { continue }
            }
            guard values?.isDirectory == true else { continue }
            guard !FileTreeExcludedExtensions.shouldExcludeDirectory(named: entry.lastPathComponent) else {
                continue
            }
            subdirs.append(entry)
        }
        return subdirs
    }

    nonisolated private static func directoryHasMatchingImage(
        at dirURL: URL,
        extensions: Set<String>,
        excludedPaths: [String],
        includeHidden: Bool
    ) -> Bool {
        let enumerationOptions: FileManager.DirectoryEnumerationOptions =
            includeHidden ? [] : [.skipsHiddenFiles]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isHiddenKey],
            options: enumerationOptions
        ) else { return false }

        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.isRegularFileKey, .isHiddenKey])
            guard values?.isRegularFile == true else { continue }
            if FileTreeImageFileFilter.isHiddenImageFile(isHidden: values?.isHidden) { continue }
            let ext = DirectoryScanner.normalizeExtensionToken(entry.pathExtension)
            guard extensions.contains(ext) else { continue }
            let filePath = entry.standardizedFileURL.path
            if DirectoryScanner.isExcludedPath(filePath, excluded: excludedPaths) { continue }
            return true
        }
        return false
    }

    nonisolated private static func shouldSkipDirectoryPath(_ path: String) -> Bool {
        for pattern in FileTreeSkippedPathPatterns.patterns {
            if path.contains(pattern) { return true }
        }
        return false
    }
}