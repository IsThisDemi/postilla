import PencilKit

/// Draw a stroke and keep the pen still at its end: the stroke becomes a
/// straight line from where it started. While still pressing, moving the pen
/// places the end of the line; lifting it keeps the line.
enum StraightLine {
    /// How long the pen has to stay still.
    static let holdDuration: TimeInterval = 0.5
    /// How far (screen points) the pen may wobble and still count as still.
    static let stillness: CGFloat = 4
    /// Strokes shorter than this (screen points) stay as they are: a pen held
    /// on a dot is not a line.
    static let minimumLength: CGFloat = 12

    /// `end`, moved onto the nearest multiple of 45° from `start` when the
    /// line is within a few degrees of it, so flat and upright lines are easy.
    static func snapped(_ end: CGPoint, from start: CGPoint) -> CGPoint {
        let dx = end.x - start.x, dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0 else { return end }
        let angle = atan2(dy, dx)
        let step = Double.pi / 4
        let nearest = (angle / step).rounded() * step
        guard abs(angle - nearest) < 4 * .pi / 180 else { return end }
        return CGPoint(x: start.x + length * cos(nearest), y: start.y + length * sin(nearest))
    }

    /// A straight stroke from `start` to `end` with the look of `sample`
    /// (its ink and the typical size, force and opacity of its points).
    static func stroke(from start: CGPoint, to end: CGPoint, ink: PKInk,
                       size: CGSize, force: CGFloat = 1, opacity: CGFloat = 1) -> PKStroke {
        let length = hypot(end.x - start.x, end.y - start.y)
        // Points every couple of units keep the ink even along the line.
        let count = max(2, Int(length / 2) + 1)
        let points = (0..<count).map { i -> PKStrokePoint in
            let t = CGFloat(i) / CGFloat(count - 1)
            let p = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            return PKStrokePoint(location: p, timeOffset: Double(i) * 0.004, size: size,
                                 opacity: opacity, force: force, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: ink, path: PKStrokePath(controlPoints: points, creationDate: Date()))
    }

    /// Size, force and opacity of a stroke's points (the middle value of
    /// each), so a line can look like the strokes drawn with the same tool.
    static func look(of stroke: PKStroke) -> (size: CGSize, force: CGFloat, opacity: CGFloat)? {
        let points = Array(stroke.path)
        guard !points.isEmpty else { return nil }
        func median(_ values: [CGFloat]) -> CGFloat { values.sorted()[values.count / 2] }
        let scale = hypot(stroke.transform.a, stroke.transform.b)
        let width = median(points.map(\.size.width)) * (scale > 0 ? scale : 1)
        let height = median(points.map(\.size.height)) * (scale > 0 ? scale : 1)
        return (CGSize(width: width, height: height), median(points.map(\.force)), median(points.map(\.opacity)))
    }
}

#if os(iOS)
import UIKit

/// Follows a touch from the very first point without ever claiming it, so
/// the canvas and the page keep handling it as usual.
private final class TouchFollower: UIGestureRecognizer {
    var onBegan: ((UITouch) -> Void)?
    var onMoved: ((UITouch) -> Void)?
    var onEnded: ((UITouch, _ cancelled: Bool) -> Void)?
    private weak var touch: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if touch == nil, let first = touches.first {
            touch = first
            onBegan?(first)
        } else if let touch {
            // A second finger: not a stroke.
            onEnded?(touch, true)
            self.touch = nil
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch, touches.contains(touch) { onMoved?(touch) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches, cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches, cancelled: true)
    }

    private func finish(_ touches: Set<UITouch>, cancelled: Bool) {
        if let touch, touches.contains(touch) {
            onEnded?(touch, cancelled)
            self.touch = nil
        }
        // Once every finger is up it is done (it never claims a touch).
        if numberOfTouches <= touches.count { state = .failed }
    }

    override func reset() {
        super.reset()
        touch = nil
    }
}

/// Turns a stroke into a straight line on a PencilKit canvas when the pen
/// stays still at its end (see `StraightLine`).
///
/// PencilKit gives no access to the stroke being drawn, so this follows the
/// same touch on its own. When the pen has been still long enough, the
/// canvas's stroke is cancelled and a preview line is shown; on lift the line
/// is added to the drawing, which notifies the canvas's delegate like any
/// stroke drawn by hand.
final class StraightLineAssist: NSObject, UIGestureRecognizerDelegate {
    /// Whether lines can be drawn right now (handwriting is on).
    var isEnabled: () -> Bool = { true }

    private weak var canvas: PKCanvasView?
    /// Its coordinates are the drawing's: the preview is drawn in it.
    private weak var host: UIView?
    private let follower = TouchFollower()
    private let preview = CAShapeLayer()

    private var start: CGPoint?
    private var end = CGPoint.zero
    /// Where the pen last stopped, on screen.
    private var still = CGPoint.zero
    private var hold: DispatchWorkItem?
    private var isStraight = false
    private var strokesBefore = 0
    private var tool: PKInkingTool?

    /// How the strokes drawn by hand look for each kind of ink: point size
    /// per unit of tool width, force and opacity. Learned from the strokes
    /// themselves, so lines match the handwriting whatever the width.
    private struct Look { var sizePerWidth: CGFloat; var force: CGFloat; var opacity: CGFloat }
    private static var looks: [PKInkingTool.InkType: Look] = [:]

