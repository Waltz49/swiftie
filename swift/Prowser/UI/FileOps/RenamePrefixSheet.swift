import SwiftUI

/// Saved values used to prime the rename dialog (Python `settings.get('rename_*')`).
struct RenamePrefixDialogRequest: Identifiable {
    let id = UUID()
    var savedPrefix: String
    var savedIncrementLength: Int
    var savedStartingNumber: Int
    var savedSortMode: RenamePrefixPlanner.SortMode
    var savedDateChangeMode: RenamePrefixPlanner.DateChangeMode
    var savedOrderDirection: RenamePrefixPlanner.OrderDirection
}

/// Port of `FileOperationsManager._show_rename_prefix_dialog` ("Rename with Custom Prefix").
/// Keyboard model matches other file-ops sheets: native controls + ``DialogButtonRow``.
@MainActor
struct RenamePrefixSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.themeColors) private var colors

    let request: RenamePrefixDialogRequest

    @State private var prefixText: String
    @State private var incrementLength: Int
    @State private var startingNumber: Int
    @State private var sortMode: RenamePrefixPlanner.SortMode
    @State private var dateChangeMode: RenamePrefixPlanner.DateChangeMode
    @State private var orderDirection: RenamePrefixPlanner.OrderDirection
    @State private var finished = false

    private static let defaultPrefix = "image-%d"

    init(request: RenamePrefixDialogRequest) {
        self.request = request
        _prefixText = State(initialValue: request.savedPrefix)
        _incrementLength = State(initialValue: min(6, max(3, request.savedIncrementLength)))
        let maxStarting = Self.maxStarting(for: request.savedIncrementLength)
        _startingNumber = State(initialValue: max(0, min(request.savedStartingNumber, maxStarting)))
        _sortMode = State(initialValue: request.savedSortMode)
        _dateChangeMode = State(initialValue: request.savedDateChangeMode)
        _orderDirection = State(initialValue: request.savedOrderDirection)
    }

    private static func maxStarting(for digits: Int) -> Int {
        Int(pow(10.0, Double(digits))) - 1
    }

    private var maxStartingNumber: Int { Self.maxStarting(for: incrementLength) }
    private var isDateMode: Bool { sortMode == .date }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename with Custom Prefix")
                .font(.headline)

            formSection

            HStack(alignment: .top, spacing: 18) {
                renamingOrderBox
                dateChangingBox
                sequenceDirectionBox
                Spacer(minLength: 0)
            }

            DialogButtonRow(
                [
                    DialogButton("Cancel", isDefault: true, isCancel: true) { finish(nil) },
                    DialogButton("OK") { validateAndAccept() },
                ],
                leadingButtons: [
                    DialogButton("Defaults") { resetToDefaults() },
                ],
                focusDefaultOnAppear: true
            )
        }
        .padding(20)
        .frame(minWidth: 520)
        .themeDialogStyle()
        .persistedDialogGeometry(
            DialogGeometryKey.renamePrefix,
            defaultWidth: 560,
            defaultHeight: 330,
            minWidth: 520,
            minHeight: 300
        )
        .onExitCommand { finish(nil) }
        .onChange(of: incrementLength) { _, _ in
            if startingNumber > maxStartingNumber {
                startingNumber = maxStartingNumber
            }
        }
        .onDisappear {
            if !finished {
                finished = true
                appState.renamePrefixService.dialogFinished(nil)
            }
        }
    }

    // MARK: - Form

    private var formSection: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow(alignment: .top) {
                Text("Prefix:")
                    .gridColumnAlignment(.trailing)
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 4) {
                        TextField("", text: $prefixText)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: .infinity)
                        resetPrefixButton
                    }
                    Text("Add %d for directory name. Example: 'image-%d'")
                        .font(.system(size: 11))
                        .foregroundStyle(colors.dialogMutedText)
                        .padding(4)
                }
            }
            GridRow {
                Text("Sequence digits (3-6):")
                    .gridColumnAlignment(.trailing)
                HStack {
                    spinBox(value: $incrementLength, range: 3...6)
                    Spacer()
                }
            }
            GridRow {
                Text("Starting number:")
                    .gridColumnAlignment(.trailing)
                HStack {
                    spinBox(value: $startingNumber, range: 0...maxStartingNumber)
                    Spacer()
                }
            }
        }
    }

    private var resetPrefixButton: some View {
        AppAssetIconButton(
            normalName: ImageGenChrome.fieldResetNormalName,
            hoverName: ImageGenChrome.fieldResetHoverName,
            fileExtension: ImageGenChrome.fieldResetFileExtension,
            size: 22,
            iconSize: 14,
            tooltip: "Reset to '\(Self.defaultPrefix)'",
            action: { prefixText = Self.defaultPrefix }
        )
        .focusable(false)
    }

    private func spinBox(value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        HStack(spacing: 2) {
            TextField(
                "",
                value: Binding(
                    get: { value.wrappedValue },
                    set: { value.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) }
                ),
                format: .number
            )
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .frame(width: 80)
            Stepper("", value: value, in: range)
                .labelsHidden()
                .focusable(false)
        }
    }

    // MARK: - Option groups

    private var renamingOrderBox: some View {
        optionBox(title: "Renaming order:", enabled: true) {
            Picker("", selection: $sortMode) {
                Text("Sort by Date\n(oldest becomes 1)").tag(RenamePrefixPlanner.SortMode.date)
                Text("Sort by Current Order").tag(RenamePrefixPlanner.SortMode.order)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
        }
    }

    private var dateChangingBox: some View {
        optionBox(title: "Date changing:", enabled: !isDateMode) {
            Picker("", selection: $dateChangeMode) {
                Text("No change").tag(RenamePrefixPlanner.DateChangeMode.none)
                Text("Top becomes oldest").tag(RenamePrefixPlanner.DateChangeMode.oldest)
                Text("Top becomes newest").tag(RenamePrefixPlanner.DateChangeMode.newest)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .disabled(isDateMode)
        }
    }

    private var sequenceDirectionBox: some View {
        optionBox(title: "Sequence direction:", enabled: !isDateMode) {
            Picker("", selection: $orderDirection) {
                Text("Top becomes 1").tag(RenamePrefixPlanner.OrderDirection.top)
                Text("Bottom becomes 1").tag(RenamePrefixPlanner.OrderDirection.bottom)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .disabled(isDateMode)
        }
    }

    private func optionBox<Content: View>(
        title: String,
        enabled: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .foregroundStyle(enabled ? colors.dialogText : colors.dialogMutedText)
            content()
        }
        .padding(EdgeInsets(top: 10, leading: 10, bottom: 18, trailing: 10))
        .frame(maxHeight: .infinity, alignment: .top)
        .background(colors.dialogBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(enabled ? colors.defaultBorder : colors.dialogMutedText, lineWidth: 1.5)
        )
    }

    // MARK: - Actions

    /// Python `reset_to_defaults` (digits / starting number are intentionally left alone).
    private func resetToDefaults() {
        prefixText = Self.defaultPrefix
        sortMode = .date
        dateChangeMode = .oldest
        orderDirection = .top
    }

    private func validateAndAccept() {
        let trimmed = prefixText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            StyledMessageDialog.showWarning(
                title: "Invalid Prefix",
                message: "Prefix cannot be blank. Please enter a prefix."
            )
            return
        }
        let mode = sortMode
        let dateMode: RenamePrefixPlanner.DateChangeMode = mode == .date ? .none : dateChangeMode
        let direction: RenamePrefixPlanner.OrderDirection = mode == .order ? orderDirection : .top
        finish(RenamePrefixPlanner.Options(
            prefixTemplate: trimmed,
            incrementLength: incrementLength,
            startingNumber: startingNumber,
            sortMode: mode,
            dateChangeMode: dateMode,
            orderDirection: direction
        ))
    }

    private func finish(_ options: RenamePrefixPlanner.Options?) {
        guard !finished else { return }
        finished = true
        appState.renamePrefixDialog = nil
        appState.renamePrefixService.dialogFinished(options)
    }
}
