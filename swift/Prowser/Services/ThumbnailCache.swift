import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Thumbnail memory + disk cache. Port of `cache/image_cache.py` (incremental).
actor ThumbnailCache {
    private struct MemoryEntry {
        let image: NSImage
        var lastUsed: UInt64
        let pixelSize: Int
    }

    private let thumbnailDirectory: URL
    private let appCacheDirectory: URL
    private let appCacheDirectoryStandardizedPath: String
    private var ignoreExifRotation: Bool
    private var memoryCache: [String: MemoryEntry] = [:]
    private var memoryKeysByPath: [String: Set<String>] = [:]
    /// Cached on-disk thumbnail sizes per normalized image path (avoids full cache-dir scans).
    private var diskSizesByPath: [String: Set<Int>] = [:]
    private var mtimeStatCache: [String: (mtime: Int?, cachedAt: Date)] = [:]
    private var lruCounter: UInt64 = 0
    private let memoryLimit = 12_000
    private let statCacheMaxAge: TimeInterval = 60
    private let statCacheMaxEntries = 10_000
    private struct InflightGeneration {
        let id: UInt64
        let imagePath: String
        let task: Task<GeneratedThumbnail?, Never>
        let priority: ThumbnailLoadPriority
        let queueOrder: Int
    }

    private var inflightGenerations: [String: InflightGeneration] = [:]
    private var inflightSequence: UInt64 = 0
    /// Bumped when viewport reprioritizes or background queue is cleared; stale work is dropped after acquire/decode.
    private var decodeQueueGeneration: UInt64 = 0
    /// Last background batch session accepted from the thumbnail grid (`backgroundLoadSession`).
    private var acceptedBackgroundLoadSession: UInt64 = 0
    /// Built once per cache lifecycle; avoids per-image `contentsOfDirectory` in `scaledDownFromLarger`.
    private var lazyDiskThumbnailIndex: DiskThumbnailIndex?
    private var diskIndexBuildTask: Task<DiskThumbnailIndex, Never>?
    /// Bumped when the on-disk thumbnail set is reset; in-flight index builds must not repopulate `lazyDiskThumbnailIndex`.
    private var diskIndexGeneration: UInt64 = 0
    private var diskIndexBuildTaskGeneration: UInt64 = 0
    /// Bumped for every disk-cache clear. In-flight JPEG writes captured an older value and must not recreate files.
    private var diskPersistGeneration: UInt64 = 0
    /// Bumped per path by `invalidate(for:)`. Same purpose as `diskPersistGeneration` for one file.
    private var diskPersistEpochByPath: [String: UInt64] = [:]
    private let decodePool = ThumbnailDecodePool(maxConcurrent: 4)

    init(paths: ProfilePaths, ignoreExifRotation: Bool) {
        thumbnailDirectory = paths.thumbnailCacheDirectory
        appCacheDirectory = paths.imageCacheDirectory
        appCacheDirectoryStandardizedPath = ThumbnailCacheKey.normalizeImagePath(appCacheDirectory.path)
        self.ignoreExifRotation = ignoreExifRotation
    }

    func updateExifSetting(ignore: Bool) {
        if ignore != ignoreExifRotation {
            ignoreExifRotation = ignore
            memoryCache.removeAll()
            memoryKeysByPath.removeAll()
            diskSizesByPath.removeAll()
            mtimeStatCache.removeAll()
            invalidateDiskIndexState()
        }
    }

    private func invalidateDiskIndexState() {
        diskIndexGeneration += 1
        lazyDiskThumbnailIndex = nil
        diskIndexBuildTask?.cancel()
        diskIndexBuildTask = nil
    }

    func invalidate(for imagePath: String) {
        let normalized = ThumbnailCacheKey.normalizeImagePath(imagePath)
        mtimeStatCache.removeValue(forKey: normalized)
        if let keys = memoryKeysByPath.removeValue(forKey: normalized) {
            for key in keys {
                memoryCache.removeValue(forKey: key)
            }
        }
        diskSizesByPath.removeValue(forKey: normalized)
        diskPersistEpochByPath[normalized, default: 0] += 1
    }

    func invalidateMemory(for imagePaths: [String]) {
        for path in imagePaths {
            invalidate(for: path)
        }
    }

    /// Python `clear_cache_for_directory(..., skip_disk_deletion=False)` — drop memory and `{key}_*.jpg` files.
    @discardableResult
    func removeDiskThumbnails(for imagePaths: [String]) async -> Int {
        guard !imagePaths.isEmpty else { return 0 }
        let indexSnapshot = lazyDiskThumbnailIndex?.sizesByKey
        let keys = imagePaths.map { cacheKey(for: $0) }
        let directoryPath = thumbnailDirectory.path
        let removed = await ThumbnailBlockingIO.removeThumbnailFiles(
            directoryPath: directoryPath,
            cacheKeys: keys,
            indexSizesByKey: indexSnapshot
        )
        for path in imagePaths {
            invalidate(for: path)
        }
        if lazyDiskThumbnailIndex != nil {
            var map = lazyDiskThumbnailIndex!.sizesByKey
            for key in keys {
                map.removeValue(forKey: key)
            }
            lazyDiskThumbnailIndex = DiskThumbnailIndex(sizesByKey: map)
        }
        return removed
    }

    /// Python `clear_cache("thumbnails")` — drop in-memory thumbnails and cancel queued decodes after disk cache changes.
    func resetAfterDiskCacheMutation() async {
        decodeQueueGeneration += 1
        diskPersistGeneration += 1
        diskPersistEpochByPath.removeAll()
        for entry in inflightGenerations.values {
            entry.task.cancel()
        }
        inflightGenerations.removeAll()
        memoryCache.removeAll()
        memoryKeysByPath.removeAll()
        diskSizesByPath.removeAll()
        mtimeStatCache.removeAll()
        invalidateDiskIndexState()
        await decodePool.cancelWaiters(withPriorityAtMost: ThumbnailLoadPriority.visible.rawValue)
    }

    private func diskIndexOrBuild() async -> DiskThumbnailIndex {
        if let lazyDiskThumbnailIndex {
            return lazyDiskThumbnailIndex
        }
        if let diskIndexBuildTask {
            let buildGeneration = diskIndexBuildTaskGeneration
            let built = await diskIndexBuildTask.value
            if let lazyDiskThumbnailIndex {
                return lazyDiskThumbnailIndex
            }
            guard buildGeneration == diskIndexGeneration else {
                return await diskIndexOrBuild()
            }
            lazyDiskThumbnailIndex = built
            return built
        }
        let buildGeneration = diskIndexGeneration
        let directoryPath = thumbnailDirectory.path
        let task = Task {
            await ThumbnailBlockingIO.diskThumbnailIndex(directoryPath: directoryPath)
        }
        diskIndexBuildTaskGeneration = buildGeneration
        diskIndexBuildTask = task
        let built = await task.value
        diskIndexBuildTask = nil
        if buildGeneration != diskIndexGeneration {
            return await diskIndexOrBuild()
        }
        if lazyDiskThumbnailIndex == nil {
            lazyDiskThumbnailIndex = built
        }
        return lazyDiskThumbnailIndex ?? built
    }

    func cacheKey(for imagePath: String) -> String {
        ThumbnailCacheKey.computeCacheKey(
            imagePath: imagePath,
            appCacheDir: appCacheDirectoryStandardizedPath,
            ignoreExifRotation: ignoreExifRotation,
            mtime: resolvedMtime(for: imagePath)
        )
    }

    func diskURL(for imagePath: String, size: Int) -> URL {
        let key = cacheKey(for: imagePath)
        return thumbnailDirectory.appendingPathComponent(
            ThumbnailCacheKey.diskFilename(cacheKey: key, size: size),
            isDirectory: false
        )
    }

    /// Cache lookup only (no generation). Returns `CGImage` so `@MainActor` callers
    /// can build `NSImage` without crossing a non-Sendable boundary.
    func cachedThumbnail(for imagePath: String, size: Int) async -> CGImage? {
        let memoryKey = memoryKey(for: imagePath, size: size)
        return await cachedThumbnailResult(memoryKey: memoryKey, imagePath: imagePath, size: size)?.image
    }

    func storeThumbnail(_ image: NSImage, for imagePath: String, size: Int) throws {
        let memoryKey = memoryKey(for: imagePath, size: size)
        storeInMemory(key: memoryKey, image: image, imagePath: imagePath, pixelSize: size)

        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
            return
        }
        let url = diskURL(for: imagePath, size: size)
        try jpeg.write(to: url, options: .atomic)
        registerDiskSize(imagePath: imagePath, size: size)
    }

    struct GeneratedThumbnail: Sendable {
        let image: CGImage
        /// Original pixel size after EXIF orientation, matching Python `loader_metadata`.
        /// Zero when served from the thumbnail JPEG cache (that file is not the original).
        let originalWidth: Int
        let originalHeight: Int
    }

    /// Python `is_thumbnail_cached_on_disk` — exact size or any larger variant on disk for this cache key.
    func isThumbnailSatisfiedOnDisk(for imagePath: String, size: Int) -> Bool {
        isThumbnailSatisfiedOnDisk(for: imagePath, size: size, diskIndex: nil)
    }

    func isThumbnailSatisfiedOnDisk(
        for imagePath: String,
        size: Int,
        diskIndex: DiskThumbnailIndex?
    ) -> Bool {
        let normalized = ThumbnailCacheKey.normalizeImagePath(imagePath)
        if let sizes = diskSizesByPath[normalized], sizes.contains(where: { $0 >= size }) {
            let key = cacheKey(for: imagePath)
            for cachedSize in sizes where cachedSize >= size {
                let url = thumbnailDirectory.appendingPathComponent(
                    ThumbnailCacheKey.diskFilename(cacheKey: key, size: cachedSize)
                )
                if FileManager.default.fileExists(atPath: url.path) {
                    return true
                }
            }
            diskSizesByPath.removeValue(forKey: normalized)
        }
        let key = cacheKey(for: imagePath)
        if let diskIndex, let sizes = diskIndex.sizesByKey[key], sizes.contains(where: { $0 >= size }) {
            for cachedSize in sizes where cachedSize >= size {
                registerDiskSize(imagePath: imagePath, size: cachedSize)
            }
            return true
        }
        let exactURL = thumbnailDirectory.appendingPathComponent(
            ThumbnailCacheKey.diskFilename(cacheKey: key, size: size)
        )
        if FileManager.default.fileExists(atPath: exactURL.path) {
            registerDiskSize(imagePath: imagePath, size: size)
            return true
        }
        if diskIndex == nil, let sizes = lazyDiskThumbnailIndex?.sizesByKey[key], sizes.contains(where: { $0 >= size }) {
            for cachedSize in sizes where cachedSize >= size {
                registerDiskSize(imagePath: imagePath, size: cachedSize)
            }
            return true
        }
        return false
    }

    /// Idle background gather: persist at `size` when missing; returns true only when disk cache newly satisfied.
    func warmIdleBackgroundThumbnail(for imagePath: String, size: Int) async -> Bool {
        if isThumbnailSatisfiedOnDisk(for: imagePath, size: size) {
            return false
        }
        _ = await generateThumbnailResult(
            for: imagePath,
            size: size,
            priority: .background,
            queueOrder: ThumbnailQueueOrdering.background
        )
        return isThumbnailSatisfiedOnDisk(for: imagePath, size: size)
    }

    /// Returns `CGImage` so callers on `@MainActor` can build `NSImage` without crossing a non-Sendable boundary.
    func generateThumbnail(
        for imagePath: String,
        size: Int,
        priority: ThumbnailLoadPriority = .default
    ) async -> CGImage? {
        await generateThumbnailResult(for: imagePath, size: size, priority: priority)?.image
    }

    func generateThumbnailResult(
        for imagePath: String,
        size: Int,
        priority: ThumbnailLoadPriority = .default,
        queueOrder: Int = ThumbnailQueueOrdering.background,
        backgroundLoadSession: UInt64? = nil
    ) async -> GeneratedThumbnail? {
        let memoryKey = memoryKey(for: imagePath, size: size)
        if let cached = await cachedThumbnailResult(memoryKey: memoryKey, imagePath: imagePath, size: size) {
            return cached
        }
        if let scaled = await scaledDownFromLarger(imagePath: imagePath, size: size) {
            return scaled
        }

        if priority == .background, let session = backgroundLoadSession,
           session != acceptedBackgroundLoadSession {
            return nil
        }

        if let existing = inflightGenerations[memoryKey] {
            let lowerPriority = priority.rawValue < existing.priority.rawValue
            let samePriorityLaterInQueue = priority.rawValue == existing.priority.rawValue
                && queueOrder >= existing.queueOrder
            if lowerPriority || samePriorityLaterInQueue {
                return await existing.task.value
            }
            existing.task.cancel()
            inflightGenerations.removeValue(forKey: memoryKey)
        }

        let enqueuedGeneration = decodeQueueGeneration
        let ignoreExif = ignoreExifRotation
        inflightSequence += 1
        let generationID = inflightSequence
        let task = Task<GeneratedThumbnail?, Never> {
            await decodePool.generate(
                imagePath: imagePath,
                size: size,
                ignoreExifRotation: ignoreExif,
                priority: priority,
                queueOrder: queueOrder
            )
        }
        inflightGenerations[memoryKey] = InflightGeneration(
            id: generationID,
            imagePath: imagePath,
            task: task,
            priority: priority,
            queueOrder: queueOrder
        )
        let generated = await task.value
        if inflightGenerations[memoryKey]?.id == generationID {
            inflightGenerations.removeValue(forKey: memoryKey)
        }

        if enqueuedGeneration != decodeQueueGeneration {
            if let generated {
                return await storeGeneratedThumbnail(generated, imagePath: imagePath, size: size, memoryKey: memoryKey)
            }
            return nil
        }
        if priority == .background, let session = backgroundLoadSession,
           session != acceptedBackgroundLoadSession {
            return nil
        }
        guard let generated else { return nil }
        return await storeGeneratedThumbnail(generated, imagePath: imagePath, size: size, memoryKey: memoryKey)
    }

    private func storeGeneratedThumbnail(
        _ generated: GeneratedThumbnail,
        imagePath: String,
        size: Int,
        memoryKey: String
    ) async -> GeneratedThumbnail {
        let image = NSImage(
            cgImage: generated.image,
            size: NSSize(width: generated.image.width, height: generated.image.height)
        )
        storeThumbnailOffDiskIO(image, for: imagePath, size: size, memoryKey: memoryKey)
        return generated
    }

    /// Drop pending decodes at or below `maxPriority` (Python `clear_queued_thumbnail_requests(max_priority:)`).
    func clearQueuedThumbnailRequests(maxPriority: ThumbnailLoadPriority) async {
        decodeQueueGeneration += 1
        let limit = maxPriority.rawValue
        for (key, entry) in inflightGenerations where entry.priority.rawValue <= limit {
            entry.task.cancel()
            inflightGenerations.removeValue(forKey: key)
        }
        await decodePool.cancelWaiters(withPriorityAtMost: limit)
    }

    /// Cancel off-viewport and stale-priority work, then callers queue viewport paths top-down.
    func reprioritizeForViewport(
        orderedVisiblePaths: [String],
        orderedNearPaths: [String]
    ) async {
        decodeQueueGeneration += 1
        let visibleSet = Set(orderedVisiblePaths)
        let nearSet = Set(orderedNearPaths)
        let keepSet = visibleSet.union(nearSet)

        for (key, entry) in inflightGenerations {
            let path = entry.imagePath
            let shouldCancel: Bool
            if visibleSet.contains(path) {
                shouldCancel = entry.priority.rawValue < ThumbnailLoadPriority.visible.rawValue
            } else if nearSet.contains(path) {
                shouldCancel = entry.priority.rawValue < ThumbnailLoadPriority.nearVisible.rawValue
            } else {
                shouldCancel = entry.priority.rawValue <= ThumbnailLoadPriority.nearVisible.rawValue
            }
            if shouldCancel {
                entry.task.cancel()
                inflightGenerations.removeValue(forKey: key)
            }
        }

        await decodePool.reprioritizeWaitersForViewport(
            visiblePaths: visibleSet,
            nearPaths: nearSet,
            keepPaths: keepSet
        )
    }

    func noteBackgroundLoadSession(_ session: UInt64) {
        acceptedBackgroundLoadSession = session
    }

    private func storeThumbnailOffDiskIO(
        _ image: NSImage,
        for imagePath: String,
        size: Int,
        memoryKey: String
    ) {
        storeInMemory(key: memoryKey, image: image, imagePath: imagePath, pixelSize: size)
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return
        }
        let url = diskURL(for: imagePath, size: size)
        let path = imagePath
        let normalized = ThumbnailCacheKey.normalizeImagePath(path)
        let pixelSize = size
        let generation = diskPersistGeneration
        let epoch = diskPersistEpochByPath[normalized] ?? 0
        Task {
            guard let jpeg = await ThumbnailBlockingIO.jpegData(from: cgImage) else { return }
            guard self.diskPersistStillValid(generation: generation, normalizedPath: normalized, epoch: epoch) else {
                return
            }
            do {
                try await ThumbnailBlockingIO.write(jpeg, to: url)
            } catch {
                return
            }
            guard self.diskPersistStillValid(generation: generation, normalizedPath: normalized, epoch: epoch) else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            self.registerDiskSize(imagePath: path, size: pixelSize)
        }
    }

    private func diskPersistStillValid(generation: UInt64, normalizedPath: String, epoch: UInt64) -> Bool {
        diskPersistGeneration == generation && (diskPersistEpochByPath[normalizedPath] ?? 0) == epoch
    }

    private func cachedThumbnailResult(memoryKey: String, imagePath: String, size: Int) async -> GeneratedThumbnail? {
        if let image = touchMemory(key: memoryKey),
           let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return GeneratedThumbnail(image: cgImage, originalWidth: 0, originalHeight: 0)
        }
        let url = diskURL(for: imagePath, size: size)
        guard let cgImage = await ThumbnailBlockingIO.readThumbnailJPEG(at: url) else {
            return nil
        }
        registerDiskSize(imagePath: imagePath, size: size)
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        storeInMemory(key: memoryKey, image: image, imagePath: imagePath, pixelSize: size)
        return GeneratedThumbnail(image: cgImage, originalWidth: 0, originalHeight: 0)
    }

    private func scaledDownFromLarger(imagePath: String, size: Int) async -> GeneratedThumbnail? {
        let normalized = ThumbnailCacheKey.normalizeImagePath(imagePath)
        if let keys = memoryKeysByPath[normalized] {
            var bestKey: String?
            var bestSize = Int.max
            for key in keys {
                guard let cachedSize = parseSize(fromMemoryKey: key), cachedSize > size else { continue }
                if cachedSize < bestSize, memoryCache[key] != nil {
                    bestSize = cachedSize
                    bestKey = key
                }
            }
            if let bestKey, let entry = memoryCache[bestKey],
               let scaled = scaleImage(entry.image, toMaxPixel: size),
               let cgImage = scaled.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let memoryKey = memoryKey(for: imagePath, size: size)
                storeInMemory(key: memoryKey, image: scaled, imagePath: imagePath, pixelSize: size)
                if !isThumbnailSatisfiedOnDisk(for: imagePath, size: size) {
                    storeThumbnailOffDiskIO(scaled, for: imagePath, size: size, memoryKey: memoryKey)
                }
                return GeneratedThumbnail(image: cgImage, originalWidth: 0, originalHeight: 0)
            }
        }

        let base = cacheKey(for: imagePath)
        // Smallest on-disk JPEG that still covers `size` (avoid loading 900px when 316 exists).
        var bestDiskSize = Int.max
        var bestDiskURL: URL?
        if let indexedSizes = diskSizesByPath[normalized], !indexedSizes.isEmpty {
            for cachedSize in indexedSizes where cachedSize >= size && cachedSize < bestDiskSize {
                bestDiskSize = cachedSize
                bestDiskURL = thumbnailDirectory.appendingPathComponent(
                    ThumbnailCacheKey.diskFilename(cacheKey: base, size: cachedSize)
                )
            }
        }
        if bestDiskURL == nil {
            let index = await diskIndexOrBuild()
            if let sizes = index.sizesByKey[base] {
                for cachedSize in sizes where cachedSize >= size && cachedSize < bestDiskSize {
                    bestDiskSize = cachedSize
                    bestDiskURL = thumbnailDirectory.appendingPathComponent(
                        ThumbnailCacheKey.diskFilename(cacheKey: base, size: cachedSize)
                    )
                }
                for cachedSize in sizes {
                    registerDiskSize(imagePath: imagePath, size: cachedSize)
                }
            }
        }
        guard let url = bestDiskURL,
              let diskImage = await ThumbnailBlockingIO.readThumbnailJPEG(at: url) else {
            return nil
        }
        let nsImage = NSImage(cgImage: diskImage, size: NSSize(width: diskImage.width, height: diskImage.height))
        guard let scaled = scaleImage(nsImage, toMaxPixel: size),
              let cgImage = scaled.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let memoryKey = memoryKey(for: imagePath, size: size)
        storeInMemory(key: memoryKey, image: scaled, imagePath: imagePath, pixelSize: size)
        if bestDiskSize != size || !isThumbnailSatisfiedOnDisk(for: imagePath, size: size) {
            storeThumbnailOffDiskIO(scaled, for: imagePath, size: size, memoryKey: memoryKey)
        }
        return GeneratedThumbnail(image: cgImage, originalWidth: 0, originalHeight: 0)
    }

    private func scaleImage(_ image: NSImage, toMaxPixel size: Int) -> NSImage? {
        let proposed = image.size
        guard proposed.width > 0, proposed.height > 0 else { return nil }
        let scale = min(Double(size) / proposed.width, Double(size) / proposed.height, 1)
        let drawSize = NSSize(width: proposed.width * scale, height: proposed.height * scale)
        let scaled = NSImage(size: drawSize)
        scaled.lockFocus()
        image.draw(
            in: NSRect(origin: .zero, size: drawSize),
            from: NSRect(origin: .zero, size: proposed),
            operation: .copy,
            fraction: 1
        )
        scaled.unlockFocus()
        return scaled
    }

    private func registerDiskSize(imagePath: String, size: Int) {
        let normalized = ThumbnailCacheKey.normalizeImagePath(imagePath)
        diskSizesByPath[normalized, default: []].insert(size)
        let cacheKeyBase = cacheKey(for: imagePath)
        if var map = lazyDiskThumbnailIndex?.sizesByKey {
            var sizes = map[cacheKeyBase] ?? []
            if !sizes.contains(size) {
                sizes.append(size)
                map[cacheKeyBase] = sizes
                lazyDiskThumbnailIndex = DiskThumbnailIndex(sizesByKey: map)
            }
        }
    }

    private func parseSize(fromMemoryKey key: String) -> Int? {
        guard let underscore = key.lastIndex(of: "_") else { return nil }
        return Int(key[key.index(after: underscore)...])
    }

    private func parseSize(fromDiskFilename filename: String, prefix: String) -> Int? {
        let stem = filename.dropFirst(prefix.count).dropLast(4)
        return Int(stem)
    }

    private func memoryKey(for imagePath: String, size: Int) -> String {
        "\(cacheKey(for: imagePath))_\(size)"
    }

    private func resolvedMtime(for imagePath: String) -> Int? {
        let pathStr = ThumbnailCacheKey.normalizeImagePath(imagePath)
        if ThumbnailCacheKey.isPathInAppCacheDirectory(
            imagePath: pathStr,
            appCacheDir: appCacheDirectoryStandardizedPath
        ) {
            return nil
        }
        let now = Date()
        if let cached = mtimeStatCache[pathStr],
           now.timeIntervalSince(cached.cachedAt) < statCacheMaxAge {
            return cached.mtime
        }
        let mtime: Int?
        if let attrs = try? FileManager.default.attributesOfItem(atPath: pathStr),
           let mtimeNumber = attrs[.modificationDate] as? Date {
            mtime = Int(mtimeNumber.timeIntervalSince1970)
        } else {
            mtime = nil
        }
        mtimeStatCache[pathStr] = (mtime, now)
        if mtimeStatCache.count > statCacheMaxEntries {
            let dropCount = statCacheMaxEntries / 10
            for key in mtimeStatCache.keys.prefix(dropCount) {
                mtimeStatCache.removeValue(forKey: key)
            }
        }
        return mtime
    }

    func statistics() -> (memoryCount: Int, diskCount: Int) {
        let diskCount = (try? FileManager.default.contentsOfDirectory(atPath: thumbnailDirectory.path).count) ?? 0
        return (memoryCache.count, diskCount)
    }

    /// One-shot thumbnail-directory listing: cache-key base → cached pixel sizes
    /// (Python `_thumbnail_prefix_index`, used by `is_thumbnail_cached_on_disk`).
    struct DiskThumbnailIndex: Sendable {
        let sizesByKey: [String: [Int]]
    }

    func diskThumbnailIndex() async -> DiskThumbnailIndex {
        await ThumbnailBlockingIO.diskThumbnailIndex(directoryPath: thumbnailDirectory.path)
    }

    /// Python `is_thumbnail_cached_on_disk` over a batch: an exact-size or any larger cached variant counts as cached.
    func pathsNeedingThumbnail(_ imagePaths: [String], size: Int, diskIndex: DiskThumbnailIndex) -> [String] {
        imagePaths.filter { path in
            guard let sizes = diskIndex.sizesByKey[cacheKey(for: path)] else { return true }
            return !sizes.contains { $0 >= size }
        }
    }

    private func touchMemory(key: String) -> NSImage? {
        guard var entry = memoryCache[key] else { return nil }
        lruCounter += 1
        entry.lastUsed = lruCounter
        memoryCache[key] = entry
        return entry.image
    }

    private func storeInMemory(key: String, image: NSImage, imagePath: String, pixelSize: Int) {
        while memoryCache.count >= memoryLimit {
            evictLeastRecentlyUsed()
        }
        lruCounter += 1
        memoryCache[key] = MemoryEntry(image: image, lastUsed: lruCounter, pixelSize: pixelSize)
        let normalized = ThumbnailCacheKey.normalizeImagePath(imagePath)
        memoryKeysByPath[normalized, default: []].insert(key)
    }

    private func evictLeastRecentlyUsed() {
        guard let victim = memoryCache.min(by: { $0.value.lastUsed < $1.value.lastUsed }) else { return }
        memoryCache.removeValue(forKey: victim.key)
        for (path, keys) in memoryKeysByPath where keys.contains(victim.key) {
            memoryKeysByPath[path] = keys.subtracting([victim.key])
            if memoryKeysByPath[path]?.isEmpty == true {
                memoryKeysByPath.removeValue(forKey: path)
            }
        }
    }
}

