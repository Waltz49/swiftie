import SwiftUI

@MainActor
struct ImageGenFieldRenderer: View {
    let layout: [[String: Any]]
    var compactSliderTracks: Bool = false
    /// When set (unified dialog / panel mode), copies slider max is 51 (continuous).
    var copiesSliderMax: Int? = nil
    @Binding var values: [String: Any]
    var onValuesChanged: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(layout.indices, id: \.self) { index in
                ImageGenFieldNodeView(
                    node: layout[index],
                    compactSliderTracks: compactSliderTracks,
                    copiesSliderMax: copiesSliderMax,
                    values: $values,
                    onValuesChanged: onValuesChanged
                )
            }
        }
    }
}

@MainActor
struct ImageGenUnifiedFieldFlow<Leading: View>: View {
    let layout: [[String: Any]]
    var copiesSliderMax: Int? = nil
    @Binding var values: [String: Any]
    var onValuesChanged: (() -> Void)? = nil
    @ViewBuilder let leading: () -> Leading

    private var flowNodes: [[String: Any]] {
        layout.flatMap { node in
            let type = node["type"] as? String ?? "field"
            let groupLayout = node["layout"] as? String ?? ""
            if type == "group", groupLayout == "steps_quant_row" {
                return node["children"] as? [[String: Any]] ?? []
            }
            return [node]
        }
    }

