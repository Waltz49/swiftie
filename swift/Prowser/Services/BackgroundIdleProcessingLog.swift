import Foundation

/// Idle background cache warming (Settings → Caches). Written to the ⌃-L session log.
enum BackgroundIdleProcessingLog {
    static func logStart(
        logFileURL: URL,
        kind: BackgroundIdleProcessingLogKind,
        firstImagePath: String? = nil
    ) {
        var message = "Background - Start  - \(kind.paddedStartLogLabel)"
        if let dir = directoryDisplay(forFirstImagePath: firstImagePath) {
            message += " \(dir)"
        }
        append(logFileURL: logFileURL, message)
    }

    static func logFinish(
        logFileURL: URL,
        kind: BackgroundIdleProcessingLogKind,
        newCount: Int,
        batchSize: Int? = nil
    ) {
        // let detail = kind.finishDetail(newCount: newCount, batchSize: batchSize)
        // append(logFileURL: logFileURL, "Background - Finish - \(kind.logLabel), \(detail)")
    }

    static func logEvent(logFileURL: URL, _ message: String) {
        append(logFileURL: logFileURL, message)
    }

    private static func append(logFileURL: URL, _ message: String) {
        let line = "[\(SessionViewLog.debugTimestamp())] \(message)"
        SessionViewLog.appendLine(line, logFileURL: logFileURL)
    }

    /// Parent directory of the first image in the batch, with `~` and a trailing slash.
    private static func directoryDisplay(forFirstImagePath path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        let parent = (path as NSString).deletingLastPathComponent
        guard !parent.isEmpty else { return nil }
        var display = (parent as NSString).abbreviatingWithTildeInPath
        if !display.hasSuffix("/") {
            display += "/"
        }
        return display
    }
}

enum BackgroundIdleProcessingLogKind {
    case thumbnails
    case clip
    case cnn
    case face

    /// Finish-line label (unchanged wording).
    var logLabel: String {
        switch self {
        case .thumbnails: return "Thumbnails"
        case .clip: return "CLIP image data"
        case .cnn: return "CNN image data"
        case .face: return "Face data"
        }
    }

    /// Short start-line label; all kinds pad to the same width so dirs share a column.
    var startLogLabel: String {
        switch self {
        case .thumbnails: return "Thumbnails"
        case .clip: return "CLIP"
        case .cnn: return "CNN"
        case .face: return "Face"
        }
    }

    fileprivate var paddedStartLogLabel: String {
        let width = Self.startLogLabelWidth
        return startLogLabel.padding(toLength: width, withPad: " ", startingAt: 0)
    }

    private static let startLogLabelWidth: Int = {
        [
            BackgroundIdleProcessingLogKind.thumbnails.startLogLabel,
            BackgroundIdleProcessingLogKind.clip.startLogLabel,
            BackgroundIdleProcessingLogKind.cnn.startLogLabel,
            BackgroundIdleProcessingLogKind.face.startLogLabel
        ]
        .map(\.count)
        .max() ?? 0
    }()

    fileprivate func finishDetail(newCount: Int, batchSize: Int?) -> String {
        let batchNote = batchSize.map { " (batch \($0))" } ?? ""
        switch self {
        case .thumbnails:
            return "\(newCount) new thumbnails cached\(batchNote)"
        case .face:
            return "\(newCount) images newly face-indexed\(batchNote)"
        case .clip, .cnn:
            return "\(newCount) images newly indexed\(batchNote)"
        }
    }
}
