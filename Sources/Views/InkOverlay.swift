import PDFKit
import PencilKit

#if os(iOS)
/// PencilKit canvas on top of a PDF page.
final class InkCanvasView: PKCanvasView {
    var pageIndex = 0
    var onResize: (() -> Void)?
    private let forwardingUndo = InkUndoManager()

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Tapping the status bar must not move the page.
        scrollsToTop = false
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Undo goes through the document, which keeps strokes and highlights in
    /// one history; PencilKit's own forgets the strokes when a page scrolls away.
    override var undoManager: UndoManager? {
        guard let shared = super.undoManager else { return nil }
        forwardingUndo.shared = shared
        return forwardingUndo
    }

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

/// What PencilKit sees as its undo manager: it records nothing, and its undo
/// and redo (the arrows of the tool picker, the three-finger gestures) are the
/// document's.
final class InkUndoManager: UndoManager {
    weak var shared: UndoManager? {
        didSet { if shared !== oldValue { observe() } }
    }
    private var observers: [NSObjectProtocol] = []

    override init() {
        super.init()
        disableUndoRegistration()
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override var canUndo: Bool { shared?.canUndo ?? false }
    override var canRedo: Bool { shared?.canRedo ?? false }
    override var isUndoing: Bool { shared?.isUndoing ?? false }
    override var isRedoing: Bool { shared?.isRedoing ?? false }
    override var undoActionName: String { shared?.undoActionName ?? "" }
    override var redoActionName: String { shared?.redoActionName ?? "" }
    override func undo() { shared?.undo() }
    override func redo() { shared?.redo() }
    override func undoNestedGroup() { shared?.undoNestedGroup() }

    /// The tool picker refreshes its arrows when its undo manager changes.
    private func observe() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let shared else { return }
        let names: [Notification.Name] = [.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange,
                                          .NSUndoManagerDidRedoChange]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: shared, queue: .main) { [weak self] _ in
                if let self { NotificationCenter.default.post(name: name, object: self) }
            }
        }
    }
}