    var body: some View {
        ImageGenBalancedColumnLayout {
            leading()
            ForEach(flowNodes.indices, id: \.self) { index in
                ImageGenFieldNodeView(
                    node: flowNodes[index],
                    compactSliderTracks: true,
                    copiesSliderMax: copiesSliderMax,
                    values: $values,
                    onValuesChanged: onValuesChanged
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ImageGenBalancedColumnLayout: Layout {
    private let rowSpacing: CGFloat = 8
    private let columnSpacing: CGFloat = 24
    private let minimumColumnWidth: CGFloat = 400

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        metrics(proposal: proposal, subviews: subviews).size
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let result = metrics(
            proposal: ProposedViewSize(width: bounds.width, height: proposal.height),
            subviews: subviews
        )
        var leftY = bounds.minY
        var rightY = bounds.minY
        for index in subviews.indices {
            let inRightColumn = result.columnCount == 2 && index >= result.splitIndex
            let point = CGPoint(
                x: inRightColumn ? bounds.minX + result.columnWidth + columnSpacing : bounds.minX,
                y: inRightColumn ? rightY : leftY
            )
            subviews[index].place(
                at: point,
                anchor: .topLeading,
                proposal: ProposedViewSize(width: result.columnWidth, height: result.itemSizes[index].height)
            )
            if inRightColumn {
                rightY += result.itemSizes[index].height + rowSpacing
            } else {
                leftY += result.itemSizes[index].height + rowSpacing
            }
        }
    }

    private func metrics(proposal: ProposedViewSize, subviews: Subviews) -> Metrics {
        guard !subviews.isEmpty else {
            return Metrics(
                size: .zero,
                columnCount: 1,
                columnWidth: 0,
                splitIndex: 0,
                itemSizes: []
            )
        }

        let idealSizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let idealWidth = idealSizes.map(\.width).max() ?? minimumColumnWidth
        let availableWidth = proposal.width ?? idealWidth
        let requiredColumnWidth = max(minimumColumnWidth, idealWidth)
        let useTwoColumns = subviews.count > 1
            && availableWidth >= requiredColumnWidth * 2 + columnSpacing
        let columnWidth = useTwoColumns
            ? (availableWidth - columnSpacing) / 2
            : availableWidth
        let itemProposal = ProposedViewSize(width: columnWidth, height: nil)
        let itemSizes = subviews.map { $0.sizeThatFits(itemProposal) }

        if useTwoColumns {
            let splitIndex = balancedSplit(for: itemSizes)
            let leftHeight = columnHeight(itemSizes[..<splitIndex])
            let rightHeight = columnHeight(itemSizes[splitIndex...])
            return Metrics(
                size: CGSize(width: availableWidth, height: max(leftHeight, rightHeight)),
                columnCount: 2,
                columnWidth: columnWidth,
                splitIndex: splitIndex,
                itemSizes: itemSizes
            )
        }

        return Metrics(
            size: CGSize(width: availableWidth, height: columnHeight(itemSizes[...])),
            columnCount: 1,
            columnWidth: columnWidth,
            splitIndex: itemSizes.count,
            itemSizes: itemSizes
        )
    }

    private func balancedSplit(for sizes: [CGSize]) -> Int {
        guard sizes.count > 1 else { return sizes.count }
        var bestIndex = 1
        var bestDifference = CGFloat.greatestFiniteMagnitude
        for index in 1..<sizes.count {
            let difference = abs(
                columnHeight(sizes[..<index]) - columnHeight(sizes[index...])
            )
            if difference < bestDifference {
                bestDifference = difference
                bestIndex = index
            }
        }
        return bestIndex
    }

    private func columnHeight(_ sizes: ArraySlice<CGSize>) -> CGFloat {
        guard !sizes.isEmpty else { return 0 }
        return sizes.reduce(0) { $0 + $1.height }
            + CGFloat(sizes.count - 1) * rowSpacing
    }

    private struct Metrics {
        let size: CGSize
        let columnCount: Int
        let columnWidth: CGFloat
        let splitIndex: Int
        let itemSizes: [CGSize]
    }
}

@MainActor
struct ImageGenFieldNodeView: View {
    let node: [String: Any]
    var compactSliderTracks: Bool = false
    var copiesSliderMax: Int? = nil
    /// Sliders inside a ``labeled`` group use the group label only (Python ``_mount_node``).
    var omitSliderLabels: Bool = false
    @Binding var values: [String: Any]
    var onValuesChanged: (() -> Void)? = nil

    var body: some View {
        let type = node["type"] as? String ?? "field"
        if type == "group" {
            let layout = node["layout"] as? String ?? ""
            if layout == "seed_row" {
                ImageGenSeedRowGroup(
                    node: node,
                    inlineLabel: compactSliderTracks,
                    values: $values,
                    onValuesChanged: onValuesChanged
                )
            } else if layout == "steps_quant_row" {
                ImageGenStepsQuantRowGroup(
                    node: node,
                    compactSliderTracks: compactSliderTracks,
                    copiesSliderMax: copiesSliderMax,
                    values: $values,
                    onValuesChanged: onValuesChanged
                )
            } else if layout == "prompt_block" {
                EmptyView()
            } else if layout == "labeled" {
                ImageGenLabeledFieldGroup(
                    node: node,
                    compactSliderTracks: compactSliderTracks,
                    copiesSliderMax: copiesSliderMax,
                    values: $values,
                    onValuesChanged: onValuesChanged
                )
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if let label = node["label"] as? String, !label.isEmpty {
                        Text(label)
                            .font(ImageGenInlineFieldLayout.stackedFieldLabelFont)
                            .foregroundStyle(.primary)
                            .padding(.top, 4)
                    }
                    if let children = node["children"] as? [[String: Any]] {
                        ForEach(children.indices, id: \.self) { idx in
                            ImageGenFieldNodeView(
                                node: children[idx],
                                compactSliderTracks: compactSliderTracks,
                                copiesSliderMax: copiesSliderMax,
                                values: $values,
                                onValuesChanged: onValuesChanged
                            )
                        }
                    }
                }
            }
        } else if let spec = node["spec"] as? [String: Any] {
            ImageGenFieldSpecView(
                spec: spec,
                compactSliderTracks: compactSliderTracks,
                copiesSliderMax: copiesSliderMax,
                omitSliderLabels: omitSliderLabels,
                values: $values,
                onValuesChanged: onValuesChanged
            )
        }
    }
}

@MainActor
private struct ImageGenLabeledFieldGroup: View {
    let node: [String: Any]
    var compactSliderTracks: Bool = false
    var copiesSliderMax: Int? = nil
    @Binding var values: [String: Any]
    var onValuesChanged: (() -> Void)? = nil

    private var groupLabel: String {
        node["label"] as? String ?? ""
    }

    private var children: [[String: Any]] {
        node["children"] as? [[String: Any]] ?? []
    }

    private var childControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(children.indices, id: \.self) { idx in
                ImageGenFieldNodeView(
                    node: children[idx],
                    compactSliderTracks: compactSliderTracks,
                    copiesSliderMax: copiesSliderMax,
                    omitSliderLabels: true,
                    values: $values,
                    onValuesChanged: onValuesChanged
                )
            }
        }
    }

    private var isCopiesLabeledGroup: Bool {
        groupLabel == "Copies"
    }

    /// Python ``klein_edit_copies_group`` / custom-size ``controlsRow``: slider inline with label; refinement under label column.
    private var copiesLabeledLayout: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let copiesNode = children.first(where: { fieldSpecKey($0) == "copies" }) {
                HStack(alignment: .center, spacing: ImageGenInlineFieldLayout.rowSpacing) {
                    Text(groupLabel)
                        .font(ImageGenInlineFieldLayout.stackedFieldLabelFont)
                        .foregroundStyle(.primary)
                        .frame(width: ImageGenInlineFieldLayout.parameterLabelWidth, alignment: .leading)
                    ImageGenFieldNodeView(
                        node: copiesNode,
                        compactSliderTracks: compactSliderTracks,
                        copiesSliderMax: copiesSliderMax,
                        omitSliderLabels: true,
                        values: $values,
                        onValuesChanged: onValuesChanged
                    )
                }
            }
            ForEach(children.indices, id: \.self) { idx in
                let child = children[idx]
                if fieldSpecKey(child) != "copies" {
                    ImageGenFieldNodeView(
                        node: child,
                        compactSliderTracks: compactSliderTracks,
                        copiesSliderMax: copiesSliderMax,
                        omitSliderLabels: true,
                        values: $values,
                        onValuesChanged: onValuesChanged
                    )
                }
            }
        }
    }

    private func fieldSpecKey(_ node: [String: Any]) -> String? {
        guard let spec = node["spec"] as? [String: Any] else { return nil }
        return spec["key"] as? String
    }

    var body: some View {
        Group {
            if isCopiesLabeledGroup, !groupLabel.isEmpty {
                copiesLabeledLayout
            } else if compactSliderTracks, !groupLabel.isEmpty {
                HStack(alignment: .center, spacing: ImageGenInlineFieldLayout.rowSpacing) {
                    Text(groupLabel)
                        .font(ImageGenInlineFieldLayout.stackedFieldLabelFont)
                        .foregroundStyle(.primary)
                        .frame(width: ImageGenInlineFieldLayout.parameterLabelWidth, alignment: .leading)
                    childControls
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if !groupLabel.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(groupLabel)
                        .font(ImageGenInlineFieldLayout.stackedFieldLabelFont)
                        .foregroundStyle(.primary)
                        .padding(.top, 4)
                    childControls
                }
            } else {
                childControls
            }
        }
    }
}

