import AppKit
import Foundation
import SwiftUI

extension Notification.Name {
    /// End inline prompt / LoRA text edits and apply sentence-case normalization (click-away + explicit flush).
    static let prowserCommitImageGenPromptSentenceCase = Notification.Name("prowser.commitImageGenPromptSentenceCase")
}

/// Blur-time prompt normalization (port of ``image_gen_form_layout`` sentence-case helpers).
enum ImageGenPromptSentenceCase {
    private static let trailingPunctNoPeriod: Set<Character> = [".", ":", "?", "!"]
    private static let sentenceStartRegex = try! NSRegularExpression(
        pattern: #"(^|[.!?;:*]\s*|\n\n+|\s-\s*)(\w)"#
    )
    private static let horizontalBlankRegex = try! NSRegularExpression(pattern: #"[ \t]+"#)
    /// Spaces/tabs before a period (not newlines): ``"foobar  ."`` → ``"foobar."``.
    private static let spaceBeforePeriodRegex = try! NSRegularExpression(pattern: #"[ \t]+\."#)
    /// Spaces/tabs before a comma (not newlines): ``"foobar  ,"`` → ``"foobar,"``.
    private static let spaceBeforeCommaRegex = try! NSRegularExpression(pattern: #"[ \t]+,"#)
    /// Ensure a space after sentence punctuation when the next character is not whitespace.
    private static let missingSpaceAfterPunctRegex = try! NSRegularExpression(pattern: #"[.,:;?!](?=[^\s])"#)

    /// Full blur/submit normalization (prepare + capitalize).
    static func normalized(_ text: String, perLine: Bool = false) -> String {
        let prepared = perLine ? prepareForSentenceCaseLines(text) : prepareForSentenceCase(text, addTrailingPeriod: true)
        return perLine ? sentenceCaseLines(prepared) : sentenceCase(prepared)
    }

    /// LoRA trigger words: same prepare/capitalize as prompts, without a trailing period.
    static func normalizedTriggerWord(_ text: String) -> String {
        let prepared = prepareForSentenceCase(text, addTrailingPeriod: false)
        return sentenceCase(prepared)
    }

    static func flushLoraMetadataStrings(
        triggerWord: inout String,
        comment: inout String,
        referencePrompt: inout String
    ) {
        let tw = normalizedTriggerWord(triggerWord)
        if tw != triggerWord { triggerWord = tw }
        let c = normalized(comment)
        if c != comment { comment = c }
        let r = normalized(referencePrompt)
        if r != referencePrompt { referencePrompt = r }
    }

    static func flushLoraImportPayload(_ values: inout [String: Any]) {
        if let raw = values["trigger_word"] as? String {
            let normalized = normalizedTriggerWord(raw)
            if normalized != raw { values["trigger_word"] = normalized }
        }
        for key in ["comment", "reference_prompt"] {
            guard let raw = values[key] as? String else { continue }
            let normalized = normalized(raw, perLine: false)
            if normalized != raw { values[key] = normalized }
        }
    }

    /// Re-capitalize after AI exit output without lowercasing (``apply_sentence_case_after_prompt_exit``).
    static func afterPromptExit(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return text }
        let normalized = sentenceCase(text)
        return normalized == text ? text : normalized
    }

    static func flushPromptValues(_ values: inout [String: Any]) {
        for key in ["prompt", "negative_prompt"] {
            guard let raw = values[key] as? String else { continue }
            let normalized = normalized(raw, perLine: false)
            if normalized != raw {
                values[key] = normalized
            }
        }
    }

    /// Apply pending blur normalization for AppKit prompt fields and SwiftUI sentence-case hooks.
    @MainActor
    static func commitAllPendingFieldEdits() {
        ImageGenPromptPlainTextEditSession.commitAllRegistered()
        if let window = NSApp.keyWindow {
            window.endEditing(for: nil)
        }
        NotificationCenter.default.post(name: .prowserCommitImageGenPromptSentenceCase, object: nil)
    }

    /// Port of Qt ``FocusOut`` plus click-away: any mouse-down outside the active field commits recasing.
    @MainActor
    static func commitPendingFieldEditsOnClickAway(in window: NSWindow, event: NSEvent) {
        guard event.type == .leftMouseDown, let contentView = window.contentView else { return }
        let point = contentView.convert(event.locationInWindow, from: nil)
        guard let hit = contentView.hitTest(point) else {
            commitAllPendingFieldEdits()
            return
        }
        if editableTextView(at: hit) != nil {
            return
        }
        if let active = activeEditableTextView(in: window),
           isHitInsideEditableTextEntry(hit, textView: active) {
            return
        }
        commitAllPendingFieldEdits()
    }

    /// Any editable ``NSTextView`` under the click (SwiftUI ``TextEditor`` or AppKit prompt fields).
    private static func editableTextView(at hit: NSView) -> NSTextView? {
        var view: NSView? = hit
        while let current = view {
            if let textView = current as? NSTextView, textView.isEditable {
                return textView
            }
            view = current.superview
        }
        return nil
    }

    private static func activeEditableTextView(in window: NSWindow) -> NSTextView? {
        guard let first = window.firstResponder as? NSTextView else { return nil }
        guard first.isEditable else { return nil }
        return first
    }

    private static func isHitInsideEditableTextEntry(_ hit: NSView, textView: NSTextView) -> Bool {
        var view: NSView? = hit
        while let current = view {
            if current === textView { return true }
            if let scrollView = textView.enclosingScrollView, current === scrollView { return true }
            view = current.superview
        }
        return false
    }

    static func sentenceCase(_ text: String) -> String {
        let stripped = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if stripped.isEmpty { return "" }
        let ns = stripped as NSString
        let range = NSRange(location: 0, length: ns.length)
        let mutable = NSMutableString(string: stripped)
        sentenceStartRegex.enumerateMatches(in: stripped, options: [], range: range) { match, _, _ in
            guard let match, match.numberOfRanges >= 3 else { return }
            let letterRange = match.range(at: 2)
            if letterRange.location == NSNotFound { return }
            let letter = ns.substring(with: letterRange)
            mutable.replaceCharacters(in: letterRange, with: letter.uppercased())
        }
        return mutable as String
    }

    static func sentenceCaseLines(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let s = String(line)
            return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? s : sentenceCase(s)
        }.joined(separator: "\n")
    }

    private static func prepareForSentenceCase(_ text: String, addTrailingPeriod: Bool) -> String {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let s = String(line)
            return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : normalizeLineContent(s)
        }
        lines = collapseConsecutiveBlankLines(lines)
        let joined = lines.joined(separator: "\n")
        return addTrailingPeriod ? ensureTrailingPeriod(joined) : joined
    }

    private static func prepareForSentenceCaseLines(_ text: String) -> String {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let s = String(line)
            return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : normalizeLineForSentenceCase(s)
        }
        lines = collapseConsecutiveBlankLines(lines)
        return lines.joined(separator: "\n")
    }