/// Holds the canvas of a page. When the PDF is zoomed the page is enlarged
/// like a picture; the canvas inside uses its own zoom instead, so PencilKit
/// draws the strokes with all the pixels the screen shows.
final class InkPageOverlay: UIView {
    let canvas = InkCanvasView()
    /// Holding the pen still at the end of a stroke makes it a straight line.
    var straightLine: StraightLineAssist?
    /// How much the page is enlarged on screen.
    var zoom: CGFloat = 1 {
        didSet { if abs(zoom - oldValue) > 0.01 { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        addSubview(canvas)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let k = zoom
        canvas.transform = .identity
        canvas.minimumZoomScale = min(1, k)
        canvas.maximumZoomScale = max(1, k)
        canvas.bounds = CGRect(x: 0, y: 0, width: bounds.width * k, height: bounds.height * k)
        canvas.center = CGPoint(x: bounds.midX, y: bounds.midY)
        canvas.zoomScale = k
        canvas.contentOffset = .zero
        // Pinching zooms the PDF, not the canvas.
        canvas.pinchGestureRecognizer?.isEnabled = false
        canvas.transform = CGAffineTransform(scaleX: 1 / k, y: 1 / k)
    }
}

/// Puts a PencilKit canvas on every visible page of the PDF (through
/// `PDFPageOverlayViewProvider`) and keeps it in sync with the saved handwriting.
///
/// The canvases show the strokes at the position computed by the session; when
/// the user writes or erases, the page's drawing goes back to the session, which
/// splits it into pieces of handwriting attached to lines of text.
final class InkOverlayController: NSObject, PDFPageOverlayViewProvider, PKCanvasViewDelegate {
    /// A page's new drawing, and whether it starts a new step to undo (rubbing
    /// out several strokes in one go is a single step).
    var onChange: ((Int, PKDrawing, _ undoable: Bool) -> Void)?
    /// The eraser touched a point (top-down page coordinates) on a page.
    var onErase: ((Int, CGPoint) -> Void)?
    private(set) var isDrawing = false

    /// The handwriting of each page, in page points (y down).
    private var drawingForPage: (Int) -> PKDrawing = { _ in PKDrawing() }
    private var overlays: [ObjectIdentifier: InkPageOverlay] = [:]
    private var canvases: [InkCanvasView] { overlays.values.map(\.canvas) }
    private weak var pdfView: PDFView?
    private let toolPicker = PKToolPicker()
    private var applying = false
    /// The pen or eraser is on the page, and whether it already changed something.
    private var usingTool = false
    private var changedWithTool = false
    private var signature: Int?
    /// Pages whose drawing was just sent by the canvas itself: there is no need
    /// to redraw them (and doing so would interrupt the next stroke).
    private var originatedHere: Set<Int> = []

    func update(view: PDFView, ink: [InkAnnotation], placements: [String: InkPlacement]) {
        var hasher = Hasher()
        hasher.combine(ink)
        hasher.combine(placements)
        update(view: view, revision: hasher.finalize()) { InkLayout.pageDrawing(page: $0, ink: ink, placements: placements) }
    }

    /// Shows `drawing(page)` on every page; `revision` changes when any of them does.
    func update(view: PDFView, revision: Int, drawing: @escaping (Int) -> PKDrawing) {
        if pdfView !== view {
            NotificationCenter.default.addObserver(self, selector: #selector(scaleChanged), name: .PDFViewScaleChanged, object: view)
        }
        pdfView = view
        drawingForPage = drawing
        var hasher = Hasher()
        hasher.combine(view.document.map(ObjectIdentifier.init))
        hasher.combine(revision)
        let s = hasher.finalize()
        guard s != signature else { return }
        signature = s
        for canvas in canvases {
            if originatedHere.remove(canvas.pageIndex) == nil { render(canvas) }
        }
        originatedHere.removeAll()
    }

    func setDrawing(_ on: Bool, in view: PDFView) {
        guard on != isDrawing else { return }
        isDrawing = on
        view.isInMarkupMode = on
        for overlay in overlays.values {
            overlay.isUserInteractionEnabled = on
            overlay.canvas.isUserInteractionEnabled = on
        }
        // A moment later: the SwiftUI toolbar redraws, and the canvas must
        // already be in the window to become first responder.
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, let view else { return }
            self.updateToolPicker(in: view)
        }
    }

    private func updateToolPicker(in view: PDFView) {
        let visible = canvases.filter { $0.window != nil }
        let current = view.currentPage.flatMap { overlays[ObjectIdentifier($0)]?.canvas } ?? visible.first
        guard let current else { return }
        toolPicker.setVisible(isDrawing, forFirstResponder: current)
        if isDrawing { current.becomeFirstResponder() } else { current.resignFirstResponder() }
    }

    // MARK: Sharpness

    /// Zooming enlarges the canvases like pictures: once the zoom settles,
    /// they are drawn again with as many pixels as the screen shows.
    @objc private func scaleChanged() {
        sharpenTask?.cancel()
        sharpenTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.overlays.values.forEach { self?.sharpen($0) }
        }
    }

    private var sharpenTask: Task<Void, Never>?

    private func sharpen(_ overlay: InkPageOverlay) {
        guard overlay.window != nil, overlay.bounds.width > 0 else { return }
        let zoom = overlay.convert(overlay.bounds, to: nil).width / overlay.bounds.width
        // At most about 30 million pixels a page, to keep memory in check.
        let scale = overlay.window?.screen.scale ?? 2
        let limit = (30_000_000 / (overlay.bounds.width * overlay.bounds.height * scale * scale)).squareRoot()
        overlay.zoom = max(1, min((zoom * 4).rounded(.up) / 4, limit))
    }

    // MARK: PDFPageOverlayViewProvider

    func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
        pdfView = view
        let key = ObjectIdentifier(page)
        if let overlay = overlays[key] { return overlay }
        let overlay = InkPageOverlay()
        let canvas = overlay.canvas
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
        overlay.isUserInteractionEnabled = isDrawing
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
        let straightLine = StraightLineAssist(canvas: canvas, host: overlay)
        straightLine.isEnabled = { [weak self] in self?.isDrawing ?? false }
        overlay.straightLine = straightLine
        overlays[key] = overlay
        render(canvas)
        DispatchQueue.main.async { [weak self, weak overlay] in
            if let overlay { self?.sharpen(overlay) }
        }
        return overlay
    }

    @objc private func eraserMoved(_ gesture: UILongPressGestureRecognizer) {
        guard isDrawing, gesture.state == .began || gesture.state == .changed,
              toolPicker.selectedTool is PKEraserTool,
              let canvas = gesture.view as? InkCanvasView, let s = scale(for: canvas)
        else { return }
        // In page points, whatever the canvas's own zoom.
        guard let overlay = canvas.superview else { return }
        let p = gesture.location(in: overlay)
        onErase?(canvas.pageIndex, CGPoint(x: p.x / s, y: p.y / s))
    }

