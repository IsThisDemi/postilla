import PDFKit
import PencilKit
import SwiftUI

/// Asks the notebook view to show a page.
final class NotebookNavigator: ObservableObject {
    fileprivate weak var view: PDFView?

    func go(to index: Int) {
        guard let view, let page = view.document?.page(at: index) else { return }
        view.go(to: page)
    }
}

/// The notebook's pages, one under the other, with the handwriting on top.
struct NotebookCanvas: PlatformViewRepresentable {
    @ObservedObject var session: NotebookSession
    /// Writing on (iPad: the Pencil tools are shown).
    let writing: Bool
    var inkTool = InkTool()
    let navigator: NotebookNavigator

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
        view.pageShadowsEnabled = true
        #if os(iOS)
        view.backgroundColor = .secondarySystemBackground
        view.pageBreakMargins = UIEdgeInsets(top: 16, left: 0, bottom: 16, right: 0)
        view.pageOverlayViewProvider = context.coordinator.inkOverlay
        #else
        view.backgroundColor = .underPageBackgroundColor
        view.pageBreakMargins = NSEdgeInsets(top: 16, left: 0, bottom: 16, right: 0)
        let ink = context.coordinator.macInk
        ink.frame = view.bounds
        ink.autoresizingMask = [.width, .height]
        ink.pdfView = view
        view.addSubview(ink)
        #endif
        navigator.view = view
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.pageChanged(_:)),
                                               name: .PDFViewPageChanged, object: view)
        return view
    }

    private func update(_ view: PDFView, _ context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        navigator.view = view
        if view.document !== session.document {
            coordinator.replaceDocument(in: view, with: session.document)
        }
        #if os(iOS)
        coordinator.inkOverlay.onChange = { [weak session] page, drawing, undoable in
            session?.setDrawing(drawing, at: page, undoable: undoable)
        }
        coordinator.inkOverlay.update(view: view, revision: session.inkRevision) { [weak session] in
            session?.drawing(at: $0) ?? PKDrawing()
        }
        coordinator.inkOverlay.setDrawing(writing, in: view)
        #else
        coordinator.macInk.isEnabled = writing
        coordinator.macInk.tool = inkTool
        coordinator.macInk.onStroke = { [weak coordinator] page, stroke in coordinator?.add(stroke, onPage: page) }
        coordinator.macInk.onErase = { [weak coordinator] page, point in coordinator?.erase(onPage: page, at: point) }
        coordinator.drawInk(in: view)
        #endif
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: NotebookCanvas
        #if os(iOS)
        let inkOverlay = InkOverlayController()
        #else
        let macInk = MacInkInputView()
        private var drawnRevision: Int?
        private var drawnDocument: ObjectIdentifier?
        #endif

        init(_ parent: NotebookCanvas) { self.parent = parent }

        static let maximumFitScale: CGFloat = 1.6

        /// Pages were added, removed or moved: keep the zoom and the page in view.
        func replaceDocument(in view: PDFView, with document: PDFDocument) {
            let hadDocument = view.document != nil
            let scale = view.scaleFactor
            let current = parent.session.currentPage
            view.document = document
            guard hadDocument else {
                // Fitting the width of a wide window makes the page huge: past
                // a point, the page stays at a comfortable size, centered.
                DispatchQueue.main.async {
                    let fit = view.scaleFactorForSizeToFit
                    guard fit > Self.maximumFitScale else { return }
                    view.autoScales = false
                    view.scaleFactor = Self.maximumFitScale
                    if let first = document.page(at: 0) { view.go(to: first) }
                }
                return
            }
            view.autoScales = false
            view.scaleFactor = scale
            if let page = document.page(at: min(current, document.pageCount - 1)) { view.go(to: page) }
        }

        @objc func pageChanged(_ note: Notification) {
            guard let view = note.object as? PDFView, let page = view.currentPage, let document = view.document else { return }
            let index = document.index(for: page)
            Task { @MainActor in
                if self.parent.session.currentPage != index { self.parent.session.currentPage = index }
            }
        }

        #if os(macOS)
        /// A stroke drawn with the mouse joins the page's handwriting.
        func add(_ stroke: PKStroke, onPage page: Int) {
            var drawing = parent.session.drawing(at: page)
            drawing.strokes.append(stroke)
            parent.session.setDrawing(drawing, at: page, undoable: true)
        }

        /// The eraser removes the strokes it touches.
        func erase(onPage page: Int, at point: CGPoint) {
            var drawing = parent.session.drawing(at: page)
            let hit = InkLayout.strokes(of: drawing, hitAt: point)
            guard !hit.isEmpty else { return }
            drawing.strokes = drawing.strokes.enumerated().filter { !hit.contains($0.offset) }.map(\.element)
            parent.session.setDrawing(drawing, at: page, undoable: true)
        }

        /// On Mac the handwriting is drawn by the pages themselves.
        func drawInk(in view: PDFView) {
            guard let document = view.document else { return }
            let revision = parent.session.inkRevision
            guard revision != drawnRevision || ObjectIdentifier(document) != drawnDocument else { return }
            drawnRevision = revision
            drawnDocument = ObjectIdentifier(document)
            for i in 0..<document.pageCount {
                guard let page = document.page(at: i) else { continue }
                for a in page.annotations where a.userName == "postilla:notebook-ink" { page.removeAnnotation(a) }
                if let image = InkImageAnnotation.make(for: parent.session.drawing(at: i), on: page) {
                    image.userName = "postilla:notebook-ink"
                    page.addAnnotation(image)
                }
            }
        }
        #endif
    }
}