// MARK: - Off-actor decode / disk I/O (Python worker threads)

private actor ThumbnailDecodePool {
    private struct WaitEntry {
        let imagePath: String
        let priority: ThumbnailLoadPriority
        let queueOrder: Int
        let sequence: UInt64
        let continuation: CheckedContinuation<Void, Error>
    }

    private let maxConcurrent: Int
    private var active = 0
    private var activeBackgroundDecodes = 0
    private var waiters: [WaitEntry] = []
    private var waiterSequence: UInt64 = 0

    init(maxConcurrent: Int) {
        self.maxConcurrent = max(1, maxConcurrent)
    }

    func generate(
        imagePath: String,
        size: Int,
        ignoreExifRotation: Bool,
        priority: ThumbnailLoadPriority,
        queueOrder: Int
    ) async -> ThumbnailCache.GeneratedThumbnail? {
        do {
            try await acquire(imagePath: imagePath, priority: priority, queueOrder: queueOrder)
        } catch {
            return nil
        }
        defer { release(priority: priority) }
        if Task.isCancelled {
            return nil
        }
        // Full original decodes stay off the thumbnail read queue so cached JPEG loads are not starved.
        return await Task.detached(priority: .userInitiated) {
            ThumbnailDecodePool.decodeThumbnail(
                imagePath: imagePath,
                size: size,
                ignoreExifRotation: ignoreExifRotation
            )
        }.value
    }

    func cancelWaiters(withPriorityAtMost maxPriority: Int) {
        cancelWaiters { $0.priority.rawValue <= maxPriority }
    }

    func reprioritizeWaitersForViewport(
        visiblePaths: Set<String>,
        nearPaths: Set<String>,
        keepPaths: Set<String>
    ) {
        cancelWaiters { entry in
            if keepPaths.contains(entry.imagePath) {
                if visiblePaths.contains(entry.imagePath) {
                    return entry.priority.rawValue < ThumbnailLoadPriority.visible.rawValue
                }
                if nearPaths.contains(entry.imagePath) {
                    return entry.priority.rawValue < ThumbnailLoadPriority.nearVisible.rawValue
                }
            }
            return entry.priority.rawValue <= ThumbnailLoadPriority.nearVisible.rawValue
        }
    }

    private func cancelWaiters(where shouldCancel: (WaitEntry) -> Bool) {
        var kept: [WaitEntry] = []
        for entry in waiters {
            if shouldCancel(entry) {
                entry.continuation.resume(throwing: CancellationError())
            } else {
                kept.append(entry)
            }
        }
        waiters = kept
    }

    private func acquire(imagePath: String, priority: ThumbnailLoadPriority, queueOrder: Int) async throws {
        try Task.checkCancellation()
        while !canTakeDecodeSlot(priority: priority) {
            waiterSequence += 1
            let sequence = waiterSequence
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                waiters.append(
                    WaitEntry(
                        imagePath: imagePath,
                        priority: priority,
                        queueOrder: queueOrder,
                        sequence: sequence,
                        continuation: continuation
                    )
                )
                sortWaiters()
            }
            // `release` already reserved this slot before resuming the waiter.
            do {
                try Task.checkCancellation()
            } catch {
                release(priority: priority)
                throw error
            }
            return
        }
        active += 1
        if priority == .background {
            activeBackgroundDecodes += 1
        }
    }

    private func canTakeDecodeSlot(priority: ThumbnailLoadPriority) -> Bool {
        if active >= maxConcurrent { return false }
        if priority == .background {
            let highPriorityWaiting = waiters.contains {
                $0.priority.rawValue >= ThumbnailLoadPriority.nearVisible.rawValue
            }
            if highPriorityWaiting,
               activeBackgroundDecodes >= ThumbnailDecodeLimits.maxConcurrentBackgroundDecodes {
                return false
            }
        }
        return true
    }

    private func release(priority: ThumbnailLoadPriority) {
        active -= 1
        if priority == .background {
            activeBackgroundDecodes = max(0, activeBackgroundDecodes - 1)
        }
        grantWaitingSlots()
    }

    /// Fill every free decode slot. Each resumed waiter already owns its slot.
    private func grantWaitingSlots() {
        guard active < maxConcurrent, !waiters.isEmpty else { return }
        sortWaiters()
        var index = 0
        while index < waiters.count, active < maxConcurrent {
            let candidate = waiters[index]
            guard canTakeDecodeSlot(priority: candidate.priority) else {
                index += 1
                continue
            }
            let next = waiters.remove(at: index)
            active += 1
            if next.priority == .background {
                activeBackgroundDecodes += 1
            }
            next.continuation.resume()
        }
    }

    private func sortWaiters() {
        waiters.sort { lhs, rhs in
            if lhs.priority.rawValue != rhs.priority.rawValue {
                return lhs.priority.rawValue > rhs.priority.rawValue
            }
            if lhs.queueOrder != rhs.queueOrder {
                return lhs.queueOrder < rhs.queueOrder
            }
            return lhs.sequence < rhs.sequence
        }
    }

    private static func decodeThumbnail(
        imagePath: String,
        size: Int,
        ignoreExifRotation: Bool
    ) -> ThumbnailCache.GeneratedThumbnail? {
        guard FileManager.default.fileExists(atPath: imagePath) else { return nil }
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(
            URL(fileURLWithPath: imagePath) as CFURL,
            sourceOptions as CFDictionary
        ) else {
            return nil
        }
        let dims = originalPixelSize(from: source, ignoreExifRotation: ignoreExifRotation)
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceThumbnailMaxPixelSize: size,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: !ignoreExifRotation,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let displayImage = ThumbnailTransparencyCompositor.compositeOntoCheckerboardIfNeeded(cgImage)
        return ThumbnailCache.GeneratedThumbnail(
            image: displayImage,
            originalWidth: dims.width,
            originalHeight: dims.height
        )
    }

    private static func imageIOInt(_ value: Any?) -> Int? {
        if let number = value as? NSNumber {
            return number.intValue
        }
        if let int = value as? Int {
            return int
        }
        return nil
    }

    private static func originalPixelSize(from source: CGImageSource, ignoreExifRotation: Bool) -> (width: Int, height: Int) {
        let propertyOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, propertyOptions as CFDictionary) as? [CFString: Any],
              let rawWidth = imageIOInt(props[kCGImagePropertyPixelWidth]),
              let rawHeight = imageIOInt(props[kCGImagePropertyPixelHeight]) else {
            return (0, 0)
        }
        let orientation = imageIOInt(props[kCGImagePropertyOrientation]) ?? 1
        if !ignoreExifRotation, (5...8).contains(orientation) {
            return (rawHeight, rawWidth)
        }
        return (rawWidth, rawHeight)
    }
}

