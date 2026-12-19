import AppKit
import SwiftUI

@MainActor
struct ImageGenPromptSection: View {
    @Environment(AppState.self) private var appState

    let function: String
    @Binding var values: [String: Any]
    @Binding var selectedPluginID: String
    let plugins: [[String: Any]]
    let sourcePath: String?
    var existingSourcePaths: [String] = []
    var showNegativePrompt: Bool = false
    var promptLabel: String = "Image Prompt"
    var promptStreamSession: ImageGenPromptStreamSession?
    var onValuesChanged: (() -> Void)?
    var onSourcePathsImported: (([String]) -> Void)?
    var onPluginImported: ((String) -> Void)?

    @State private var showImportButtons = true

    var body: some View {
        let _ = appState.config.settingsEditRevision
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(promptLabel)
                    .font(ImageGenInlineFieldLayout.stackedFieldLabelFont)
                    .foregroundStyle(.primary)
                    .padding(.top, 4)
                Spacer(minLength: 0)
                ImageGenPromptActionButtons(
                    text: promptText,
                    defaultText: ImageGenPromptDefaults.imagePromptReset(
                        function: function,
                        config: appState.config
                    ),
                    onTextChanged: { newText in
                        values["prompt"] = newText
                        onValuesChanged?()
                    }
                )
            }

            if showImportButtons {
                HStack(spacing: 6) {
                    importSideButton(
                        title: "Import Prompt",
                        tooltip: importPromptTooltip,
                        action: importPrompt
                    )
                    .id(importPromptTooltip)
                    importSideButton(
                        title: "Import Rest",
                        tooltip: importRestTooltip,
                        action: importRest
                    )
                    .id(importRestTooltip)
                    ImageGenGrammarButton(
                        text: promptBinding,
                        onTextChanged: onValuesChanged
                    )
                }
            }

            ImageGenPromptPlainTextEdit(
                text: promptBinding,
                streamSession: promptStreamSession,
                onEditingEnded: { onValuesChanged?() }
            )
            .id("\(selectedPluginID)-image-gen-main-prompt")

