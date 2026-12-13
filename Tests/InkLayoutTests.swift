import PDFKit
import PencilKit
import XCTest

final class InkLayoutTests: XCTestCase {
    func testNearbyStrokesFormOneGroupAndDistantOnesAnother() {
        let a = penStroke([CGPoint(x: 10, y: 10), CGPoint(x: 40, y: 12)])
        let b = penStroke([CGPoint(x: 44, y: 14), CGPoint(x: 70, y: 10)])      // touches a
        let c = penStroke([CGPoint(x: 300, y: 400), CGPoint(x: 330, y: 400)])  // far away
        let groups = InkLayout.clusters(of: [a, b, c])
        XCTAssertEqual(groups.map(\.count).sorted(), [1, 2])
    }

    func testPageDrawingPlacesInkAtItsCurrentOrigin() throws {
        let local = PKDrawing(strokes: [penStroke([CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 0)])])
        let ink = InkAnnotation(anchor: nil, page: 0, origin: .zero, drawing: local.dataRepresentation())
        let placements = [ink.id: InkPlacement(page: 0, origin: CGPoint(x: 100, y: 200), attached: true)]

        let drawing = InkLayout.pageDrawing(page: 0, ink: [ink], placements: placements)
        XCTAssertEqual(drawing.bounds.midX, local.bounds.midX + 100, accuracy: 0.5)
        XCTAssertEqual(drawing.bounds.midY, local.bounds.midY + 200, accuracy: 0.5)
        XCTAssertTrue(InkLayout.pageDrawing(page: 1, ink: [ink], placements: placements).strokes.isEmpty)
    }

    func testTopDownConversionRoundTrips() throws {
        let page = PDFPage()
        page.setBounds(CGRect(x: 0, y: 0, width: 300, height: 500), for: .mediaBox)
        let rect = CGRect(x: 20, y: 30, width: 100, height: 12)
        let topDown = InkLayout.toTopDown(rect, on: page)
        XCTAssertEqual(topDown.minY, 500 - rect.maxY, accuracy: 0.001)
        XCTAssertEqual(InkLayout.fromTopDown(topDown, on: page), rect)
    }

    func testNearestLinePrefersVerticalDistance() {
        let lines = [
            InkLayout.Line(range: 0..<10, rect: CGRect(x: 0, y: 100, width: 300, height: 12)),
            InkLayout.Line(range: 10..<20, rect: CGRect(x: 0, y: 140, width: 300, height: 12)),
        ]
        // Far to the right of the first line (in the margin) but at its height.
        let nearest = InkLayout.nearestLine(to: CGPoint(x: 420, y: 106), in: lines)
        XCTAssertEqual(nearest?.range, 0..<10)
    }

    func testEraserHitsOnlyTheStrokesItTouches() {
        let drawing = PKDrawing(strokes: [
            penStroke([CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 10)]),
            penStroke([CGPoint(x: 10, y: 40), CGPoint(x: 60, y: 40)]),
        ])
        XCTAssertEqual(InkLayout.strokes(of: drawing, hitAt: CGPoint(x: 35, y: 12)), [0])
        XCTAssertEqual(InkLayout.strokes(of: drawing, hitAt: CGPoint(x: 35, y: 25)), [])
        XCTAssertEqual(InkLayout.strokes(of: drawing, hitAt: CGPoint(x: 62, y: 41)), [1])
    }

    func testMouseStrokesUseTheChosenTool() throws {
        var tool = InkTool()
        tool.kind = .marker
        tool.markerColor = .green
        let stroke = try XCTUnwrap(tool.stroke(through: [CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 0)]))
        XCTAssertEqual(stroke.ink.inkType, .marker)
        XCTAssertNotNil(tool.stroke(through: [CGPoint(x: 5, y: 5)]), "a click leaves a dot")
        tool.kind = .eraser
        XCTAssertNil(tool.stroke(through: [CGPoint(x: 0, y: 0), CGPoint(x: 9, y: 9)]))
    }
}

