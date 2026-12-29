import SwiftUI

/// Request to select a spot in the source (for example an error).
struct EditorJump: Equatable {
    let range: NSRange
    /// Give the editor the focus (on iPad this brings up the keyboard).
    var focus = true
    let token = UUID()
}

/// Where the cursor is in the editor, and scrolling the editor from outside.
/// A plain object, not observed: moving the cursor must not redraw the screen.
@MainActor
final class EditorController {
    var range = NSRange(location: 0, length: 0)

    #if os(macOS)
    typealias TextView = NSTextView
    #else
    typealias TextView = UITextView
    #endif
    fileprivate weak var view: TextView?

    private struct Target {
        var place: SourceMap.Place
        var height: Double
    }
    /// Where to scroll as soon as the editor is on screen.
    private var pending: Target?

    /// Scrolls so that `place` is at `height` of the visible part
    /// (0: at the top, 1: at the bottom).
    func scroll(to place: SourceMap.Place, height: Double) {
        let target = Target(place: place, height: height)
        pending = apply(target) ? nil : target
    }

    /// A new editor is about to appear: once it has a size, it goes where it should.
    fileprivate func attach(_ view: TextView, attempts: Int = 20) {
        // SwiftUI may make the new editor before it takes the old one away.
        if let old = self.view, old !== view { detach(old) }
        self.view = view
        guard pending != nil else { return }
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, let view, self.view === view, let target = self.pending else { return }
            if self.apply(target) {
                self.pending = nil
            } else if attempts > 0 {
                self.attach(view, attempts: attempts - 1)
            }
        }
    }

    /// The editor is going away (another view was picked): the next one starts from here.
    fileprivate func detach(_ view: TextView) {
        guard self.view === view else { return }
        self.view = nil
        guard let first = Self.firstVisible(in: view) else { return }
        pending = Target(place: .init(from: first, to: first, fraction: 0), height: 0)
    }

    private func apply(_ target: Target) -> Bool {
        guard let view, view.window != nil, let area = Self.visibleArea(of: view), area.height > 0 else { return false }
        // Far lines are only roughly placed until they are laid out: look again
        // once they are.
        for _ in 0..<2 {
            guard let a = Self.line(at: target.place.from, in: view),
                  let b = Self.line(at: target.place.to, in: view) else { return false }
            let top = a.minY + (b.minY - a.minY) * target.place.fraction
            Self.scroll(view, top: top + a.height * target.height - area.height * target.height)
        }
        return true
    }

    /// The line of text at UTF-16 offset `offset`, in the text view's coordinates.
    private static func line(at offset: Int, in view: TextView) -> CGRect? {
        guard let layout = view.textLayoutManager, let content = layout.textContentManager,
              let location = content.location(content.documentRange.location, offsetBy: min(offset, content.length)) else { return nil }
        layout.ensureLayout(for: NSTextRange(location: location))
        // Past the last character there is no line: take the one before.
        let fragment = layout.textLayoutFragment(for: location)
            ?? content.location(location, offsetBy: -1).flatMap { layout.textLayoutFragment(for: $0) }
        guard let fragment else { return nil }
        let within = content.offset(from: fragment.rangeInElement.location, to: location)
        let lines = fragment.textLineFragments
        guard let line = lines.first(where: { NSMaxRange($0.characterRange) > within }) ?? lines.last else { return nil }
        return line.typographicBounds.offsetBy(dx: 0, dy: fragment.layoutFragmentFrame.minY + textTop(of: view))
    }

    /// Offset of the first line showing.
    private static func firstVisible(in view: TextView) -> Int? {
        guard let layout = view.textLayoutManager, let content = layout.textContentManager, let area = visibleArea(of: view),
              let fragment = layout.textLayoutFragment(for: CGPoint(x: 0, y: max(0, area.minY - textTop(of: view) + 1))) else { return nil }
        let y = area.minY - textTop(of: view) - fragment.layoutFragmentFrame.minY
        let line = fragment.textLineFragments.first { $0.typographicBounds.maxY > y + 1 }
        return content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location) + (line?.characterRange.location ?? 0)
    }

    #if os(macOS)
    private static func textTop(of view: NSTextView) -> CGFloat { view.textContainerOrigin.y }

    /// The part of the text view that shows, without what the toolbar covers.
    private static func visibleArea(of view: NSTextView) -> CGRect? {
        guard let scroll = view.enclosingScrollView else { return nil }
        let bounds = scroll.contentView.bounds, insets = scroll.contentInsets
        return CGRect(x: 0, y: bounds.minY + insets.top, width: bounds.width, height: bounds.height - insets.top - insets.bottom)
    }

    private static func scroll(_ view: NSTextView, top: CGFloat) {
        guard let scroll = view.enclosingScrollView else { return }
        let clip = scroll.contentView, insets = scroll.contentInsets
        let last = view.frame.height + insets.bottom - clip.bounds.height
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: max(-insets.top, min(top - insets.top, last))))
        scroll.reflectScrolledClipView(clip)
        view.layoutSubtreeIfNeeded()
    }
    #else
    private static func textTop(of view: UITextView) -> CGFloat { view.textContainerInset.top }

    /// The part of the text view that shows, without what the toolbar covers.
    private static func visibleArea(of view: UITextView) -> CGRect? {
        view.bounds.inset(by: view.adjustedContentInset)
    }

    private static func scroll(_ view: UITextView, top: CGFloat) {
        let insets = view.adjustedContentInset
        let last = view.contentSize.height + insets.bottom - view.bounds.height
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: max(-insets.top, min(top - insets.top, last))), animated: false)
        view.layoutIfNeeded()
    }
    #endif
}

