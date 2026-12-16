import CryptoKit
import Foundation

struct ExifCommentRecoverMatch: Sendable, Equatable, Identifiable {
    var id: String { newPath }
    let newPath: String
    let backupPath: String
}

struct ExifCommentRecoverProgress: Sendable {
    let message: String
    let current: Int
    let total: Int
}

struct ExifCommentRecoverScanStats: Sendable, Equatable {
    let newImageCount: Int
    let backupImageCount: Int
    let newWithoutCommentCount: Int
    let backupWithCommentCount: Int
    let newUndecodableCount: Int
    let newNoPixelMatchCount: Int
    let matchCount: Int
}

struct ExifCommentRecoverScanResult: Sendable {
    let matches: [ExifCommentRecoverMatch]
    let cancelled: Bool
    let stats: ExifCommentRecoverScanStats
}

struct ExifCommentRecoverTransferFailure: Sendable, Equatable {
    let newPath: String
    let message: String
}

struct ExifCommentRecoverTransferReport: Sendable {
    let succeededNewPaths: [String]
    let failures: [ExifCommentRecoverTransferFailure]
    let cancelled: Bool
}

enum ExifCommentRecoverService {
    nonisolated private static let digestProgressStride = 32

    /// Matches new-directory images missing UserComment to backup images that have UserComment,
    /// using the same 128px oriented RGB digest as similar-image grouping (exact compare size).
    static func findMatches(
        newDirectory: String,
        backupDirectory: String,
        imageExtensions: [String],
        progress: @escaping @Sendable (ExifCommentRecoverProgress) -> Void,
        shouldCancel: @escaping @Sendable () -> Bool
    ) async -> ExifCommentRecoverScanResult {
        let emptyStats = ExifCommentRecoverScanStats(
            newImageCount: 0,
            backupImageCount: 0,
            newWithoutCommentCount: 0,
            backupWithCommentCount: 0,
            newUndecodableCount: 0,
            newNoPixelMatchCount: 0,
            matchCount: 0
        )
        progress(ExifCommentRecoverProgress(message: "Listing images in new directory…", current: 0, total: 0))
        if shouldCancel() { return ExifCommentRecoverScanResult(matches: [], cancelled: true, stats: emptyStats) }

        let newRoot = expandedPath(newDirectory)
        let backupRoot = expandedPath(backupDirectory)

        let newImagePaths = DirectoryScanner.scanDirectoryRecursive(
            at: newRoot,
            extensions: imageExtensions
        ).sorted()
        if shouldCancel() { return ExifCommentRecoverScanResult(matches: [], cancelled: true, stats: emptyStats) }

        progress(ExifCommentRecoverProgress(message: "Listing images in backup directory…", current: 0, total: 0))
        let backupImagePaths = DirectoryScanner.scanDirectoryRecursive(
            at: backupRoot,
            extensions: imageExtensions
        ).sorted()
        if shouldCancel() { return ExifCommentRecoverScanResult(matches: [], cancelled: true, stats: emptyStats) }

        let newWithoutComment = filterPathsWithoutUserComment(
            paths: newImagePaths,
            label: "new",
            progress: progress,
            shouldCancel: shouldCancel
        )
        if shouldCancel() {
            return ExifCommentRecoverScanResult(matches: [], cancelled: true, stats: partialStats(
                newImageCount: newImagePaths.count,
                backupImageCount: backupImagePaths.count,
                newWithoutCommentCount: newWithoutComment.count,
                backupWithCommentCount: 0
            ))
        }

        let backupWithComment = filterPathsWithUserComment(
            paths: backupImagePaths,
            label: "backup",
            progress: progress,
            shouldCancel: shouldCancel
        )
        if shouldCancel() {
            return ExifCommentRecoverScanResult(matches: [], cancelled: true, stats: partialStats(
                newImageCount: newImagePaths.count,
                backupImageCount: backupImagePaths.count,
                newWithoutCommentCount: newWithoutComment.count,
                backupWithCommentCount: backupWithComment.count
            ))
        }

        progress(
            ExifCommentRecoverProgress(
                message: "Indexing backup images (\(backupWithComment.count))…",
                current: 0,
                total: max(1, backupWithComment.count)
            )
        )

        var backupByDigest: [Data: [String]] = [:]
        for (index, path) in backupWithComment.enumerated() {
            if index % digestProgressStride == 0 {
                if shouldCancel() {
                    return ExifCommentRecoverScanResult(matches: [], cancelled: true, stats: partialStats(
                        newImageCount: newImagePaths.count,
                        backupImageCount: backupImagePaths.count,
                        newWithoutCommentCount: newWithoutComment.count,
                        backupWithCommentCount: backupWithComment.count
                    ))
                }
                progress(
                    ExifCommentRecoverProgress(
                        message: "Indexing backup images…",
                        current: index,
                        total: backupWithComment.count
                    )
                )
            }
            guard let digest = compareDigest(for: path) else { continue }
            backupByDigest[digest, default: []].append(path)
        }
        if shouldCancel() {
            return ExifCommentRecoverScanResult(matches: [], cancelled: true, stats: partialStats(
                newImageCount: newImagePaths.count,
                backupImageCount: backupImagePaths.count,
                newWithoutCommentCount: newWithoutComment.count,
                backupWithCommentCount: backupWithComment.count
            ))
        }

        progress(
            ExifCommentRecoverProgress(
                message: "Matching new images (\(newWithoutComment.count))…",
                current: 0,
                total: max(1, newWithoutComment.count)
            )
        )

        var matches: [ExifCommentRecoverMatch] = []
        var undecodable = 0
        var noPixelMatch = 0
        for (index, newPath) in newWithoutComment.enumerated() {
            if index % digestProgressStride == 0 {
                if shouldCancel() {
                    let stats = finalStats(
                        newImageCount: newImagePaths.count,
                        backupImageCount: backupImagePaths.count,
                        newWithoutCommentCount: newWithoutComment.count,
                        backupWithCommentCount: backupWithComment.count,
                        undecodable: undecodable,
                        noPixelMatch: noPixelMatch,
                        matchCount: matches.count
                    )
                    return ExifCommentRecoverScanResult(matches: matches, cancelled: true, stats: stats)
                }
                progress(
                    ExifCommentRecoverProgress(
                        message: "Matching new images…",
                        current: index,
                        total: newWithoutComment.count
                    )
                )
            }
            guard let digest = compareDigest(for: newPath) else {
                undecodable += 1
                continue
            }
            guard let backupPath = backupByDigest[digest]?.first else {
                noPixelMatch += 1
                continue
            }
            matches.append(ExifCommentRecoverMatch(newPath: newPath, backupPath: backupPath))
        }

        let stats = finalStats(
            newImageCount: newImagePaths.count,
            backupImageCount: backupImagePaths.count,
            newWithoutCommentCount: newWithoutComment.count,
            backupWithCommentCount: backupWithComment.count,
            undecodable: undecodable,
            noPixelMatch: noPixelMatch,
            matchCount: matches.count
        )
        progress(
            ExifCommentRecoverProgress(
                message: ExifCommentRecoverService.summaryLine(stats: stats),
                current: newWithoutComment.count,
                total: max(1, newWithoutComment.count)
            )
        )
        return ExifCommentRecoverScanResult(matches: matches, cancelled: false, stats: stats)
    }

