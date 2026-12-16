import PDFKit
import PencilKit
import SwiftUI

/// The pen, marker or eraser used to write by hand with a mouse or trackpad
/// (on iPad the Apple Pencil tool picker does this).
struct InkTool: Equatable {
    enum Kind: String, CaseIterable, Identifiable {
        case pen, marker, eraser
        var id: String { rawValue }
    }

    var kind: Kind = .pen
    var penColor: InkColor = .black
    var markerColor: InkColor = .yellow

    var color: InkColor { kind == .marker ? markerColor : penColor }

    enum InkColor: Hashable, Identifiable {
        case black, blue, red, green, yellow, pink, purple
        /// Any color, as "#RRGGBB".
        case custom(String)

        var id: String {
            if case .custom(let hex) = self { return hex }
            return label
        }

        var isCustom: Bool {
            if case .custom = self { return true }
            return false
        }

        static let pens: [InkColor] = [.black, .blue, .red, .green, .purple]
        static let markers: [InkColor] = [.yellow, .green, .pink, .blue, .purple]

        var platformColor: PlatformColor {
            switch self {
            case .black: PlatformColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1)
            case .blue: PlatformColor(red: 0.10, green: 0.36, blue: 0.85, alpha: 1)
            case .red: PlatformColor(red: 0.84, green: 0.16, blue: 0.16, alpha: 1)
            case .green: PlatformColor(red: 0.13, green: 0.58, blue: 0.30, alpha: 1)
            case .yellow: PlatformColor(red: 1.00, green: 0.85, blue: 0.20, alpha: 1)
            case .pink: PlatformColor(red: 1.00, green: 0.45, blue: 0.62, alpha: 1)
            case .purple: PlatformColor(red: 0.50, green: 0.30, blue: 0.85, alpha: 1)
            case .custom(let hex): ColorHex.platformColor(hex)
            }
        }

        var color: Color { Color(platformColor) }

        var label: String {
            switch self {
            case .black: String(localized: "Black")
            case .blue: String(localized: "Blue")
            case .red: String(localized: "Red")
            case .green: String(localized: "Green")
            case .yellow: String(localized: "Yellow")
            case .pink: String(localized: "Pink")
            case .purple: String(localized: "Purple")
            case .custom(let hex): String(localized: "Custom (\(hex))")
            }
        }
    }

    /// Stroke for the given points (top-down page coordinates).
    func stroke(through points: [CGPoint]) -> PKStroke? {
        guard kind != .eraser, !points.isEmpty else { return nil }
        var points = points
        // A click without dragging still leaves a dot.
        if points.count == 1 { points.append(CGPoint(x: points[0].x + 0.5, y: points[0].y + 0.5)) }
        let width: CGFloat = kind == .marker ? 12 : 2.6
        // The marker is see-through, so the text under it stays readable.
        let ink = kind == .marker
            ? PKInk(.marker, color: color.platformColor.withAlphaComponent(0.6))
            : PKInk(.pen, color: color.platformColor)
        let start = Date()
        let controlPoints = points.enumerated().map { i, p in
            PKStrokePoint(location: p, timeOffset: Double(i) * 0.008, size: CGSize(width: width, height: width),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: ink, path: PKStrokePath(controlPoints: controlPoints, creationDate: start))
    }
}

extension InkLayout {
    /// Strokes of `drawing` that pass within `radius` of `point`.
    static func strokes(of drawing: PKDrawing, hitAt point: CGPoint, radius: CGFloat = 5) -> IndexSet {
        var hit = IndexSet()
        for (i, stroke) in drawing.strokes.enumerated() {
            let reach = radius + (stroke.path.first?.size.width ?? 2) / 2
            guard stroke.renderBounds.insetBy(dx: -reach, dy: -reach).contains(point) else { continue }
            let points = stroke.path.interpolatedPoints(by: .distance(1.5)).map { $0.location.applying(stroke.transform) }
            if points.contains(where: { hypot($0.x - point.x, $0.y - point.y) <= reach }) { hit.insert(i) }
        }
        return hit
    }
}

#if os(macOS)
import AppKit

