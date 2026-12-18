import Foundation

/// Port of `browser_window/managers/rename_status_manager.py`.
@Observable
@MainActor
final class RenameStatusManager {
    private let statusFileURL: URL
    private var statusCache: [String: Bool] = [:]
    private(set) var isEnabled = false

    init(dataDirectory: URL) {
        statusFileURL = dataDirectory.appendingPathComponent("rename_status.json")
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if !enabled {
            statusCache.removeAll()
            try? FileManager.default.removeItem(at: statusFileURL)
        }
    }

    func toggle() {
        setEnabled(!isEnabled)
    }

    func directoryStatus(_ directory: String) -> Bool? {
        guard isEnabled else { return nil }
        let key = Self.normalizePath(directory)
        return statusCache[key]
    }

    func migrateDirectoryPath(from oldPath: String, to newPath: String) {
        guard isEnabled else { return }
        let oldKey = Self.normalizePath(oldPath)
        let newKey = Self.normalizePath(newPath)
        if let value = statusCache.removeValue(forKey: oldKey) {
            statusCache[newKey] = value
            persistCache()
        }
    }

    /// Full recursive scan from each root (used when enabling the feature).
    /// Returns sorted normalized paths of directories that would otherwise pass but contain
    /// hidden image files that do not match the rename pattern.
    @discardableResult
    func fullScanFromRoots(_ roots: [String], config: AppConfig, filterPattern: String) -> [String] {
        guard isEnabled else { return [] }
        let params = Self.scanParameters(config: config, filterPattern: filterPattern)
        var blockedByHidden = Set<String>()
        for root in roots {
            blockedByHidden.formUnion(
                updateStatusForDirectoryTree(
                    rootDirectory: root,
                    params: params,
                    visibleDirectories: nil
                )
            )
        }
        return blockedByHidden.sorted()
    }

    /// Scan visible directories and their immediate child folders (tree expand).
    func scanVisibleDirectories(_ directories: [String], config: AppConfig, filterPattern: String) {
        guard isEnabled else { return }
        let params = Self.scanParameters(config: config, filterPattern: filterPattern)
        for directory in directories {
            updateStatusForDirectoryTree(
                rootDirectory: directory,
                params: params,
                visibleDirectories: [directory]
            )
        }
    }

    private struct ScanParameters {
        var renamePrefixTemplate: String
        var incrementLength: Int
        var maxDepth: Int
        var filterPattern: String
        var extensions: [String]
    }

    private static func scanParameters(config: AppConfig, filterPattern: String) -> ScanParameters {
        let settings = config.rawSettings()
        let renamePrefixTemplate = settings["rename_custom_prefix"] as? String ?? "image-%d"
        return ScanParameters(
            renamePrefixTemplate: renamePrefixTemplate,
            incrementLength: config.int(forKey: "rename_increment_length", default: 5),
            maxDepth: config.int(forKey: "rename_status_max_depth", default: 3),
            filterPattern: filterPattern,
            extensions: config.imageExtensions
        )
    }

    private enum DirectoryCheckResult {
        case valid
        case invalid
        case blockedByHiddenImages
    }

    @discardableResult
    private func updateStatusForDirectoryTree(
        rootDirectory: String,
        params: ScanParameters,
        visibleDirectories: [String]?
    ) -> Set<String> {
        let (statusMap, blockedByHidden) = Self.scanDirectoryTree(
            rootDirectory: rootDirectory,
            maxDepth: params.maxDepth,
            renamePrefixTemplate: params.renamePrefixTemplate,
            incrementLength: params.incrementLength,
            filterPattern: params.filterPattern,
            extensions: params.extensions,
            visibleDirectories: visibleDirectories
        )
        applyStatusMap(statusMap)
        persistCache()
        return blockedByHidden
    }

    private func applyStatusMap(_ statusMap: [String: Bool]) {
        for (directory, status) in statusMap {
            let key = Self.normalizePath(directory)
            if status {
                statusCache[key] = true
            } else {
                statusCache.removeValue(forKey: key)
            }
        }
    }

    private func persistCache() {
        let trueOnly = statusCache.filter { $0.value }
        guard let data = try? JSONSerialization.data(withJSONObject: trueOnly) else { return }
        try? data.write(to: statusFileURL)
    }

    private static func normalizePath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private static func recordCheckResult(
        _ result: DirectoryCheckResult,
        for directory: String,
        statusMap: inout [String: Bool],
        blockedByHidden: inout Set<String>
    ) {
        statusMap[directory] = (result == .valid)
        if result == .blockedByHiddenImages {
            blockedByHidden.insert(normalizePath(directory))
        }
    }

