import CryptoKit
import Foundation

/// Face encodings captured before bulk rename (mtime-agnostic).
struct FaceRenameSnapshot: Sendable {
    var byPath: [String: [[Double]]]
}

/// Per-image face embeddings under shared `face_cache/` (port of `faces/face_cache.py`).
final class FaceCacheService: @unchecked Sendable {
    private let cacheRoot: URL
    private let lock = NSLock()
    private var indexMemory: [String: IndexEntry]?
    private var writesSincePersist = 0
    private static let persistInterval = 50

    struct IndexEntry: Codable {
        var mtime: Double
        var size: Int
        var md5: String?
    }

    init(profile: ProfilePaths) {
        cacheRoot = profile.sharedFaceCacheDirectory
        try? FileManager.default.createDirectory(
            at: cacheRoot.appendingPathComponent("data", isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    func hasCachedFaces(imagePath: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let index = loadIndex()
        var matchedKey: String?
        var entry: IndexEntry?
        for key in FaceCacheNormalization.candidateIndexKeys(path: imagePath) {
            if let e = index[key] {
                matchedKey = key
                entry = e
                break
            }
        }
        guard let entry, let matchedKey else { return false }
        let dataPath = dataPathForIndexKey(matchedKey)
        guard FileManager.default.fileExists(atPath: dataPath.path) else { return false }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: imagePath),
              let modified = attrs[.modificationDate] as? Date,
              let size = attrs[.size] as? Int else {
            // Payload on disk is authoritative when source file stats are temporarily unavailable.
            return true
        }
        let mtime = modified.timeIntervalSince1970
        if size != entry.size { return false }
        if Self.mtimeMatchesIndex(mtime, entry.mtime) { return true }
        if entry.md5 != nil {
            guard let storedMD5 = entry.md5,
                  let currentMD5 = Self.fileMD5(path: imagePath),
                  currentMD5 == storedMD5 else { return false }
            var refreshed = entry
            refreshed.mtime = mtime
            refreshed.size = size
            var updated = index
            updated[matchedKey] = refreshed
            indexMemory = updated
            writesSincePersist += 1
            if writesSincePersist >= Self.persistInterval {
                persistIndex(updated)
                writesSincePersist = 0
            }
            return true
        }
        return false
    }

    func getEncodings(imagePath: String, mtime: Double? = nil, size: Int? = nil) -> [[Double]]? {
        lock.lock()
        defer { lock.unlock() }
        let index = loadIndex()
        var matchedKey: String?
        var entry: IndexEntry?
        for key in FaceCacheNormalization.candidateIndexKeys(path: imagePath) {
            if let e = index[key] {
                matchedKey = key
                entry = e
                break
            }
        }
        guard let entry, let matchedKey else { return nil }
        if let mtime, !Self.mtimeMatchesIndex(mtime, entry.mtime) { return nil }
        if let size, entry.size != size { return nil }
        if mtime == nil, size == nil {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: imagePath),
                  let modified = attrs[.modificationDate] as? Date,
                  let fileSize = attrs[.size] as? Int else { return nil }
            if fileSize != entry.size { return nil }
            if !Self.mtimeMatchesIndex(modified.timeIntervalSince1970, entry.mtime) {
                if let storedMD5 = entry.md5, let currentMD5 = Self.fileMD5(path: imagePath), currentMD5 == storedMD5 {
                    var refreshed = entry
                    refreshed.mtime = modified.timeIntervalSince1970
                    refreshed.size = fileSize
                    var updated = index
                    updated[matchedKey] = refreshed
                    indexMemory = updated
                } else {
                    return nil
                }
            }
        }
        let dataPath = dataPathForIndexKey(matchedKey)
        guard let data = try? Data(contentsOf: dataPath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let encodings = json["encodings"] as? [[Double]] else { return nil }
        return encodings
    }

    func setEncodings(imagePath: String, encodings: [[Double]], mtime: Double?, size: Int?) {
        let key = FaceCacheNormalization.normalizePathForFaceCache(imagePath)
        var m = mtime
        var s = size
        if m == nil || s == nil {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: imagePath),
               let mt = attrs[.modificationDate] as? Date,
               let sz = attrs[.size] as? Int {
                m = mt.timeIntervalSince1970
                s = sz
            } else {
                m = 0
                s = 0
            }
        }
        let dataPath = dataPath(for: imagePath)
        let payload: [String: Any] = ["encodings": encodings]
        if let data = try? JSONSerialization.data(withJSONObject: payload) {
            try? data.write(to: dataPath, options: .atomic)
        }
        lock.lock()
        var index = loadIndex()
        let entry = IndexEntry(mtime: m!, size: s!, md5: nil)
        index[key] = entry
        indexMemory = index
        writesSincePersist += 1
        if writesSincePersist >= Self.persistInterval {
            persistIndex(index)
            writesSincePersist = 0
        }
        lock.unlock()
    }

    func flushIndex() {
        lock.lock()
        if let index = indexMemory {
            persistIndex(index)
            writesSincePersist = 0
        }
        lock.unlock()
    }

    func snapshotEncodingsForRename(paths: [String]) -> FaceRenameSnapshot {
        var byPath: [String: [[Double]]] = [:]
        for path in paths {
            let key = FaceCacheNormalization.normalizePathForFaceCache(path)
            if let encodings = peekEncodings(imagePath: path) {
                byPath[key] = encodings
            }
        }
        return FaceRenameSnapshot(byPath: byPath)
    }

    func restoreEncodingsAfterRename(_ snapshot: FaceRenameSnapshot, pathMap: [String: String]) {
        lock.lock()
        defer { lock.unlock() }
        var index = loadIndex()
        for (oldPath, newPath) in pathMap {
            guard let encodings = snapshot.byPath[oldPath] else { continue }
            if oldPath != newPath {
                for key in FaceCacheNormalization.candidateIndexKeys(path: oldPath) {
                    guard index.removeValue(forKey: key) != nil else { continue }
                    let dataPath = dataPathForIndexKey(key)
                    try? FileManager.default.removeItem(at: dataPath)
                }
            }
            // Match feature restore: skip writing a new row without real mtime/size
            // (mtime=0/size=0 poisoned lookups against the renamed file).
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: newPath),
                  let modified = attrs[.modificationDate] as? Date,
                  let fileSize = attrs[.size] as? Int else { continue }
            let mtime = modified.timeIntervalSince1970
            let key = FaceCacheNormalization.normalizePathForFaceCache(newPath)
            let dataPath = dataPath(for: newPath)
            let payload: [String: Any] = ["encodings": encodings]
            if let data = try? JSONSerialization.data(withJSONObject: payload) {
                try? data.write(to: dataPath, options: .atomic)
            }
            index[key] = IndexEntry(mtime: mtime, size: fileSize, md5: nil)
        }
        indexMemory = index
        persistIndex(index)
        writesSincePersist = 0
    }

