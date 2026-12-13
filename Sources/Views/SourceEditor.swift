import SwiftUI

/// Request to select a spot in the source (for example an error).
struct EditorJump: Equatable {
    let range: NSRange
    /// Give the editor the focus (on iPad this brings up the keyboard).
    var focus = true
    let token = UUID()
}

/// Where the cursor is in the editor. A plain object, not observed:
/// moving the cursor must not redraw the screen.
final class EditorCursor {
    var range = NSRange(location: 0, length: 0)
}

/// Typst source editor: monospaced font, syntax highlighting,
/// underlined errors, no autocorrection or "smart" quotes.
struct SourceEditor: View {
    @Binding var text: String
    var jump: EditorJump?
    var issues: [EditorIssue] = []
    var cursor: EditorCursor?

    var body: some View {
        PlatformTextView(text: $text, jump: jump, issues: issues, cursor: cursor)
    }
}

/// Recomputes the colors shortly after each edit, off the main thread.
@MainActor
final class EditorHighlighter {
    private var task: Task<Void, Never>?
    private var cachedText = ""
    private var cachedSpans: [TypstSyntax.Span] = []
    private var appliedIssues: [EditorIssue] = []

    func refresh(_ storage: NSTextStorage, issues: [EditorIssue], font: PlatformFont, delay: Duration = .milliseconds(60)) {
        let text = storage.string
        if text == cachedText {
            guard issues != appliedIssues else { return }
            appliedIssues = issues
            SyntaxTheme.apply(to: storage, spans: cachedSpans, issues: issues, font: font)
            return
        }
        task?.cancel()
        task = Task { [weak self, weak storage] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            let spans = await Task.detached(priority: .userInitiated) { TypstSyntax.spans(for: text) }.value
            guard !Task.isCancelled, let self, let storage, storage.string == text else { return }
            self.cachedText = text
            self.cachedSpans = spans
            self.appliedIssues = issues
            SyntaxTheme.apply(to: storage, spans: spans, issues: issues, font: font)
        }
    }

    /// The text was replaced: the colors must be redone right away.
    func invalidate() { cachedText = "\u{0}" }
}

#if os(macOS)
private struct PlatformTextView: NSViewRepresentable {
    @Binding var text: String
    var jump: EditorJump?
    var issues: [EditorIssue]
    var cursor: EditorCursor?

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let view = scroll.documentView as! NSTextView
        view.delegate = context.coordinator
        view.font = PlatformFont.editorFont(size: 13)
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.textContainerInset = NSSize(width: 6, height: 8)
        view.string = text
        context.coordinator.view = view
        context.coordinator.issues = issues
        context.coordinator.highlight(delay: .zero)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let view = scroll.documentView as! NSTextView
        if view.string != text {
            let selection = view.selectedRanges
            view.string = text
            view.selectedRanges = selection.filter { $0.rangeValue.upperBound <= (text as NSString).length }
            context.coordinator.highlighter.invalidate()
        }
        context.coordinator.issues = issues
        context.coordinator.cursor = cursor
        context.coordinator.highlight()
        if let jump, jump != context.coordinator.lastJump {
            context.coordinator.lastJump = jump
            let length = (view.string as NSString).length
            let range = NSRange(location: min(jump.range.location, length), length: min(jump.range.length, max(0, length - jump.range.location)))
            view.window?.makeFirstResponder(view)
            view.setSelectedRange(range)
            view.scrollRangeToVisible(range)
            view.showFindIndicator(for: range)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var lastJump: EditorJump?
        var issues: [EditorIssue] = []
        var cursor: EditorCursor?
        weak var view: NSTextView?
        let highlighter = EditorHighlighter()
        init(text: Binding<String>) { self.text = text }

        func highlight(delay: Duration = .milliseconds(60)) {
            guard let view, let storage = view.textStorage else { return }
            highlighter.refresh(storage, issues: issues, font: PlatformFont.editorFont(size: 13), delay: delay)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            cursor?.range = view.selectedRange()
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            text.wrappedValue = view.string
            highlight()
        }
    }
}
#else
private struct PlatformTextView: UIViewRepresentable {
    @Binding var text: String
    var jump: EditorJump?
    var issues: [EditorIssue]
    var cursor: EditorCursor?

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.font = PlatformFont.editorFont(size: 14)
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.keyboardDismissMode = .interactive
        view.textContainerInset = UIEdgeInsets(top: 10, left: 6, bottom: 10, right: 6)
        view.text = text
        view.typingAttributes = [.font: PlatformFont.editorFont(size: 14), .foregroundColor: PlatformColor.editorText]
        context.coordinator.view = view
        context.coordinator.issues = issues
        context.coordinator.highlight(delay: .zero)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text {
            let selection = view.selectedRange
            view.text = text
            if selection.upperBound <= (text as NSString).length { view.selectedRange = selection }
            context.coordinator.highlighter.invalidate()
        }
        context.coordinator.issues = issues
        context.coordinator.cursor = cursor
        context.coordinator.highlight()
        if let jump, jump != context.coordinator.lastJump {
            context.coordinator.lastJump = jump
            let length = (view.text as NSString).length
            let range = NSRange(location: min(jump.range.location, length), length: min(jump.range.length, max(0, length - jump.range.location)))
            view.selectedRange = range
            view.scrollRangeToVisible(range)
            if jump.focus {
                view.becomeFirstResponder()
            } else {
                // No keyboard: mark the spot for a moment instead.
                let storage = view.textStorage
                storage.addAttribute(.backgroundColor, value: UIColor.systemBlue.withAlphaComponent(0.25), range: range)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                    if range.upperBound <= storage.length { storage.removeAttribute(.backgroundColor, range: range) }
                }
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>
        var lastJump: EditorJump?
        var issues: [EditorIssue] = []
        var cursor: EditorCursor?
        weak var view: UITextView?
        let highlighter = EditorHighlighter()
        init(text: Binding<String>) { self.text = text }

        func highlight(delay: Duration = .milliseconds(60)) {
            guard let view else { return }
            highlighter.refresh(view.textStorage, issues: issues, font: PlatformFont.editorFont(size: 14), delay: delay)
        }

        func textViewDidChangeSelection(_ view: UITextView) {
            cursor?.range = view.selectedRange
        }

        func textViewDidChange(_ view: UITextView) {
            text.wrappedValue = view.text
            highlight()
        }
    }
}
#endif