@MainActor
private struct ImageGenFieldSpecView: View {
    let spec: [String: Any]
    var compactSliderTracks: Bool = false
    var copiesSliderMax: Int? = nil
    var omitSliderLabels: Bool = false
    @Binding var values: [String: Any]
    var onValuesChanged: (() -> Void)? = nil

    private func effectiveIntSliderMax(spec: [String: Any], key: String) -> Int {
        if key == "copies", let copiesSliderMax {
            return copiesSliderMax
        }
        return spec["max_value"] as? Int ?? 100
    }

    /// Disable image-series refinement when only one copy remains (Python copies-group UX).
    private var seriesRefinementControlEnabled: Bool {
        JobStepQueue.normalizeCopies(values["copies"] ?? 1) > 1
    }

    private var editSourceImageCount: Int {
        if let paths = values["source_image_paths"] as? [String] {
            return ImageGenEditSourcePaths.normalizedPaths(paths).count
        }
        if let path = values["source_image_path"] as? String, !path.isEmpty {
            return ImageGenEditSourcePaths.normalizedPaths([path]).count
        }
        return 0
    }

    /// ``aspect_ratio_test`` only applies when several edit sources are loaded.
    private var aspectRatioTestControlEnabled: Bool {
        editSourceImageCount > 1
    }

