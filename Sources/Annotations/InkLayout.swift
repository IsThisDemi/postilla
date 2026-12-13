import Foundation
import PDFKit
import PencilKit

/// Geometry for handwriting: the pages' lines of text, stroke grouping
/// and placement in the compiled PDF.
///
/// All coordinates here are "page coordinates with y pointing down": PDF points
/// measured from the top-left corner of the page, as in PencilKit.
enum InkLayout {
    struct Line {
        let range: Range<Int>   // normalized units of `PageText`
        let rect: CGRect        // y pointing down
    }

    static func toTopDown(_ rect: CGRect, on page: PDFPage) -> CGRect {
        let box = page.bounds(for: .mediaBox)
        return CGRect(x: rect.minX - box.minX, y: box.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    static func fromTopDown(_ rect: CGRect, on page: PDFPage) -> CGRect {
        let box = page.bounds(for: .mediaBox)
        return CGRect(x: rect.minX + box.minX, y: box.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The page's lines of text, in reading order.
    static func lines(of page: PDFPage, text: PageText) -> [Line] {
        let length = (page.string ?? "").utf16.count
        guard length > 0, let all = page.selection(for: NSRange(location: 0, length: length)) else { return [] }
        return all.selectionsByLine().compactMap { line in
            guard line.numberOfTextRanges(on: page) > 0 else { return nil }
            let r = line.range(at: 0, on: page)
            guard r.location != NSNotFound, let range = text.normalizedRange(for: r) else { return nil }
            let rect = toTopDown(line.bounds(for: page), on: page)
            return rect.width > 0.5 ? Line(range: range, rect: rect) : nil
        }
    }

    /// Line closest to a point: vertical distance matters most.
    static func nearestLine(to point: CGPoint, in lines: [Line]) -> Line? {
        lines.min { distance(point, $0.rect) < distance(point, $1.rect) }
    }

    private static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        let dy = p.y < r.minY ? r.minY - p.y : (p.y > r.maxY ? p.y - r.maxY : 0)
        let dx = p.x < r.minX ? r.minX - p.x : (p.x > r.maxX ? p.x - r.maxX : 0)
        return dy * 4 + dx * 0.25
    }

    /// Groups strokes that touch or nearly touch (a word, a mark, a
    /// circle): each group becomes a piece of handwriting with its own anchor.
    static func clusters(of strokes: [PKStroke], gap: CGFloat = 10) -> [[PKStroke]] {
        let boxes = strokes.map { $0.renderBounds.insetBy(dx: -gap, dy: -gap) }
        var parent = Array(strokes.indices)
        func find(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        for i in strokes.indices {
            for j in strokes.indices where j > i && boxes[i].intersects(boxes[j]) {
                parent[find(i)] = find(j)
            }
        }
        var groups: [Int: [PKStroke]] = [:]
        var order: [Int] = []
        for i in strokes.indices {
            let root = find(i)
            if groups[root] == nil { order.append(root) }
            groups[root, default: []].append(strokes[i])
        }
        return order.map { groups[$0]! }
    }

    /// Where to draw each piece of handwriting in the current document.
    static func placements(for ink: [InkAnnotation], in document: PDFDocument, texts: [PageText]) -> [String: InkPlacement] {
        var out: [String: InkPlacement] = [:]
        for item in ink {
            let fallback = InkPlacement(page: item.page, origin: item.origin, attached: false)
            guard let anchor = item.anchor else {
                out[item.id] = InkPlacement(page: item.page, origin: item.origin, attached: true)
                continue
            }
            let r = AnchorEngine.resolve(anchor, in: texts)
            guard r.status != .notFound, let range = r.pageRange, let page = document.page(at: r.page),
                  let line = page.selection(for: range)?.selectionsByLine().first
            else { out[item.id] = fallback; continue }
            let rect = toTopDown(line.bounds(for: page), on: page)
            out[item.id] = InkPlacement(page: r.page, origin: rect.origin, attached: true)
        }
        return out
    }

    /// Drawing of a page with all its handwriting in its current position.
    static func pageDrawing(page: Int, ink: [InkAnnotation], placements: [String: InkPlacement]) -> PKDrawing {
        var strokes: [PKStroke] = []
        for item in ink {
            guard let p = placements[item.id], p.page == page, let drawing = try? PKDrawing(data: item.drawing) else { continue }
            strokes += drawing.transformed(using: CGAffineTransform(translationX: p.origin.x, y: p.origin.y)).strokes
        }
        return PKDrawing(strokes: strokes)
    }
}