/// Index-based disk thumbnail deletion (unit-testable; one dir listing when index is missing).
enum ThumbnailDiskRemoval {
    static func removeFiles(
        directoryPath: String,
        cacheKeys: [String],
        indexSizesByKey: [String: [Int]]?
    ) -> Int {
        guard !cacheKeys.isEmpty else { return 0 }
        var index = indexSizesByKey ?? [:]
        var directoryListing: [String]?
        var removed = 0

        func listing() -> [String] {
            if let directoryListing {
                return directoryListing
            }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directoryPath)) ?? []
            directoryListing = names
            if indexSizesByKey == nil {
                for filename in names where filename.hasSuffix(".jpg") {
                    guard let underscore = filename.lastIndex(of: "_"),
                          let size = Int(filename[filename.index(after: underscore)...].dropLast(4)) else { continue }
                    index[String(filename[..<underscore]), default: []].append(size)
                }
            }
            return names
        }

        for key in cacheKeys {
            if let sizes = index[key], !sizes.isEmpty {
                for size in sizes {
                    let filename = ThumbnailCacheKey.diskFilename(cacheKey: key, size: size)
                    let filePath = (directoryPath as NSString).appendingPathComponent(filename)
                    if (try? FileManager.default.removeItem(atPath: filePath)) != nil {
                        removed += 1
                    }
                }
                index.removeValue(forKey: key)
                continue
            }
            let prefix = "\(key)_"
            for filename in listing() where filename.hasPrefix(prefix) && filename.hasSuffix(".jpg") {
                let filePath = (directoryPath as NSString).appendingPathComponent(filename)
                if (try? FileManager.default.removeItem(atPath: filePath)) != nil {
                    removed += 1
                }
            }
            index.removeValue(forKey: key)
        }
        return removed
    }
}

