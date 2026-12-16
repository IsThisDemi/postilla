import SwiftUI
import WatchKit

/// A displayed formula laid out in two dimensions (fractions, limits,
/// matrices) on a grid of equal cells, like in a terminal. Fraction bars,
/// roots and tall brackets are drawn as lines so they join up.
struct MathView: View {
    let rows: [ReadingLine]
    let linear: ReadingLine
    let number: String?

    private static let size: CGFloat = 14
    private static let cell = CGSize(width: size * 0.6, height: size * 1.3)

    var body: some View {
        let grid = Self.cells(rows)
        let columns = grid.map(\.count).max() ?? 0
        let width = CGFloat(columns) * Self.cell.width
        let screen = WKInterfaceDevice.current().screenBounds.width - 16
        VStack(alignment: .trailing, spacing: 2) {
            if width > screen * 1.8 && !linear.isEmpty {
                // Too wide to follow sideways: one line that wraps.
                Text(Styled.text([linear], base: .body))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    canvas(grid, width: width)
                        .frame(minWidth: screen, alignment: .center)
                }
                .scrollDisabled(width <= screen)
            }
            if let number {
                Text(number).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityLabel(linear.map(\.text).joined())
    }

    private func canvas(_ grid: [[Cell]], width: CGFloat) -> some View {
        let cell = Self.cell
        return Canvas { context, _ in
            for (y, row) in grid.enumerated() {
                let midY = CGFloat(y) * cell.height + cell.height / 2
                var x = 0
                while x < row.count {
                    let c = row[x]
                    let rect = CGRect(x: CGFloat(x) * cell.width, y: CGFloat(y) * cell.height,
                                      width: cell.width, height: cell.height)
                    if c.char == " " { x += 1; continue }
                    if let path = Self.drawn(c.char, in: rect) {
                        context.stroke(path, with: .color(c.color ?? .white),
                                       style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
                        x += 1
                        continue
                    }
                    // A word is drawn whole, centered on its cells, so letters
                    // and small indices keep their natural spacing.
                    var end = x + 1
                    while end < row.count, row[end].char != " ", Self.drawn(row[end].char, in: rect) == nil {
                        end += 1
                    }
                    let word = row[x..<end].reduce(Text(verbatim: "")) { text, cell in
                        var font = Font.system(size: Self.size + 1, design: cell.mono ? .monospaced : .default)
                        if cell.bold { font = font.bold() }
                        if cell.italic { font = font.italic() }
                        return text + Text(String(cell.char)).font(font).foregroundColor(cell.color ?? .white)
                    }
                    let center = (CGFloat(x) + CGFloat(end - x) / 2) * cell.width
                    context.draw(context.resolve(word), at: CGPoint(x: center, y: midY), anchor: .center)
                    x = end
                }
            }
        }
        .frame(width: max(1, width), height: CGFloat(grid.count) * cell.height)
    }

    struct Cell {
        var char: Character
        var color: Color?
        var bold = false
        var italic = false
        var mono = false
    }

    /// One cell per character (a letter with its accents is one character).
    static func cells(_ rows: [ReadingLine]) -> [[Cell]] {
        rows.map { line in
            line.flatMap { span in
                span.text.map { Cell(char: $0, color: span.color, bold: span.bold, italic: span.italic, mono: span.mono) }
            }
        }
    }

    /// Pieces of fractions, roots and brackets, drawn so that they join
    /// across cells. Nil for ordinary characters.
    static func drawn(_ c: Character, in r: CGRect) -> Path? {
        let (x0, x1, y0, y1, mx, my, w) = (r.minX, r.maxX, r.minY, r.maxY, r.midX, r.midY, r.width)
        var p = Path()
        switch c {
        case "─":
            p.move(to: CGPoint(x: x0, y: my)); p.addLine(to: CGPoint(x: x1, y: my))
        case "_":
            p.move(to: CGPoint(x: x0, y: y1 - 1)); p.addLine(to: CGPoint(x: x1, y: y1 - 1))
        case "‾", "¯":
            p.move(to: CGPoint(x: x0, y: y0 + 1)); p.addLine(to: CGPoint(x: x1, y: y0 + 1))
        case "│":
            p.move(to: CGPoint(x: mx, y: y0)); p.addLine(to: CGPoint(x: mx, y: y1))
        case "√":
            p.move(to: CGPoint(x: x0 + w * 0.05, y: my + r.height * 0.05))
            p.addLine(to: CGPoint(x: x0 + w * 0.3, y: my - r.height * 0.02))
            p.addLine(to: CGPoint(x: mx, y: y1 - 2))
            p.addLine(to: CGPoint(x: x1, y: y0 - 1))
        // Parentheses: top, middle, bottom.
        case "⎛", "⎞":
            let s: CGFloat = c == "⎛" ? 1 : -1
            p.move(to: CGPoint(x: mx + s * w * 0.3, y: y0 + 1))
            p.addQuadCurve(to: CGPoint(x: mx - s * w * 0.1, y: y1), control: CGPoint(x: mx - s * w * 0.12, y: y0 + r.height * 0.25))
        case "⎜", "⎟":
            let s: CGFloat = c == "⎜" ? 1 : -1
            p.move(to: CGPoint(x: mx - s * w * 0.1, y: y0)); p.addLine(to: CGPoint(x: mx - s * w * 0.1, y: y1))
        case "⎝", "⎠":
            let s: CGFloat = c == "⎝" ? 1 : -1
            p.move(to: CGPoint(x: mx - s * w * 0.1, y: y0))
            p.addQuadCurve(to: CGPoint(x: mx + s * w * 0.3, y: y1 - 1), control: CGPoint(x: mx - s * w * 0.12, y: y1 - r.height * 0.25))
        // Square brackets.
        case "⎡", "⎤":
            let s: CGFloat = c == "⎡" ? 1 : -1
            p.move(to: CGPoint(x: mx + s * w * 0.3, y: y0 + 1))
            p.addLine(to: CGPoint(x: mx - s * w * 0.15, y: y0 + 1))
            p.addLine(to: CGPoint(x: mx - s * w * 0.15, y: y1))
        case "⎢", "⎥":
            let s: CGFloat = c == "⎢" ? 1 : -1
            p.move(to: CGPoint(x: mx - s * w * 0.15, y: y0)); p.addLine(to: CGPoint(x: mx - s * w * 0.15, y: y1))
        case "⎣", "⎦":
            let s: CGFloat = c == "⎣" ? 1 : -1
            p.move(to: CGPoint(x: mx - s * w * 0.15, y: y0))
            p.addLine(to: CGPoint(x: mx - s * w * 0.15, y: y1 - 1))
            p.addLine(to: CGPoint(x: mx + s * w * 0.3, y: y1 - 1))
        // Braces: top, middle, bottom, extension.
        case "⎧", "⎫":
            let s: CGFloat = c == "⎧" ? 1 : -1
            p.move(to: CGPoint(x: mx + s * w * 0.35, y: y0 + 1))
            p.addQuadCurve(to: CGPoint(x: mx, y: y0 + r.height * 0.45), control: CGPoint(x: mx, y: y0 + 1))
            p.addLine(to: CGPoint(x: mx, y: y1))
        case "⎨", "⎬":
            let s: CGFloat = c == "⎨" ? 1 : -1
            p.move(to: CGPoint(x: mx, y: y0))
            p.addQuadCurve(to: CGPoint(x: mx - s * w * 0.35, y: my), control: CGPoint(x: mx, y: my))
            p.addQuadCurve(to: CGPoint(x: mx, y: y1), control: CGPoint(x: mx, y: my))
        case "⎩", "⎭":
            let s: CGFloat = c == "⎩" ? 1 : -1
            p.move(to: CGPoint(x: mx, y: y0))
            p.addLine(to: CGPoint(x: mx, y: y0 + r.height * 0.55))
            p.addQuadCurve(to: CGPoint(x: mx + s * w * 0.35, y: y1 - 1), control: CGPoint(x: mx, y: y1 - 1))
        case "⎪":
            p.move(to: CGPoint(x: mx, y: y0)); p.addLine(to: CGPoint(x: mx, y: y1))
        default:
            return nil
        }
        return p
    }
}
