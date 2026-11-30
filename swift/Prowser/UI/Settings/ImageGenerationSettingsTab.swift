import SwiftUI

@MainActor
struct ImageGenerationSettingsTab: View {
    @Environment(AppState.self) private var appState
    @State private var promptModificationExpanded = false
    @State private var cooldownTimesExpanded = false
    @State private var miscellaneousExpanded = false
    @State private var pythonEnvironmentExpanded = false

    private static let groupsStorageKey = "image_generation_settings_groups_expanded"

    var body: some View {
        SettingsCollapsibleTabLayout(
            onExpandAll: {
                promptModificationExpanded = true
                cooldownTimesExpanded = true
                miscellaneousExpanded = true
                pythonEnvironmentExpanded = true
            },
            onCollapseAll: {
                promptModificationExpanded = false
                cooldownTimesExpanded = false
                miscellaneousExpanded = false
                pythonEnvironmentExpanded = false
            }
        ) {
            VStack(alignment: .leading, spacing: 18) {
                Text("Image Generation").font(.title2)
                ImageGenerationSettingsSection(
                    promptModificationExpanded: $promptModificationExpanded,
                    cooldownTimesExpanded: $cooldownTimesExpanded,
                    miscellaneousExpanded: $miscellaneousExpanded,
                    pythonEnvironmentExpanded: $pythonEnvironmentExpanded
                )
            }
        }
        .onAppear { loadGroupExpansion() }
        .onChange(of: promptModificationExpanded) { _, value in
            persistGroupExpanded("imagegen_prompt_modification", expanded: value)
        }
        .onChange(of: cooldownTimesExpanded) { _, value in
            persistGroupExpanded("imagegen_cooldown_times", expanded: value)
        }
        .onChange(of: miscellaneousExpanded) { _, value in
            persistGroupExpanded("imagegen_miscellaneous", expanded: value)
        }
        .onChange(of: pythonEnvironmentExpanded) { _, value in
            persistGroupExpanded("python_environment", expanded: value)
        }
    }

    private func loadGroupExpansion() {
        let groups = appState.config.settingsGroupsExpanded(storageKey: Self.groupsStorageKey)
        promptModificationExpanded = groups["imagegen_prompt_modification"] ?? false
        cooldownTimesExpanded = groups["imagegen_cooldown_times"] ?? false
        miscellaneousExpanded = groups["imagegen_miscellaneous"] ?? false
        pythonEnvironmentExpanded = groups["python_environment"] ?? false
    }

    private func persistGroupExpanded(_ groupKey: String, expanded: Bool) {
        appState.config.setSettingsGroupExpanded(
            storageKey: Self.groupsStorageKey,
            groupKey: groupKey,
            expanded: expanded
        )
    }
}
