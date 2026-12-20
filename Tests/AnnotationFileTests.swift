import XCTest

final class AnnotationFileTests: XCTestCase {
    private func sampleAnchor() -> TextAnchor {
        let page = PageText(index: 0, string: "Some text before. The highlighted sentence. Some text after.")
        return AnchorEngine.makeAnchor(page: page, range: 15..<38)
    }

    func testSidecarLivesNextToTheDocument() {
        let doc = URL(fileURLWithPath: "/tmp/course/notes.typ")
        XCTAssertEqual(AnnotationFile.url(for: doc).path, "/tmp/course/notes.postilla.json")
    }

    func testSaveAndLoadRoundTrip() throws {
        let project = try TemporaryProject(source: "Hello")
        var note = StudyAnnotation(kind: .note, color: .green, anchor: sampleAnchor(), body: "Remember this")
        note.resolvedPage = 0
        let ink = InkAnnotation(anchor: sampleAnchor(), page: 0, origin: CGPoint(x: 12, y: 34), drawing: Data([1, 2, 3]))
        try AnnotationFile(annotations: [note], ink: [ink]).save(for: project.document)

        let loaded = AnnotationFile.load(for: project.document)
        XCTAssertEqual(loaded.annotations, [note])
        XCTAssertEqual(loaded.ink, [ink])
    }

    func testMissingSidecarLoadsEmpty() throws {
        let project = try TemporaryProject(source: "Hello")
        let loaded = AnnotationFile.load(for: project.document)
        XCTAssertTrue(loaded.annotations.isEmpty)
        XCTAssertTrue(loaded.ink.isEmpty)
    }

    func testLegacyWatcherFileIsMigrated() throws {
        let project = try TemporaryProject(source: "Hello")
        let legacy = project.document.deletingPathExtension().appendingPathExtension("watcher.json")
        let json = """
        {"version": 1, "annotations": [{"id": "abc12345", "kind": "highlight", "color": "yellow",
          "created_at": "2026-12-01T10:00:00Z",
          "anchor": {"text": "Thehighlightedsentence.", "page_hint": 0, "prefix": "", "suffix": ""}}]}
        """
        try json.write(to: legacy, atomically: true, encoding: .utf8)

        let loaded = AnnotationFile.load(for: project.document)
        XCTAssertEqual(loaded.annotations.map(\.id), ["abc12345"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: AnnotationFile.url(for: project.document).path))
    }

    func testDecodingToleratesMissingOptionalFields() throws {
        // Written by an older version: no "ink" list, no note body, no resolved page.
        let json = """
        {"annotations": [{"id": "abc12345", "kind": "note", "color": "blue",
          "anchor": {"text": "x", "page_hint": 2, "prefix": "", "suffix": ""}}]}
        """
        let file = try JSONDecoder().decode(AnnotationFile.self, from: Data(json.utf8))
        XCTAssertEqual(file.annotations.count, 1)
        XCTAssertEqual(file.annotations[0].body, "")
        XCTAssertEqual(file.annotations[0].anchor.pageHint, 2)
        XCTAssertTrue(file.ink.isEmpty)
    }

    func testSnakeCaseKeysOnDisk() throws {
        let project = try TemporaryProject(source: "Hello")
        try AnnotationFile(annotations: [StudyAnnotation(kind: .highlight, color: .pink, anchor: sampleAnchor())])
            .save(for: project.document)
        let text = try String(contentsOf: AnnotationFile.url(for: project.document), encoding: .utf8)
        XCTAssertTrue(text.contains("\"page_hint\""))
        XCTAssertTrue(text.contains("\"created_at\""))
    }

    func testMergeKeepsWhatEachSideChanged() {
        let anchor = sampleAnchor()
        let a = StudyAnnotation(kind: .highlight, color: .yellow, anchor: anchor)
        let b = StudyAnnotation(kind: .highlight, color: .green, anchor: anchor)
        let c = StudyAnnotation(kind: .highlight, color: .blue, anchor: anchor)
        let base = AnnotationFile(annotations: [a, b, c])

        // Here: a recolored, c removed, d added.
        var a2 = a
        a2.color = .pink
        let d = StudyAnnotation(kind: .note, color: .orange, anchor: anchor, body: "mine")
        let mine = AnnotationFile(annotations: [a2, b, d])
        // The other app: a note on b, e added. Where c was found doesn't count as a change.
        var b2 = b
        b2.body = "theirs"
        b2.kind = .note
        var c2 = c
        c2.resolvedPage = 3
        let e = StudyAnnotation(kind: .highlight, color: .purple, anchor: anchor)
        let theirs = AnnotationFile(annotations: [a, b2, c2, e])

        let merged = AnnotationFile.merged(base: base, mine: mine, theirs: theirs)
        XCTAssertEqual(merged.annotations.map(\.id), [a.id, b.id, e.id, d.id])
        XCTAssertEqual(merged.annotations[0].color, .pink)
        XCTAssertEqual(merged.annotations[1].body, "theirs")
    }

    func testMergeWhenBothChangedTheSameAnnotation() {
        let anchor = sampleAnchor()
        let a = StudyAnnotation(kind: .highlight, color: .yellow, anchor: anchor)
        let b = StudyAnnotation(kind: .highlight, color: .green, anchor: anchor)
        var mineA = a
        mineA.color = .pink
        var theirA = a
        theirA.color = .blue
        // Removed there and untouched here: gone. Changed on both sides: this side wins.
        let merged = AnnotationFile.merged(base: AnnotationFile(annotations: [a, b]),
                                           mine: AnnotationFile(annotations: [mineA, b]),
                                           theirs: AnnotationFile(annotations: [theirA]))
        XCTAssertEqual(merged.annotations.map(\.color), [.pink])
    }
}