    func pdfView(_ view: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
        if let overlay = overlayView as? InkPageOverlay { toolPicker.removeObserver(overlay.canvas) }
        overlays[ObjectIdentifier(page)] = nil
    }

    // MARK: Drawing

    /// Canvas (drawing) units per page point. The drawing is in the
    /// canvas's content units, which its own zoom doesn't change.
    private func scale(for canvas: InkCanvasView) -> CGFloat? {
        guard let page = pdfView?.document?.page(at: canvas.pageIndex), let overlay = canvas.superview,
              overlay.bounds.width > 0 else { return nil }
        return overlay.bounds.width / page.bounds(for: .mediaBox).width
    }

    private func render(_ canvas: InkCanvasView) {
        guard let s = scale(for: canvas) else { return }
        let drawing = drawingForPage(canvas.pageIndex)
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
        let continuing = usingTool && changedWithTool
        changedWithTool = true
        onChange?(canvas.pageIndex, canvas.drawing.transformed(using: CGAffineTransform(scaleX: 1 / s, y: 1 / s)), !continuing)
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        usingTool = true
        changedWithTool = false
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        usingTool = false
    }
}
extension InkOverlayController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
#endif

/// On Mac (no PencilKit canvas) handwriting is drawn by the page itself.
/// The strokes are drawn as shapes, not as a picture, so they stay sharp
/// at any zoom.
final class InkImageAnnotation: PDFAnnotation {
    private var strokes: [PKStroke] = []
    /// From top-down page coordinates (as the strokes are saved) to the page's own.
    private var flip = CGAffineTransform.identity

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        context.saveGState()
        context.concatenate(flip)
        InkRenderer.draw(strokes, in: context)
        context.restoreGState()
    }

    static func make(for drawing: PKDrawing, on page: PDFPage) -> InkImageAnnotation? {
        guard !drawing.bounds.isEmpty else { return nil }
        // Room for the full width of the strokes: the page clips what is outside.
        let widest = drawing.strokes.flatMap { $0.path.map(\.size.width) }.max() ?? 0
        let rect = drawing.bounds.insetBy(dx: -widest - 2, dy: -widest - 2)
        let annotation = InkImageAnnotation(bounds: InkLayout.fromTopDown(rect, on: page), forType: .stamp, withProperties: nil)
        let box = page.bounds(for: .mediaBox)
        annotation.flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: box.minX, ty: box.maxY)
        annotation.strokes = drawing.strokes
        annotation.isReadOnly = true
        return annotation
    }
}

/// Draws PencilKit strokes as vector shapes, close to how PencilKit shows them.
enum InkRenderer {
    static func draw(_ strokes: [PKStroke], in context: CGContext) {
        for stroke in strokes {
            let points = stroke.path.interpolatedPoints(by: .distance(0.6)).map {
                (location: $0.location.applying(stroke.transform), width: max(0.4, $0.size.width), opacity: $0.opacity)
            }
            guard let first = points.first else { continue }
            let color = stroke.ink.color.cgColor
            context.setLineCap(.round)
            context.setLineJoin(.round)
            switch stroke.ink.inkType {
            case .marker:
                // One see-through band of even width, so overlaps don't darken.
                context.setLineCap(.butt)
                context.setStrokeColor(color.copy(alpha: min(color.alpha, 0.6) * first.opacity) ?? color)
                context.setLineWidth(points.map(\.width).max() ?? first.width)
                context.setBlendMode(.multiply)
                context.beginPath()
                context.move(to: first.location)
                for p in points.dropFirst() { context.addLine(to: p.location) }
                if points.count == 1 { context.addLine(to: CGPoint(x: first.location.x + 0.1, y: first.location.y)) }
                context.strokePath()
                context.setBlendMode(.normal)
            default:
                // Pen and pencil: the width follows the pressure of each point.
                let alpha = stroke.ink.inkType == .pencil ? 0.85 : 1.0
                context.setStrokeColor(color.copy(alpha: color.alpha * alpha) ?? color)
                if points.count == 1 {
                    context.setFillColor(color)
                    context.fillEllipse(in: CGRect(x: first.location.x - first.width / 2, y: first.location.y - first.width / 2,
                                                   width: first.width, height: first.width))
                    continue
                }
                for (a, b) in zip(points, points.dropFirst()) {
                    context.setLineWidth((a.width + b.width) / 2)
                    context.beginPath()
                    context.move(to: a.location)
                    context.addLine(to: b.location)
                    context.strokePath()
                }
            }
        }
    }
}
