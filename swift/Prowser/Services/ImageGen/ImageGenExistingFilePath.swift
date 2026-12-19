import Foundation

/// Validates a filesystem path for image-gen expand/infill/edit bootstrap.
enum ImageGenExistingFilePath {
    static func normalizedExistingFile(_ path: String?) -> String? {
        let trimmed = (path ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = (trimmed as NSString).standardizingPath
        guard FileManager.default.fileExists(atPath: normalized) else { return nil }
        return normalized
    }
}