    var body: some View {
        let key = spec["key"] as? String ?? ""
        let label = spec["label"] as? String ?? key
        let kind = spec["kind"] as? String ?? "text"
        switch kind {
        case "text":
            TextField(label, text: bindingString(key, default: spec["default"] as? String ?? ""))
        case "bool":
            if key == "series_refinement" {
                Toggle(label, isOn: bindingBool(key, default: spec["default"] as? Bool ?? false))
                    .disabled(!seriesRefinementControlEnabled)
                    .help(
                        "For a series of generations, replace the first source image with\n"
                            + "the new result of the previous generation before the next copy.\n"
                            + "Other source images, if any, stay in the same order for subsequent\n"
                            + "generations."
                    )
            } else if key == "aspect_ratio_test" {
                Toggle(label, isOn: bindingBool(key, default: spec["default"] as? Bool ?? false))
                    .disabled(!aspectRatioTestControlEnabled)
                    .help(
                        "When you use several images,\n"
                            + "use copies to preserve the aspect ratio.\n"
                            + "May introduce borders in result, but not\n"
                            + "checking this may produce stretched or squashed\n"
                            + "results."
                    )
            } else {
                Toggle(label, isOn: bindingBool(key, default: spec["default"] as? Bool ?? false))
            }
        case "int_slider":
            ImageGenIntSliderRow(
                label: label,
                key: key,
                minValue: spec["min_value"] as? Int ?? 0,
                maxValue: effectiveIntSliderMax(spec: spec, key: key),
                step: spec["step"] as? Int ?? 1,
                resetDefault: spec["reset_default"],
                compactTrack: compactSliderTracks,
                inlineLabel: compactSliderTracks && !omitSliderLabels,
                hideLabel: omitSliderLabels,
                continuousAt: key == "copies" && copiesSliderMax != nil
                    ? JobStepQueue.seriesContinuousCopies
                    : nil,
                values: $values,
                onValuesChanged: onValuesChanged
            )
        case "float_slider":
            ImageGenFloatSliderRow(
                label: label,
                key: key,
                minValue: doubleValue(spec["min_value"], default: 0),
                maxValue: doubleValue(spec["max_value"], default: 1),
                step: doubleValue(spec["step"], default: 0.1),
                resetDefault: spec["reset_default"],
                compactTrack: compactSliderTracks,
                inlineLabel: compactSliderTracks && !omitSliderLabels,
                hideLabel: omitSliderLabels,
                values: $values,
                onValuesChanged: onValuesChanged
            )
        case "choice":
            ImageGenChoiceRow(
                label: label,
                key: key,
                spec: spec,
                inlineLabel: compactSliderTracks,
                values: $values,
                onValuesChanged: onValuesChanged
            )
        case "seed":
            ImageGenSeedRow(spec: spec, values: $values, onValuesChanged: onValuesChanged)
        default:
            EmptyView()
        }
    }

    private func doubleValue(_ raw: Any?, default defaultValue: Double) -> Double {
        if let value = raw as? Double { return value }
        if let value = raw as? Int { return Double(value) }
        return defaultValue
    }

    private func bindingString(_ key: String, default defaultValue: String) -> Binding<String> {
        Binding(
            get: { values[key] as? String ?? defaultValue },
            set: {
                values[key] = $0
                onValuesChanged?()
            }
        )
    }

    private func bindingBool(_ key: String, default defaultValue: Bool) -> Binding<Bool> {
        Binding(
            get: {
                if let value = values[key] as? Bool { return value }
                if let number = values[key] as? NSNumber { return number.boolValue }
                return defaultValue
            },
            set: { newValue in
                var updated = values
                updated[key] = newValue
                values = updated
                onValuesChanged?()
            }
        )
    }
}

@MainActor
private struct ImageGenChoiceRow: View {
    let label: String
    let key: String
    let spec: [String: Any]
    var inlineLabel: Bool = false
    var inlineLabelWidth: CGFloat = ImageGenInlineFieldLayout.parameterLabelWidth
    @Binding var values: [String: Any]
    var onValuesChanged: (() -> Void)? = nil

    private var options: [(title: String, tag: String)] {
        if let pairs = spec["choices"] as? [[Any]] {
            return pairs.map { pair in
                let title = stringifyChoiceValue(pair.first)
                let tag = stringifyChoiceValue(pair.count > 1 ? pair[1] : pair.first)
                return (title, tag)
            }
        }
        let choices = (spec["choices"] as? [Any])?.map { stringifyChoiceValue($0) } ?? []
        return choices.map { ($0, $0) }
    }

