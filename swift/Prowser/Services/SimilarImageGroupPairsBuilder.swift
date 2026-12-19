import Accelerate
import CryptoKit
import CoreGraphics
import Foundation
import ImageIO

/// Pixel MSE grouping for “Find Similar Image Files” (port of `file_operations_manager.py` similar-image helpers).
enum SimilarImageGroupPairsBuilder {
    static let compareWidth = 128
    static let mseThreshold: Float = 0.0026
    static let workerThreadMinPaths = 2000
    static let binnedClusterMin = 350
    static let maxCandidatesPerIndex = 650
    static let decodeParallelMin = 40
    static let decodeMaxWorkers = 8
    static let bucketProgressStride = 50

    typealias GroupPair = (groupKey: String, path: String)
    typealias ProgressHandler = @Sendable (Int, Int, String) -> Void
    typealias BucketProgressHandler = @Sendable (Int, Int) -> Void
    typealias CancelHandler = @Sendable () -> Bool
    typealias TickHandler = @Sendable () -> Void

    /// Build sorted `(group_key, path)` pairs for images with at least one similar neighbor.
    static func buildGroupPairs(
        imagePaths: [String],
        shouldCancel: CancelHandler = { false },
        progress: ProgressHandler = { _, _, _ in },
        bucketProgress: BucketProgressHandler = { _, _ in },
        progressTick: TickHandler = {}
    ) -> (pairs: [GroupPair], cancelled: Bool) {
        var dimBucket: [String: [String]] = [:]
        let n = imagePaths.count

        for (idx, imagePath) in imagePaths.enumerated() {
            if idx % 64 == 0 {
                progressTick()
            }
            if shouldCancel() { return ([], true) }
            if n > 0 {
                let name = (imagePath as NSString).lastPathComponent
                progress(
                    idx,
                    max(1, n),
                    "Sizing \(RenamePrefixPlanner.elideProgressFilename(name))... (\(idx + 1)/\(n))"
                )
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: imagePath, isDirectory: &isDir),
                  !isDir.boolValue else { continue }
            guard let dims = orientedDimensions(path: imagePath) else { continue }
            let key = compareBucketKey(orientedWidth: dims.width, orientedHeight: dims.height)
            dimBucket[key, default: []].append(imagePath)
        }

        if shouldCancel() { return ([], true) }

        progress(n, max(1, n), "Grouping by size...")

        let bucketList = dimBucket
            .filter { $0.value.count >= 2 }
            .sorted { $0.key < $1.key }
            .map(\.value)
        let totalBuckets = bucketList.count
        var rawPairs: [GroupPair] = []

        for (bidx, plist) in bucketList.enumerated() {
            progressTick()
            if shouldCancel() { return ([], true) }
            if let dims = orientedDimensions(path: plist[0]) {
                let compare = compareBucketDimensions(orientedWidth: dims.width, orientedHeight: dims.height)
                progress(
                    bidx,
                    max(1, totalBuckets),
                    "Comparing similar images (\(compare.width)×\(compare.height), \(plist.count) files)... "
                        + "bucket \(bidx + 1)/\(totalBuckets)"
                )
            }
            let bucketUnits = bucketTotalUnits(imageCount: plist.count)
            reportBucketProgress(current: 0, maximum: bucketUnits, handler: bucketProgress)
            guard let groups = clusterPathsBySimilarityMSE(
                paths: plist,
                shouldCancel: shouldCancel,
                bucketProgress: bucketProgress,
                progressTick: progressTick
            ) else {
                return ([], true)
            }
            for group in groups {
                let groupKey = group.min() ?? ""
                for path in group.sorted() {
                    rawPairs.append((groupKey, path))
                }
            }
        }

        rawPairs.sort { $0.groupKey < $1.groupKey || ($0.groupKey == $1.groupKey && $0.path < $1.path) }
        return (rawPairs, false)
    }

    private static func reportBucketProgress(
        current: Int,
        maximum: Int,
        handler: BucketProgressHandler
    ) {
        guard maximum > 0 else { return }
        if current >= maximum || current % bucketProgressStride == 0 {
            handler(min(current, maximum), maximum)
        }
    }

    /// Fixed UI scale so decode/compare phases stay visible on large buckets (not dwarfed by n×650 estimate).
    private enum BucketDisplayScale {
        static let maximum = 1000
        static let decodeEnd = 200
        static let digestEnd = 250
        static let compareSpan = maximum - digestEnd
    }

    private static func bucketTotalUnits(imageCount: Int) -> Int {
        BucketDisplayScale.maximum
    }

    private static func reportDecodeBucketProgress(
        decoded: Int,
        imageCount: Int,
        handler: BucketProgressHandler
    ) {
        let current = (decoded * BucketDisplayScale.decodeEnd) / max(1, imageCount)
        reportBucketProgress(current: current, maximum: BucketDisplayScale.maximum, handler: handler)
    }

