import SwiftUI

@MainActor
struct ImageGenModelSelector: View {
    @Environment(\.imageGenControlsInSplitPane) private var inSplitPane
    let plugins: [[String: Any]]
    @Binding var selectedPluginID: String

    private struct ModelChoice: Identifiable {
        let id: String
        let label: String
        let available: Bool
    }

    private var modelChoices: [ModelChoice] {
        plugins.compactMap { plugin in
            guard let id = plugin["plugin_id"] as? String, !id.isEmpty else { return nil }
            let label = plugin["model_label"] as? String ?? plugin["display_name"] as? String ?? id
            let available = plugin["available"] as? Bool ?? true
            return ModelChoice(id: id, label: label, available: available)
        }
    }

    var body: some View {
        Picker("", selection: $selectedPluginID) {
            ForEach(modelChoices) { choice in
                Text(choice.available ? choice.label : "\(choice.label) (unavailable)")
                    .tag(choice.id)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .accessibilityLabel("Model")
        .frame(
            minWidth: inSplitPane ? 0 : ImageGenInlineFieldLayout.fieldControlMinWidth,
            maxWidth: inSplitPane ? .infinity : ImageGenInlineFieldLayout.fieldControlMaxWidth,
            alignment: .leading
        )
    }
}