    /// Read encodings for rename hand-off without requiring current mtime/size on disk.
    func peekEncodings(imagePath: String) -> [[Double]]? {
        lock.lock()
        defer { lock.unlock() }
        let index = loadIndex()
        var matchedKey: String?
        for key in FaceCacheNormalization.candidateIndexKeys(path: imagePath) {
            if index[key] != nil {
                matchedKey = key
                break
            }
        }
        guard let matchedKey else { return nil }
        let dataPath = dataPathForIndexKey(matchedKey)
        guard let data = try? Data(contentsOf: dataPath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let encodings = json["encodings"] as? [[Double]] else { return nil }
        return encodings
    }

    /// Drop index row and data file for an image path (after rename to a new path).
    func removeCacheEntry(imagePath: String) {
        lock.lock()
        var index = loadIndex()
        var keysToRemove: [String] = []
        for key in FaceCacheNormalization.candidateIndexKeys(path: imagePath) {
            if index[key] != nil {
                keysToRemove.append(key)
            }
        }
        for key in keysToRemove {
            index.removeValue(forKey: key)
            let dataPath = dataPathForIndexKey(key)
            try? FileManager.default.removeItem(at: dataPath)
        }
        indexMemory = index
        writesSincePersist += 1
        if writesSincePersist >= Self.persistInterval {
            persistIndex(index)
            writesSincePersist = 0
        }
        lock.unlock()
    }

    func clearAll() {
        lock.lock()
        indexMemory = [:]
        lock.unlock()
        let fm = FileManager.default
        let dataDir = cacheRoot.appendingPathComponent("data", isDirectory: true)
        if let files = try? fm.contentsOfDirectory(at: dataDir, includingPropertiesForKeys: nil) {
            for f in files { try? fm.removeItem(at: f) }
        }
        let sampleThumbs = cacheRoot.appendingPathComponent("sample_thumbs", isDirectory: true)
        if let files = try? fm.contentsOfDirectory(at: sampleThumbs, includingPropertiesForKeys: nil) {
            for f in files { try? fm.removeItem(at: f) }
        }
        try? fm.removeItem(at: indexFile)
    }

    private var indexFile: URL { cacheRoot.appendingPathComponent("index.json") }

    private func loadIndex() -> [String: IndexEntry] {
        if let indexMemory { return indexMemory }
        guard let data = try? Data(contentsOf: indexFile),
              let raw = try? JSONDecoder().decode([String: IndexEntry].self, from: data) else {
            indexMemory = [:]
            return [:]
        }
        indexMemory = raw
        return raw
    }

    private func persistIndex(_ index: [String: IndexEntry]) {
        guard let data = try? JSONEncoder().encode(index) else { return }
        try? data.write(to: indexFile, options: .atomic)
    }

    private func dataPath(for imagePath: String) -> URL {
        let key = FaceCacheNormalization.normalizePathForFaceCache(imagePath)
        let hash = FaceCacheNormalization.pathHash(key)
        return cacheRoot.appendingPathComponent("data/\(hash).json")
    }

    private func dataPathForIndexKey(_ key: String) -> URL {
        let hash = FaceCacheNormalization.pathHash(key)
        return cacheRoot.appendingPathComponent("data/\(hash).json")
    }

    private static func fileMD5(path: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        let digest = Insecure.MD5.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Match Python `_mtime_matches_index` (JSON/fs float noise).
    private static func mtimeMatchesIndex(_ fileMtime: Double, _ indexMtime: Double) -> Bool {
        fileMtime == indexMtime || abs(fileMtime - indexMtime) < 1e-4
    }
}
