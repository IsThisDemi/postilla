import Foundation
import PDFKit
import PencilKit

/// A handwritten notebook, saved as a folder:
///
///     Biology.postillanote/
///         notebook.json        title, cover and the list of pages
///         ink/<page id>.drawing   the handwriting of each page (PencilKit)
///         pdfs/<id>.pdf        PDFs imported as pages to write on
///
/// Handwriting is stored in page points with the y axis pointing down, the
/// same as the handwriting on Typst documents.
struct NotebookFile: Codable, Equatable {
    var format = "postilla-notebook"
    var version = 1
    var title: String
    var cover: HighlightColor
    var pages: [NotebookPage]

    enum CodingKeys: String, CodingKey {
        case format, version, title, cover, pages
    }
}

struct NotebookPage: Codable, Identifiable, Hashable {
    var id: String
    var width: Double
    var height: Double
    var paper: PaperStyle
    /// A page of an imported PDF under the handwriting, instead of paper.
    var background: PDFBackground?

    init(id: String = NotebookPage.newID(), size: CGSize, paper: PaperStyle, background: PDFBackground? = nil) {
        self.id = id
        width = Double(size.width)
        height = Double(size.height)
        self.paper = paper
        self.background = background
    }

    var size: CGSize { CGSize(width: width, height: height) }

    static func newID() -> String { String(UUID().uuidString.prefix(8)).lowercased() }
}

struct PDFBackground: Codable, Hashable {
    /// File name inside `pdfs/`.
    var file: String
    /// Page index in that PDF (from 0).
    var page: Int
}

/// The look of a blank page.
struct PaperStyle: Codable, Hashable {
    enum Pattern: String, Codable, CaseIterable, Identifiable {
        case blank, lined, grid, dotted
        var id: String { rawValue }

        var label: String {
            switch self {
            case .blank: String(localized: "Blank")
            case .lined: String(localized: "Lined")
            case .grid: String(localized: "Grid")
            case .dotted: String(localized: "Dotted")
            }
        }

        var symbol: String {
            switch self {
            case .blank: "doc"
            case .lined: "line.3.horizontal"
            case .grid: "squareshape.split.3x3"
            case .dotted: "circle.grid.3x3"
            }
        }
    }

    enum Tint: String, Codable, CaseIterable, Identifiable {
        case white, cream, mint, sky
        var id: String { rawValue }

        var label: String {
            switch self {
            case .white: String(localized: "White")
            case .cream: String(localized: "Cream")
            case .mint: String(localized: "Mint")
            case .sky: String(localized: "Sky")
            }
        }

        var color: CGColor {
            switch self {
            case .white: CGColor(red: 1, green: 1, blue: 1, alpha: 1)
            case .cream: CGColor(red: 0.99, green: 0.97, blue: 0.91, alpha: 1)
            case .mint: CGColor(red: 0.93, green: 0.98, blue: 0.95, alpha: 1)
            case .sky: CGColor(red: 0.93, green: 0.96, blue: 1.0, alpha: 1)
            }
        }
    }

    var pattern: Pattern = .lined
    var tint: Tint = .white
}

enum PaperSize: String, CaseIterable, Identifiable {
    case a4Portrait, a4Landscape, letterPortrait, letterLandscape
    var id: String { rawValue }

    var size: CGSize {
        switch self {
        case .a4Portrait: CGSize(width: 595.28, height: 841.89)
        case .a4Landscape: CGSize(width: 841.89, height: 595.28)
        case .letterPortrait: CGSize(width: 612, height: 792)
        case .letterLandscape: CGSize(width: 792, height: 612)
        }
    }

    var label: String {
        switch self {
        case .a4Portrait: String(localized: "A4 Portrait")
        case .a4Landscape: String(localized: "A4 Landscape")
        case .letterPortrait: String(localized: "Letter Portrait")
        case .letterLandscape: String(localized: "Letter Landscape")
        }
    }

    /// The closest size for a page of `size`.
    static func matching(_ size: CGSize) -> PaperSize {
        allCases.min { abs($0.size.width - size.width) + abs($0.size.height - size.height)
            < abs($1.size.width - size.width) + abs($1.size.height - size.height) } ?? .a4Portrait
    }
}

/// Reading and writing notebook folders.
enum NotebookStore {
    static let manifest = "notebook.json"

    enum StoreError: LocalizedError {
        case unreadablePDF
        var errorDescription: String? { String(localized: "This PDF can't be opened.") }
    }

    static func create(at url: URL, title: String, cover: HighlightColor, paper: PaperStyle, size: PaperSize) throws {
        let file = NotebookFile(title: title, cover: cover, pages: [NotebookPage(size: size.size, paper: paper)])
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try write(file, to: url)
    }