/// Transparent layer over the PDF that turns mouse and trackpad drags into
/// strokes while handwriting is on. When it is off, clicks go straight through.
final class MacInkInputView: NSView {
    weak var pdfView: PDFView?
    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            window?.invalidateCursorRects(for: self)
            if !isEnabled { cancel() }
        }
    }
    var tool = InkTool()
    /// A finished stroke on a page (top-down page coordinates).
    var onStroke: ((Int, PKStroke) -> Void)?
    /// The eraser touched a point on a page (top-down page coordinates).
    var onErase: ((Int, CGPoint) -> Void)?

    private var page: PDFPage?
    private var pageIndex = 0
    private var points: [CGPoint] = []
    /// Keeping the pointer still at the end of a stroke makes it a straight
    /// line (see `StraightLine`); until release, dragging places its end.
    private var isStraight = false
    private var still = CGPoint.zero
    private var hold: DispatchWorkItem?

    override var isFlipped: Bool { pdfView?.isFlipped ?? false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isEnabled ? super.hitTest(point) : nil
    }

    override func resetCursorRects() {
        if isEnabled { addCursorRect(bounds, cursor: .crosshair) }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let pdfView else { return }
        let location = pdfView.convert(event.locationInWindow, from: nil)
        guard let page = pdfView.page(for: location, nearest: true), let document = pdfView.document else { return }
        self.page = page
        pageIndex = document.index(for: page)
        points = [topDown(location, on: page)]
        if tool.kind == .eraser { onErase?(pageIndex, points[0]) } else { waitForHold(at: event.locationInWindow) }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pdfView, let page else { return }
        let point = topDown(pdfView.convert(event.locationInWindow, from: nil), on: page)
        if tool.kind == .eraser {
            onErase?(pageIndex, point)
            return
        }
        if isStraight, let first = points.first {
            points = [first, StraightLine.snapped(point, from: first)]
            needsDisplay = true
            return
        }
        let onScreen = event.locationInWindow
        if hypot(onScreen.x - still.x, onScreen.y - still.y) > StraightLine.stillness { waitForHold(at: onScreen) }
        // Skip points closer than half a point: they only add noise.
        if let last = points.last, hypot(point.x - last.x, point.y - last.y) < 0.5 { return }
        points.append(point)
        needsDisplay = true
    }

    private func waitForHold(at onScreen: CGPoint) {
        still = onScreen
        hold?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.straighten() }
        hold = work
        DispatchQueue.main.asyncAfter(deadline: .now() + StraightLine.holdDuration, execute: work)
    }

    /// The pointer stayed still: the stroke becomes a line.
    private func straighten() {
        guard page != nil, !isStraight, let first = points.first, let last = points.last else { return }
        let zoom = pdfView?.scaleFactor ?? 1
        guard hypot(last.x - first.x, last.y - first.y) * zoom >= StraightLine.minimumLength else { return }
        isStraight = true
        points = [first, StraightLine.snapped(last, from: first)]
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { cancel() }
        if isStraight, let a = points.first, let b = points.last {
            // Evenly spaced points keep the ink even along the line.
            let count = max(2, Int(hypot(b.x - a.x, b.y - a.y) / 2) + 1)
            points = (0..<count).map { i in
                let t = CGFloat(i) / CGFloat(count - 1)
                return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            }
        }
        guard page != nil, let stroke = tool.stroke(through: points) else { return }
        onStroke?(pageIndex, stroke)
    }

    private func cancel() {
        hold?.cancel()
        hold = nil
        isStraight = false
        page = nil
        points = []
        needsDisplay = true
    }

    // Scrolling and zooming keep working while writing.
    override func scrollWheel(with event: NSEvent) {
        pdfView?.documentView?.enclosingScrollView?.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        pdfView?.magnify(with: event)
    }

    #if DEBUG
    /// Screenshots: draws with synthetic mouse events, like a person would.
    func demoScribble(circle: String, mark: String) {
        guard let pdfView, let document = pdfView.document, let window else { return }
        func send(_ type: NSEvent.EventType, _ point: CGPoint, on page: PDFPage) {
            let location = pdfView.convert(pdfView.convert(point, from: page), to: nil)
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                 clickCount: 1, pressure: 1) else { return }
            switch type {
            case .leftMouseDown: mouseDown(with: event)
            case .leftMouseDragged: mouseDragged(with: event)
            default: mouseUp(with: event)
            }
        }
        func drag(_ points: [CGPoint], on page: PDFPage) {
            send(.leftMouseDown, points[0], on: page)
            points.dropFirst().forEach { send(.leftMouseDragged, $0, on: page) }
            send(.leftMouseUp, points[points.count - 1], on: page)
        }
        let saved = tool
        defer { tool = saved }
        if let found = document.findString(circle, withOptions: []).first, let page = found.pages.first {
            let b = found.bounds(for: page)
            tool.kind = .pen
            tool.penColor = .red
            drag((0...64).map { i in
                let t = Double(i) / 60 * 2 * .pi + 0.4
                return CGPoint(x: b.midX + (b.width / 2 + 9) * cos(t), y: b.midY + (b.height / 2 + 7) * sin(t) + Double(i) * 0.05)
            }, on: page)
        }
        // A second stroke a moment later, like a person would.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
            guard let found = document.findString(mark, withOptions: []).first, let page = found.pages.first else { return }
            let b = found.bounds(for: page)
            let previous = tool
            tool.kind = .marker
            tool.markerColor = .green
            drag(stride(from: b.minX, through: b.maxX, by: 3).map { CGPoint(x: $0, y: b.midY - 1) }, on: page)
            tool = previous
        }
    }
    #endif

    private func topDown(_ location: CGPoint, on page: PDFPage) -> CGPoint {
        guard let pdfView else { return location }
        let p = pdfView.convert(location, to: page)
        let box = page.bounds(for: .mediaBox)
        return CGPoint(x: p.x - box.minX, y: box.maxY - p.y)
    }

    /// The stroke being drawn, until the mouse is released.
    override func draw(_ dirtyRect: NSRect) {
        guard let pdfView, let page, points.count > 1, tool.kind != .eraser else { return }
        let box = page.bounds(for: .mediaBox)
        let path = NSBezierPath()
        for (i, p) in points.enumerated() {
            let inView = convert(pdfView.convert(CGPoint(x: p.x + box.minX, y: box.maxY - p.y), from: page), from: pdfView)
            if i == 0 { path.move(to: inView) } else { path.line(to: inView) }
        }
        let scale = pdfView.scaleFactor
        path.lineWidth = (tool.kind == .marker ? 12 : 2.6) * scale
        path.lineCapStyle = tool.kind == .marker ? .square : .round
        path.lineJoinStyle = .round
        tool.color.platformColor.withAlphaComponent(tool.kind == .marker ? 0.4 : 1).setStroke()
        path.stroke()
    }
}
#endif

