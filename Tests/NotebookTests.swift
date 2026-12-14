import PDFKit
import PencilKit
import XCTest

@MainActor
final class NotebookTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func newNotebook() throws -> URL {
        let url = folder.appendingPathComponent("Biology.postillanote")
        try NotebookStore.create(at: url, title: "Biology", cover: .green, paper: PaperStyle(pattern: .grid, tint: .cream), size: .a4Portrait)
        return url
    }

    private func stroke(at y: CGFloat) -> PKDrawing {
        let points = (0..<5).map {
            PKStrokePoint(location: CGPoint(x: 50 + CGFloat($0) * 10, y: y), timeOffset: Double($0) * 0.01,
                          size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))])
    }

    func testCreateWriteAndReopen() throws {
        let url = try newNotebook()
        let session = NotebookSession(url: url)
        XCTAssertNil(session.loadError)
        XCTAssertEqual(session.pages.count, 1)
        XCTAssertEqual(session.document.pageCount, 1)
        XCTAssertEqual(session.pages[0].paper, PaperStyle(pattern: .grid, tint: .cream))
        session.setDrawing(stroke(at: 100), at: 0)
        session.addPage()
        XCTAssertEqual(session.pages.count, 2)
        // New pages take the paper of the page in view.
        XCTAssertEqual(session.pages[1].paper.pattern, .grid)
        session.save()

        let again = NotebookSession(url: url)
        XCTAssertEqual(again.pages, session.pages)
        XCTAssertEqual(again.drawing(at: 0).strokes.count, 1)
        XCTAssertTrue(again.drawing(at: 1).strokes.isEmpty)
    }

    func testPageOperationsUndo() throws {
        let session = NotebookSession(url: try newNotebook())
        let undo = UndoManager()
        undo.groupsByEvent = false
        session.undoManager = undo
        func step(_ action: () -> Void) {
            undo.beginUndoGrouping()
            action()
            undo.endUndoGrouping()
        }
        session.setDrawing(stroke(at: 100), at: 0)
        step { session.duplicatePage(0) }
        XCTAssertEqual(session.pages.count, 2)
        XCTAssertEqual(session.drawing(at: 1).strokes.count, 1)
        XCTAssertNotEqual(session.pages[0].id, session.pages[1].id)
        step { session.addPage(after: 1, paper: PaperStyle(pattern: .dotted)) }
        step { session.movePage(2, to: 0) }
        XCTAssertEqual(session.pages[0].paper.pattern, .dotted)
        step { session.deletePage(1) }
        XCTAssertEqual(session.pages.count, 2)
        undo.undo()
        undo.undo()
        XCTAssertEqual(session.pages[2].paper.pattern, .dotted)
        XCTAssertEqual(session.drawing(at: 0).strokes.count, 1)
        undo.undo()
        undo.undo()
        XCTAssertEqual(session.pages.count, 1)
        XCTAssertEqual(session.document.pageCount, 1)
    }

    func testUnusedInkFilesAreRemoved() throws {
        let url = try newNotebook()
        let session = NotebookSession(url: url)
        session.addPage()
        session.setDrawing(stroke(at: 100), at: 1)
        session.save()
        let id = session.pages[1].id
        XCTAssertTrue(FileManager.default.fileExists(atPath: NotebookStore.inkURL(url, page: id).path))
        session.deletePage(1)
        session.save()
        XCTAssertFalse(FileManager.default.fileExists(atPath: NotebookStore.inkURL(url, page: id).path))
    }

    func testPDFBecomesPagesToWriteOn() throws {
        let pdfURL = folder.appendingPathComponent("slides.pdf")
        try makePDF(pages: 3, size: CGSize(width: 800, height: 450)).write(to: pdfURL)
        let url = folder.appendingPathComponent("Slides.postillanote")
        try NotebookStore.create(fromPDF: pdfURL, at: url, title: "Slides")
        let session = NotebookSession(url: url)
        XCTAssertEqual(session.pages.count, 3)
        XCTAssertEqual(session.pages[2].background?.page, 2)
        XCTAssertEqual(session.pages[0].size, CGSize(width: 800, height: 450))
        XCTAssertEqual(session.document.page(at: 0)?.bounds(for: .mediaBox).size, CGSize(width: 800, height: 450))

        session.setDrawing(stroke(at: 40), at: 1)
        let exported = try XCTUnwrap(PDFDocument(data: session.exportPDF()))
        XCTAssertEqual(exported.pageCount, 3)
        XCTAssertEqual(exported.page(at: 0)?.bounds(for: .mediaBox).size, CGSize(width: 800, height: 450))
        // The slide's text is still there under the handwriting.
        XCTAssertTrue(exported.page(at: 1)?.string?.contains("Slide 2") ?? false)
    }

    func testWorkspaceFindsNotebooksAndDecks() throws {
        _ = try newNotebook()
        try ReviewDeck(title: "Exam").write(to: folder.appendingPathComponent("Exam.review.json"))
        try "= Hi".write(to: folder.appendingPathComponent("notes.typ"), atomically: true, encoding: .utf8)
        try "{}".write(to: folder.appendingPathComponent("other.json"), atomically: true, encoding: .utf8)
        let workspace = Workspace()
        workspace.open(folder: folder)
        XCTAssertEqual(workspace.files.map(\.lastPathComponent), ["notes.typ"])
        XCTAssertEqual(workspace.notebooks.map(\.lastPathComponent), ["Biology.postillanote"])
        XCTAssertEqual(workspace.decks.map(\.lastPathComponent), ["Exam.review.json"])
        XCTAssertEqual(WorkspaceItem.deck(workspace.decks[0]).name, "Exam")

        workspace.createNotebook(title: "Biology", cover: .pink, paper: PaperStyle(), size: .a4Landscape)
        XCTAssertEqual(workspace.notebooks.map(\.lastPathComponent), ["Biology 2.postillanote", "Biology.postillanote"])
        XCTAssertEqual(workspace.selection?.url.resolvingSymlinksInPath().path,
                       folder.appendingPathComponent("Biology 2.postillanote").resolvingSymlinksInPath().path)
        XCTAssertNotNil(workspace.notebook)
    }

    private func makePDF(pages: Int, size: CGSize) -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        for i in 1...pages {
            context.beginPDFPage(nil)
            let text = NSAttributedString(string: "Slide \(i)", attributes: [.font: NSFont.systemFont(ofSize: 40)])
            let line = CTLineCreateWithAttributedString(text)
            context.textPosition = CGPoint(x: 60, y: size.height - 100)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}
