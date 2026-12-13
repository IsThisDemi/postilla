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
        view.highlightedSelections = marks.isEmpty ? nil : marks
        if scroll, searchResults.indices.contains(searchIndex) {
            view.go(to: searchResults[searchIndex])
        }
    }

    /// The PDF was recompiled: the old matches belong to the old document.
    fileprivate func documentReplaced() {
        flashed = nil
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
    /// Handwriting mode (iPad only).
    let drawingEnabled: Bool
    let controller: PDFController
    let onTapAnnotation: (String?) -> Void
    let onInkChanged: (Int, PKDrawing) -> Void
    /// The Apple Pencil eraser touched an annotation.
    var onErase: (String) -> Void = { _ in }
    /// Pen, marker or eraser for writing with the mouse (Mac).
    var inkTool = InkTool()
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
        let view = PDFView()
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
            parent.onInkChanged(page, drawing)
        }

        /// The eraser removes the strokes it touches, and highlights too.
        func eraseInk(onPage page: Int, at point: CGPoint) {
            var drawing = InkLayout.pageDrawing(page: page, ink: parent.ink, placements: parent.inkPlacements)
            let hit = InkLayout.strokes(of: drawing, hitAt: point)
            if !hit.isEmpty {
                drawing.strokes = drawing.strokes.enumerated().filter { !hit.contains($0.offset) }.map(\.element)
                parent.onInkChanged(page, drawing)
            }
            erase(onPage: page, at: point)
        }
        #endif

        init(_ parent: PDFStudyView) { self.parent = parent }

        /// Replaces the PDF while keeping the page and the spot being read.
        func replaceDocument(in view: PDFView, with document: PDFDocument?) {
            let hadDocument = view.document != nil
            let scale = view.scaleFactor
            let offset = Self.scrollOffset(of: view)
            view.document = document
            drawnSignature = nil
            parent.controller.menu = nil
            parent.controller.documentReplaced()
            guard hadDocument, document != nil, let offset else { return }
            // The pages have the same size: restoring scale and scroll
            // position leaves the reader exactly where they were.
            view.autoScales = false
            view.scaleFactor = scale
            Self.setScrollOffset(offset, of: view)
            DispatchQueue.main.async { Self.setScrollOffset(offset, of: view) }
        }

        #if os(iOS)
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
        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            if gesture.modifierFlags.contains(.command) { return jumpToSource(at: gesture.location(in: gesture.view)) }
            hit(at: gesture.location(in: gesture.view))
        }
        #else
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

        // MARK: Scrolling hides the quick menu

        #if os(iOS)
        private var scrollObservation: NSKeyValueObservation?

        func observeScrolling(in view: PDFView) {
            guard scrollObservation == nil, let scroll = Self.scrollView(in: view) else { return }
            scrollObservation = scroll.observe(\.contentOffset, options: [.new]) { [weak self] _, change in
                Task { @MainActor in
                    guard let controller = self?.parent.controller, controller.menu != nil,
                          let offset = change.newValue else { return }
                    controller.hideMenuIfScrolled(to: offset)
                }
            }
        }
        #else
        private var scrollObserver: NSObjectProtocol?

        func observeScrolling(in view: PDFView) {
            guard scrollObserver == nil, let clip = view.documentView?.enclosingScrollView?.contentView else { return }
            clip.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
            ) { [weak self, weak clip] _ in
                MainActor.assumeIsolated {
                    guard let controller = self?.parent.controller, controller.menu != nil,
                          let offset = clip?.bounds.origin else { return }
                    controller.hideMenuIfScrolled(to: offset)
                }
            }
        }
        #endif
    }
}

#if os(iOS)
extension PDFStudyView.Coordinator: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
#endif
