import PencilKit
import XCTest

final class StraightLineTests: XCTestCase {
    func testNearlyFlatLinesSnapFlat() {
        let start = CGPoint(x: 10, y: 10)
        let end = StraightLine.snapped(CGPoint(x: 210, y: 17), from: start)   // about 2°
        XCTAssertEqual(end.y, 10, accuracy: 0.001)
        XCTAssertEqual(end.x, 10 + hypot(200, 7), accuracy: 0.001)
    }

    func testNearlyDiagonalLinesSnapTo45Degrees() {
        let start = CGPoint.zero
        let end = StraightLine.snapped(CGPoint(x: 100, y: 105), from: start)
        XCTAssertEqual(end.x, end.y, accuracy: 0.001)
    }

    func testOtherAnglesStayAsDrawn() {
        let end = CGPoint(x: 100, y: 30)   // about 17°
        XCTAssertEqual(StraightLine.snapped(end, from: .zero), end)
    }

    func testLineIsEvenAndKeepsTheLook() {
        let stroke = StraightLine.stroke(from: CGPoint(x: 0, y: 5), to: CGPoint(x: 40, y: 5),
                                         ink: PKInk(.pen, color: .black), size: CGSize(width: 3, height: 3), force: 0.4)
        let points = Array(stroke.path)
        XCTAssertEqual(points.count, 21)
        XCTAssertEqual(points.first?.location, CGPoint(x: 0, y: 5))
        XCTAssertEqual(points.last?.location, CGPoint(x: 40, y: 5))
        XCTAssertTrue(points.allSatisfy { $0.location.y == 5 && $0.size.width == 3 && $0.force == 0.4 })
        XCTAssertEqual(StraightLine.look(of: stroke)?.size.width, 3)
    }
}
