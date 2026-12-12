import SwiftUI

@MainActor
struct PromptDefaultsSettingsTab: View {
    @Environment(AppState.self) private var appState

    @State private var createExpanded = false
    @State private var editExpanded = false
    @State private var expandExpanded = false
    @State private var infillExpanded = false
    @State private var captioningExpanded = false

    private static let groupsStorageKey = "prompt_defaults_settings_groups_expanded"
    private static let editorMinHeight: CGFloat = 88

    var body: some View {
        SettingsCollapsibleTabLayout(
            onExpandAll: {
                createExpanded = true
                editExpanded = true
                expandExpanded = true
                infillExpanded = true
                captioningExpanded = true
            },
            onCollapseAll: {
                createExpanded = false
                editExpanded = false
                expandExpanded = false
                infillExpanded = false
                captioningExpanded = false
            }
        ) {
            VStack(alignment: .leading, spacing: 18) {
                Text("Prompt Defaults").font(.title2)
                Text(
                    "Text restored when you choose Reset to default on matching prompt fields "
                        + "in Image Generation and captioning."
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                CollapsibleSettingsSection(
                    title: "Create image from text",
                    stateKey: "prompt_defaults_create",
                    isExpanded: $createExpanded
                ) {
                    SettingsPreferencePanel {
                        promptDefaultField(
                            label: "Image Prompt",
                            key: ImageGenPromptDefaultsStore.configKey(
                                function: .create,
                                kind: .imagePrompt
                            ),
                            factoryDefault: ""
                        )
                        promptDefaultField(
                            label: "Negative prompt",
                            key: ImageGenPromptDefaultsStore.configKey(
                                function: .create,
                                kind: .negativePrompt
                            ),
                            factoryDefault: ""
                        )
                        promptDefaultField(
                            label: "System Prompt",
                            key: ImageGenPromptDefaultsStore.configKey(
                                function: .create,
                                kind: .systemPrompt
                            ),
                            factoryDefault: ImageGenPromptDefaultsStore.imageGenerationSystemPromptFactoryDefault
                        )
                    }
                }

                CollapsibleSettingsSection(
                    title: "Modify image(s) with AI",
                    stateKey: "prompt_defaults_edit",
                    isExpanded: $editExpanded
                ) {
                    SettingsPreferencePanel {
                        promptDefaultField(
                            label: "Image Prompt",
                            key: ImageGenPromptDefaultsStore.configKey(
                                function: .edit,
                                kind: .imagePrompt
                            ),
                            factoryDefault: ""
                        )
                        promptDefaultField(
                            label: "System Prompt",
                            key: ImageGenPromptDefaultsStore.configKey(
                                function: .edit,
                                kind: .systemPrompt
                            ),
                            factoryDefault: ImageGenPromptDefaultsStore.imageGenerationSystemPromptFactoryDefault
                        )
                    }
                }

                CollapsibleSettingsSection(
                    title: "Expand Image",
                    stateKey: "prompt_defaults_expand",
                    isExpanded: $expandExpanded
                ) {
                    SettingsPreferencePanel {
                        promptDefaultField(
                            label: "Image Prompt",
                            key: ImageGenPromptDefaultsStore.configKey(
                                function: .expand,
                                kind: .imagePrompt
                            ),
                            factoryDefault: ""
                        )
                        promptDefaultField(
                            label: "System Prompt",
                            key: ImageGenPromptDefaultsStore.configKey(
                                function: .expand,
                                kind: .systemPrompt
                            ),
                            factoryDefault: ImageGenPromptDefaultsStore.imageGenerationSystemPromptFactoryDefault
                        )
                    }
                }

                CollapsibleSettingsSection(
                    title: "Generative Infill",
                    stateKey: "prompt_defaults_infill",
                    isExpanded: $infillExpanded
                ) {
                    SettingsPreferencePanel {
                        promptDefaultField(
                            label: "Image Prompt",
                            key: ImageGenPromptDefaultsStore.configKey(
                                function: .infill,
                                kind: .imagePrompt
                            ),
                            factoryDefault: ""
                        )
                        promptDefaultField(
                            label: "System Prompt",
                            key: ImageGenPromptDefaultsStore.configKey(
                                function: .infill,
                                kind: .systemPrompt
                            ),
                            factoryDefault: ImageGenPromptDefaultsStore.imageGenerationSystemPromptFactoryDefault
                        )
                    }
                }

                CollapsibleSettingsSection(
                    title: "Captioning",
                    stateKey: "prompt_defaults_captioning",
                    isExpanded: $captioningExpanded
                ) {
                    SettingsPreferencePanel {
                        promptDefaultField(
                            label: "System Prompt",
                            key: ImageGenPromptDefaultsStore.captionSystemPromptTemplateKey,
                            factoryDefault: ImageGenPromptDefaultsStore.factoryCaptionSystemPromptDefault()
                        )
                    }
                }
            }
        }
        .onAppear { loadGroupExpansion() }
        .onChange(of: createExpanded) { _, value in
            persistGroupExpanded("prompt_defaults_create", expanded: value)
        }
        .onChange(of: editExpanded) { _, value in
            persistGroupExpanded("prompt_defaults_edit", expanded: value)
        }
        .onChange(of: expandExpanded) { _, value in
            persistGroupExpanded("prompt_defaults_expand", expanded: value)
        }
        .onChange(of: infillExpanded) { _, value in
            persistGroupExpanded("prompt_defaults_infill", expanded: value)
        }
        .onChange(of: captioningExpanded) { _, value in
            persistGroupExpanded("prompt_defaults_captioning", expanded: value)
        }
    }

    private func promptDefaultField(label: String, key: String, factoryDefault: String) -> some View {
        let _ = appState.config.settingsEditRevision
        let binding = SettingsSupport.stringBinding(
            config: appState.config,
            key: key,
            default: factoryDefault
        ) {
            appState.config.applySettingsChange(emit: appState.eventBus)
        }
        return VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.subheadline)
            LoRAReferencePromptEditor(text: binding, continuousSpellChecking: true)
                .frame(minHeight: Self.editorMinHeight)
        }
    }

    private func loadGroupExpansion() {
        let groups = appState.config.settingsGroupsExpanded(storageKey: Self.groupsStorageKey)
        createExpanded = groups["prompt_defaults_create"] ?? false
        editExpanded = groups["prompt_defaults_edit"] ?? false
        expandExpanded = groups["prompt_defaults_expand"] ?? false
        infillExpanded = groups["prompt_defaults_infill"] ?? false
        captioningExpanded = groups["prompt_defaults_captioning"] ?? false
    }

    private func persistGroupExpanded(_ groupKey: String, expanded: Bool) {
        appState.config.setSettingsGroupExpanded(
            storageKey: Self.groupsStorageKey,
            groupKey: groupKey,
            expanded: expanded
        )
    }
}