import Foundation
import ImageIO

/// Persists file metadata for sorting. Port of `cache/image_cache.py` metadata cache (simplified).
@MainActor
final class MetadataCacheService {
    struct Entry: Codable {
        var mtime: TimeInterval
        var size: Int64
        var pixelWidth: Int
        var pixelHeight: Int
        var exifTimestamp: Int?
    }

    private var cache: [String: Entry] = [:]
    /// Last known on-disk mtime/size for change detection. Survives `invalidate(path)` so
    /// thumbnail/b browse caches can be dropped when a file is overwritten at the same path.
    private var diskSnapshots: [String: (mtime: TimeInterval, size: Int64)] = [:]
    private let cacheFile: URL
    private var dirty = false
    private let maxEntries = 12_000

    var entryCount: Int { cache.count }

    var persistedCacheFilePath: String { cacheFile.path }

    /// Paths with persisted metadata entries (used when scrubbing thumbnail disk cache).
    func allCachedPaths() -> [String] {
        Array(cache.keys)
    }

    init(paths: ProfilePaths) {
        cacheFile = paths.metadataCacheDirectory.appendingPathComponent("metadata_cache.json")
        load()
    }

    func fileTimestamp(path: String, preferExif: Bool) -> Int {
        let entry = entry(for: path)
        if preferExif, let exif = entry?.exifTimestamp {
            return exif
        }
        if let entry {
            return Int(entry.mtime)
        }
        return Int(readMtime(for: path) ?? 0)
    }

    func fileSize(path: String) -> Int64 {
        if let cached = cache[path], cached.size > 0 {
            return cached.size
        }
        return entry(for: path)?.size ?? readSize(for: path) ?? 0
    }

    func pixelSize(path: String) -> (width: Int, height: Int)? {
        if let cached = cachedPixelSize(path: path) {
            return cached
        }
        guard let dims = loadPixelSize(path: path) else { return nil }
        storePixelSize(path: path, width: dims.width, height: dims.height)
        return dims
    }

    /// Lightweight header read when dimensions are not yet in the metadata cache.
    func ensurePixelSizeCached(path: String) {
        guard cachedPixelSize(path: path) == nil else { return }
        _ = pixelSize(path: path)
    }

    /// Pixel dimensions already in the metadata cache (no image file I/O).
    func cachedPixelSize(path: String) -> (width: Int, height: Int)? {
        if let cached = cache[path], cached.pixelWidth > 0, cached.pixelHeight > 0 {
            return (cached.pixelWidth, cached.pixelHeight)
        }
        return nil
    }

    /// Store original dimensions captured while generating a thumbnail
    /// (Python `cache_thumbnail_sync` → `_cache_metadata_from_loader`).
    func storePixelSize(path: String, width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        if var existing = cache[path] {
            if existing.pixelWidth == width, existing.pixelHeight == height { return }
            existing.pixelWidth = width
            existing.pixelHeight = height
            cache[path] = existing
            dirty = true
            return
        }
        cache[path] = Entry(
            mtime: readMtime(for: path) ?? 0,
            size: readSize(for: path) ?? 0,
            pixelWidth: width,
            pixelHeight: height,
            exifTimestamp: nil
        )
        dirty = true
        recordDiskSnapshot(path: path)
    }

    func invalidate(path: String) {
        cache.removeValue(forKey: path)
        dirty = true
    }

    /// Re-read mtime/size and EXIF timestamp from disk (after in-place metadata edits that preserve mtime).
    func refreshFromDisk(path: String) {
        guard let mtime = readMtime(for: path), let size = readSize(for: path) else { return }
        let props = loadImageIOProps(path: path)
        cache[path] = Entry(
            mtime: mtime,
            size: size,
            pixelWidth: props?.width ?? 0,
            pixelHeight: props?.height ?? 0,
            exifTimestamp: props?.exifTimestamp
        )
        diskSnapshots[path] = (mtime, size)
        dirty = true
    }

    /// Cached entry without disk validation (pre-rename capture; Python `get_metadata_sync(old_path)`).
    func rawEntry(for path: String) -> Entry? {
        cache[path]
    }

    /// Re-key a captured entry under a renamed path. mtime/size are re-read from disk; pixel
    /// dimensions and EXIF timestamp are kept so headers are not decoded again
    /// (Python `ImageMetadata._replace(filename=..., modified_time=..., file_size=...)`).
    func storeMigratedEntry(_ entry: Entry, for newPath: String) {
        guard let mtime = readMtime(for: newPath), let size = readSize(for: newPath) else { return }
        cache[newPath] = Entry(
            mtime: mtime,
            size: size,
            pixelWidth: entry.pixelWidth,
            pixelHeight: entry.pixelHeight,
            exifTimestamp: entry.exifTimestamp
        )
        dirty = true
    }

    /// Update only the recorded mtime after `os.utime` (Python `_replace(modified_time=...)`).
    func updateModificationTime(path: String) {
        guard let existing = cache[path], let mtime = readMtime(for: path) else { return }
        cache[path] = Entry(
            mtime: mtime,
            size: existing.size,
            pixelWidth: existing.pixelWidth,
            pixelHeight: existing.pixelHeight,
            exifTimestamp: existing.exifTimestamp
        )
        dirty = true
    }

