import AppKit
import SwiftUI

/// Tools → Debug → EXIF Comment Transfer — match images missing UserComment to backup images by pixel digest.
@MainActor
final class ExifCommentRecoverUtilityController: NSObject, NSWindowDelegate {
    private static var activeInstance: ExifCommentRecoverUtilityController?

    private var panel: NSPanel?
    private weak var appState: AppState?

    static func show(appState: AppState) {
        if let existing = activeInstance, existing.panel != nil {
            existing.raise()
            return
        }
        let controller = ExifCommentRecoverUtilityController()
        activeInstance = controller
        controller.present(appState: appState)
    }

    private func raise() {
        guard let panel else { return }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func present(appState: AppState) {
        self.appState = appState
        let root = ExifCommentRecoverUtilityView(onClose: { [weak self] in self?.panel?.close() })
            .environment(appState)
            .environment(\.themeColors, appState.theme.colors)

        let host = NSHostingController(rootView: root)
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = "EXIF Comment Transfer"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 640, height: 440)
        panel.contentViewController = host
        panel.delegate = self
        self.panel = panel

        DialogGeometryPersistence.apply(
            to: panel,
            config: appState.config,
            key: DialogGeometryKey.exifCommentRecoverUtility,
            defaultSize: NSSize(width: 920, height: 640),
            minSize: NSSize(width: 640, height: 440)
        )

        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        if let panel, let appState {
            DialogGeometryPersistence.saveFrame(
                config: appState.config,
                key: DialogGeometryKey.exifCommentRecoverUtility,
                frame: panel.frame
            )
        }
        panel = nil
        if Self.activeInstance === self {
            Self.activeInstance = nil
        }
    }
}

@MainActor
private struct ExifCommentRecoverUtilityView: View {
    private static let newDirectoryConfigKey = "exif_recover_utility_new_directory"
    private static let backupDirectoryConfigKey = "exif_recover_utility_backup_directory"

    @Environment(AppState.self) private var appState
    var onClose: () -> Void

    @State private var newDirectoryPath = ""
    @State private var backupDirectoryPath = ""
    @State private var statusText = "Set folders, then Scan."
    @State private var summaryText = ""
    @State private var isScanning = false
    @State private var isTransferring = false
    @State private var scanTask: Task<Void, Never>?
    @State private var transferTask: Task<Void, Never>?
    @State private var matches: [ExifCommentRecoverMatch] = []
    @State private var lastStats: ExifCommentRecoverScanStats?

    private var isBusy: Bool { isScanning || isTransferring }

    private var newValidation: SettingsPathValidationState {
        SettingsPathValidation.validateDirectoryPath(newDirectoryPath)
    }

    private var backupValidation: SettingsPathValidationState {
        SettingsPathValidation.validateDirectoryPath(backupDirectoryPath)
    }

    private var canScan: Bool {
        guard !isBusy else { return false }
        if case .valid = newValidation, case .valid = backupValidation { return true }
        return false
    }