/// Blocking file and ImageIO work. Actors must not call this synchronously: one stuck read
/// otherwise holds the actor, and the cooperative thread pool, so later thumbnails never start.
private enum ThumbnailBlockingIO {
    private static let readQueue = DispatchQueue(
        label: "com.prowser.thumbnail-io.read",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private static let writeQueue = DispatchQueue(
        label: "com.prowser.thumbnail-io.write",
        qos: .utility,
        attributes: .concurrent
    )
    private static let writeSlots = DispatchSemaphore(value: 2)
    private static let readSlots = DispatchSemaphore(value: 12)

    static func performRead<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            readQueue.async {
                readSlots.wait()
                defer { readSlots.signal() }
                continuation.resume(returning: body())
            }
        }
    }

    private static func performWrite<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            writeQueue.async {
                writeSlots.wait()
                defer { writeSlots.signal() }
                continuation.resume(returning: body())
            }
        }
    }

    static func removeThumbnailFiles(
        directoryPath: String,
        cacheKeys: [String],
        indexSizesByKey: [String: [Int]]?
    ) async -> Int {
        await performRead {
            ThumbnailDiskRemoval.removeFiles(
                directoryPath: directoryPath,
                cacheKeys: cacheKeys,
                indexSizesByKey: indexSizesByKey
            )
        }
    }

    static func readThumbnailJPEG(at url: URL) async -> CGImage? {
        await performRead {
            readThumbnailJPEGSync(at: url)
        }
    }

    static func jpegData(from image: CGImage) async -> Data? {
        await performWrite {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                data,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else {
                return nil
            }
            let properties = [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
            CGImageDestinationAddImage(destination, image, properties)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return data as Data
        }
    }

    static func write(_ data: Data, to url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writeQueue.async {
                writeSlots.wait()
                defer { writeSlots.signal() }
                do {
                    try data.write(to: url, options: .atomic)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    static func diskThumbnailIndex(directoryPath: String) async -> ThumbnailCache.DiskThumbnailIndex {
        await performRead {
            var sizesByKey: [String: [Int]] = [:]
            if let filenames = try? FileManager.default.contentsOfDirectory(atPath: directoryPath) {
                for filename in filenames where filename.hasSuffix(".jpg") {
                    guard let underscore = filename.lastIndex(of: "_"),
                          let size = Int(filename[filename.index(after: underscore)...].dropLast(4)) else { continue }
                    sizesByKey[String(filename[..<underscore]), default: []].append(size)
                }
            }
            return ThumbnailCache.DiskThumbnailIndex(sizesByKey: sizesByKey)
        }
    }

    private static func readThumbnailJPEGSync(at url: URL) -> CGImage? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return nil
        }
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return image
    }
}