    private var controlRow: some View {
        HStack(spacing: 8) {
            Picker("", selection: selectionBinding) {
                ForEach(options, id: \.tag) { option in
                    Text(option.title).tag(option.tag)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: isQuantizationChoice ? 64 : nil)
            .frame(minWidth: isQuantizationChoice ? nil : 140)
            if spec["reset_default"] != nil {
                let trashIcons = ImageGenChrome.fieldResetTrashIcons(
                    fieldKey: key,
                    compactTrack: inlineLabel
                )
                ImageGenFieldResetButton(
                    isActive: !ImageGenFieldResetLogic.matchesDefault(
                        current: values[key],
                        resetDefault: spec["reset_default"],
                        kind: "choice"
                    ),
                    normalName: trashIcons.normalName,
                    hoverName: trashIcons.hoverName,
                    fileExtension: trashIcons.normalExtension,
                    hoverFileExtension: trashIcons.hoverExtension,
                    tooltip: "Reset to default",
                    action: resetToDefault
                )
            }
        }
    }

    var body: some View {
        Group {
            if inlineLabel {
                HStack(alignment: .center, spacing: ImageGenInlineFieldLayout.rowSpacing) {
                    Text(label)
                        .font(ImageGenInlineFieldLayout.stackedFieldLabelFont)
                        .foregroundStyle(.primary)
                        .frame(width: inlineLabelWidth, alignment: .leading)
                    controlRow
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(label)
                        .font(ImageGenInlineFieldLayout.stackedFieldLabelFont)
                        .foregroundStyle(.primary)
                        .padding(.top, 4)
                    controlRow
                }
            }
        }
    }

    private var isQuantizationChoice: Bool {
        key == "mflux_quantize" || label.caseInsensitiveCompare("Quantization") == .orderedSame
    }

    private var selectionBinding: Binding<String> {
        return Binding(
            get: {
                if let string = values[key] as? String { return string }
                return stringifyChoiceValue(values[key])
            },
            set: { newValue in
                if let intValue = Int(newValue) {
                    values[key] = intValue
                } else if let doubleValue = Double(newValue) {
                    values[key] = doubleValue
                } else {
                    values[key] = newValue
                }
                onValuesChanged?()
            }
        )
    }

    private func stringifyChoiceValue(_ value: Any?) -> String {
        if let string = value as? String { return string }
        if let number = value as? Int { return String(number) }
        if let number = value as? Double { return String(number) }
        return ""
    }

    private func resetToDefault() {
        guard let resetDefault = spec["reset_default"] else { return }
        if let intValue = resetDefault as? Int {
            values[key] = intValue
        } else if let doubleValue = resetDefault as? Double {
            values[key] = doubleValue
        } else {
            values[key] = ImageGenFieldResetLogic.stringify(resetDefault)
        }
        onValuesChanged?()
    }
}

@MainActor
private struct ImageGenSeedRowGroup: View {
    let node: [String: Any]
    var inlineLabel: Bool = false
    var inlineLabelWidth: CGFloat = ImageGenInlineFieldLayout.parameterLabelWidth
    @Binding var values: [String: Any]
    var onValuesChanged: (() -> Void)? = nil

    private var childSpecs: [[String: Any]] {
        (node["children"] as? [[String: Any]] ?? []).compactMap { child in
            child["spec"] as? [String: Any]
        }
    }

    var body: some View {
        let seedSpec = childSpecs.first { $0["key"] as? String == "seed" }
        let randomSpec = childSpecs.first { $0["key"] as? String == "random_seed" }
        let seedLabel = seedSpec?["label"] as? String ?? "Seed"
        let controls = HStack(alignment: .center, spacing: 10) {
            if let seedSpec {
                ImageGenSeedInput(spec: seedSpec, values: $values, onValuesChanged: onValuesChanged)
            }
            if let randomSpec {
                let label = randomSpec["bool_label_override"] as? String
                    ?? randomSpec["label"] as? String
                    ?? "Randomize"
                Toggle(label, isOn: bindingRandomSeed(randomSpec))
                    .help(
                        "Use a new random number\n"
                        + "each time you generate."
                    )
            }
        }
        Group {
            if inlineLabel {
                HStack(alignment: .center, spacing: ImageGenInlineFieldLayout.rowSpacing) {
                    Text(seedLabel)
                        .font(ImageGenInlineFieldLayout.stackedFieldLabelFont)
                        .foregroundStyle(.primary)
                        .frame(width: inlineLabelWidth, alignment: .leading)
                    controls
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(seedLabel)
                        .font(ImageGenInlineFieldLayout.stackedFieldLabelFont)
                        .foregroundStyle(.primary)
                        .padding(.top, 4)
                    controls
                }
            }
        }
    }