    private static func normalizeLineForSentenceCase(_ line: String) -> String {
        if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "" }
        return ensureTrailingPeriod(normalizeLineContent(line))
    }

    /// Collapse horizontal blanks, lowercase, and fix punctuation spacing (Python ``_normalize_line_content``).
    private static func normalizeLineContent(_ line: String) -> String {
        let lowered = collapseDuplicateBlanks(line).lowercased()
        return normalizePeriodSpacing(normalizeSeparatorSpacing(lowered))
    }

    private static func normalizeSeparatorSpacing(_ text: String) -> String {
        replaceMatches(in: text, regex: missingSpaceAfterPunctRegex, with: "$0 ")
    }

    private static func collapseDuplicateBlanks(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return replaceMatches(in: trimmed, regex: horizontalBlankRegex, with: " ")
    }

    private static func normalizePeriodSpacing(_ text: String) -> String {
        var result = replaceMatches(in: text, regex: spaceBeforeCommaRegex, with: ",")
        result = replaceMatches(in: result, regex: spaceBeforePeriodRegex, with: ".")
        result = result.replacingOccurrences(of: ",.", with: ".")
        // Comma removal can leave blanks before the period again (e.g. "foo ,." → "foo .").
        return replaceMatches(in: result, regex: spaceBeforePeriodRegex, with: ".")
    }

    private static func ensureTrailingPeriod(_ text: String) -> String {
        let stripped = text.trimmingCharacters(in: .whitespaces)
        if stripped.isEmpty { return text }
        if let last = stripped.last, trailingPunctNoPeriod.contains(last) {
            return text
        }
        return stripped + "."
    }

    private static func collapseConsecutiveBlankLines(_ lines: [String]) -> [String] {
        var collapsed: [String] = []
        var prevBlank = false
        for line in lines {
            let isBlank = line.isEmpty
            if isBlank, prevBlank { continue }
            prevBlank = isBlank
            collapsed.append(line)
        }
        return collapsed
    }

    private static func replaceMatches(in text: String, regex: NSRegularExpression, with replacement: String) -> String {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }
}