    private var canTransfer: Bool {
        !isBusy && !matches.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("New Directory = folder where you lost EXIF UserComment. Backup Directory = copy that still has those comments (names may differ). You may set both fields to the same folder to copy a comment from one matching file onto other copies in that tree.")
                    .font(.callout)
                Text("Scan pairs files with empty UserComment against files with a non-empty UserComment when the picture is identical (128px pixel compare, not file bytes). First source file with a comment wins when several match.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)

            directoryRow(title: "New Directory", path: $newDirectoryPath, validation: newValidation)
            directoryRow(title: "Backup Directory", path: $backupDirectoryPath, validation: backupValidation)

            if isBusy, let fraction = progressFraction {
                ProgressView(value: fraction)
            }

            Text(statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !summaryText.isEmpty {
                Text(summaryText)
                    .font(.caption.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            if matches.isEmpty {
                Spacer(minLength: 8)
                Text(emptyResultsCaption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                HStack(spacing: 16) {
                    Text(matchColumnHeaders.target)
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(width: 20)
                    Text(matchColumnHeaders.source)
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 8)

                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(matches) { match in
                            ExifCommentRecoverMatchRow(match: match)
                            Divider()
                        }
                    }
                }
            }

            DialogButtonRow([
                DialogButton("Close", isCancel: true, isEnabled: !isBusy) { onClose() },
                DialogButton("Cancel", isEnabled: isBusy) { requestCancel() },
                DialogButton("Transfer", isEnabled: canTransfer) { startTransfer() },
                DialogButton("Scan", isDefault: true, isEnabled: canScan) { startScan() },
            ])
        }
        .padding(16)
        .frame(minWidth: 620, minHeight: 400)
        .onAppear { loadPersistedDirectories() }
        .onDisappear {
            persistDirectories()
            scanTask?.cancel()
            scanTask = nil
            transferTask?.cancel()
            transferTask = nil
        }
    }

    private var matchColumnHeaders: (target: String, source: String) {
        if lastStats?.isSameDirectory == true {
            return ("No UserComment (target)", "Has UserComment (source)")
        }
        return ("No UserComment (new)", "Has UserComment (backup)")
    }

    private var emptyResultsCaption: String {
        if let lastStats, lastStats.matchCount == 0, !isScanning {
            if lastStats.newWithoutCommentCount == 0 {
                if lastStats.isSameDirectory {
                    return "Scan finished: no images in this folder are missing UserComment."
                }
                return "Scan finished: no images in the new tree are missing UserComment."
            }
            if lastStats.isSameDirectory {
                return "Scan finished: no pairs found in this folder. See summary above (pixel mismatch or no file with the same image and a UserComment)."
            }
            return "Scan finished: no pairs found. See summary above (pixel mismatch, missing backup comment, or still have comment in new file)."
        }
        return "No matches yet — set both directories and press Scan."
    }

    @State private var progressCurrent = 0
    @State private var progressTotal = 0

    private var progressFraction: Double? {
        guard progressTotal > 0 else { return nil }
        return Double(progressCurrent) / Double(progressTotal)
    }

    private func directoryRow(
        title: String,
        path: Binding<String>,
        validation: SettingsPathValidationState
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .frame(width: 118, alignment: .trailing)
            SettingsPathTextField(
                title: title,
                text: path,
                prompt: Text("Directory path"),
                help: "Recursive scan under this folder.",
                onCommit: { persistDirectories() }
            )
            SettingsPathValidationIndicator(state: validation)
            Button("Choose…") {
                SettingsSupport.pickDirectory(into: Binding(
                    get: { path.wrappedValue.isEmpty ? nil : path.wrappedValue },
                    set: { picked in
                        let raw = picked ?? ""
                        path.wrappedValue = raw.isEmpty
                            ? ""
                            : SettingsPathValidation.normalizedTypedPathDisplayPath(raw)
                    }
                ))
            }
        }
    }

    private func loadPersistedDirectories() {
        let config = appState.config
        let newStored = config.string(forKey: Self.newDirectoryConfigKey)
        let backupStored = config.string(forKey: Self.backupDirectoryConfigKey)
        if !newStored.isEmpty {
            newDirectoryPath = SettingsPathValidation.displayPath(newStored)
        }
        if !backupStored.isEmpty {
            backupDirectoryPath = SettingsPathValidation.displayPath(backupStored)
        }
    }

    private func persistDirectories() {
        let config = appState.config
        config.updateSetting(
            Self.newDirectoryConfigKey,
            value: storedPathOrNil(newDirectoryPath)
        )
        config.updateSetting(
            Self.backupDirectoryConfigKey,
            value: storedPathOrNil(backupDirectoryPath)
        )
    }

    private func storedPathOrNil(_ displayPath: String) -> String? {
        let trimmed = displayPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return SettingsPathValidation.normalizedStoredPath(trimmed)
    }

    private func startScan() {
        for window in NSApp.windows where window.title == "EXIF Comment Transfer" {
            window.makeKeyAndOrderFront(nil)
            break
        }
        SettingsPathValidation.commitPendingPathFieldEdits()
        persistDirectories()

        newDirectoryPath = SettingsPathValidation.normalizedTypedPathDisplayPath(newDirectoryPath)
        backupDirectoryPath = SettingsPathValidation.normalizedTypedPathDisplayPath(backupDirectoryPath)

        let newStored = SettingsPathValidation.normalizedStoredPath(newDirectoryPath)
        let backupStored = SettingsPathValidation.normalizedStoredPath(backupDirectoryPath)
        let extensions = appState.config.imageExtensions

        matches = []
        lastStats = nil
        summaryText = ""
        isScanning = true
        progressCurrent = 0
        progressTotal = 0
        statusText = "Starting scan…"

        scanTask?.cancel()
        scanTask = Task {
            let progressHandler: @Sendable (ExifCommentRecoverProgress) -> Void = { update in
                Task { @MainActor in
                    guard !Task.isCancelled else { return }
                    statusText = update.message
                    progressCurrent = update.current
                    progressTotal = update.total
                }
            }
            let shouldCancel: @Sendable () -> Bool = { Task.isCancelled }

            let result = await ExifCommentRecoverService.findMatches(
                newDirectory: newStored,
                backupDirectory: backupStored,
                imageExtensions: extensions,
                progress: progressHandler,
                shouldCancel: shouldCancel
            )

            isScanning = false
            scanTask = nil
            lastStats = result.stats
            summaryText = ExifCommentRecoverService.summaryLine(stats: result.stats)
            if result.cancelled {
                statusText = "Scan cancelled (\(result.matches.count) partial match(es))."
            } else {
                statusText = "Scan finished."
            }
            matches = result.matches
        }
    }

    private func requestCancel() {
        scanTask?.cancel()
        transferTask?.cancel()
        statusText = "Cancelling…"
    }

    private func startTransfer() {
        let count = matches.count
        guard count > 0 else { return }
        let noun = count == 1 ? "pair" : "pairs"
        let transferMessage: String
        if lastStats?.isSameDirectory == true {
            transferMessage = """
            Copy EXIF UserComment from each source file into the matching target file for \(count) \(noun) in this folder?

            Modification and creation dates on the target files will be preserved.
            """
        } else {
            transferMessage = """
            Copy EXIF UserComment from each backup file into the matching new file for \(count) \(noun)?

            Modification and creation dates on the new (destination) files will be preserved.
            """
        }
        guard StyledMessageDialog.showConfirm(
            title: "Transfer UserComment",
            message: transferMessage,
            confirmTitle: "Transfer"
        ) else { return }

        isTransferring = true
        progressCurrent = 0
        progressTotal = count
        statusText = "Starting transfer…"
        let pairs = matches

        transferTask?.cancel()
        transferTask = Task {
            let shouldCancel: @Sendable () -> Bool = { Task.isCancelled }
            let progressHandler: @Sendable (ExifCommentRecoverProgress) -> Void = { update in
                Task { @MainActor in
                    guard !Task.isCancelled else { return }
                    statusText = update.message
                    progressCurrent = update.current
                    progressTotal = update.total
                }
            }

            let report = await Task.detached {
                ExifCommentRecoverService.transferUserComments(
                    matches: pairs,
                    progress: progressHandler,
                    shouldCancel: shouldCancel
                )
            }.value

            for path in report.succeededNewPaths {
                ExifService.didUpdateUserCommentAtPath?(path)
            }

            let succeededSet = Set(report.succeededNewPaths)
            matches = matches.filter { !succeededSet.contains($0.newPath) }

            isTransferring = false
            transferTask = nil

            if report.cancelled {
                statusText = "Transfer cancelled."
            } else if report.failures.isEmpty {
                statusText = ExifCommentRecoverService.transferSummaryLine(
                    succeeded: report.succeededNewPaths.count,
                    failed: 0
                )
            } else {
                let first = report.failures[0]
                let name = (first.newPath as NSString).lastPathComponent
                statusText = """
                \(ExifCommentRecoverService.transferSummaryLine(
                    succeeded: report.succeededNewPaths.count,
                    failed: report.failures.count
                )) First error (\(name)): \(first.message)
                """
            }
        }
    }
}

@MainActor
private struct ExifCommentRecoverMatchRow: View {
    let match: ExifCommentRecoverMatch

