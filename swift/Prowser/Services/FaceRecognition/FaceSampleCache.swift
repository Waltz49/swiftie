import CryptoKit
import Foundation

/// Sample face thumbs under shared `face_cache/sample_thumbs/` (port of `faces/face_sample_cache.py`).
enum FaceSampleCache {
    private static let lock = NSLock()

    static func embeddingToFaceKey(_ embedding: [Double]) -> String? {
        guard embedding.count == 128 else { return nil }
        var data = Data(count: 128 * MemoryLayout<Double>.size)
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: Double.self) else { return }
            for i in 0..<128 { base[i] = embedding[i] }
        }
        let digest = SHA256.hash(data: data)
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func sampleThumbsRoot(profile: ProfilePaths) -> URL {
        profile.sharedFaceCacheDirectory.appendingPathComponent("sample_thumbs", isDirectory: true)
    }

    /// Read order matches Python `ensure_face_sample_thumbnail` (`fk`, then `fk_L`).
    static func faceKeyReadCandidates(faceKey: String?) -> [String?] {
        guard let faceKey, !faceKey.isEmpty else { return [nil] }
        if faceKey.hasSuffix("_L") {
            let base = String(faceKey.dropLast(2))
            return [base, faceKey]
        }
        return [faceKey, "\(faceKey)_L"]
    }

    static func cachedPNGPath(
        profile: ProfilePaths,
        imagePath: String,
        faceKey: String?
    ) -> URL? {
        let fm = FileManager.default
        let imagesDir = imagesDirectory(profile: profile)
        for pathVariant in pathVariantsForCacheLookup(imagePath) {
            for fk in faceKeyReadCandidates(faceKey: faceKey) {
                let key = indexKey(path: pathVariant, faceKey: fk)
                let file = imagesDir.appendingPathComponent("\(FaceCacheNormalization.pathHash(key)).png")
                if fm.fileExists(atPath: file.path) {
                    return file
                }
            }
        }
        return nil
    }

    static func cachedPNGByFaceKey(profile: ProfilePaths, faceKey: String) -> URL? {
        let dir = byFaceKeyDirectory(profile: profile)
        for fk in faceKeyReadCandidates(faceKey: faceKey).compactMap({ $0 }) {
            let file = dir.appendingPathComponent("\(fk).png")
            if FileManager.default.fileExists(atPath: file.path) {
                return file
            }
        }
        return nil
    }

    static func writePNG(
        profile: ProfilePaths,
        imagePath: String,
        faceKey: String?,
        pngData: Data
    ) {
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        try? fm.createDirectory(at: imagesDirectory(profile: profile), withIntermediateDirectories: true)
        try? fm.createDirectory(at: byFaceKeyDirectory(profile: profile), withIntermediateDirectories: true)

        let key = indexKey(path: imagePath, faceKey: faceKey)
        let thumbURL = imagesDirectory(profile: profile)
            .appendingPathComponent("\(FaceCacheNormalization.pathHash(key)).png")
        try? pngData.write(to: thumbURL, options: .atomic)

        var mtime: Double = 0
        var size: Int = 0
        if !imagePath.isEmpty, let attrs = try? fm.attributesOfItem(atPath: imagePath) {
            mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            size = (attrs[.size] as? Int) ?? 0
        }
        var index = loadIndex(profile: profile)
        index[key] = ["mtime": mtime, "size": Double(size)]
        saveIndex(profile: profile, index: index)

        if let faceKey {
            let byKey = byFaceKeyDirectory(profile: profile).appendingPathComponent("\(faceKey).png")
            try? pngData.write(to: byKey, options: .atomic)
        }
    }

    private static func pathVariantsForCacheLookup(_ imagePath: String) -> [String] {
        if imagePath.isEmpty { return [""] }
        var keys = FaceCacheNormalization.candidateIndexKeys(path: imagePath)
        let norm = FaceCacheNormalization.normalizePathForFaceCache(imagePath)
        if !keys.contains(norm) { keys.append(norm) }
        return keys
    }

    private static func indexKey(path: String, faceKey: String?) -> String {
        let pk = path.isEmpty ? "" : FaceCacheNormalization.normalizePathForFaceCache(path)
        if let faceKey, !faceKey.isEmpty {
            return "\(pk)::\(faceKey)"
        }
        return pk
    }

    private static func imagesDirectory(profile: ProfilePaths) -> URL {
        sampleThumbsRoot(profile: profile).appendingPathComponent("images", isDirectory: true)
    }

    private static func byFaceKeyDirectory(profile: ProfilePaths) -> URL {
        sampleThumbsRoot(profile: profile).appendingPathComponent("by_face_key", isDirectory: true)
    }

    private static func indexURL(profile: ProfilePaths) -> URL {
        sampleThumbsRoot(profile: profile).appendingPathComponent("index.json")
    }

    private static func loadIndex(profile: ProfilePaths) -> [String: [String: Double]] {
        guard let data = try? Data(contentsOf: indexURL(profile: profile)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Double]] else {
            return [:]
        }
        return json
    }

    private static func saveIndex(profile: ProfilePaths, index: [String: [String: Double]]) {
        guard let data = try? JSONSerialization.data(withJSONObject: index) else { return }
        try? data.write(to: indexURL(profile: profile), options: .atomic)
    }

    /// Port of `migrate_path_in_index` in `face_sample_cache.py`.
    @discardableResult
    static func migratePathInIndex(profile: ProfilePaths, oldPath: String, newPath: String) -> Int {
        let oldPK = FaceCacheNormalization.normalizePathForFaceCache(oldPath)
        let newPK = FaceCacheNormalization.normalizePathForFaceCache(newPath)
        guard oldPK != newPK else { return 0 }
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: newPath),
              let modified = attrs[.modificationDate] as? Date,
              let size = attrs[.size] as? Int else { return 0 }
        let newMtime = modified.timeIntervalSince1970
        lock.lock()
        defer { lock.unlock() }
        var index = loadIndex(profile: profile)
        var toProcess: [(oldKey: String, faceKey: String?)] = []
        for key in index.keys {
            if key == oldPK {
                toProcess.append((key, nil))
            } else if key.hasPrefix(oldPK + "::") {
                toProcess.append((key, String(key.dropFirst(oldPK.count + 2))))
            }
        }
        var migrated = 0
        var indexChanged = false
        let imagesDir = imagesDirectory(profile: profile)
        for item in toProcess {
            guard index[item.oldKey] != nil else { continue }
            let oldThumb = imagesDir.appendingPathComponent("\(FaceCacheNormalization.pathHash(item.oldKey)).png")
            guard fm.fileExists(atPath: oldThumb.path) else {
                index.removeValue(forKey: item.oldKey)
                indexChanged = true
                continue
            }
            let newIdxKey = indexKey(path: newPath, faceKey: item.faceKey)
            let newThumb = imagesDir.appendingPathComponent("\(FaceCacheNormalization.pathHash(newIdxKey)).png")
            do {
                try fm.createDirectory(at: imagesDir, withIntermediateDirectories: true)
                try fm.copyItem(at: oldThumb, to: newThumb)
                try? fm.removeItem(at: oldThumb)
            } catch {
                continue
            }
            index.removeValue(forKey: item.oldKey)
            index[newIdxKey] = ["mtime": newMtime, "size": Double(size)]
            migrated += 1
            indexChanged = true
        }
        if indexChanged {
            saveIndex(profile: profile, index: index)
        }
        return migrated
    }

    static func migratePathsForRename(profile: ProfilePaths, pathMap: [String: String]) {
        for (oldPath, newPath) in pathMap where oldPath != newPath {
            _ = migratePathInIndex(profile: profile, oldPath: oldPath, newPath: newPath)
        }
    }
}
