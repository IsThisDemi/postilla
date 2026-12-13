import PDFKit
import XCTest

final class TypstTests: XCTestCase {
    func testCompilesADocumentToPDF() async throws {
        let project = try TemporaryProject(source: "")
        let engine = try XCTUnwrap(TypstEngine(root: project.root, main: project.document))
        let result = await engine.compile("= Hello\n\nThis is a test document.")

        XCTAssertTrue(result.diagnostics.filter(\.isError).isEmpty)
        let pdf = try XCTUnwrap(result.pdf.flatMap(PDFDocument.init(data:)))
        XCTAssertEqual(pdf.pageCount, 1)
        XCTAssertTrue(pdf.string?.contains("This is a test document.") ?? false)
    }

    func testRecompilingAfterAnEditUsesTheNewText() async throws {
        let project = try TemporaryProject(source: "")
        let engine = try XCTUnwrap(TypstEngine(root: project.root, main: project.document))
        _ = await engine.compile("First version.")
        let second = await engine.compile("Second version.")
        let text = PDFDocument(data: try XCTUnwrap(second.pdf))?.string ?? ""
        XCTAssertTrue(text.contains("Second version."))
        XCTAssertFalse(text.contains("First version."))
    }

    func testSyntaxErrorsComeBackWithTheirLocation() async throws {
        let project = try TemporaryProject(source: "")
        let engine = try XCTUnwrap(TypstEngine(root: project.root, main: project.document))
        let result = await engine.compile("Fine line.\n#let x = \n")

        XCTAssertNil(result.pdf)
        let error = try XCTUnwrap(result.diagnostics.first(where: \.isError))
        XCTAssertEqual(error.line, 2)
        XCTAssertEqual(error.file, "notes.typ")
        XCTAssertNotNil(error.utf16Start)
    }

    func testReadsOtherFilesFromTheProjectFolder() async throws {
        let project = try TemporaryProject(source: "")
        try "#let greeting = [Imported text.]".write(to: project.root.appendingPathComponent("lib.typ"), atomically: true, encoding: .utf8)
        let engine = try XCTUnwrap(TypstEngine(root: project.root, main: project.document))
        let result = await engine.compile("#import \"lib.typ\": greeting\n#greeting")
        let text = PDFDocument(data: try XCTUnwrap(result.pdf))?.string ?? ""
        XCTAssertTrue(text.contains("Imported text."))
    }

    func testSyntaxHighlightingCategories() {
        let source = "= Title\n#let answer = 42 // the answer\nSome *bold* text and $x^2$."
        let spans = TypstSyntax.spans(for: source)
        let ns = source as NSString
        func text(of category: TypstSyntax.Category) -> [String] {
            spans.filter { $0.category == category }.map { ns.substring(with: $0.range) }
        }
        XCTAssertTrue(text(of: .heading).contains("= Title"))
        XCTAssertEqual(text(of: .keyword), ["#", "let"])
        XCTAssertTrue(text(of: .number).contains("42"))
        XCTAssertTrue(text(of: .comment).contains("// the answer"))
        XCTAssertTrue(text(of: .strong).contains("*bold*"))
        XCTAssertTrue(text(of: .math).contains("$x^2$"))
    }

    func testSyntaxHighlightingUsesUTF16Offsets() {
        let source = "Café 😀 = no heading\n= Heading"
        let spans = TypstSyntax.spans(for: source)
        let heading = spans.first { $0.category == .heading }
        XCTAssertEqual(heading.map { (source as NSString).substring(with: $0.range) }, "= Heading")
    }
}
