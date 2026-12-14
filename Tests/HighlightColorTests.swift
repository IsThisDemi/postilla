import XCTest

final class HighlightColorTests: XCTestCase {
    func testReadyMadeColorsAreSavedByName() throws {
        let data = try JSONEncoder().encode([HighlightColor.yellow, .purple])
        XCTAssertEqual(String(data: data, encoding: .utf8), #"["yellow","purple"]"#)
        XCTAssertEqual(try JSONDecoder().decode([HighlightColor].self, from: data), [.yellow, .purple])
    }

    func testCustomColorsAreSavedAsHex() throws {
        let color = try XCTUnwrap(HighlightColor(rawValue: "#7b61ff"))
        XCTAssertEqual(color, .custom("#7B61FF"))
        let data = try JSONEncoder().encode(color)
        XCTAssertEqual(String(data: data, encoding: .utf8), "\"#7B61FF\"")
        XCTAssertEqual(try JSONDecoder().decode(HighlightColor.self, from: data), color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        color.platformColor.usingColorSpace(.sRGB)?.getRed(&r, green: &g, blue: &b, alpha: nil)
        XCTAssertEqual(Int((r * 255).rounded()), 0x7B)
        XCTAssertEqual(Int((g * 255).rounded()), 0x61)
        XCTAssertEqual(Int((b * 255).rounded()), 0xFF)
    }

    func testUnknownColorsAreRejected() {
        XCTAssertNil(HighlightColor(rawValue: "teal"))
        XCTAssertNil(HighlightColor(rawValue: "#12345"))
        XCTAssertNil(HighlightColor(rawValue: "#GGGGGG"))
    }

    func testAnnotationWithAnUnknownColorFallsBackToYellow() throws {
        let json = #"{"id":"a1","kind":"highlight","color":"teal","anchor":{"text":"x","page_hint":0,"prefix":"","suffix":""},"body":""}"#
        let annotation = try JSONDecoder().decode(StudyAnnotation.self, from: Data(json.utf8))
        XCTAssertEqual(annotation.color, .yellow)
    }

    func testRecentCustomColorsAreKeptNewestFirst() {
        var saved = ""
        for hex in ["#111111", "#222222", "#111111", "#333333", "#444444"] {
            saved = HighlightColor.remembering(.custom(hex), in: saved)
        }
        XCTAssertEqual(saved, "#444444,#333333,#111111")
        XCTAssertEqual(HighlightColor.remembering(.green, in: saved), saved, "ready-made colors aren't remembered")
        XCTAssertEqual(HighlightColor.palette(recent: saved).count, 6 + 3)
    }
}