// MARK: - SwiftUI blur hook

private struct ImageGenPromptSentenceCaseOnBlurModifier: ViewModifier {
    @Binding var text: String
    var perLine: Bool
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .focused($isFocused)
            .onChange(of: isFocused) { wasFocused, nowFocused in
                if wasFocused, !nowFocused {
                    commitSentenceCase()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .prowserCommitImageGenPromptSentenceCase)) { _ in
                commitSentenceCase()
            }
    }

    private func commitSentenceCase() {
        let normalized = ImageGenPromptSentenceCase.normalized(text, perLine: perLine)
        if normalized != text {
            text = normalized
        }
    }
}

private struct ImageGenPromptTriggerSentenceCaseOnBlurModifier: ViewModifier {
    @Binding var text: String
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .focused($isFocused)
            .onChange(of: isFocused) { wasFocused, nowFocused in
                if wasFocused, !nowFocused {
                    commitTriggerSentenceCase()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .prowserCommitImageGenPromptSentenceCase)) { _ in
                commitTriggerSentenceCase()
            }
    }

    private func commitTriggerSentenceCase() {
        let normalized = ImageGenPromptSentenceCase.normalizedTriggerWord(text)
        if normalized != text {
            text = normalized
        }
    }
}

extension View {
    /// Apply Python ``install_image_gen_prompt_sentence_case_on_blur`` when the field loses focus.
    func imageGenPromptSentenceCaseOnBlur(_ text: Binding<String>, perLine: Bool = false) -> some View {
        modifier(ImageGenPromptSentenceCaseOnBlurModifier(text: text, perLine: perLine))
    }

    /// LoRA trigger field blur normalization (no trailing period).
    func imageGenPromptTriggerSentenceCaseOnBlur(_ text: Binding<String>) -> some View {
        modifier(ImageGenPromptTriggerSentenceCaseOnBlurModifier(text: text))
    }

    /// Commits sentence-case fields when the user clicks anywhere in the dialog outside the active text entry.
    func imageGenPromptSentenceCaseClickAwayCommit() -> some View {
        background(ImageGenPromptSentenceCaseClickAwayMonitor())
    }
}

// MARK: - Dialog click-away

@MainActor
private final class ImageGenPromptSentenceCaseClickAwayMonitorView: NSView {
    private var mouseMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeMouseMonitor()
        guard let window else { return }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak window] event in
            guard let window, event.window === window else { return event }
            MainActor.assumeIsolated {
                ImageGenPromptSentenceCase.commitPendingFieldEditsOnClickAway(in: window, event: event)
            }
            return event
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    deinit {
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
        }
    }

    private func removeMouseMonitor() {
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
    }
}

private struct ImageGenPromptSentenceCaseClickAwayMonitor: NSViewRepresentable {
    func makeNSView(context: Context) -> ImageGenPromptSentenceCaseClickAwayMonitorView {
        ImageGenPromptSentenceCaseClickAwayMonitorView()
    }

    func updateNSView(_ nsView: ImageGenPromptSentenceCaseClickAwayMonitorView, context: Context) {}
}
