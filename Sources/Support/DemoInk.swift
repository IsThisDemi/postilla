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

    private static func stroke(_ pts: [CGPoint], _ type: PKInk.InkType, _ color: PlatformColor, _ width: CGFloat) -> PKStroke {
        let points = pts.enumerated().map { i, p in
            PKStrokePoint(location: p, timeOffset: Double(i) * 0.01, size: CGSize(width: width, height: width),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(type, color: color), path: PKStrokePath(controlPoints: points, creationDate: Date()))
    }
}
#endif