    nonisolated static func summaryLine(stats: ExifCommentRecoverScanStats) -> String {
        var parts: [String] = [
            "New tree: \(stats.newImageCount) image(s), \(stats.newWithoutCommentCount) missing UserComment",
            "Backup tree: \(stats.backupImageCount) image(s), \(stats.backupWithCommentCount) with UserComment",
            "Matched pairs: \(stats.matchCount)",
        ]
        if stats.newNoPixelMatchCount > 0 {
            parts.append("\(stats.newNoPixelMatchCount) missing comment but no backup with same pixels + comment")
        }
        if stats.newUndecodableCount > 0 {
            parts.append("\(stats.newUndecodableCount) could not decode for pixel compare")
        }
        return parts.joined(separator: " · ")
    }

    nonisolated private static func partialStats(
        newImageCount: Int,
        backupImageCount: Int,
        newWithoutCommentCount: Int,
        backupWithCommentCount: Int
    ) -> ExifCommentRecoverScanStats {
        ExifCommentRecoverScanStats(
            newImageCount: newImageCount,
            backupImageCount: backupImageCount,
            newWithoutCommentCount: newWithoutCommentCount,
            backupWithCommentCount: backupWithCommentCount,
            newUndecodableCount: 0,
            newNoPixelMatchCount: 0,
            matchCount: 0
        )
    }

    nonisolated private static func finalStats(
        newImageCount: Int,
        backupImageCount: Int,
        newWithoutCommentCount: Int,
        backupWithCommentCount: Int,
        undecodable: Int,
        noPixelMatch: Int,
        matchCount: Int
    ) -> ExifCommentRecoverScanStats {
        ExifCommentRecoverScanStats(
            newImageCount: newImageCount,
            backupImageCount: backupImageCount,
            newWithoutCommentCount: newWithoutCommentCount,
            backupWithCommentCount: backupWithCommentCount,
            newUndecodableCount: undecodable,
            newNoPixelMatchCount: noPixelMatch,
            matchCount: matchCount
        )
    }

