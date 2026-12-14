#if DEBUG
import PencilKit
import SwiftUI

/// Sample strokes for screenshots and testing during development.
enum DemoInk {
    static func marks(around r: CGRect) -> PKDrawing {
        let red = PlatformColor(red: 0.85, green: 0.1, blue: 0.1, alpha: 1)
        let blue = PlatformColor(red: 0.1, green: 0.3, blue: 0.85, alpha: 1)
        // Ellipse around the line, slightly irregular as if hand-drawn.
        let ellipse = (0...60).map { k -> CGPoint in
            let a = Double(k) / 60 * 2.1 * .pi
            let wobble = 1 + 0.04 * sin(a * 3)
            return CGPoint(x: r.midX + (r.width / 2 + 8) * cos(a) * wobble, y: r.midY + (r.height / 2 + 5) * sin(a) * wobble)
        }
        // Arrow and exclamation mark in the left margin.
        let y = r.midY
        let arrow = [CGPoint(x: 18, y: y + 30), CGPoint(x: 30, y: y + 14), CGPoint(x: r.minX - 12, y: y)]
        let head = [CGPoint(x: r.minX - 22, y: y - 6), CGPoint(x: r.minX - 12, y: y), CGPoint(x: r.minX - 21, y: y + 7)]
        // Wavy underline below the next line.
        let wave = stride(from: r.minX, through: r.minX + min(r.width, 220), by: 4).map {
            CGPoint(x: $0, y: r.maxY + 16 + 2 * sin(($0 - r.minX) / 6))
        }
        return PKDrawing(strokes: [
            stroke(ellipse, .pen, red, 3),
            stroke(arrow, .pen, blue, 2.6), stroke(head, .pen, blue, 2.6),
            stroke(wave, .marker, PlatformColor(red: 1, green: 0.85, blue: 0, alpha: 1), 7),
        ])
    }

    /// A page of notes: a heading, "handwritten" lines, a sketched graph and a boxed formula.
    static func notebookPage() -> PKDrawing {
        let ink = PlatformColor(red: 0.12, green: 0.14, blue: 0.22, alpha: 1)
        let blue = PlatformColor(red: 0.1, green: 0.35, blue: 0.85, alpha: 1)
        let red = PlatformColor(red: 0.85, green: 0.15, blue: 0.15, alpha: 1)
        var strokes: [PKStroke] = []
        // Writing-like scribbles: loops along a line, broken into words.
        func words(x: CGFloat, y: CGFloat, lengths: [CGFloat], color: PlatformColor = ink, height: CGFloat = 7) {
            var x = x
            for (w, length) in lengths.enumerated() {
                let pts = stride(from: 0, through: length, by: 1.5).map { t -> CGPoint in
                    let phase: CGFloat = t / 4.2 + CGFloat(w)
                    let wave: CGFloat = cos(phase * 2) * (0.7 + 0.3 * sin(phase / 3))
                    return CGPoint(x: x + t + 2.2 * sin(phase * 2), y: y - height / 2 - height / 2 * wave)
                }
                strokes.append(stroke(pts, .pen, color, 2.6))
                x += length + 9
            }
        }
        // Heading and underline.
        words(x: 80, y: 74, lengths: [64, 92, 40], color: blue, height: 13)
        strokes.append(stroke(stride(from: CGFloat(78), through: 300, by: 6).map { (x: CGFloat) in CGPoint(x: x, y: 84 + sin(x / 9)) }, .pen, blue, 2.6))
        // Lines of notes on the ruled lines (24 pt apart from y = 72 + 24).
        let lines: [[CGFloat]] = [[40, 72, 30, 88, 54], [66, 28, 90, 44], [52, 80, 36, 70, 48, 30], [84, 40, 62]]
        for (i, l) in lines.enumerated() {
            words(x: i == 3 ? 100 : 80, y: 72 + 24 * CGFloat(i + 2) - 3, lengths: l)
        }
        strokes.append(stroke([CGPoint(x: 82, y: 159), CGPoint(x: 92, y: 165)], .pen, ink, 2.6))
        // A sketched graph: axes and a curve.
        let origin = CGPoint(x: 110, y: 420)
        strokes.append(stroke([origin, CGPoint(x: origin.x + 210, y: origin.y)], .pen, ink, 2.6))
        strokes.append(stroke([CGPoint(x: origin.x + 200, y: origin.y - 6), CGPoint(x: origin.x + 210, y: origin.y), CGPoint(x: origin.x + 200, y: origin.y + 6)], .pen, ink, 2.6))
        strokes.append(stroke([origin, CGPoint(x: origin.x, y: origin.y - 150)], .pen, ink, 2.6))
        strokes.append(stroke([CGPoint(x: origin.x - 6, y: origin.y - 140), CGPoint(x: origin.x, y: origin.y - 150), CGPoint(x: origin.x + 6, y: origin.y - 140)], .pen, ink, 2.6))
        let curve = stride(from: 0, through: 190, by: 3).map { t -> CGPoint in
            CGPoint(x: origin.x + t, y: origin.y - 12 - 120 * (1 - exp(-t / 55)))
        }
        strokes.append(stroke(curve, .pen, blue, 2.6))
        strokes.append(stroke(stride(from: 0, through: 190, by: 3).map { CGPoint(x: origin.x + $0, y: origin.y - 132) }, .pen, red, 2.6))
        words(x: 330, y: 292, lengths: [30, 22], color: red, height: 6)
        // A boxed formula with a highlighter swipe.
        strokes.append(stroke(stride(from: 360, through: 520, by: 4).map { CGPoint(x: $0, y: 520) }, .marker, PlatformColor(red: 1, green: 0.85, blue: 0, alpha: 1), 16))
        words(x: 368, y: 526, lengths: [34, 18, 60], height: 9)
        let box: [CGPoint] = [CGPoint(x: 352, y: 500), CGPoint(x: 532, y: 498), CGPoint(x: 534, y: 540), CGPoint(x: 350, y: 542), CGPoint(x: 352, y: 498)]
        strokes.append(stroke(box, .pen, red, 2.6))
        strokes.append(stroke([CGPoint(x: 280, y: 470), CGPoint(x: 320, y: 500), CGPoint(x: 345, y: 515)], .pen, red, 2.6))
        words(x: 80, y: 600, lengths: [58, 34, 76, 40], height: 7)
        words(x: 80, y: 624, lengths: [44, 90, 30], height: 7)
        return PKDrawing(strokes: strokes)
    }

    private static func stroke(_ pts: [CGPoint], _ type: PKInk.InkType, _ color: PlatformColor, _ width: CGFloat) -> PKStroke {
        // Points close together, as the Pencil records them, at a hand's speed.
        var pts = pts
        var dense: [CGPoint] = pts.isEmpty ? [] : [pts[0]]
        for (a, b) in zip(pts, pts.dropFirst()) {
            let steps = max(1, Int((hypot(b.x - a.x, b.y - a.y) / 2).rounded(.up)))
            for k in 1...steps {
                let t = CGFloat(k) / CGFloat(steps)
                dense.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        pts = dense
        var travelled: CGFloat = 0
        let points = pts.enumerated().map { i, p in
            if i > 0 { travelled += hypot(p.x - pts[i - 1].x, p.y - pts[i - 1].y) }
            return PKStrokePoint(location: p, timeOffset: Double(travelled / 120), size: CGSize(width: width, height: width),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(type, color: color), path: PKStrokePath(controlPoints: points, creationDate: Date()))
    }
}
#endif
