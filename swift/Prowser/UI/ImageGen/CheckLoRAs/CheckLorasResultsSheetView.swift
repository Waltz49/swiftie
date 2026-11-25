import SwiftUI

struct CheckLorasResultsSheetView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.closeDialog) private var closeDialog
    let bodyText: String
    var cancelledBanner: String?

    @State private var showingDebugReport = false
    @State private var debugReportText: String?

    private var resultsCopyText: String {
        var parts: [String] = []
        if let cancelledBanner, !cancelledBanner.isEmpty {
            parts.append(cancelledBanner)
        }
        parts.append(bodyText)
        return parts.joined(separator: "\n")
    }

    private var displayedBody: String {
        showingDebugReport ? (debugReportText ?? "") : bodyText
    }

    private var copyText: String {
        showingDebugReport ? (debugReportText ?? "") : resultsCopyText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(showingDebugReport ? "Test LoRAs debug report:" : "Test LoRAs results:")
                .foregroundStyle(.secondary)
            if !showingDebugReport, let cancelledBanner, !cancelledBanner.isEmpty {
                Text(cancelledBanner)
                    .foregroundStyle(.orange)
                    .font(.callout)
            }
            ScrollView {
                Text(displayedBody)
                    .font(.system(.body, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(minHeight: 360)
            DialogButtonRow(
                [
                    DialogButton("OK", isDefault: true, isCancel: true) { closeDialog() },
                ],
                leadingButtons: [
                    DialogButton("Copy", id: "copy") {
                        appState.copyTextToClipboard(copyText)
                    },
                    showingDebugReport
                        ? DialogButton("Results", id: "showResults") {
                            showingDebugReport = false
                        }
                        : DialogButton("Debug report", id: "debugReport") {
                            Task { @MainActor in toggleToDebugReport() }
                        },
                ],
                focusDefaultOnAppear: true
            )
        }
        .padding(20)
        .themeDialogStyle()
        .persistedDialogGeometry(
            DialogGeometryKey.checkLorasResults,
            defaultWidth: 640,
            defaultHeight: 520,
            minWidth: 520,
            minHeight: 400
        )
    }

    @MainActor
    private func toggleToDebugReport() {
        if let debugReportText, !debugReportText.isEmpty {
            showingDebugReport = true
            return
        }
        let paths = appState.config.profilePaths
        guard let text = CheckLorasPreviousReport.loadDebugReport(profilePaths: paths) else {
            StyledMessageDialog.showInformation(
                title: "Test LoRAs — Debug Report",
                message: "No debug report found.\n\n"
                    + CheckLorasPreviousReport.debugReportURL(profilePaths: paths).path
            )
            return
        }
        debugReportText = text
        showingDebugReport = true
    }
}