            if showNegativePrompt {
                HStack {
                    Text("Negative prompt")
                        .font(ImageGenInlineFieldLayout.stackedFieldLabelFont)
                        .foregroundStyle(.primary)
                        .padding(.top, 4)
                    Spacer(minLength: 0)
                    ImageGenPromptActionButtons(
                        text: negativePromptText,
                        defaultText: ImageGenPromptDefaults.negativePromptReset(config: appState.config),
                        includeFavorite: false,
                        onTextChanged: { newText in
                            values["negative_prompt"] = newText
                            onValuesChanged?()
                        }
                    )
                }
                ImageGenPromptPlainTextEdit(
                    text: negativePromptBinding,
                    minLines: ImageGenPromptLayout.negativeMinLines,
                    maxLines: ImageGenPromptLayout.negativeMaxLines,
                    onEditingEnded: { onValuesChanged?() }
                )
                .id("\(selectedPluginID)-image-gen-negative-prompt")
            }
        }
        .onAppear {
            showImportButtons = shouldShowImportButtons
            NotificationCenter.default.post(name: .imageGenPanelClientScrollLayoutNeeded, object: nil)
        }
        .onChange(of: showNegativePrompt) { _, _ in
            NotificationCenter.default.post(name: .imageGenPanelClientScrollLayoutNeeded, object: nil)
        }
    }

    private var promptText: String {
        values["prompt"] as? String ?? ""
    }

    private var negativePromptText: String {
        values["negative_prompt"] as? String ?? ""
    }

    private var shouldShowImportButtons: Bool {
        switch function {
        case "create", "edit":
            return true
        case "expand", "infill":
            return sourcePath != nil
        default:
            return false
        }
    }

    private var importTooltipImage: NSImage? {
        let _ = appState.fileData.currentImagePath
        let _ = appState.fileData.currentViewMode
        return ImageGenExifImport.importTooltipImage(
            function: function,
            sourcePath: sourcePath,
            appState: appState
        )
    }

    private var importPromptTooltip: String {
        let _ = appState.fileData.currentImagePath
        let _ = appState.fileData.currentViewMode
        return ImageGenExifImport.importButtonTooltip(
            base: "Load prompt text from the image EXIF user comment.",
            kind: .prompt,
            function: function,
            sourcePath: sourcePath,
            appState: appState,
            plugins: plugins
        )
    }

    private var importRestTooltip: String {
        let _ = appState.fileData.currentImagePath
        let _ = appState.fileData.currentViewMode
        let _ = selectedPluginID
        return ImageGenExifImport.importButtonTooltip(
            base: "Import seed, steps, model, and other generation settings from EXIF.",
            kind: .rest,
            function: function,
            sourcePath: sourcePath,
            appState: appState,
            plugins: plugins
        )
    }

    private func importSideButton(title: String, tooltip: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .frame(width: 112, alignment: .center)
            .graphicButtonTooltip(
                text: tooltip,
                icon: importTooltipImage,
                iconPixelSize: ImageGenExifImport.importTooltipImageSide
            )
    }

    private var promptBinding: Binding<String> {
        Binding(
            get: { values["prompt"] as? String ?? "" },
            set: { values["prompt"] = $0 }
        )
    }

    private var negativePromptBinding: Binding<String> {
        Binding(
            get: { values["negative_prompt"] as? String ?? "" },
            set: { values["negative_prompt"] = $0 }
        )
    }

    private func importPrompt() {
        if function == "create" || function == "edit", !isBrowseOrThumbnail {
            ImageGenExifImport.showWarning(
                title: "Import Text",
                message: "Select an image in browse view, or select a single thumbnail, before importing."
            )
            return
        }
        Task { @MainActor in
        guard let prompt = await ImageGenExifImport.importPrompt(
            function: function,
            sourcePath: sourcePath,
            appState: appState
        ) else {
            let title = function == "create" ? "Import Text" : "Import"
            if ImageGenExifImport.imagePathForImport(function: function, sourcePath: sourcePath, appState: appState) == nil {
                ImageGenExifImport.showWarning(title: title, message: "No image selected.")
            } else {
                ImageGenExifImport.showWarning(title: title, message: "No EXIF user comment was found for this image.")
            }
            return
        }
        values["prompt"] = prompt
        onValuesChanged?()
        appState.status.show("Prompt imported.")
        }
    }

    private func importRest() {
        if function == "create" || function == "edit", !isBrowseOrThumbnail {
            ImageGenExifImport.showWarning(
                title: "Import Rest",
                message: "Select an image in browse view, or select a single thumbnail, before importing."
            )
            return
        }
        Task { @MainActor in
        guard let result = await ImageGenExifImport.applyImportRest(
            function: function,
            sourcePath: sourcePath,
            values: values,
            selectedPluginID: selectedPluginID,
            plugins: plugins,
            appState: appState,
            existingSourcePaths: existingSourcePaths
        ) else {
            if ImageGenExifImport.imagePathForImport(function: function, sourcePath: sourcePath, appState: appState) == nil {
                ImageGenExifImport.showWarning(title: "Import Rest", message: "No image selected.")
            } else {
                ImageGenExifImport.showWarning(title: "Import Rest", message: "No EXIF user comment was found for this image.")
            }
            return
        }
        values = result.values
        if let pluginID = result.selectedPluginID {
            onPluginImported?(pluginID)
            selectedPluginID = pluginID
        }
        if let sourcePaths = result.sourcePaths {
            onSourcePathsImported?(sourcePaths)
        }
        onValuesChanged?()
        appState.status.show("Settings imported from EXIF.")
        }
    }

    private var isBrowseOrThumbnail: Bool {
        switch appState.fileData.currentViewMode {
        case .browse, .thumbnail: return true
        default: return false
        }
    }
}
