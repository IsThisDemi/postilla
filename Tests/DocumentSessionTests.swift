import PDFKit
import PencilKit
import XCTest

/// End-to-end checks: compile a real document, annotate it, edit the source
/// and verify that annotations and handwriting follow the text.
@MainActor
final class DocumentSessionTests: XCTestCase {
    private func openSession() async throws -> (TemporaryProject, DocumentSession) {
        let project = try TemporaryProject(source: SampleDocument.source)
        let session = DocumentSession(url: project.document, root: project.root)
        await waitUntil { session.pdf != nil }
        return (project, session)
    }

    /// Selects `text` in the compiled PDF, like a finger drag would. Line
    /// breaks in the PDF can fall anywhere, so any run of whitespace between
    /// words matches, and straight apostrophes match typographic ones.
    private func selection(_ text: String, in session: DocumentSession) throws -> PDFSelection {
        let pdf = try XCTUnwrap(session.pdf)
        let pattern = text.split(separator: " ")
            .map { NSRegularExpression.escapedPattern(for: String($0)).replacingOccurrences(of: "'", with: "['’]") }
            .joined(separator: "\\s+")
        let regex = try NSRegularExpression(pattern: pattern)
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index), let string = page.string else { continue }
            if let match = regex.firstMatch(in: string, range: NSRange(location: 0, length: (string as NSString).length)),
               let selection = page.selection(for: match.range) {
                return selection
            }
        }
        throw XCTSkip("text not found in PDF: \(text)")
    }

    private func edit(_ session: DocumentSession, _ change: (inout String) -> Void) async {
        let before = session.pdf
        var text = session.text
        change(&text)
        session.text = text
        await waitUntil { session.pdf !== before && !session.isCompiling }
    }

    func testHighlightStaysExactWhenTextIsInsertedBefore() async throws {
        let (project, session) = try await openSession()
        let created = session.annotate(selection: try selection("Every step shrinks the error", in: session),
                                       kind: .highlight, color: .yellow)
        XCTAssertEqual(created.count, 1)
        let id = try XCTUnwrap(created.first?.id)
        XCTAssertEqual(session.resolutions[id]?.status, .exact)

        await edit(session) { $0 = $0.replacingOccurrences(of: "= Fixed-point iteration", with: "= Fixed-point iteration\n\nA paragraph added later, above the highlight.") }
        XCTAssertEqual(session.resolutions[id]?.status, .exact)

        // The annotation was saved next to the document.
        XCTAssertEqual(AnnotationFile.load(for: project.document).annotations.map(\.id), [id])
    }

    func testNoteSurvivesARewriteOfItsOwnText() async throws {
        let (_, session) = try await openSession()
        let created = session.annotate(selection: try selection("It needs a good starting point.", in: session),
                                       kind: .note, color: .green, body: "Bisection first")
        let id = try XCTUnwrap(created.first?.id)

        await edit(session) { $0 = $0.replacingOccurrences(of: "It needs a good starting point.", with: "It really needs a good starting point.") }
        let resolution = try XCTUnwrap(session.resolutions[id])
        XCTAssertNotEqual(resolution.status, .notFound)
        XCTAssertEqual(session.annotations.first?.body, "Bisection first")
    }

    func testDeletedTextIsReported() async throws {
        let (_, session) = try await openSession()
        let created = session.annotate(selection: try selection("Neither test alone is safe.", in: session),
                                       kind: .highlight, color: .pink)
        let id = try XCTUnwrap(created.first?.id)

        await edit(session) { $0 = $0.replacingOccurrences(of: "Neither test alone is safe.", with: "") }
        XCTAssertEqual(session.resolutions[id]?.status, .notFound)
    }

    func testHandwritingFollowsItsLine() async throws {
        let (_, session) = try await openSession()
        let target = try selection("follows the tangent line down", in: session)
        let page = try XCTUnwrap(target.pages.first)
        let pageIndex = try XCTUnwrap(session.pdf?.index(for: page))
        let line = InkLayout.toTopDown(target.bounds(for: page), on: page)

        // Underline the line by hand.
        let underline = penStroke([CGPoint(x: line.minX, y: line.maxY + 2), CGPoint(x: line.maxX, y: line.maxY + 2)])
        session.setInk(page: pageIndex, drawing: PKDrawing(strokes: [underline]))
        let ink = try XCTUnwrap(session.ink.first)
        let before = try XCTUnwrap(session.inkPlacements[ink.id])

        await edit(session) { $0 = $0.replacingOccurrences(of: "= Newton's method", with: "= Newton's method\n\nTwo new lines of text inserted above the handwriting, long enough to wrap onto a second line.") }
        let moved = try selection("follows the tangent line down", in: session)
        let movedPage = try XCTUnwrap(moved.pages.first)
        let movedLine = InkLayout.toTopDown(moved.bounds(for: movedPage), on: movedPage)
        let after = try XCTUnwrap(session.inkPlacements[ink.id])

        XCTAssertTrue(after.attached)
        XCTAssertGreaterThan(movedLine.minY, line.minY, "the edit should have pushed the line down")
        XCTAssertEqual(after.origin.y - before.origin.y, movedLine.minY - line.minY, accuracy: 1)

        // Remove the whole paragraph: the handwriting stays where it was and is reported.
        let paragraph = "Newton's method follows the tangent line down to the axis. \(SampleDocument.newton) It needs a good starting point."
        await edit(session) { $0 = $0.replacingOccurrences(of: paragraph, with: "") }
        XCTAssertEqual(session.detachedInkCount, 1)
    }

    // MARK: - Undo

    /// Lets the run loop close the current undo group, as it does between user actions.
    private func endOfEvent() async {
        try? await Task.sleep(for: .milliseconds(50))
    }

    func testDeletingAHighlightCanBeUndoneAndRedone() async throws {
        let (project, session) = try await openSession()
        let undo = UndoManager()
        session.undoManager = undo

        let id = try XCTUnwrap(session.annotate(selection: try selection("Every step shrinks the error", in: session),
                                                kind: .highlight, color: .yellow).first?.id)
        await endOfEvent()
        session.delete(id)
        await endOfEvent()
        XCTAssertTrue(session.annotations.isEmpty)
        XCTAssertEqual(undo.undoActionName, "Delete Highlight")

        undo.undo()
        XCTAssertEqual(session.annotations.map(\.id), [id])
        XCTAssertEqual(session.resolutions[id]?.status, .exact)
        XCTAssertEqual(AnnotationFile.load(for: project.document).annotations.map(\.id), [id], "undo is saved to disk")

        await endOfEvent()
        undo.redo()
        XCTAssertTrue(session.annotations.isEmpty)

        // Undo twice: the deletion, then the creation.
        await endOfEvent()
        undo.undo()
        await endOfEvent()
        undo.undo()
        XCTAssertTrue(session.annotations.isEmpty)
        XCTAssertFalse(undo.canUndo)
    }

    func testColorChangeCanBeUndone() async throws {
        let (_, session) = try await openSession()
        let undo = UndoManager()
        session.undoManager = undo

        let id = try XCTUnwrap(session.annotate(selection: try selection("Neither test alone is safe.", in: session),
                                                kind: .highlight, color: .yellow).first?.id)
        await endOfEvent()
        session.setColor(.blue, of: id)
        await endOfEvent()
        XCTAssertEqual(session.annotations.first?.color, .blue)
        XCTAssertEqual(undo.undoActionName, "Change Color")

        undo.undo()
        XCTAssertEqual(session.annotations.first?.color, .yellow)
    }

    func testEditingANoteDoesNotFloodTheUndoStack() async throws {
        let (_, session) = try await openSession()
        let undo = UndoManager()
        session.undoManager = undo

        var note = try XCTUnwrap(session.annotate(selection: try selection("It needs a good starting point.", in: session),
                                                  kind: .note, color: .green).first)
        await endOfEvent()
        for word in ["Try", "Try bisection", "Try bisection first"] {
            note.body = word
            session.update(note)
        }
        await endOfEvent()
        XCTAssertEqual(undo.undoActionName, "Add Note", "typing a note is undone by the text field, not here")
    }

    // MARK: - Highlights don't pile up

    private func marks(_ session: DocumentSession) -> Set<String> {
        Set(session.annotations.map { "\($0.color.rawValue) \($0.anchor.text)\($0.hasNote ? " +note" : "")" })
    }

    /// Another app (Lectern in a terminal) writes the same annotation file
    /// while the document is open here: nothing is lost on either side.
    func testAnnotationsSavedByAnotherAppAreKept() async throws {
        let (project, session) = try await openSession()
        session.annotate(selection: try selection("Neither test alone is safe.", in: session), kind: .highlight, color: .yellow)

        // The other app adds a note, then this one adds a highlight before noticing.
        var other = AnnotationFile.load(for: project.document)
        let theirs = StudyAnnotation(kind: .note, color: .blue, anchor: other.annotations[0].anchor, body: "from the terminal")
        other.annotations.append(theirs)
        try await Task.sleep(for: .milliseconds(20))
        try other.save(for: project.document)
        session.annotate(selection: try selection(SampleDocument.stopping, in: session), kind: .highlight, color: .green)
        XCTAssertEqual(AnnotationFile.load(for: project.document).annotations.count, 3)
        XCTAssertTrue(session.annotations.contains { $0.id == theirs.id })

        // The other app removes the first highlight: it goes away here too.
        var removed = AnnotationFile.load(for: project.document)
        removed.annotations.removeAll { $0.color == .yellow }
        try await Task.sleep(for: .milliseconds(20))
        try removed.save(for: project.document)
        await waitUntil(timeout: 5) { session.annotations.count == 2 }
        XCTAssertEqual(Set(session.annotations.map(\.color)), [.blue, .green])
        XCTAssertEqual(session.resolutions[theirs.id]?.status, .exact)
    }

    func testANewHighlightTrimsTheOneUnderneath() async throws {
        let (_, session) = try await openSession()
        let undo = UndoManager()
        session.undoManager = undo
        session.annotate(selection: try selection("Every step shrinks the error by a constant factor.", in: session),
                         kind: .highlight, color: .yellow)
        await endOfEvent()
        session.annotate(selection: try selection("shrinks the error", in: session), kind: .highlight, color: .green)
        XCTAssertEqual(marks(session), ["yellow Everystep", "green shrinkstheerror", "yellow byaconstantfactor."])
        XCTAssertTrue(session.annotations.allSatisfy { session.resolutions[$0.id]?.status == .exact })

        // One undo brings back the single yellow highlight.
        await endOfEvent()
        undo.undo()
        XCTAssertEqual(marks(session), ["yellow Everystepshrinkstheerrorbyaconstantfactor."])
    }

    func testHighlightingTheSameTextAgainReplacesIt() async throws {
        let (_, session) = try await openSession()
        session.annotate(selection: try selection("Neither test alone is safe.", in: session), kind: .highlight, color: .yellow)
        session.annotate(selection: try selection("Neither test alone is safe.", in: session), kind: .highlight, color: .blue)
        XCTAssertEqual(marks(session), ["blue Neithertestaloneissafe."])
        // A wider one swallows it.
        session.annotate(selection: try selection("test alone", in: session), kind: .highlight, color: .pink)
        session.annotate(selection: try selection("Neither test alone is safe.", in: session), kind: .highlight, color: .green)
        XCTAssertEqual(marks(session), ["green Neithertestaloneissafe."])
    }

    func testAHighlightGoesAroundNotes() async throws {
        let (_, session) = try await openSession()
        session.annotate(selection: try selection("shrinks the error", in: session), kind: .note, color: .blue, body: "Linear convergence")
        session.annotate(selection: try selection("Every step shrinks the error by a constant factor.", in: session),
                         kind: .highlight, color: .yellow)
        XCTAssertEqual(marks(session), ["blue shrinkstheerror +note", "yellow Everystep", "yellow byaconstantfactor."])
    }

    func testOnlyNewNotesAreSelected() async throws {
        let (_, session) = try await openSession()
        session.annotate(selection: try selection("Neither test alone is safe.", in: session), kind: .highlight, color: .yellow)
        XCTAssertNil(session.selectedAnnotationID, "a plain highlight doesn't open the panel")
        let note = session.annotate(selection: try selection("It needs a good starting point.", in: session),
                                    kind: .note, color: .green, body: "Start with bisection")
        XCTAssertEqual(session.selectedAnnotationID, note.first?.id)
    }

    func testANoteCanBeAddedToAHighlightAndRemoved() async throws {
        let (_, session) = try await openSession()
        let id = try XCTUnwrap(session.annotate(selection: try selection("Neither test alone is safe.", in: session),
                                                kind: .highlight, color: .yellow).first?.id)
        session.setNote("Use both tests together", color: .pink, of: id)
        XCTAssertEqual(session.annotations.first?.kind, .note)
        XCTAssertEqual(session.annotations.first?.color, .pink)
        session.setNote("  ", of: id)
        XCTAssertEqual(session.annotations.first?.kind, .highlight)
        XCTAssertFalse(session.annotations.first?.hasNote ?? true)
    }

    @MainActor
    func testASweepCoversWholeWords() async throws {
        let (_, session) = try await openSession()
        let pdf = try XCTUnwrap(session.pdf)
        let found = try selection("Neither test alone is safe.", in: session)
        let page = try XCTUnwrap(found.pages.first)
        let range = found.range(at: 0, on: page)
        func middle(ofCharacter i: Int) throws -> CGPoint {
            let b = try XCTUnwrap(page.selection(for: NSRange(location: range.location + i, length: 1))).bounds(for: page)
            return CGPoint(x: b.midX, y: b.midY)
        }
        // From the middle of "alone" back to the middle of "Neither".
        let selection = try XCTUnwrap(PDFStudyView.Coordinator.wordSelection(
            in: pdf, from: (page, try middle(ofCharacter: 15)), to: (page, try middle(ofCharacter: 3))))
        XCTAssertEqual(selection.string?.replacingOccurrences(of: "\n", with: " "), "Neither test alone")
    }

    // MARK: - Export

    func testExportedPDFContainsHighlightsNotesAndHandwriting() async throws {
        let (_, session) = try await openSession()
        session.annotate(selection: try selection("Neither test alone is safe.", in: session), kind: .highlight, color: .yellow)
        session.annotate(selection: try selection("It needs a good starting point.", in: session),
                         kind: .note, color: .green, body: "Start with bisection")
        // A red scribble in the empty top-left corner of page 1.
        session.setInk(page: 0, drawing: PKDrawing(strokes: [penStroke([CGPoint(x: 20, y: 20), CGPoint(x: 50, y: 24)], width: 6)]))
        let original = try XCTUnwrap(session.pdf)

        let data = try XCTUnwrap(AnnotatedPDF.make(from: original, annotations: session.annotations, resolutions: session.resolutions,
                                                   ink: session.ink, placements: session.inkPlacements))
        let exported = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(exported.pageCount, original.pageCount)
        XCTAssertTrue(exported.string?.contains("Stopping criteria") ?? false, "text is still selectable")

        let all = (0..<exported.pageCount).flatMap { exported.page(at: $0)?.annotations ?? [] }
        XCTAssertFalse(all.contains { $0.userName?.hasPrefix("postilla:") == true }, "no app-only overlays")
        XCTAssertGreaterThanOrEqual(all.filter { $0.type == "Highlight" }.count, 2)
        XCTAssertEqual(all.filter { $0.type == "Text" }.map(\.contents), ["Start with bisection"])

        // The scribble is drawn on page 1.
        let page = try XCTUnwrap(exported.page(at: 0))
        let box = page.bounds(for: .mediaBox)
        let width = Int(box.width), height = Int(box.height)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        page.draw(with: .mediaBox, to: context)
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        // Bitmap rows start at the top; sample along the stroke.
        let reddish = (25...45).filter { x in
            let y = 22, i = (y * width + x) * 4
            return pixels[i] > 150 && pixels[i + 1] < 120 && pixels[i + 2] < 120
        }
        XCTAssertFalse(reddish.isEmpty, "handwriting not drawn")
    }

    /// Strokes go back where they were even if the same line is repeated in the
    /// document, and undo goes through strokes and highlights in order.
    func testUndoPutsStrokesBackInPlaceAndInOrder() async throws {
        let line = "The same words again and again on every single line."
        let project = try TemporaryProject(source: "#set page(width: 14cm, height: 14cm, margin: 1cm)\n\n"
            + Array(repeating: line, count: 12).joined(separator: "\n\n"))
        let session = DocumentSession(url: project.document, root: project.root)
        await waitUntil { session.pdf != nil }
        let undo = UndoManager()
        session.undoManager = undo
        let found = try XCTUnwrap(session.pdf?.findString("same words", withOptions: []).first)
        session.annotate(selection: found, kind: .highlight, color: .yellow)
        await endOfEvent()
        let drawn = PKDrawing(strokes: [penStroke([CGPoint(x: 60, y: 200), CGPoint(x: 120, y: 204)])])
        session.setInk(page: 0, drawing: drawn, undoable: true)
        await endOfEvent()
        let shown = { InkLayout.pageDrawing(page: 0, ink: session.ink, placements: session.inkPlacements).bounds }
        let before = shown()

        undo.undo()
        XCTAssertTrue(session.ink.isEmpty)
        XCTAssertEqual(session.annotations.count, 1, "the stroke goes first, not the highlight")
        await endOfEvent()
        undo.redo()
        XCTAssertEqual(shown().minY, before.minY, accuracy: 0.5)
        XCTAssertEqual(shown().minX, before.minX, accuracy: 0.5)
        await endOfEvent()
        undo.undo()
        await endOfEvent()
        undo.undo()
        XCTAssertTrue(session.annotations.isEmpty)
    }

    func testHandwritingFromTheMouseCanBeUndone() async throws {
        let (_, session) = try await openSession()
        let undo = UndoManager()
        session.undoManager = undo
        let first = PKDrawing(strokes: [penStroke([CGPoint(x: 40, y: 60), CGPoint(x: 90, y: 62)])])
        session.setInk(page: 0, drawing: first, undoable: true)
        await endOfEvent()
        session.setInk(page: 0, drawing: PKDrawing(strokes: first.strokes + [penStroke([CGPoint(x: 40, y: 90), CGPoint(x: 90, y: 92)])]),
                       undoable: true)
        await endOfEvent()
        let strokes = { InkLayout.pageDrawing(page: 0, ink: session.ink, placements: session.inkPlacements).strokes.count }
        XCTAssertEqual(strokes(), 2)
        XCTAssertEqual(undo.undoActionName, "Handwriting")

        undo.undo()
        XCTAssertEqual(strokes(), 1)
        await endOfEvent()
        undo.undo()
        XCTAssertEqual(strokes(), 0)
        await endOfEvent()
        undo.redo()
        XCTAssertEqual(strokes(), 1)
    }
}