    private static func scanDirectoryTree(
        rootDirectory: String,
        maxDepth: Int,
        renamePrefixTemplate: String,
        incrementLength: Int,
        filterPattern: String,
        extensions: [String],
        visibleDirectories: [String]?
    ) -> ([String: Bool], Set<String>) {
        var statusMap: [String: Bool] = [:]
        var blockedByHidden = Set<String>()

        if let visibleDirectories {
            for directory in visibleDirectories {
                guard isDirectory(at: directory) else { continue }
                recordCheckResult(
                    checkDirectoryStatus(
                        directory: directory,
                        renamePrefixTemplate: renamePrefixTemplate,
                        incrementLength: incrementLength,
                        filterPattern: filterPattern,
                        extensions: extensions
                    ),
                    for: directory,
                    statusMap: &statusMap,
                    blockedByHidden: &blockedByHidden
                )
                guard let entries = try? FileManager.default.contentsOfDirectory(atPath: directory) else { continue }
                for entry in entries {
                    let subdir = (directory as NSString).appendingPathComponent(entry)
                    guard isDirectory(at: subdir) else { continue }
                    recordCheckResult(
                        checkDirectoryStatus(
                            directory: subdir,
                            renamePrefixTemplate: renamePrefixTemplate,
                            incrementLength: incrementLength,
                            filterPattern: filterPattern,
                            extensions: extensions
                        ),
                        for: subdir,
                        statusMap: &statusMap,
                        blockedByHidden: &blockedByHidden
                    )
                }
            }
        } else {
            scanRecursive(
                directory: rootDirectory,
                currentDepth: 0,
                maxDepth: maxDepth,
                renamePrefixTemplate: renamePrefixTemplate,
                incrementLength: incrementLength,
                filterPattern: filterPattern,
                extensions: extensions,
                statusMap: &statusMap,
                blockedByHidden: &blockedByHidden
            )
        }

        return (statusMap, blockedByHidden)
    }

    private static func scanRecursive(
        directory: String,
        currentDepth: Int,
        maxDepth: Int,
        renamePrefixTemplate: String,
        incrementLength: Int,
        filterPattern: String,
        extensions: [String],
        statusMap: inout [String: Bool],
        blockedByHidden: inout Set<String>
    ) {
        guard currentDepth <= maxDepth else { return }
        guard isDirectory(at: directory) else { return }

        recordCheckResult(
            checkDirectoryStatus(
                directory: directory,
                renamePrefixTemplate: renamePrefixTemplate,
                incrementLength: incrementLength,
                filterPattern: filterPattern,
                extensions: extensions
            ),
            for: directory,
            statusMap: &statusMap,
            blockedByHidden: &blockedByHidden
        )

        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return }
        for entry in entries {
            let subdir = (directory as NSString).appendingPathComponent(entry)
            guard isDirectory(at: subdir) else { continue }
            scanRecursive(
                directory: subdir,
                currentDepth: currentDepth + 1,
                maxDepth: maxDepth,
                renamePrefixTemplate: renamePrefixTemplate,
                incrementLength: incrementLength,
                filterPattern: filterPattern,
                extensions: extensions,
                statusMap: &statusMap,
                blockedByHidden: &blockedByHidden
            )
        }
    }

    private static func isDirectory(at path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    private static func checkDirectoryStatus(
        directory: String,
        renamePrefixTemplate: String,
        incrementLength: Int,
        filterPattern: String,
        extensions: [String]
    ) -> DirectoryCheckResult {
        guard isDirectory(at: directory) else { return .invalid }

        let dirname = (directory as NSString).lastPathComponent
        let prefix: String
        if renamePrefixTemplate.contains("%d") || renamePrefixTemplate.contains("%D") {
            prefix = renamePrefixTemplate
                .replacingOccurrences(of: "%d", with: dirname)
                .replacingOccurrences(of: "%D", with: dirname)
        } else if renamePrefixTemplate.isEmpty {
            prefix = "image"
        } else {
            prefix = renamePrefixTemplate.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        }

        let extSet = Set(extensions.map { AppConfig.normalizeExtension($0) })
        guard !extSet.isEmpty else { return .invalid }

        guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory) else {
            return .invalid
        }
        var imageFiles = files.filter { name in
            let path = (directory as NSString).appendingPathComponent(name)
            var isFileDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isFileDir), !isFileDir.boolValue else {
                return false
            }
            return extSet.contains(AppConfig.normalizeExtension((name as NSString).pathExtension))
        }
        guard !imageFiles.isEmpty else { return .invalid }

        if !filterPattern.isEmpty, filterPattern != "*" {
            imageFiles = imageFiles.filter {
                DirectoryScanner.matchesGlob($0, pattern: filterPattern)
            }
        }
        guard !imageFiles.isEmpty else { return .invalid }

        var hasVisibleImage = false
        var hasInvalidHiddenImage = false
        for filename in imageFiles {
            let isHidden = filename.hasPrefix(".")
            if !isHidden {
                hasVisibleImage = true
            }
            if extractNumber(from: filename, prefix: prefix, incrementLength: incrementLength) == nil {
                if isHidden {
                    hasInvalidHiddenImage = true
                } else {
                    return .invalid
                }
            }
        }
        if hasInvalidHiddenImage {
            return hasVisibleImage ? .blockedByHiddenImages : .invalid
        }
        return .valid
    }

    private static func extractNumber(
        from filename: String,
        prefix: String,
        incrementLength: Int
    ) -> Int? {
        let base = (filename as NSString).deletingPathExtension
        let patterns = [
            "^\(NSRegularExpression.escapedPattern(for: prefix))-(\\d+)$",
            "^\(NSRegularExpression.escapedPattern(for: prefix))(\\d+)$",
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(base.startIndex..<base.endIndex, in: base)
            guard let match = regex.firstMatch(in: base, range: range),
                  match.numberOfRanges > 1,
                  let numberRange = Range(match.range(at: 1), in: base) else { continue }
            let numberStr = String(base[numberRange])
            guard numberStr.count == incrementLength, let number = Int(numberStr) else { continue }
            return number
        }
        return nil
    }
}