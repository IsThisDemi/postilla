import PDFKit
import PencilKit

/// Builds a standalone copy of the PDF with the annotations inside it, for
/// sharing or printing: highlights and notes become standard PDF annotations
/// (visible and editable in Preview, Acrobat and so on), handwriting is drawn
/// onto the pages.
@MainActor
enum AnnotatedPDF {
    /// Prefix of the annotations the app draws on its own copy of the PDF.
    static let appOverlayPrefix = "postilla:"

    static func make(
        from document: PDFDocument,
        annotations: [StudyAnnotation],
        resolutions: [String: AnchorResolution],
        ink: [InkAnnotation],
        placements: [String: InkPlacement]
    ) -> Data? {
        guard let data = document.dataRepresentation(), let copy = PDFDocument(data: data) else { return nil }
        removeAppOverlays(from: copy)

        let hasInk = (0..<copy.pageCount).contains {
            !InkLayout.pageDrawing(page: $0, ink: ink, placements: placements).strokes.isEmpty
        }
        let output: PDFDocument
        if hasInk, let flattened = drawingInk(ink, placements: placements, onto: copy), let reopened = PDFDocument(data: flattened) {
            output = reopened
        } else {
            output = copy
        }

        for annotation in annotations {
            guard let r = resolutions[annotation.id], r.status != .notFound,
                  let range = r.pageRange, let page = output.page(at: r.page),
                  let selection = page.selection(for: range)
            else { continue }
            let lines = selection.selectionsByLine().map { $0.bounds(for: page) }.filter { $0.width > 0.5 }
            let note = annotation.body.trimmingCharacters(in: .whitespacesAndNewlines)
            for (i, rect) in lines.enumerated() {
                let mark = PDFAnnotation(bounds: rect.insetBy(dx: -1, dy: -1), forType: .highlight, withProperties: nil)
                mark.color = annotation.color.platformColor.withAlphaComponent(0.5)
                if i == 0, !note.isEmpty { mark.contents = note }
                page.addAnnotation(mark)
            }
            if !note.isEmpty, let first = lines.first {
                page.addAnnotation(noteIcon(note, color: annotation.color, near: first, on: page))
            }
        }
        return output.dataRepresentation()
    }

    private static func removeAppOverlays(from document: PDFDocument) {
        for i in 0..<document.pageCount {
            guard let page = document.page(at: i) else { continue }
            for a in page.annotations where a.userName?.hasPrefix(appOverlayPrefix) == true {
                page.removeAnnotation(a)
            }
        }
    }

    /// Redraws every page with its handwriting on top. PDF annotations can't
    /// hold PencilKit strokes, so the ink becomes part of the page.
    private static func drawingInk(_ ink: [InkAnnotation], placements: [String: InkPlacement], onto document: PDFDocument) -> Data? {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil)
        else { return nil }
        for i in 0..<document.pageCount {
            guard let page = document.page(at: i) else { continue }
            var box = page.bounds(for: .mediaBox)
            context.beginPDFPage([kCGPDFContextMediaBox as String: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary)
            page.draw(with: .mediaBox, to: context)
            let drawing = InkLayout.pageDrawing(page: i, ink: ink, placements: placements)
            if !drawing.strokes.isEmpty {
                // Strokes are in top-down page points.
                let bounds = drawing.bounds.insetBy(dx: -2, dy: -2)
                if let image = cgImage(of: drawing, in: bounds) {
                    context.draw(image, in: InkLayout.fromTopDown(bounds, on: page))
                }
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private static func cgImage(of drawing: PKDrawing, in rect: CGRect) -> CGImage? {
        // Light appearance: the page is white whatever the system theme.
        #if os(iOS)
        var image: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = drawing.image(from: rect, scale: 4)
        }
        return image?.cgImage
        #else
        var image: NSImage?
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            image = drawing.image(from: rect, scale: 4)
        }
        return image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
    }

    private static func noteIcon(_ text: String, color: HighlightColor, near line: CGRect, on page: PDFPage) -> PDFAnnotation {
        let size: CGFloat = 16
        let box = page.bounds(for: .mediaBox)
        let x = max(box.minX + 4, min(line.minX - size - 6, box.minX + 30))
        let icon = PDFAnnotation(bounds: CGRect(x: x, y: line.midY - size / 2, width: size, height: size),
                                 forType: .text, withProperties: nil)
        icon.iconType = .comment
        icon.color = color.platformColor
        icon.contents = text
        return icon
    }
}