private extension NSTextContentManager {
    var length: Int { offset(from: documentRange.location, to: documentRange.endLocation) }
}

/// Typst source editor: monospaced font, syntax highlighting,
/// underlined errors, no autocorrection or "smart" quotes.
struct SourceEditor: View {
    @Binding var text: String
    var jump: EditorJump?
    var issues: [EditorIssue] = []
    var controller: EditorController?

    var body: some View {
        PlatformTextView(text: $text, jump: jump, issues: issues, controller: controller)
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
    var controller: EditorController?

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
        controller?.attach(view)
        return scroll
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        if let view = scroll.documentView as? NSTextView { coordinator.controller?.detach(view) }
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
        context.coordinator.controller = controller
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
        var controller: EditorController?
        weak var view: NSTextView?
        let highlighter = EditorHighlighter()
        init(text: Binding<String>) { self.text = text }

        func highlight(delay: Duration = .milliseconds(60)) {
            guard let view, let storage = view.textStorage else { return }
            highlighter.refresh(storage, issues: issues, font: PlatformFont.editorFont(size: 13), delay: delay)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            controller?.range = view.selectedRange()
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            text.wrappedValue = view.string
            highlight()
        }
    }
}
#else
/// A PDF view takes the focus whenever its document is replaced, which happens
/// after every edit: the keyboard would close at each key.
final class EditorTextView: UITextView {
    private static var keepsFocus = false

    /// Runs `change` without letting it take the focus from the editor.
    static func keepingFocus(_ change: () -> Void) {
        keepsFocus = true
        defer { keepsFocus = false }
        change()
    }

    override var canResignFirstResponder: Bool { !Self.keepsFocus && super.canResignFirstResponder }
}

private struct PlatformTextView: UIViewRepresentable {
    @Binding var text: String
    var jump: EditorJump?
    var issues: [EditorIssue]
    var controller: EditorController?

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UITextView {
        let view = EditorTextView()
        view.delegate = context.coordinator
        view.font = PlatformFont.editorFont(size: 14)
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.keyboardDismissMode = .interactive
        // Tapping the top bar must not lose the place.
        view.scrollsToTop = false
        view.textContainerInset = UIEdgeInsets(top: 10, left: 6, bottom: 10, right: 6)
        view.text = text
        view.typingAttributes = [.font: PlatformFont.editorFont(size: 14), .foregroundColor: PlatformColor.editorText]
        context.coordinator.view = view
        context.coordinator.issues = issues
        context.coordinator.highlight(delay: .zero)
        controller?.attach(view)
        return view
    }

    static func dismantleUIView(_ view: UITextView, coordinator: Coordinator) {
        coordinator.controller?.detach(view)
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text {
            let selection = view.selectedRange
            view.text = text
            if selection.upperBound <= (text as NSString).length { view.selectedRange = selection }
            context.coordinator.highlighter.invalidate()
        }
        context.coordinator.issues = issues
        context.coordinator.controller = controller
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
        var controller: EditorController?
        weak var view: UITextView?
        let highlighter = EditorHighlighter()
        init(text: Binding<String>) { self.text = text }

        func highlight(delay: Duration = .milliseconds(60)) {
            guard let view else { return }
            highlighter.refresh(view.textStorage, issues: issues, font: PlatformFont.editorFont(size: 14), delay: delay)
        }

        func textViewDidChangeSelection(_ view: UITextView) {
            controller?.range = view.selectedRange
        }

        func textViewDidChange(_ view: UITextView) {
            text.wrappedValue = view.text
            highlight()
        }
    }
}
#endif