    nonisolated private static func expandedPath(_ path: String) -> String {
        (path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
    }

    nonisolated private static func filterPathsWithoutUserComment(
        paths: [String],
        label: String,
        progress: @escaping @Sendable (ExifCommentRecoverProgress) -> Void,
        shouldCancel: @escaping @Sendable () -> Bool
    ) -> [String] {
        filterPaths(paths: paths, label: label, progress: progress, shouldCancel: shouldCancel) { path in
            !hasNonEmptyUserComment(path: path)
        }
    }

    nonisolated private static func filterPathsWithUserComment(
        paths: [String],
        label: String,
        progress: @escaping @Sendable (ExifCommentRecoverProgress) -> Void,
        shouldCancel: @escaping @Sendable () -> Bool
    ) -> [String] {
        filterPaths(paths: paths, label: label, progress: progress, shouldCancel: shouldCancel) { path in
            hasNonEmptyUserComment(path: path)
        }
    }

    nonisolated private static func filterPaths(
        paths: [String],
        label: String,
        progress: @escaping @Sendable (ExifCommentRecoverProgress) -> Void,
        shouldCancel: @escaping @Sendable () -> Bool,
        include: (String) -> Bool
    ) -> [String] {
        var kept: [String] = []
        let total = paths.count
        progress(
            ExifCommentRecoverProgress(
                message: "Checking EXIF in \(label) directory (\(total) images)…",
                current: 0,
                total: max(1, total)
            )
        )
        for (index, path) in paths.enumerated() {
            if index % digestProgressStride == 0 {
                if shouldCancel() { return kept }
                progress(
                    ExifCommentRecoverProgress(
                        message: "Checking EXIF in \(label) directory…",
                        current: index,
                        total: total
                    )
                )
            }
            if include(path) {
                kept.append(path)
            }
        }
        return kept
    }

    nonisolated private static func hasNonEmptyUserComment(path: String) -> Bool {
        let comment = ExifService.userComment(path: path) ?? ""
        return !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    nonisolated private static func compareDigest(for path: String) -> Data? {
        guard let rgb = SimilarImageGroupPairsBuilder.compareArray(path: path) else { return nil }
        let data = rgb.withUnsafeBufferPointer { Data(buffer: $0) }
        let hash = SHA256.hash(data: data)
        return Data(hash.prefix(16))
    }

    /// Copies EXIF UserComment bytes from backup into the new file; preserves new file modification and creation times.
    static func transferUserComments(
        matches: [ExifCommentRecoverMatch],
        progress: @escaping @Sendable (ExifCommentRecoverProgress) -> Void,
        shouldCancel: @escaping @Sendable () -> Bool
    ) -> ExifCommentRecoverTransferReport {
        var succeeded: [String] = []
        var failures: [ExifCommentRecoverTransferFailure] = []
        let total = matches.count
        progress(ExifCommentRecoverProgress(message: "Transferring UserComment…", current: 0, total: max(1, total)))

        for (index, match) in matches.enumerated() {
            if index % digestProgressStride == 0, shouldCancel() {
                return ExifCommentRecoverTransferReport(
                    succeededNewPaths: succeeded,
                    failures: failures,
                    cancelled: true
                )
            }
            progress(
                ExifCommentRecoverProgress(
                    message: "Transferring UserComment…",
                    current: index,
                    total: total
                )
            )
            do {
                try transferUserComment(backupPath: match.backupPath, newPath: match.newPath)
                succeeded.append(match.newPath)
            } catch {
                failures.append(
                    ExifCommentRecoverTransferFailure(
                        newPath: match.newPath,
                        message: error.localizedDescription
                    )
                )
            }
        }

        progress(
            ExifCommentRecoverProgress(
                message: transferSummaryLine(succeeded: succeeded.count, failed: failures.count),
                current: total,
                total: max(1, total)
            )
        )
        return ExifCommentRecoverTransferReport(
            succeededNewPaths: succeeded,
            failures: failures,
            cancelled: false
        )
    }

    nonisolated static func transferSummaryLine(succeeded: Int, failed: Int) -> String {
        if failed == 0 {
            return "Transfer finished: \(succeeded) file(s) updated."
        }
        return "Transfer finished: \(succeeded) succeeded, \(failed) failed."
    }

    nonisolated private static func transferUserComment(backupPath: String, newPath: String) throws {
        guard ExifService.canWriteExif(path: newPath) else {
            throw ExifService.ExifError.unsupportedFormat
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: newPath)
        let mtime = attrs[.modificationDate] as? Date
        let creationDate = attrs[.creationDate] as? Date

        if let payload = ExifService.userCommentRawPayload(path: backupPath), !payload.isEmpty {
            try ExifUserCommentRestore.restore(
                path: newPath,
                userCommentPayload: payload,
                mtime: mtime,
                atime: creationDate
            )
            return
        }
        let text = ExifService.userComment(path: backupPath) ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExifService.ExifError.writeFailed
        }
        try ExifUserCommentRestore.restore(path: newPath, text: text, mtime: mtime, atime: creationDate)
    }
}