    init(canvas: PKCanvasView, host: UIView) {
        self.canvas = canvas
        self.host = host
        super.init()
        follower.cancelsTouchesInView = false
        follower.delaysTouchesBegan = false
        follower.delaysTouchesEnded = false
        follower.delegate = self
        follower.onBegan = { [weak self] in self?.began($0) }
        follower.onMoved = { [weak self] in self?.moved($0) }
        follower.onEnded = { [weak self] in self?.ended($0, cancelled: $1) }
        canvas.addGestureRecognizer(follower)
        preview.fillColor = nil
        preview.lineCap = .round
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    private func began(_ touch: UITouch) {
        reset()
        guard isEnabled(), let canvas, let host, let tool = canvas.tool as? PKInkingTool else { return }
        start = touch.location(in: host)
        end = start ?? .zero
        still = touch.location(in: nil)
        self.tool = tool
        strokesBefore = canvas.drawing.strokes.count
        waitForHold()
    }

    private func moved(_ touch: UITouch) {
        guard let start, let host else { return }
        let point = touch.location(in: host)
        if isStraight {
            end = StraightLine.snapped(point, from: start)
            drawPreview()
            return
        }
        end = point
        let onScreen = touch.location(in: nil)
        if hypot(onScreen.x - still.x, onScreen.y - still.y) > StraightLine.stillness {
            still = onScreen
            waitForHold()
        }
    }

    private func ended(_ touch: UITouch, cancelled: Bool) {
        defer { reset() }
        guard start != nil else { return }
        if isStraight {
            if !cancelled { commit() }
        } else if !cancelled, let tool {
            // The canvas adds the hand-drawn stroke right after: learn its look.
            let before = strokesBefore
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.learn(from: before, tool: tool) }
        }
    }

    private func waitForHold() {
        hold?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.straighten() }
        hold = work
        DispatchQueue.main.asyncAfter(deadline: .now() + StraightLine.holdDuration, execute: work)
    }

    /// The pen stayed still: the stroke becomes a line.
    private func straighten() {
        guard !isStraight, let start, let canvas, let host, tool != nil, isEnabled() else { return }
        // Only a touch that is drawing (not one scrolling the page).
        let drawing = canvas.drawingGestureRecognizer
        guard drawing.state == .began || drawing.state == .changed else { return }
        let a = host.convert(start, to: nil), b = host.convert(end, to: nil)
        guard hypot(b.x - a.x, b.y - a.y) >= StraightLine.minimumLength else { return }
        isStraight = true
        end = StraightLine.snapped(end, from: start)
        // Cancelling the canvas's gesture drops the stroke being drawn.
        drawing.isEnabled = false
        drawing.isEnabled = true
        drawPreview()
        if #available(iOS 17.5, *) {
            UICanvasFeedbackGenerator(view: host).alignmentOccurred(at: end)
        }
    }

    private func drawPreview() {
        guard let host, let tool, let start else { return }
        if preview.superlayer !== host.layer { host.layer.addSublayer(preview) }
        let path = UIBezierPath()
        path.move(to: start)
        path.addLine(to: end)
        // The canvas is always drawn in light mode.
        let color = tool.color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preview.path = path.cgPath
        preview.strokeColor = (tool.inkType == .marker ? color.withAlphaComponent(0.5) : color).cgColor
        preview.lineWidth = look(for: tool).size.width
        CATransaction.commit()
    }

    private func commit() {
        guard let canvas, let tool, let start, hypot(end.x - start.x, end.y - start.y) > 1 else { return }
        var drawing = canvas.drawing
        // If the canvas kept the hand-drawn stroke after all, it goes.
        if drawing.strokes.count > strokesBefore {
            drawing.strokes.removeLast(drawing.strokes.count - strokesBefore)
        }
        let look = look(for: tool)
        drawing.strokes.append(StraightLine.stroke(from: start, to: end, ink: PKInk(tool.inkType, color: tool.color),
                                                   size: look.size, force: look.force, opacity: look.opacity))
        canvas.drawing = drawing
    }

    /// The look of a line drawn with `tool` now.
    private func look(for tool: PKInkingTool) -> (size: CGSize, force: CGFloat, opacity: CGFloat) {
        // Before any stroke was drawn with this ink: what PencilKit draws with
        // a light touch.
        let learned = Self.looks[tool.inkType] ?? Look(sizePerWidth: 1.2, force: 1, opacity: 1)
        let width = tool.width * learned.sizePerWidth
        return (CGSize(width: width, height: width), learned.force, learned.opacity)
    }

    private func learn(from before: Int, tool: PKInkingTool) {
        guard let canvas, canvas.drawing.strokes.count == before + 1, let stroke = canvas.drawing.strokes.last,
              stroke.ink.inkType == tool.inkType, tool.width > 0, let look = StraightLine.look(of: stroke) else { return }
        Self.looks[tool.inkType] = Look(sizePerWidth: look.size.width / tool.width, force: look.force, opacity: look.opacity)
    }

    private func reset() {
        hold?.cancel()
        hold = nil
        start = nil
        isStraight = false
        tool = nil
        preview.removeFromSuperlayer()
    }
}
#endif