    /// JSON/plist settings store booleans as ``NSNumber``. ``as? Bool`` misses those and the
    /// checkbox falls through to the spec default (on).
    private func bindingRandomSeed(_ spec: [String: Any]) -> Binding<Bool> {
        Binding(
            get: {
                if let raw = values["random_seed"] {
                    return ImageGenPipelineModes.boolFromSettingsValue(raw)
                }
                if let raw = spec["default"] {
                    return ImageGenPipelineModes.boolFromSettingsValue(raw)
                }
                return true
            },
            set: {
                values["random_seed"] = $0
                onValuesChanged?()
            }
        )
    }
}

@MainActor
private struct ImageGenStepsQuantRowGroup: View {
    let node: [String: Any]
    var compactSliderTracks: Bool = false
    var copiesSliderMax: Int? = nil
    @Binding var values: [String: Any]
    var onValuesChanged: (() -> Void)? = nil

    private var childSpecs: [[String: Any]] {
        (node["children"] as? [[String: Any]] ?? []).compactMap { child in
            child["spec"] as? [String: Any]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compactSliderTracks ? 0 : 8) {
            if let stepsSpec = childSpecs.first(where: { $0["key"] as? String == "steps" }) {
                ImageGenFieldSpecView(
                    spec: stepsSpec,
                    compactSliderTracks: compactSliderTracks,
                    copiesSliderMax: copiesSliderMax,
                    values: $values,
                    onValuesChanged: onValuesChanged
                )
            }
            if let quantSpec = childSpecs.first(where: { $0["key"] as? String == "mflux_quantize" }) {
                ImageGenFieldSpecView(
                    spec: quantSpec,
                    compactSliderTracks: compactSliderTracks,
                    copiesSliderMax: copiesSliderMax,
                    values: $values,
                    onValuesChanged: onValuesChanged
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
private struct ImageGenSeedRow: View {
    let spec: [String: Any]
    @Binding var values: [String: Any]
    var onValuesChanged: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(spec["label"] as? String ?? "Seed")
                .font(ImageGenInlineFieldLayout.stackedFieldLabelFont)
                .foregroundStyle(.primary)
                .padding(.top, 4)
            ImageGenSeedInput(spec: spec, values: $values, onValuesChanged: onValuesChanged)
        }
    }
}

@MainActor
private struct ImageGenSeedInput: View {
    let spec: [String: Any]
    @Binding var values: [String: Any]
    var onValuesChanged: (() -> Void)? = nil

    @State private var seedText = ""
    /// True only after the user changes the field. Teardown must not write the previous text back.
    @State private var userEditedSeed = false
    @FocusState private var isEditing: Bool

    private var seedMaximum: Int { Int(UInt32.max) }

    private var storedSeed: Int {
        intSeed(values["seed"]) ?? intSeed(spec["default"]) ?? 0
    }

    var body: some View {
        TextField("Seed", text: $seedText)
            .textFieldStyle(.roundedBorder)
            .frame(width: 96)
            .focused($isEditing)
            .onSubmit { commitSeedText() }
            .onChange(of: isEditing) { _, editing in
                if editing { return }
                if userEditedSeed {
                    commitSeedText()
                } else {
                    syncSeedText()
                }
                userEditedSeed = false
            }
            .onAppear { syncSeedText() }
            .onChange(of: storedSeed) { _, _ in
                guard !isEditing else { return }
                userEditedSeed = false
                syncSeedText()
            }
            .onChange(of: seedText) { _, _ in
                guard isEditing else { return }
                userEditedSeed = true
                guard let parsed = parsedSeed(seedText) else { return }
                guard intSeed(values["seed"]) != parsed else { return }
                values["seed"] = parsed
                onValuesChanged?()
            }
    }

    private func syncSeedText() {
        let text = String(storedSeed)
        if seedText != text {
            seedText = text
        }
    }

    private func commitSeedText() {
        guard let parsed = parsedSeed(seedText) else {
            syncSeedText()
            return
        }
        values["seed"] = parsed
        let text = String(parsed)
        if seedText != text {
            seedText = text
        }
        onValuesChanged?()
    }

    private func parsedSeed(_ text: String) -> Int? {
        guard let parsed = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return max(0, min(seedMaximum, parsed))
    }

    private func intSeed(_ raw: Any?) -> Int? {
        if let value = raw as? Int { return value }
        if let value = raw as? NSNumber { return value.intValue }
        if let value = raw as? String {
            return Int(value.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }
}
