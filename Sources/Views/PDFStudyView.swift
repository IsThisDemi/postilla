import PDFKit
import PencilKit
import SwiftUI

/// Connects the PDF view to the rest of the UI: current selection,
/// clearing the selection, jumping to an annotation.
@MainActor
final class PDFController: ObservableObject {
    @Published private(set) var selection: PDFSelection?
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

    func clearSelection() {
        view?.clearSelection()
        selection = nil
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
        view.pageShadowsEnabled = true
        // Must be set before assigning the document.
        view.pageOverlayViewProvider = context.coordinator.inkOverlay
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        #else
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
        #if os(iOS)
        coordinator.inkOverlay.onChange = onInkChanged
        coordinator.inkOverlay.update(view: view, ink: ink, placements: inkPlacements)
        coordinator.inkOverlay.setDrawing(drawingEnabled, in: view)
        #endif
    }

    final class Coordinator: NSObject {
        var parent: PDFStudyView
        weak var view: PDFView?
        private var drawnSignature: Int?
        #if os(iOS)
        let inkOverlay = InkOverlayController()
        #endif

        init(_ parent: PDFStudyView) { self.parent = parent }

        /// Replaces the PDF while keeping the page and the spot being read.
        func replaceDocument(in view: PDFView, with document: PDFDocument?) {
            let hadDocument = view.document != nil
            let scale = view.scaleFactor
            let offset = Self.scrollOffset(of: view)
            view.document = document
            drawnSignature = nil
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
            hit(at: gesture.location(in: gesture.view))
        }
        #else
        @objc func tapped(_ gesture: NSClickGestureRecognizer) {
            hit(at: gesture.location(in: gesture.view))
        }
        #endif

        private func hit(at point: CGPoint) {
            guard let view, let page = view.page(for: point, nearest: false) else { return }
            let pagePoint = view.convert(point, to: page)
            let id = page.annotations
                .filter { $0.userName?.hasPrefix(overlayPrefix) == true && $0.userName != overlayPrefix + "ink"
                    && $0.bounds.insetBy(dx: -3, dy: -3).contains(pagePoint) }
                .first?.userName?.dropFirst(overlayPrefix.count)
            parent.onTapAnnotation(id.map(String.init))
        }
    }
}

#if os(iOS)
extension PDFStudyView.Coordinator: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
#endif