    private static let thumbSize: CGFloat = 128

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            thumbColumn(path: match.newPath)
            Image(systemName: "arrow.left.arrow.right")
                .foregroundStyle(.secondary)
                .padding(.top, 40)
            thumbColumn(path: match.backupPath)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func thumbColumn(path: String) -> some View {
        let filename = (path as NSString).lastPathComponent
        let folder = SettingsPathValidation.displayPath((path as NSString).deletingLastPathComponent)
        return VStack(alignment: .leading, spacing: 4) {
            ExifCommentRecoverThumb(path: path, size: Self.thumbSize)
            Text(filename)
                .font(.caption.weight(.semibold))
                .lineLimit(2)
            Text(folder)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .help(path)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

}

@MainActor
private struct ExifCommentRecoverThumb: View {
    @Environment(AppState.self) private var appState
    let path: String
    let size: CGFloat

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Rectangle()
                    .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.15))
                    .overlay { ProgressView().controlSize(.small) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay {
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
        }
        .task(id: path) {
            image = nil
            let pixelSize = Int(size * 2)
            if let cg = await appState.thumbnailCache.generateThumbnail(for: path, size: pixelSize) {
                image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            } else if let fallback = ImageDisplayLoader.orientedImage(for: path, maxPixelSize: pixelSize) {
                image = fallback
            }
        }
    }
}