    private static func reportDigestBucketProgress(handler: BucketProgressHandler) {
        reportBucketProgress(
            current: BucketDisplayScale.digestEnd,
            maximum: BucketDisplayScale.maximum,
            handler: handler
        )
    }

    private static func reportMseBucketProgress(
        ops: Int,
        totalMseAttempts: Int,
        handler: BucketProgressHandler
    ) {
        let denom = max(1, totalMseAttempts)
        let fraction = min(1.0, Double(ops) / Double(denom))
        let current = BucketDisplayScale.digestEnd
            + Int(fraction * Double(BucketDisplayScale.compareSpan))
        reportBucketProgress(
            current: min(BucketDisplayScale.maximum, current),
            maximum: BucketDisplayScale.maximum,
            handler: handler
        )
    }

    private static func meanBinKey(_ key: (Int, Int, Int)) -> Int {
        key.0 * 64 + key.1 * 8 + key.2
    }

    private static func firstIndexGreaterThan(_ value: Int, in sorted: [Int]) -> Int {
        var low = 0
        var high = sorted.count
        while low < high {
            let mid = low + (high - low) / 2
            if sorted[mid] <= value {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    private static func binnedCandidates(
        index i: Int,
        meanKeys: [(Int, Int, Int)],
        binToIndices: [Int: [Int]]
    ) -> [Int] {
        let ki = meanKeys[i]
        var neighborKeys = Set<Int>()
        for dr in -1 ... 1 {
            for dg in -1 ... 1 {
                for db in -1 ... 1 {
                    let nk = (
                        max(0, min(7, ki.0 + dr)),
                        max(0, min(7, ki.1 + dg)),
                        max(0, min(7, ki.2 + db))
                    )
                    neighborKeys.insert(meanBinKey(nk))
                }
            }
        }

        let lists = neighborKeys.compactMap { binToIndices[$0] }
        var positions = lists.map { firstIndexGreaterThan(i, in: $0) }
        var candidates: [Int] = []
        candidates.reserveCapacity(maxCandidatesPerIndex)

        while candidates.count < maxCandidatesPerIndex {
            var bestCandidate: Int?
            var bestList = -1
            for listIndex in lists.indices where positions[listIndex] < lists[listIndex].count {
                let candidate = lists[listIndex][positions[listIndex]]
                if bestCandidate.map({ candidate < $0 }) ?? true {
                    bestCandidate = candidate
                    bestList = listIndex
                }
            }
            guard let bestCandidate else { break }
            candidates.append(bestCandidate)
            positions[bestList] += 1
        }
        return candidates
    }

    // MARK: - Clustering (testable)

    /// Cluster decoded compare arrays; used by tests with synthetic pixels.
    static func clusterLoaded(
        loaded: [(path: String, rgb: [Float])],
        shouldCancel: CancelHandler = { false },
        progressTick: TickHandler = {}
    ) -> [[String]]? {
        let n = loaded.count
        return clusterByMSE(
            loaded: loaded,
            shouldCancel: shouldCancel,
            bucketUnits: bucketTotalUnits(imageCount: n),
            bucketProgress: { _, _ in },
            progressTick: progressTick
        )
    }

    private static func clusterPathsBySimilarityMSE(
        paths: [String],
        shouldCancel: CancelHandler,
        bucketProgress: BucketProgressHandler,
        progressTick: TickHandler
    ) -> [[String]]? {
        guard paths.count >= 2 else { return [] }
        let bucketUnits = bucketTotalUnits(imageCount: paths.count)
        guard let loaded = loadCompareArrays(
            paths: paths,
            shouldCancel: shouldCancel,
            bucketUnits: bucketUnits,
            bucketProgress: bucketProgress,
            progressTick: progressTick
        ) else { return nil }
        guard loaded.count >= 2 else { return [] }
        return clusterByMSE(
            loaded: loaded,
            shouldCancel: shouldCancel,
            bucketUnits: bucketUnits,
            bucketProgress: bucketProgress,
            progressTick: progressTick
        )
    }

    private static func clusterByMSE(
        loaded: [(path: String, rgb: [Float])],
        shouldCancel: CancelHandler,
        bucketUnits: Int,
        bucketProgress: BucketProgressHandler,
        progressTick: TickHandler
    ) -> [[String]]? {
        let n = loaded.count
        var parent = Array(0 ..< n)

        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x {
                parent[x] = parent[parent[x]]
                x = parent[x]
            }
            return x
        }

        func union(_ a: Int, _ b: Int) {
            let ra = find(a)
            let rb = find(b)
            if ra != rb { parent[rb] = ra }
        }

        var digestToIndices: [Data: [Int]] = [:]
        let useBins = n >= binnedClusterMin
        var meanKeys: [(Int, Int, Int)] = []
        var binToIndices: [Int: [Int]] = [:]

        for idx in 0 ..< n {
            if idx % 64 == 0 {
                if shouldCancel() { return nil }
                progressTick()
            }
            let arr = loaded[idx].rgb
            let digest = compareDigest(arr)
            digestToIndices[digest, default: []].append(idx)
            if useBins {
                let mk = meanColorCell(arr)
                meanKeys.append(mk)
                binToIndices[meanBinKey(mk), default: []].append(idx)
            }
        }

        for ids in digestToIndices.values where ids.count >= 2 {
            let head = ids[0]
            for other in ids.dropFirst() {
                union(head, other)
            }
        }

        reportDigestBucketProgress(handler: bucketProgress)

        var ops = 0
        if useBins {
            var candidatesByIndex: [[Int]] = []
            candidatesByIndex.reserveCapacity(n)
            var totalMseAttempts = 0
            for i in 0 ..< n {
                if shouldCancel() { return nil }
                let cand = binnedCandidates(index: i, meanKeys: meanKeys, binToIndices: binToIndices)
                candidatesByIndex.append(cand)
                totalMseAttempts += cand.count
            }
            totalMseAttempts = max(1, totalMseAttempts)

            for i in 0 ..< n {
                if i % 12 == 0 {
                    if shouldCancel() { return nil }
                    progressTick()
                }
                let ai = loaded[i].rgb
                for j in candidatesByIndex[i] {
                    if find(i) == find(j) { continue }
                    let bj = loaded[j].rgb
                    guard ai.count == bj.count else { continue }
                    ops += 1
                    if ops % 400 == 0 { progressTick() }
                    if ops % bucketProgressStride == 0 {
                        reportMseBucketProgress(
                            ops: ops,
                            totalMseAttempts: totalMseAttempts,
                            handler: bucketProgress
                        )
                    }
                    if shouldCancel() { return nil }
                    if mse(ai, bj) <= mseThreshold {
                        union(i, j)
                    }
                }
            }
        } else {
            let totalMseAttempts = max(1, n * (n - 1) / 2)
            for i in 0 ..< n {
                if i % 8 == 0 {
                    if shouldCancel() { return nil }
                    progressTick()
                }
                let ai = loaded[i].rgb
                for j in (i + 1) ..< n {
                    if find(i) == find(j) { continue }
                    let bj = loaded[j].rgb
                    guard ai.count == bj.count else { continue }
                    ops += 1
                    if ops % 300 == 0 { progressTick() }
                    if ops % bucketProgressStride == 0 {
                        reportMseBucketProgress(
                            ops: ops,
                            totalMseAttempts: totalMseAttempts,
                            handler: bucketProgress
                        )
                    }
                    if shouldCancel() { return nil }
                    if mse(ai, bj) <= mseThreshold {
                        union(i, j)
                    }
                }
            }
        }

        reportBucketProgress(
            current: BucketDisplayScale.maximum,
            maximum: BucketDisplayScale.maximum,
            handler: bucketProgress
        )

        var rootToPaths: [Int: [String]] = [:]
        for idx in 0 ..< n {
            let r = find(idx)
            rootToPaths[r, default: []].append(loaded[idx].path)
        }
        return rootToPaths.values.filter { $0.count > 1 }
    }

    private static func loadCompareArrays(
        paths: [String],
        shouldCancel: CancelHandler,
        bucketUnits: Int,
        bucketProgress: BucketProgressHandler,
        progressTick: TickHandler
    ) -> [(path: String, rgb: [Float])]? {
        let n = paths.count
        if n < decodeParallelMin {
            var loaded: [(String, [Float])] = []
            for (bi, path) in paths.enumerated() {
                if bi % 24 == 0 {
                    if shouldCancel() { return nil }
                    progressTick()
                }
                if let arr = compareArray(path: path) {
                    loaded.append((path, arr))
                }
                reportDecodeBucketProgress(decoded: bi + 1, imageCount: n, handler: bucketProgress)
            }
            return loaded
        }

        let lock = NSLock()
        var arrays: [[Float]?] = Array(repeating: nil, count: n)
        var cancelled = false
        var processedCount = 0

        let workerCount = min(decodeMaxWorkers, n)
        DispatchQueue.concurrentPerform(iterations: workerCount) { workerIndex in
            var bi = workerIndex
            while bi < n {
                if shouldCancel() {
                    lock.lock()
                    cancelled = true
                    lock.unlock()
                }
                if bi % 24 == 0 {
                    progressTick()
                }
                lock.lock()
                let stop = cancelled
                lock.unlock()
                if stop { return }

                let array = compareArray(path: paths[bi])
                lock.lock()
                arrays[bi] = array
                processedCount += 1
                let done = processedCount
                lock.unlock()
                reportDecodeBucketProgress(decoded: done, imageCount: n, handler: bucketProgress)
                bi += workerCount
            }
        }

        if cancelled || shouldCancel() { return nil }

        var loaded: [(String, [Float])] = []
        for bi in 0 ..< n {
            if let arr = arrays[bi] {
                loaded.append((paths[bi], arr))
            }
        }
        return loaded
    }

    static func mse(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        var distanceSquared: Float = 0
        a.withUnsafeBufferPointer { aBuffer in
            b.withUnsafeBufferPointer { bBuffer in
                vDSP_distancesq(
                    aBuffer.baseAddress!,
                    1,
                    bBuffer.baseAddress!,
                    1,
                    &distanceSquared,
                    vDSP_Length(a.count)
                )
            }
        }
        return distanceSquared / Float(a.count)
    }

    private static func meanColorCell(_ rgb: [Float]) -> (Int, Int, Int) {
        let pixelCount = rgb.count / 3
        guard pixelCount > 0 else { return (0, 0, 0) }
        var r: Float = 0
        var g: Float = 0
        var b: Float = 0
        for i in 0 ..< pixelCount {
            let o = i * 3
            r += rgb[o]
            g += rgb[o + 1]
            b += rgb[o + 2]
        }
        let inv = 1 / Float(pixelCount)
        r *= inv
        g *= inv
        b *= inv
        return (
            Int(min(7.999, max(0, r * 7.999))),
            Int(min(7.999, max(0, g * 7.999))),
            Int(min(7.999, max(0, b * 7.999)))
        )
    }

    private static func compareDigest(_ rgb: [Float]) -> Data {
        let data = rgb.withUnsafeBufferPointer { Data(buffer: $0) }
        let hash = SHA256.hash(data: data)
        return Data(hash.prefix(16))
    }

    /// Compare thumbnail size at `compareWidth` px width (same formula as MSE resize). Buckets images by aspect ratio.
    static func compareBucketDimensions(orientedWidth: Int, orientedHeight: Int) -> (width: Int, height: Int) {
        guard orientedWidth > 0, orientedHeight > 0 else { return (compareWidth, 1) }
        let newH = max(1, Int(round(Double(orientedHeight) * Double(compareWidth) / Double(orientedWidth))))
        return (compareWidth, newH)
    }

    static func compareBucketKey(orientedWidth: Int, orientedHeight: Int) -> String {
        let d = compareBucketDimensions(orientedWidth: orientedWidth, orientedHeight: orientedHeight)
        return "\(d.width)x\(d.height)"
    }

    static func compareArray(path: String) -> [Float]? {
        guard let cg = ImageRecognitionImageLoader.loadCGImage(path: path) else { return nil }
        let resized = resizeToCompareWidth(cg, width: compareWidth)
        return rgbNormalizedFlat(resized)
    }

    static func resizeToCompareWidth(_ image: CGImage, width: Int) -> CGImage {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { return image }
        let compare = compareBucketDimensions(orientedWidth: w, orientedHeight: h)
        let newW = compare.width
        let newH = compare.height
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: newW,
            height: newH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: newW, height: newH))
        return ctx.makeImage() ?? image
    }