/// Pen, marker and eraser for writing with a mouse or trackpad.
struct InkToolPalette: View {
    @Binding var tool: InkTool
    /// The ready-made colors, plus the custom one if it is in use.
    private var choices: [InkTool.InkColor] {
        let base = tool.kind == .marker ? InkTool.InkColor.markers : InkTool.InkColor.pens
        return tool.color.isCustom ? base + [tool.color] : base
    }

    private func setColor(_ color: InkTool.InkColor) {
        if tool.kind == .marker { tool.markerColor = color } else { tool.penColor = color }
    }

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 4) {
                ForEach(InkTool.Kind.allCases) { kind in
                    Button {
                        tool.kind = kind
                    } label: {
                        Image(systemName: symbol(for: kind))
                            .font(.system(size: 15, weight: .medium))
                            .frame(width: 34, height: 30)
                            .background(tool.kind == kind ? Color.accentColor.opacity(0.18) : .clear,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .foregroundStyle(tool.kind == kind ? Color.accentColor : .primary)
                    }
                    .buttonStyle(.plain)
                    .help(label(for: kind))
                    .accessibilityLabel(label(for: kind))
                }
            }
            if tool.kind != .eraser {
                Divider().frame(height: 22)
                HStack(spacing: 9) {
                    ForEach(choices) { color in
                        Button {
                            setColor(color)
                        } label: {
                            Circle()
                                .fill(color.color)
                                .frame(width: 18, height: 18)
                                .padding(3)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(tool.color == color ? 0.55 : 0), lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                        .help(color.label)
                        .accessibilityLabel(color.label)
                    }
                    CustomColorWell(current: tool.color.color, size: 22) { setColor(.custom(ColorHex.hex($0))) }
                }
            } else {
                Text("Erases handwriting and highlights")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        .padding(.bottom, 18)
        .animation(.snappy(duration: 0.15), value: tool)
    }

    private func symbol(for kind: InkTool.Kind) -> String {
        switch kind {
        case .pen: "pencil.tip"
        case .marker: "highlighter"
        case .eraser: "eraser"
        }
    }

    private func label(for kind: InkTool.Kind) -> String {
        switch kind {
        case .pen: String(localized: "Pen")
        case .marker: String(localized: "Marker")
        case .eraser: String(localized: "Eraser")
        }
    }
}
