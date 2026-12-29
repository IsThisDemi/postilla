import PDFKit
import XCTest

final class SourceMapTests: XCTestCase {
    func testPlacesBetweenKnownLines() {
        let map = SourceMap(lines: [(0.2, 100), (0.6, 300), (1.5, 500)], pageCount: 2, length: 600)
        XCTAssertEqual(map.place(at: 0), .init(from: 0, to: 100, fraction: 0))
        let middle = map.place(at: 0.4)
        XCTAssertEqual([middle.from, middle.to], [100, 300])
        XCTAssertEqual(middle.fraction, 0.5, accuracy: 1e-9)
        // Across pages, and at the very end.
        XCTAssertEqual(map.place(at: 1.05).fraction, 0.5, accuracy: 1e-9)
        XCTAssertEqual(map.place(at: 2).from, 600)
        XCTAssertEqual(map.place(at: 9).from, 600)
    }

    func testTextShownOutOfOrderIsLeftOut() {
        // An outline at the start, and a header written at offset 5 on every page.
        let map = SourceMap(lines: [(0.1, 400), (0.2, 900), (0.3, 50), (0.5, 100), (1.01, 5), (1.2, 400), (1.6, 700), (2.01, 5), (2.2, 900)],
                            pageCount: 3, length: 1000)
        XCTAssertEqual(map.offsets, [0, 50, 100, 400, 700, 900, 1000])
    }

    func testLongestRunKeepsRepeatedValues() {
        XCTAssertEqual(SourceMap.longestRun([]), [])
        XCTAssertEqual(SourceMap.longestRun([3, 3, 1, 3, 2]), [0, 1, 3])
    }

    func testEveryParagraphIsFoundInTheSource() async throws {
        let paragraphs = (1...60).map { "Paragraph \($0) begins here. " + String(repeating: "Some more words to fill a line. ", count: 6) }
        let source = "#set page(width: 12cm, height: 12cm, header: [Running header])\n#outline()\n= Café 😀\n\n"
            + paragraphs.joined(separator: "\n\n")
        let project = try TemporaryProject(source: "")
        let engine = try XCTUnwrap(TypstEngine(root: project.root, main: project.document))
        let result = await engine.compile(source)
        let pdf = try XCTUnwrap(result.pdf.flatMap(PDFDocument.init(data:)))
        XCTAssertGreaterThan(pdf.pageCount, 3)
        let map = SourceMap(lines: await engine.sourceLines(), pageCount: pdf.pageCount, length: (source as NSString).length)

        for i in 1...60 {
            let words = "Paragraph \(i) begins"
            let found = try XCTUnwrap(pdf.findString(words, withOptions: []).first)
            let page = try XCTUnwrap(found.pages.first)
            let rect = InkLayout.toTopDown(found.bounds(for: page), on: page)
            let position = Double(pdf.index(for: page)) + rect.maxY / page.bounds(for: .mediaBox).height
            let place = map.place(at: position)
            let offset = Double(place.from) + Double(place.to - place.from) * place.fraction
            // Within a line of the PDF or so.
            XCTAssertEqual(offset, Double((source as NSString).range(of: words).location), accuracy: 60, words)
        }
    }

    func testNoLinesBeforeTheFirstSuccessfulCompile() async throws {
        let project = try TemporaryProject(source: "")
        let engine = try XCTUnwrap(TypstEngine(root: project.root, main: project.document))
        let lines = await engine.sourceLines()
        XCTAssertTrue(lines.isEmpty)
    }
}