    /// A notebook with one page for each page of `pdf`.
    static func create(fromPDF pdf: URL, at url: URL, title: String) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var file = NotebookFile(title: title, cover: .blue, pages: [])
        file.pages = try importPages(of: pdf, into: url)
        try write(file, to: url)
    }

    /// Copies `pdf` into the notebook and returns one page for each of its pages.
    static func importPages(of pdf: URL, into notebook: URL) throws -> [NotebookPage] {
        guard let document = PDFDocument(url: pdf), document.pageCount > 0 else { throw StoreError.unreadablePDF }
        let folder = notebook.appendingPathComponent("pdfs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = NotebookPage.newID() + ".pdf"
        try FileManager.default.copyItem(at: pdf, to: folder.appendingPathComponent(name))
        return (0..<document.pageCount).compactMap { i in
            guard let page = document.page(at: i) else { return nil }
            let box = page.bounds(for: .mediaBox)
            let rotated = page.rotation % 180 != 0
            let size = rotated ? CGSize(width: box.height, height: box.width) : box.size
            return NotebookPage(size: size, paper: PaperStyle(pattern: .blank), background: PDFBackground(file: name, page: i))
        }
    }

    static func read(_ url: URL) throws -> NotebookFile {
        let data = try Data(contentsOf: url.appendingPathComponent(manifest))
        return try JSONDecoder().decode(NotebookFile.self, from: data)
    }

    static func write(_ file: NotebookFile, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(file).write(to: url.appendingPathComponent(manifest), options: .atomic)
    }

    static func inkURL(_ notebook: URL, page id: String) -> URL {
        notebook.appendingPathComponent("ink", isDirectory: true).appendingPathComponent(id + ".drawing")
    }

    static func readInk(_ notebook: URL, page id: String) -> PKDrawing? {
        guard let data = try? Data(contentsOf: inkURL(notebook, page: id)) else { return nil }
        return try? PKDrawing(data: data)
    }

    static func writeInk(_ drawing: PKDrawing, to notebook: URL, page id: String) throws {
        let url = inkURL(notebook, page: id)
        if drawing.strokes.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try drawing.dataRepresentation().write(to: url, options: .atomic)
    }

    /// Removes the handwriting and PDFs no page uses anymore.
    static func removeUnused(in notebook: URL, keeping file: NotebookFile) {
        let fm = FileManager.default
        let ids = Set(file.pages.map(\.id))
        let inkFolder = notebook.appendingPathComponent("ink", isDirectory: true)
        for url in (try? fm.contentsOfDirectory(at: inkFolder, includingPropertiesForKeys: nil)) ?? []
        where url.pathExtension == "drawing" && !ids.contains(url.deletingPathExtension().lastPathComponent) {
            try? fm.removeItem(at: url)
        }
        let pdfs = Set(file.pages.compactMap { $0.background?.file })
        let pdfFolder = notebook.appendingPathComponent("pdfs", isDirectory: true)
        for url in (try? fm.contentsOfDirectory(at: pdfFolder, includingPropertiesForKeys: nil)) ?? []
        where !pdfs.contains(url.lastPathComponent) {
            try? fm.removeItem(at: url)
        }
    }
}

/// A blank page of a notebook: paper color and lines, grid or dots.
final class PaperPage: PDFPage {
    let style: PaperStyle

    init(size: CGSize, style: PaperStyle) {
        self.style = style
        super.init()
        setBounds(CGRect(origin: .zero, size: size), for: .mediaBox)
    }

    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        let rect = bounds(for: .mediaBox)
        context.saveGState()
        PaperPage.drawPaper(style, in: rect, context: context)
        context.restoreGState()
    }

    /// Draws the paper in `rect` (PDF coordinates, y pointing up).
    static func drawPaper(_ style: PaperStyle, in rect: CGRect, context: CGContext) {
        context.setFillColor(style.tint.color)
        context.fill(rect)
        let step: CGFloat = style.pattern == .lined ? 24 : 18
        let line = CGColor(red: 0.55, green: 0.66, blue: 0.80, alpha: style.pattern == .lined ? 0.55 : 0.35)
        context.setStrokeColor(line)
        context.setLineWidth(0.6)
        switch style.pattern {
        case .blank:
            break
        case .lined:
            // A header band at the top, then evenly spaced lines.
            var y = rect.maxY - 72
            while y > rect.minY + 24 {
                context.move(to: CGPoint(x: rect.minX, y: y))
                context.addLine(to: CGPoint(x: rect.maxX, y: y))
                y -= step
            }
            context.strokePath()
            context.setStrokeColor(CGColor(red: 0.92, green: 0.45, blue: 0.45, alpha: 0.45))
            context.move(to: CGPoint(x: rect.minX + 64, y: rect.minY))
            context.addLine(to: CGPoint(x: rect.minX + 64, y: rect.maxY))
            context.strokePath()
        case .grid:
            var x = rect.minX + step
            while x < rect.maxX {
                context.move(to: CGPoint(x: x, y: rect.minY))
                context.addLine(to: CGPoint(x: x, y: rect.maxY))
                x += step
            }
            var y = rect.maxY - step
            while y > rect.minY {
                context.move(to: CGPoint(x: rect.minX, y: y))
                context.addLine(to: CGPoint(x: rect.maxX, y: y))
                y -= step
            }
            context.strokePath()
        case .dotted:
            context.setFillColor(CGColor(red: 0.45, green: 0.52, blue: 0.62, alpha: 0.55))
            var y = rect.maxY - step
            while y > rect.minY {
                var x = rect.minX + step
                while x < rect.maxX {
                    context.fillEllipse(in: CGRect(x: x - 0.9, y: y - 0.9, width: 1.8, height: 1.8))
                    x += step
                }
                y -= step
            }
        }
    }
}