    private static func rgbNormalizedFlat(_ image: CGImage) -> [Float]? {
        let w = image.width
        let h = image.height
        let bpp = 4
        let row = w * bpp
        var raw = [UInt8](repeating: 0, count: h * row)
        guard let ctx = CGContext(
            data: &raw,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: row,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var out = [Float]()
        out.reserveCapacity(w * h * 3)
        for y in 0 ..< h {
            for x in 0 ..< w {
                let i = (y * w + x) * bpp
                out.append(Float(raw[i]) / 255)
                out.append(Float(raw[i + 1]) / 255)
                out.append(Float(raw[i + 2]) / 255)
            }
        }
        return out
    }

    static func orientedDimensions(path: String) -> (width: Int, height: Int)? {
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return dimensionsFromLoadedImage(path: path)
        }
        let rawW = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let rawH = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if rawW > 0, rawH > 0 {
            if (5 ... 8).contains(orientation) {
                return (rawH, rawW)
            }
            return (rawW, rawH)
        }
        return dimensionsFromLoadedImage(path: path)
    }

    private static func dimensionsFromLoadedImage(path: String) -> (width: Int, height: Int)? {
        guard let cg = ImageRecognitionImageLoader.loadCGImage(path: path) else { return nil }
        let w = cg.width
        let h = cg.height
        guard w > 0, h > 0 else { return nil }
        return (w, h)
    }
}