    /// Returns true when file mtime or size differs from the last recorded on-disk snapshot.
    func fileChangedOnDisk(path: String) -> Bool {
        guard let diskMtime = readMtime(for: path),
              let diskSize = readSize(for: path) else { return false }
        guard let snapshot = diskSnapshots[path] else {
            diskSnapshots[path] = (diskMtime, diskSize)
            return false
        }
        return abs(snapshot.mtime - diskMtime) >= 0.001 || snapshot.size != diskSize
    }

    func recordDiskSnapshot(path: String) {
        guard let mtime = readMtime(for: path),
              let size = readSize(for: path) else { return }
        applyDiskSnapshot(path: path, mtime: mtime, size: size)
    }

    func applyDiskSnapshot(path: String, mtime: TimeInterval, size: Int64) {
        let priorSize = diskSnapshots[path]?.size
        diskSnapshots[path] = (mtime, size)
        let sizeChanged = priorSize != nil && priorSize != size
        if let existing = cache[path] {
            let exifTs: Int?
            if sizeChanged {
                exifTs = ExifService.exifTimestamp(path: path).map { Int($0.timeIntervalSince1970) }
            } else {
                exifTs = existing.exifTimestamp
            }
            cache[path] = Entry(
                mtime: mtime,
                size: size,
                pixelWidth: existing.pixelWidth,
                pixelHeight: existing.pixelHeight,
                exifTimestamp: exifTs
            )
        } else {
            cache[path] = Entry(
                mtime: mtime,
                size: size,
                pixelWidth: 0,
                pixelHeight: 0,
                exifTimestamp: nil
            )
        }
        dirty = true
    }

    /// Copy of persisted fields for background sorting (same mtime validation rules as live reads).
    func sortingSnapshot() -> MetadataCacheSnapshot {
        var entries: [String: MetadataCacheSnapshot.Entry] = [:]
        entries.reserveCapacity(cache.count)
        for (path, entry) in cache {
            entries[path] = MetadataCacheSnapshot.Entry(
                mtime: entry.mtime,
                size: entry.size,
                pixelWidth: entry.pixelWidth,
                pixelHeight: entry.pixelHeight,
                exifTimestamp: entry.exifTimestamp
            )
        }
        return MetadataCacheSnapshot(entries: entries)
    }

    func saveIfNeeded() {
        guard dirty else { return }
        dirty = false
        if cache.count > maxEntries {
            let trimmed = Array(cache.sorted { $0.key < $1.key }.suffix(maxEntries))
            cache = Dictionary(uniqueKeysWithValues: trimmed)
        }
        guard let data = try? JSONEncoder().encode(cache) else { return }
        try? data.write(to: cacheFile, options: .atomic)
    }

    private func entry(for path: String) -> Entry? {
        guard let mtime = readMtime(for: path) else { return nil }
        if let cached = cache[path], abs(cached.mtime - mtime) < 0.001 {
            if cached.pixelWidth > 0, cached.pixelHeight > 0 {
                return cached
            }
        }
        let size = readSize(for: path) ?? 0
        let props = loadImageIOProps(path: path)
        let entry = Entry(
            mtime: mtime,
            size: size,
            pixelWidth: props?.width ?? 0,
            pixelHeight: props?.height ?? 0,
            exifTimestamp: props?.exifTimestamp
        )
        cache[path] = entry
        dirty = true
        return entry
    }

    private func load() {
        guard let data = try? Data(contentsOf: cacheFile),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else {
            return
        }
        cache = decoded
        for (path, entry) in decoded {
            diskSnapshots[path] = (entry.mtime, entry.size)
        }
    }

    nonisolated static func readDiskSnapshot(path: String) -> (mtime: TimeInterval, size: Int64)? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let date = attrs[.modificationDate] as? Date else {
            return nil
        }
        guard let size = (attrs[.size] as? NSNumber)?.int64Value else { return nil }
        return (date.timeIntervalSince1970, size)
    }

    private func readMtime(for path: String) -> TimeInterval? {
        guard let date = try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date else {
            return nil
        }
        return date.timeIntervalSince1970
    }

    private func readSize(for path: String) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value
    }

    private func loadPixelSize(path: String) -> (width: Int, height: Int)? {
        guard let props = loadImageIOProps(path: path), props.width > 0, props.height > 0 else {
            return nil
        }
        return (props.width, props.height)
    }

    private func loadImageIOProps(path: String) -> (width: Int, height: Int, exifTimestamp: Int?)? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(
            URL(fileURLWithPath: path) as CFURL,
            sourceOptions as CFDictionary
        ) else {
            return nil
        }
        let propertyOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let props = CGImageSourceCopyPropertiesAtIndex(
            source, 0, propertyOptions as CFDictionary
        ) as? [CFString: Any] else {
            return nil
        }
        let rawWidth = imageIOInt(props[kCGImagePropertyPixelWidth]) ?? 0
        let rawHeight = imageIOInt(props[kCGImagePropertyPixelHeight]) ?? 0
        let orientation = imageIOInt(props[kCGImagePropertyOrientation]) ?? 1
        let width: Int
        let height: Int
        if (5...8).contains(orientation) {
            width = rawHeight
            height = rawWidth
        } else {
            width = rawWidth
            height = rawHeight
        }
        let exifTs = ExifService.exifTimestamp(path: path).map { Int($0.timeIntervalSince1970) }
        return (width, height, exifTs)
    }

    private func imageIOInt(_ value: Any?) -> Int? {
        if let number = value as? NSNumber {
            return number.intValue
        }
        if let int = value as? Int {
            return int
        }
        return nil
    }

}
