import PDFKit
import PencilKit
import SwiftUI

/// Connects the PDF view to the rest of the UI: current selection,
/// clearing the selection, jumping to an annotation.
@MainActor
final class PDFController: ObservableObject {
    @Published private(set) var selection: PDFSelection?
    /// Annotation whose quick menu is showing, and where (in the PDF view's coordinates).
    @Published var menu: AnnotationMenuAnchor? {
        didSet { menuScrollOffset = view.flatMap(PDFStudyView.Coordinator.scrollOffset(of:)) }
    }
    /// Scroll position when the menu appeared: scrolling away from it hides the menu.
    fileprivate var menuScrollOffset: CGPoint?
    fileprivate weak var view: PDFView?

    var hasSelection: Bool {
        guard let s = selection, let text = s.string else { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    fileprivate func selectionChanged() {
        selection = view?.currentSelection
    }

    func select(_ selection: PDFSelection) {
        view?.setCurrentSelection(selection, animate: false)
        view?.go(to: selection)
        self.selection = selection
    }

    var document: PDFDocument? { view?.document }

    // MARK: Place in the document

    /// What was at the top of the view, as page (from 0) plus how far down it
    /// (0 to 1): a new view (another layout was picked) starts from there.
    fileprivate(set) var topPosition: Double?

    /// The spot being read, and at which height of the view it is (0: at the
    /// top, 1: at the bottom). It is at the top at the start of the document and
    /// moves down to the bottom at its end, so that every line gets there.
    func readingSpot() -> (position: Double, height: Double)? {
        guard let view, let area = PDFStudyView.Coordinator.visibleArea(of: view),
              let position = PDFStudyView.Coordinator.position(at: area.minY + area.height * area.progress, in: view) else { return nil }
        return (position, area.progress)
    }

    /// Small layout adjustments move the scroll position a little: only a real
    /// scroll or zoom hides the menu.
    fileprivate func hideMenuIfScrolled(to offset: CGPoint) {
        guard let start = menuScrollOffset else { return }
        if abs(offset.x - start.x) > 6 || abs(offset.y - start.y) > 6 { menu = nil }
    }

    /// Shows the quick menu above annotation `id` on `page`.
    func showMenu(for id: String, on page: PDFPage) {
        guard let view else { return }
        let parts = page.annotations.filter { $0.userName == overlayPrefix + id }
        let marks = parts.filter { $0.type == "Highlight" }
        let bounds = (marks.isEmpty ? parts : marks).reduce(CGRect.null) { $0.union($1.bounds) }
        guard !bounds.isNull else { menu = nil; return }
        var rect = view.convert(bounds, from: page)
        #if os(macOS)
        // SwiftUI measures from the top; AppKit views usually from the bottom.
        if !view.isFlipped { rect.origin.y = view.bounds.height - rect.maxY }
        #endif
        menu = AnnotationMenuAnchor(id: id, rect: rect)
    }

    func clearSelection() {
        view?.clearSelection()
        selection = nil
    }

    // MARK: Search

    @Published private(set) var searchResults: [PDFSelection] = []
    @Published private(set) var searchIndex = 0
    private var searchQuery = ""
    private var flashed: PDFSelection?

    /// Finds `text` in the whole document and highlights every match.
    func search(_ text: String, scroll: Bool = true) {
        searchQuery = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let document = view?.document, !searchQuery.isEmpty else {
            searchResults = []
            showSearchResults(scroll: false)
            return
        }
        searchResults = document.findString(searchQuery, withOptions: [.caseInsensitive, .diacriticInsensitive])
        if searchIndex >= searchResults.count || scroll { searchIndex = 0 }
        showSearchResults(scroll: scroll)
    }

    func showNextResult(_ step: Int = 1) {
        guard !searchResults.isEmpty else { return }
        searchIndex = (searchIndex + step + searchResults.count) % searchResults.count
        showSearchResults(scroll: true)
    }

    func endSearch() {
        searchQuery = ""
        searchResults = []
        showSearchResults(scroll: false)
    }

    private func showSearchResults(scroll: Bool) {
        guard let view else { return }
        var marks: [PDFSelection] = []
        for (i, result) in searchResults.enumerated() {
            guard let copy = result.copy() as? PDFSelection else { continue }
            copy.color = i == searchIndex ? PlatformColor.systemOrange.withAlphaComponent(0.6)
                                          : PlatformColor.systemYellow.withAlphaComponent(0.35)
            marks.append(copy)
        }
        if let flashed { marks.append(flashed) }
        if let sweep { marks.append(sweep) }
        view.highlightedSelections = marks.isEmpty ? nil : marks
        if scroll, searchResults.indices.contains(searchIndex) {
            view.go(to: searchResults[searchIndex])
        }
    }

    #if DEBUG
    /// Screenshots: zooms in `factor` times on the first occurrence of `text`.
    func demoZoom(_ factor: CGFloat, at text: String) {
        guard let view, let found = view.document?.findString(text, withOptions: []).first, let page = found.pages.first else { return }
        view.autoScales = false
        view.scaleFactor = view.scaleFactorForSizeToFit * factor
        let b = found.bounds(for: page)
        view.go(to: CGRect(x: b.minX - 40, y: b.midY - 60, width: 80, height: 120), on: page)
    }
    #endif

    /// Text the Pencil is sweeping over with the highlighter, shown in its color.
    private var sweep: PDFSelection?

    fileprivate func showSweep(_ selection: PDFSelection?, color: HighlightColor) {
        selection?.color = color.platformColor.withAlphaComponent(0.5)
        sweep = selection
        showSearchResults(scroll: false)
    }

    /// The PDF was recompiled: the old matches belong to the old document.
    fileprivate func documentReplaced() {
        flashed = nil
        sweep = nil
        if !searchQuery.isEmpty { search(searchQuery, scroll: false) }
    }

    // MARK: Jumps

    /// Briefly highlights the line at `point` (top-down page coordinates) and scrolls to it.
    func flash(page index: Int, point: CGPoint) {
        guard let view, let page = view.document?.page(at: index) else { return }
        let box = page.bounds(for: .mediaBox)
        let pdfPoint = CGPoint(x: point.x + box.minX, y: box.maxY - point.y)
        guard let line = page.selectionForLine(at: pdfPoint), !(line.string ?? "").isEmpty else {
            view.go(to: PDFDestination(page: page, at: pdfPoint))
            return
        }
        line.color = PlatformColor.systemBlue.withAlphaComponent(0.3)
        flashed = line
        view.go(to: line)
        showSearchResults(scroll: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self, weak line] in
            guard let self, self.flashed === line else { return }
            self.flashed = nil
            self.showSearchResults(scroll: false)
        }
    }

    /// Page and top-down point of the start of `selection`, for jumping to the source.
    func startPoint(of selection: PDFSelection) -> (page: Int, point: CGPoint)? {
        guard let document = view?.document, let page = selection.pages.first,
              let first = selection.selectionsByLine().first?.bounds(for: page) ?? Optional(selection.bounds(for: page)),
              !first.isEmpty
        else { return nil }
        let box = page.bounds(for: .mediaBox)
        let point = CGPoint(x: first.minX + min(2, first.width / 2) - box.minX, y: box.maxY - first.midY)
        return (document.index(for: page), point)
    }

    /// Start of annotation `id`, as resolved on `page`.
    func startPoint(page index: Int, range: NSRange?) -> (page: Int, point: CGPoint)? {
        guard let range, let selection = view?.document?.page(at: index)?.selection(for: range) else { return nil }
        return startPoint(of: selection)
    }

    func reveal(page index: Int, range: NSRange?) {
        guard let view, let page = view.document?.page(at: index) else { return }
        if let range, let selection = page.selection(for: range) {
            view.go(to: selection)
        } else {
            view.go(to: page)
        }
    }
}

struct AnnotationMenuAnchor: Equatable {
    let id: String
    let rect: CGRect
}

private let overlayPrefix = "postilla:"

#if os(macOS)
typealias PlatformViewRepresentable = NSViewRepresentable
#else
typealias PlatformViewRepresentable = UIViewRepresentable
#endif

struct PDFStudyView: PlatformViewRepresentable {
    let document: PDFDocument?
    let annotations: [StudyAnnotation]
    let resolutions: [String: AnchorResolution]
    let selectedID: String?
    let ink: [InkAnnotation]
    let inkPlacements: [String: InkPlacement]
    /// Handwriting mode.
    let drawingEnabled: Bool
    /// Highlighter mode and its color: selections are highlighted as soon as
    /// they are made, and on iPad the Pencil highlights by sweeping over text.
    var highlighter: HighlightColor?
    let controller: PDFController
    let onTapAnnotation: (String?) -> Void
    /// New handwriting of a page, and whether it is a new step to undo.
    let onInkChanged: (Int, PKDrawing, Bool) -> Void
    /// The Apple Pencil eraser touched an annotation.
    var onErase: (String) -> Void = { _ in }
    /// Text to highlight, from the highlighter mode.
    var onHighlight: (PDFSelection) -> Void = { _ in }
    /// Pen, marker or eraser for writing with the mouse (Mac).
    var inkTool = InkTool()
    /// The document was scrolled by hand.
    var onScroll: () -> Void = {}
    /// A new view reached the place it starts from.
    var onReady: () -> Void = {}
    /// ⌘-click on the PDF: page and top-down point, to show in the source.
    var onJumpToSource: (Int, CGPoint) -> Void = { _, _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    #if os(macOS)
    func makeNSView(context: Context) -> PDFView { makeView(context) }
    func updateNSView(_ view: PDFView, context: Context) { update(view, context) }
    #else
    func makeUIView(context: Context) -> PDFView { makeView(context) }
    func updateUIView(_ view: PDFView, context: Context) { update(view, context) }
    #endif

    private func makeView(_ context: Context) -> PDFView {
        #if os(iOS)
        let view = SteadyPDFView()
        #else
        let view = PDFView()
        #endif
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        #if os(iOS)
        // The "desk" the pages lie on, like Books and Files.
        view.backgroundColor = .secondarySystemBackground
        view.pageBreakMargins = UIEdgeInsets(top: 14, left: 0, bottom: 14, right: 0)
        view.pageShadowsEnabled = true
        // Must be set before assigning the document.
        view.pageOverlayViewProvider = context.coordinator.inkOverlay
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        // Highlighter: the Pencil sweeps over text, a finger selects as usual.
        let sweep = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.swept(_:)))
        sweep.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        sweep.maximumNumberOfTouches = 1
        sweep.delegate = context.coordinator
        sweep.isEnabled = false
        view.addGestureRecognizer(sweep)
        context.coordinator.sweepGesture = sweep
        let lifted = TouchEndObserver { [weak coordinator = context.coordinator] in coordinator?.selectionMayBeDone() }
        lifted.delegate = context.coordinator
        view.addGestureRecognizer(lifted)
        #else
        view.backgroundColor = .underPageBackgroundColor
        view.pageBreakMargins = NSEdgeInsets(top: 14, left: 0, bottom: 14, right: 0)
        view.pageShadowsEnabled = true
        let ink = context.coordinator.macInk
        ink.frame = view.bounds
        ink.autoresizingMask = [.width, .height]
        ink.pdfView = view
        view.addSubview(ink)
        let click = NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        click.delaysPrimaryMouseButtonEvents = false
        view.addGestureRecognizer(click)
        context.coordinator.watchMouseUp()
        #endif
        controller.view = view
        context.coordinator.view = view
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.selectionChanged),
            name: .PDFViewSelectionChanged, object: view
        )
        return view
    }

    private func update(_ view: PDFView, _ context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        controller.view = view
        if view.document !== document {
            coordinator.replaceDocument(in: view, with: document)
        }
        coordinator.drawOverlays(in: view)
        #if DEBUG
        if highlighter != nil, !coordinator.didDemoSweep, view.document != nil,
           let text = UserDefaults.standard.string(forKey: "demoSweep") {
            coordinator.didDemoSweep = true
            let hold = UserDefaults.standard.double(forKey: "demoSweepHold")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak coordinator] in
                coordinator?.demoSweep(over: text, hold: hold > 0 ? hold : 0.5)
            }
        }
        #endif
        #if os(macOS)
        coordinator.observeScrolling(in: view)
        coordinator.macInk.isEnabled = drawingEnabled
        coordinator.macInk.tool = inkTool
        coordinator.macInk.onStroke = { [weak coordinator] page, stroke in coordinator?.add(stroke, onPage: page) }
        coordinator.macInk.onErase = { [weak coordinator] page, point in coordinator?.eraseInk(onPage: page, at: point) }
        #if DEBUG
        if drawingEnabled, !coordinator.didDemoScribble, view.document != nil,
           let circle = UserDefaults.standard.string(forKey: "demoMouseInk") {
            coordinator.didDemoScribble = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak coordinator] in
                coordinator?.macInk.demoScribble(circle: circle, mark: UserDefaults.standard.string(forKey: "demoMouseMark") ?? circle)
            }
        }
        #endif
        #endif
        #if os(iOS)
        coordinator.inkOverlay.onChange = onInkChanged
        coordinator.inkOverlay.onErase = { [weak coordinator] page, point in
            coordinator?.erase(onPage: page, at: point)
        }
        coordinator.observeScrolling(in: view)
        coordinator.inkOverlay.update(view: view, ink: ink, placements: inkPlacements)
        coordinator.inkOverlay.setDrawing(drawingEnabled, in: view)
        coordinator.setHighlighter(highlighter != nil, in: view)
        #endif
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: PDFStudyView
        weak var view: PDFView?
        private var drawnSignature: Int?
        #if os(iOS)
        let inkOverlay = InkOverlayController()
        #else
        let macInk = MacInkInputView()
        #if DEBUG
        var didDemoScribble = false
        #endif

        /// A stroke drawn with the mouse joins the page's handwriting.
        func add(_ stroke: PKStroke, onPage page: Int) {
            var drawing = InkLayout.pageDrawing(page: page, ink: parent.ink, placements: parent.inkPlacements)
            drawing.strokes.append(stroke)
            parent.onInkChanged(page, drawing, true)
        }

        /// The eraser removes the strokes it touches, and highlights too.
        func eraseInk(onPage page: Int, at point: CGPoint) {
            var drawing = InkLayout.pageDrawing(page: page, ink: parent.ink, placements: parent.inkPlacements)
            let hit = InkLayout.strokes(of: drawing, hitAt: point)
            if !hit.isEmpty {
                drawing.strokes = drawing.strokes.enumerated().filter { !hit.contains($0.offset) }.map(\.element)
                parent.onInkChanged(page, drawing, true)
            }
            erase(onPage: page, at: point)
        }
        #endif

        init(_ parent: PDFStudyView) { self.parent = parent }

        // MARK: Highlighter mode

        /// A selection was just made (finger or mouse lifted): with the
        /// highlighter on, it becomes a highlight.
        func selectionMayBeDone() {
            guard parent.highlighter != nil else { return }
            // Let the PDF view finish updating the selection first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self, self.parent.highlighter != nil, let selection = self.view?.currentSelection,
                      !(selection.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                self.parent.onHighlight(selection)
            }
        }

        /// A point on a page, in the page's own coordinates.
        typealias PagePoint = (page: PDFPage, point: CGPoint)

        /// Text from `start` to `end`, extended to whole words, so a quick
        /// sweep doesn't cut words in half.
        static func wordSelection(in document: PDFDocument, from start: PagePoint, to end: PagePoint) -> PDFSelection? {
            var a = start, b = end
            if document.index(for: b.page) < document.index(for: a.page) { swap(&a, &b) }
            guard let raw = a.page == b.page ? a.page.selection(from: a.point, to: b.point)
                                             : document.selection(from: a.page, at: a.point, to: b.page, at: b.point),
                  let first = raw.pages.first, let last = raw.pages.last else { return nil }
            let ranges = { (page: PDFPage) in
                (0..<raw.numberOfTextRanges(on: page)).map { raw.range(at: $0, on: page) }
                    .filter { $0.location != NSNotFound && $0.length > 0 }
            }
            guard let lo0 = ranges(first).map(\.location).min(),
                  let hi0 = ranges(last).map({ $0.location + $0.length - 1 }).max() else { return nil }
            func isWord(_ page: PDFPage, _ i: Int) -> Bool {
                guard let text = page.string as NSString?, i >= 0, i < text.length,
                      let scalar = UnicodeScalar(text.character(at: i)) else { return false }
                return CharacterSet.alphanumerics.contains(scalar)
            }
            var lo = lo0, hi = hi0
            while lo > 0, isWord(first, lo - 1) { lo -= 1 }
            while isWord(last, hi + 1) { hi += 1 }
            if first == last { return first.selection(for: NSRange(location: lo, length: hi - lo + 1)) }
            return document.selection(from: first, atCharacterIndex: lo, to: last, atCharacterIndex: hi)
        }

        /// The point under `point` (in the PDF view), if there is text there.
        func character(at point: CGPoint) -> PagePoint? {
            guard let view, let page = view.page(for: point, nearest: true) else { return nil }
            let p = view.convert(point, to: page)
            // Between two lines there is no character: look a little up and down.
            for dy in [0, -3, 3, -6, 6] as [CGFloat] {
                let q = CGPoint(x: p.x, y: p.y + dy)
                let i = page.characterIndex(at: q)
                if i >= 0, i != NSNotFound { return (page, q) }
            }
            return nil
        }

        #if DEBUG
        var didDemoSweep = false

        /// Screenshots: with the highlighter on, sweeps over `text` from a bit
        /// inside its first word to a bit inside its last one (Pencil on iPad,
        /// a mouse selection on Mac). The highlight is made after `hold` seconds.
        func demoSweep(over text: String, hold: Double) {
            guard let view, let found = view.document?.findString(text, withOptions: []).first,
                  let page = found.pages.first else { return }
            let lines = found.selectionsByLine().map { $0.bounds(for: page) }
            guard let first = lines.first, let last = lines.last else { return }
            let a = view.convert(CGPoint(x: first.minX + 6, y: first.midY), from: page)
            let b = view.convert(CGPoint(x: last.maxX - 6, y: last.midY), from: page)
            #if os(iOS)
            sweep(began: a)
            for i in 1...12 { sweep(movedTo: CGPoint(x: a.x + (b.x - a.x) * Double(i) / 12, y: a.y + (b.y - a.y) * Double(i) / 12)) }
            DispatchQueue.main.asyncAfter(deadline: .now() + hold) { self.sweepEnded() }
            #else
            guard let document = view.document, let start = character(at: a), let end = character(at: b),
                  let selection = Self.wordSelection(in: document, from: start, to: end) else { return }
            view.setCurrentSelection(selection, animate: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + hold) {
                guard let window = view.window, let up = NSEvent.mouseEvent(
                    with: .leftMouseUp, location: view.convert(b, to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0) else { return }
                NSApp.postEvent(up, atStart: false)
            }
            #endif
        }
        #endif

        private var sweepStart: PagePoint?
        private var sweepEnd: PagePoint?

        func sweep(began point: CGPoint) {
            sweepStart = character(at: point)
            sweepEnd = sweepStart
            updateSweep()
        }

        func sweep(movedTo point: CGPoint) {
            if sweepStart == nil { sweepStart = character(at: point) }
            if let here = character(at: point) { sweepEnd = here }
            updateSweep()
        }

        func sweepEnded(cancelled: Bool = false) {
            defer {
                sweepStart = nil
                sweepEnd = nil
                if let color = parent.highlighter { parent.controller.showSweep(nil, color: color) }
            }
            guard !cancelled, let selection = currentSweep(),
                  !(selection.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            parent.onHighlight(selection)
        }

        private func currentSweep() -> PDFSelection? {
            guard let document = view?.document, let a = sweepStart, let b = sweepEnd else { return nil }
            return Self.wordSelection(in: document, from: a, to: b)
        }

        private func updateSweep() {
            guard let color = parent.highlighter else { return }
            parent.controller.showSweep(currentSweep(), color: color)
        }

        /// Replaces the PDF while keeping the page and the spot being read.
        func replaceDocument(in view: PDFView, with document: PDFDocument?) {
            let hadDocument = view.document != nil
            let scale = view.scaleFactor
            let offset = Self.scrollOffset(of: view)
            #if os(iOS)
            EditorTextView.keepingFocus { view.document = document }
            #else
            view.document = document
            #endif
            drawnSignature = nil
            parent.controller.menu = nil
            parent.controller.documentReplaced()
            if !hadDocument, document != nil { return startFromTopPosition(view) }
            guard hadDocument, document != nil, let offset else { return }
            // The pages have the same size: restoring scale and scroll
            // position leaves the reader exactly where they were.
            view.autoScales = false
            view.scaleFactor = scale
            Self.setScrollOffset(offset, of: view)
            DispatchQueue.main.async { Self.setScrollOffset(offset, of: view) }
        }

        /// A new view starts where the last one was. It gets its size only when
        /// it is on screen.
        private func startFromTopPosition(_ view: PDFView, attempts: Int = 20) {
            isPlacing = true
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view else { return }
                guard view.window != nil, view.bounds.width > 0 else {
                    if attempts > 0 { self.startFromTopPosition(view, attempts: attempts - 1) } else { self.isPlacing = false }
                    return
                }
                if let top = self.parent.controller.topPosition { Self.scroll(view, toTop: top) }
                self.isPlacing = false
                self.parent.onReady()
            }
        }

        /// The view isn't yet where it should be: its position doesn't count.
        private var isPlacing = false

        /// The view was scrolled, by hand or not.
        private func scrolled(byHand: Bool) {
            guard !isPlacing, let view, view.window != nil, parent.controller.view === view else { return }
            if let area = Self.visibleArea(of: view), let top = Self.position(at: area.minY, in: view) {
                parent.controller.topPosition = top
            }
            if byHand { parent.onScroll() }
        }

        /// Page (from 0) plus how far down it (0 to 1) at height `y` of the
        /// view, measured from the top.
        static func position(at y: CGFloat, in view: PDFView) -> Double? {
            var point = CGPoint(x: view.bounds.midX, y: y)
            #if os(macOS)
            if !view.isFlipped { point.y = view.bounds.height - y }
            #endif
            guard let document = view.document, let page = view.page(for: point, nearest: true) else { return nil }
            let box = page.bounds(for: view.displayBox)
            guard box.height > 0 else { return nil }
            let down = (box.maxY - view.convert(point, to: page).y) / box.height
            return Double(document.index(for: page)) + min(max(down, 0), 1)
        }

        private static func scroll(_ view: PDFView, toTop position: Double) {
            guard let document = view.document, document.pageCount > 0 else { return }
            let index = min(max(Int(position), 0), document.pageCount - 1)
            guard let page = document.page(at: index) else { return }
            let box = page.bounds(for: view.displayBox)
            let point = CGPoint(x: box.minX, y: box.maxY - (position - Double(index)) * box.height)
            #if os(iOS)
            view.layoutIfNeeded()
            guard let area = visibleArea(of: view), let offset = scrollOffset(of: view) else { return }
            setScrollOffset(CGPoint(x: offset.x, y: offset.y + view.convert(point, from: page).y - area.minY), of: view)
            #else
            view.layoutSubtreeIfNeeded()
            view.go(to: PDFDestination(page: page, at: point))
            #endif
        }

        #if os(iOS)
        /// The part of the view that shows (without what the toolbar covers),
        /// from the top of the view, and how much of the document is scrolled by.
        static func visibleArea(of view: PDFView) -> (minY: CGFloat, height: CGFloat, progress: Double)? {
            guard let scroll = scrollView(in: view) else { return nil }
            let insets = scroll.adjustedContentInset
            let height = scroll.bounds.height - insets.top - insets.bottom
            let hidden = scroll.contentSize.height - height
            let progress = hidden > 0 ? (scroll.contentOffset.y + insets.top) / hidden : 0
            return (insets.top, height, min(max(progress, 0), 1))
        }

        private static func scrollView(in view: UIView) -> UIScrollView? {
            for sub in view.subviews {
                if let scroll = sub as? UIScrollView { return scroll }
                if let found = scrollView(in: sub) { return found }
            }
            return nil
        }

        static func scrollOffset(of view: PDFView) -> CGPoint? {
            scrollView(in: view)?.contentOffset
        }

        static func setScrollOffset(_ offset: CGPoint, of view: PDFView) {
            guard let scroll = scrollView(in: view) else { return }
            let maxY = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            scroll.setContentOffset(CGPoint(x: offset.x, y: min(offset.y, maxY)), animated: false)
        }
        #else
        /// The part of the view that shows (without what the toolbar covers),
        /// from the top of the view, and how much of the document is scrolled by.
        static func visibleArea(of view: PDFView) -> (minY: CGFloat, height: CGFloat, progress: Double)? {
            guard let content = view.documentView, let scroll = content.enclosingScrollView else { return nil }
            let insets = scroll.contentInsets, visible = scroll.contentView.bounds
            let height = visible.height - insets.top - insets.bottom
            let hidden = content.frame.height - height
            let above = (content.isFlipped ? visible.minY - content.frame.minY : content.frame.maxY - visible.maxY) + insets.top
            return (insets.top, height, hidden > 0 ? min(max(above / hidden, 0), 1) : 0)
        }

        static func scrollOffset(of view: PDFView) -> CGPoint? {
            view.documentView?.enclosingScrollView?.contentView.bounds.origin
        }

        static func setScrollOffset(_ offset: CGPoint, of view: PDFView) {
            guard let scroll = view.documentView?.enclosingScrollView else { return }
            scroll.contentView.scroll(to: offset)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        #endif

        func drawOverlays(in view: PDFView) {
            guard let document = view.document else { return }
            var hasher = Hasher()
            hasher.combine(ObjectIdentifier(document))
            hasher.combine(parent.annotations)
            hasher.combine(parent.resolutions)
            hasher.combine(parent.selectedID)
            #if os(macOS)
            hasher.combine(parent.ink)
            hasher.combine(parent.inkPlacements)
            #endif
            let signature = hasher.finalize()
            guard signature != drawnSignature else { return }
            drawnSignature = signature

            for i in 0..<document.pageCount {
                guard let page = document.page(at: i) else { continue }
                for a in page.annotations where a.userName?.hasPrefix(overlayPrefix) == true {
                    page.removeAnnotation(a)
                }
            }
            for annotation in parent.annotations {
                guard let r = parent.resolutions[annotation.id], r.status != .notFound,
                      let range = r.pageRange, let page = document.page(at: r.page),
                      let selection = page.selection(for: range)
                else { continue }
                let selected = annotation.id == parent.selectedID
                let lines = selection.selectionsByLine().map { $0.bounds(for: page) }.filter { $0.width > 0.5 }
                for rect in lines {
                    page.addAnnotation(Self.mark(rect, annotation: annotation, selected: selected))
                }
                if annotation.kind == .note, let first = lines.first {
                    page.addAnnotation(Self.noteIcon(near: first, on: page, annotation: annotation))
                }
            }
            #if os(macOS)
            // On Mac handwriting is shown as images (no canvas).
            for i in 0..<document.pageCount {
                guard let page = document.page(at: i) else { continue }
                let drawing = InkLayout.pageDrawing(page: i, ink: parent.ink, placements: parent.inkPlacements)
                if let image = InkImageAnnotation.make(for: drawing, on: page) {
                    image.userName = overlayPrefix + "ink"
                    page.addAnnotation(image)
                }
            }
            #endif
        }

        private static func quad(for bounds: CGRect) -> [NSValue] {
            let w = bounds.width, h = bounds.height
            #if os(macOS)
            return [NSValue(point: CGPoint(x: 0, y: h)), NSValue(point: CGPoint(x: w, y: h)),
                    NSValue(point: CGPoint(x: 0, y: 0)), NSValue(point: CGPoint(x: w, y: 0))]
            #else
            return [NSValue(cgPoint: CGPoint(x: 0, y: h)), NSValue(cgPoint: CGPoint(x: w, y: h)),
                    NSValue(cgPoint: CGPoint(x: 0, y: 0)), NSValue(cgPoint: CGPoint(x: w, y: 0))]
            #endif
        }

        private static func mark(_ rect: CGRect, annotation: StudyAnnotation, selected: Bool) -> PDFAnnotation {
            let bounds = rect.insetBy(dx: -1, dy: -1)
            let mark = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
            mark.quadrilateralPoints = quad(for: bounds)
            mark.color = annotation.color.platformColor.withAlphaComponent(selected ? 0.85 : 0.5)
            mark.userName = overlayPrefix + annotation.id
            mark.isReadOnly = true
            return mark
        }

        private static func noteIcon(near line: CGRect, on page: PDFPage, annotation: StudyAnnotation) -> PDFAnnotation {
            let size: CGFloat = 14
            let box = page.bounds(for: .mediaBox)
            // In the left margin, level with the first annotated line.
            let x = max(box.minX + 4, min(line.minX - size - 6, box.minX + 30))
            let icon = PDFAnnotation(
                bounds: CGRect(x: x, y: line.midY - size / 2, width: size, height: size),
                forType: .text, withProperties: nil
            )
            icon.iconType = .comment
            icon.color = annotation.color.platformColor
            icon.contents = annotation.body
            icon.userName = overlayPrefix + annotation.id
            icon.isReadOnly = true
            return icon
        }

        @objc func selectionChanged() {
            Task { @MainActor in self.parent.controller.selectionChanged() }
        }

        #if os(iOS)
        weak var sweepGesture: UIPanGestureRecognizer?
        private var highlighterOn = false

        /// With the highlighter on, the Pencil highlights instead of scrolling
        /// (fingers still scroll).
        func setHighlighter(_ on: Bool, in view: PDFView) {
            guard on != highlighterOn else { return }
            highlighterOn = on
            sweepGesture?.isEnabled = on
            var types: [UITouch.TouchType] = [.direct, .indirect, .indirectPointer]
            if !on { types.append(.pencil) }
            Self.scrollView(in: view)?.panGestureRecognizer.allowedTouchTypes = types.map { NSNumber(value: $0.rawValue) }
        }

        @objc func swept(_ gesture: UIPanGestureRecognizer) {
            let point = gesture.location(in: view)
            switch gesture.state {
            case .began:
                // Where the Pencil touched down, not where the gesture was recognized.
                sweep(began: CGPoint(x: point.x - gesture.translation(in: view).x, y: point.y - gesture.translation(in: view).y))
                sweep(movedTo: point)
            case .changed: sweep(movedTo: point)
            case .ended: sweepEnded()
            default: sweepEnded(cancelled: true)
            }
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            if gesture.modifierFlags.contains(.command) { return jumpToSource(at: gesture.location(in: gesture.view)) }
            hit(at: gesture.location(in: gesture.view))
        }
        #else
        private var mouseUpMonitor: Any?

        /// With the highlighter on, a selection made with the mouse is
        /// highlighted when the button is released.
        func watchMouseUp() {
            guard mouseUpMonitor == nil else { return }
            mouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let view = self.view, event.window === view.window, !self.macInk.isEnabled,
                          view.bounds.contains(view.convert(event.locationInWindow, from: nil)) else { return }
                    self.selectionMayBeDone()
                }
                return event
            }
        }

        deinit {
            if let mouseUpMonitor { NSEvent.removeMonitor(mouseUpMonitor) }
        }

        @objc func tapped(_ gesture: NSClickGestureRecognizer) {
            if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                return jumpToSource(at: gesture.location(in: gesture.view))
            }
            hit(at: gesture.location(in: gesture.view))
        }
        #endif

        /// ⌘-click (⌘-tap with a keyboard on iPad) shows that spot in the source.
        private func jumpToSource(at point: CGPoint) {
            guard let view, let page = view.page(for: point, nearest: false), let document = view.document else { return }
            let p = view.convert(point, to: page)
            let box = page.bounds(for: .mediaBox)
            parent.onJumpToSource(document.index(for: page), CGPoint(x: p.x - box.minX, y: box.maxY - p.y))
        }

        private func hit(at point: CGPoint) {
            guard let view, let page = view.page(for: point, nearest: false) else {
                parent.controller.menu = nil
                return
            }
            let id = annotationID(on: page, at: view.convert(point, to: page))
            if let id {
                parent.controller.showMenu(for: id, on: page)
            } else {
                parent.controller.menu = nil
            }
            parent.onTapAnnotation(id)
        }

        /// Annotation drawn at `point` (page coordinates), if any.
        private func annotationID(on page: PDFPage, at point: CGPoint, tolerance: CGFloat = 3) -> String? {
            page.annotations
                .first { $0.userName?.hasPrefix(overlayPrefix) == true && $0.userName != overlayPrefix + "ink"
                    && $0.bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point) }
                .flatMap { $0.userName.map { String($0.dropFirst(overlayPrefix.count)) } }
        }

        /// The eraser touched `point` (top-down page coordinates) on page `index`.
        func erase(onPage index: Int, at point: CGPoint) {
            guard let page = view?.document?.page(at: index) else { return }
            let box = page.bounds(for: .mediaBox)
            let pdfPoint = CGPoint(x: point.x + box.minX, y: box.maxY - point.y)
            guard let id = annotationID(on: page, at: pdfPoint, tolerance: 4) else { return }
            if parent.controller.menu?.id == id { parent.controller.menu = nil }
            parent.onErase(id)
        }

        // MARK: Scrolling (hides the quick menu, moves the source along)

        #if os(iOS)
        private var scrollObservation: NSKeyValueObservation?
        private weak var observedScroll: UIScrollView?

        func observeScrolling(in view: PDFView) {
            guard let scroll = Self.scrollView(in: view), scroll !== observedScroll else { return }
            observedScroll = scroll
            scrollObservation = scroll.observe(\.contentOffset, options: [.new]) { [weak self] scroll, change in
                let byHand = MainActor.assumeIsolated { scroll.isTracking || scroll.isDragging || scroll.isDecelerating }
                Task { @MainActor in
                    self?.scrolled(byHand: byHand)
                    guard let controller = self?.parent.controller, controller.menu != nil,
                          let offset = change.newValue else { return }
                    controller.hideMenuIfScrolled(to: offset)
                }
            }
        }
        #else
        private var scrollObserver: NSObjectProtocol?
        private var liveScrollObserver: NSObjectProtocol?

        func observeScrolling(in view: PDFView) {
            guard scrollObserver == nil, let clip = view.documentView?.enclosingScrollView?.contentView else { return }
            clip.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
            ) { [weak self, weak clip] _ in
                MainActor.assumeIsolated {
                    self?.scrolled(byHand: false)
                    guard let controller = self?.parent.controller, controller.menu != nil,
                          let offset = clip?.bounds.origin else { return }
                    controller.hideMenuIfScrolled(to: offset)
                }
            }
            liveScrollObserver = NotificationCenter.default.addObserver(
                forName: NSScrollView.didLiveScrollNotification, object: clip.enclosingScrollView, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.scrolled(byHand: true) }
            }
        }
        #endif
    }
}

#if os(iOS)
/// Tapping the status bar scrolls to the top: easy to do by mistake when
/// reaching for the toolbar, and the place in the document is lost.
final class SteadyPDFView: PDFView {
    override func layoutSubviews() {
        super.layoutSubviews()
        Self.keepPlace(in: self)
    }

    private static func keepPlace(in view: UIView) {
        for sub in view.subviews {
            if let scroll = sub as? UIScrollView { scroll.scrollsToTop = false }
            keepPlace(in: sub)
        }
    }
}

/// Never recognizes anything: it only reports when the fingers are lifted,
/// without getting in the way of scrolling or selecting.
final class TouchEndObserver: UIGestureRecognizer {
    private let onEnd: () -> Void

    init(onEnd: @escaping () -> Void) {
        self.onEnd = onEnd
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        // Only fingers: the Pencil has its own sweep.
        if touches.contains(where: { $0.type == .pencil }) { state = .failed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .possible { onEnd() }
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        // Selecting text cancels the touches of the views underneath.
        if state == .possible { onEnd() }
        state = .failed
    }
}

extension PDFStudyView.Coordinator: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
#endif
