import PDFKit
import PencilKit

#if os(iOS)
/// PencilKit canvas on top of a PDF page.
final class InkCanvasView: PKCanvasView {
    var pageIndex = 0
    var onResize: (() -> Void)?
    /// Last drawing set by the app (not by the user).
    var rendered = PKDrawing()
    private var lastWidth: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        if abs(bounds.width - lastWidth) > 0.5 {
            lastWidth = bounds.width
            onResize?()
        }
    }
}

/// Puts a PencilKit canvas on every visible page of the PDF (through
/// `PDFPageOverlayViewProvider`) and keeps it in sync with the saved handwriting.
///
/// The canvases show the strokes at the position computed by the session; when
/// the user writes or erases, the page's drawing goes back to the session, which
/// splits it into pieces of handwriting attached to lines of text.
final class InkOverlayController: NSObject, PDFPageOverlayViewProvider, PKCanvasViewDelegate {
    var onChange: ((Int, PKDrawing) -> Void)?
    /// The eraser touched a point (top-down page coordinates) on a page.
    var onErase: ((Int, CGPoint) -> Void)?
    private(set) var isDrawing = false

    private var ink: [InkAnnotation] = []
    private var placements: [String: InkPlacement] = [:]
    private var canvases: [ObjectIdentifier: InkCanvasView] = [:]
    private weak var pdfView: PDFView?
    private let toolPicker = PKToolPicker()
    private var applying = false
    private var signature: Int?
    /// Pages whose drawing was just sent by the canvas itself: there is no need
    /// to redraw them (and doing so would interrupt the next stroke).
    private var originatedHere: Set<Int> = []

    func update(view: PDFView, ink: [InkAnnotation], placements: [String: InkPlacement]) {
        pdfView = view
        self.ink = ink
        self.placements = placements
        var hasher = Hasher()
        hasher.combine(view.document.map(ObjectIdentifier.init))
        hasher.combine(ink)
        hasher.combine(placements)
        let s = hasher.finalize()
        guard s != signature else { return }
        signature = s
        for canvas in canvases.values {
            if originatedHere.remove(canvas.pageIndex) == nil { render(canvas) }
        }
        originatedHere.removeAll()
    }

    func setDrawing(_ on: Bool, in view: PDFView) {
        guard on != isDrawing else { return }
        isDrawing = on
        view.isInMarkupMode = on
        for canvas in canvases.values { canvas.isUserInteractionEnabled = on }
        // A moment later: the SwiftUI toolbar redraws, and the canvas must
        // already be in the window to become first responder.
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, let view else { return }
            self.updateToolPicker(in: view)
        }
    }

    private func updateToolPicker(in view: PDFView) {
        let visible = canvases.values.filter { $0.window != nil }
        let current = view.currentPage.flatMap { canvases[ObjectIdentifier($0)] } ?? visible.first
        guard let current else { return }
        toolPicker.setVisible(isDrawing, forFirstResponder: current)
        if isDrawing { current.becomeFirstResponder() } else { current.resignFirstResponder() }
    }

    // MARK: PDFPageOverlayViewProvider

    func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
        pdfView = view
        let key = ObjectIdentifier(page)
        if let canvas = canvases[key] { return canvas }
        let canvas = InkCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        // The page stays white even in dark mode: no color inversion.
        canvas.overrideUserInterfaceStyle = .light
        #if targetEnvironment(simulator)
        canvas.drawingPolicy = .anyInput
        #else
        canvas.drawingPolicy = .default   // follows the "Only Draw with Apple Pencil" setting
        #endif
        canvas.delegate = self
        canvas.pageIndex = view.document?.index(for: page) ?? 0
        canvas.isUserInteractionEnabled = isDrawing
        canvas.onResize = { [weak self, weak canvas] in
            if let canvas { self?.render(canvas) }
        }
        toolPicker.addObserver(canvas)
        // Lets the eraser remove highlights too, not just handwriting.
        let eraser = UILongPressGestureRecognizer(target: self, action: #selector(eraserMoved(_:)))
        eraser.minimumPressDuration = 0
        eraser.cancelsTouchesInView = false
        eraser.delaysTouchesBegan = false
        eraser.delegate = self
        #if !targetEnvironment(simulator)
        // Fingers scroll the page; only the pencil erases (as it is the one drawing).
        eraser.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        #endif
        canvas.addGestureRecognizer(eraser)
        canvases[key] = canvas
        render(canvas)
        return canvas
    }

    @objc private func eraserMoved(_ gesture: UILongPressGestureRecognizer) {
        guard isDrawing, gesture.state == .began || gesture.state == .changed,
              toolPicker.selectedTool is PKEraserTool,
              let canvas = gesture.view as? InkCanvasView, let s = scale(for: canvas)
        else { return }
        let p = gesture.location(in: canvas)
        onErase?(canvas.pageIndex, CGPoint(x: p.x / s, y: p.y / s))
    }

    func pdfView(_ view: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
        if let canvas = overlayView as? InkCanvasView { toolPicker.removeObserver(canvas) }
        canvases[ObjectIdentifier(page)] = nil
    }

    // MARK: Drawing

    private func scale(for canvas: InkCanvasView) -> CGFloat? {
        guard let page = pdfView?.document?.page(at: canvas.pageIndex), canvas.bounds.width > 0 else { return nil }
        return canvas.bounds.width / page.bounds(for: .mediaBox).width
    }

    private func render(_ canvas: InkCanvasView) {
        guard let s = scale(for: canvas) else { return }
        let drawing = InkLayout.pageDrawing(page: canvas.pageIndex, ink: ink, placements: placements)
        let scaled = drawing.transformed(using: CGAffineTransform(scaleX: s, y: s))
        canvas.rendered = scaled
        applying = true
        canvas.drawing = scaled
        applying = false
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        // PencilKit also notifies (sometimes late) when the drawing is set
        // by the app: only changes made by hand are forwarded.
        guard !applying, isDrawing, let canvas = canvasView as? InkCanvasView,
              canvas.drawing != canvas.rendered, let s = scale(for: canvas) else { return }
        canvas.rendered = canvas.drawing
        originatedHere.insert(canvas.pageIndex)
        onChange?(canvas.pageIndex, canvas.drawing.transformed(using: CGAffineTransform(scaleX: 1 / s, y: 1 / s)))
    }
}
extension InkOverlayController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
#endif

/// On Mac (no Pencil) handwriting is shown as images on top of the page.
final class InkImageAnnotation: PDFAnnotation {
    var image: CGImage?

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let image else { return }
        context.saveGState()
        context.draw(image, in: bounds)
        context.restoreGState()
    }

    static func make(for drawing: PKDrawing, on page: PDFPage) -> InkImageAnnotation? {
        let rect = drawing.bounds
        guard !rect.isEmpty else { return nil }
        let annotation = InkImageAnnotation(bounds: InkLayout.fromTopDown(rect, on: page), forType: .stamp, withProperties: nil)
        #if os(macOS)
        // Always the light look: the page is white even in dark mode, and
        // PencilKit would otherwise turn black ink white.
        var image: NSImage?
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            image = drawing.image(from: rect, scale: 3)
        }
        annotation.image = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        annotation.image = drawing.image(from: rect, scale: 3).cgImage
        #endif
        annotation.isReadOnly = true
        return annotation
    }
}
