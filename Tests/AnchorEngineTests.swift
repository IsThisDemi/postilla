import XCTest

final class AnchorEngineTests: XCTestCase {
    private let intro = "Fixed-point iteration rewrites the equation as x = g(x) and repeats the map from a starting guess."
    private let key = "The iteration converges when the map pulls points closer together near the fixed point."
    private let bound = "The error bound tells you in advance how many steps you need for a given accuracy."
    private let newton = "Newton's method follows the tangent line down to the axis and converges quadratically."

    private var original: [String] {
        ["\(intro) \(key) \(bound)", newton]
    }

    func testNormalizationIgnoresWhitespaceAndLineEndHyphens() {
        let page = PageText(index: 0, string: "Conver-\ngence  is\tfast\nhere")
        XCTAssertEqual(String(decoding: page.units, as: UTF16.self), "Convergenceisfasthere")
        XCTAssertEqual(page.origin.count, page.units.count)
    }

    func testFreshAnchorResolvesExactly() throws {
        let strings = original
        let a = try anchor(for: key, of: strings)
        let r = AnchorEngine.resolve(a, in: pageTexts(strings))
        XCTAssertEqual(r.status, .exact)
        XCTAssertEqual(r.page, 0)
        XCTAssertEqual(resolvedText(r, in: strings), key)
    }

    func testUnrelatedEditKeepsExactMatch() throws {
        let a = try anchor(for: bound, of: original)
        let edited = ["A new opening sentence added later. \(intro) \(key) \(bound)", newton]
        let r = AnchorEngine.resolve(a, in: pageTexts(edited))
        XCTAssertEqual(r.status, .exact)
        XCTAssertEqual(resolvedText(r, in: edited), bound)
    }

    func testRewordedTextIsFoundFuzzily() throws {
        let a = try anchor(for: bound, of: original)
        let reworded = "The error bound tells you in advance how many iterations you will need to reach a given accuracy."
        let edited = ["\(intro) \(key) \(reworded)", newton]
        let r = AnchorEngine.resolve(a, in: pageTexts(edited))
        XCTAssertEqual(r.status, .fuzzy)
        XCTAssertGreaterThanOrEqual(r.score, AnchorEngine.minimumScore)
        let text = try XCTUnwrap(resolvedText(r, in: edited))
        XCTAssertTrue(text.hasPrefix("The error bound"), "match should start where the annotation started: \(text)")
        XCTAssertTrue(text.hasSuffix("accuracy."), "match should end where the annotation ended: \(text)")
    }

    func testAnnotationFollowsTextToAnotherPage() throws {
        let a = try anchor(for: key, of: original)
        let edited = ["A whole new first page full of other material.", "\(intro) \(key) \(bound)", newton]
        let r = AnchorEngine.resolve(a, in: pageTexts(edited))
        XCTAssertEqual(r.status, .exact)
        XCTAssertEqual(r.page, 1)
        XCTAssertEqual(resolvedText(r, in: edited), key)
    }

    func testDeletedTextIsReportedAsNotFound() throws {
        let a = try anchor(for: key, of: original)
        let edited = ["\(intro) \(bound)", newton]
        let r = AnchorEngine.resolve(a, in: pageTexts(edited))
        XCTAssertEqual(r.status, .notFound)
        XCTAssertNil(r.pageRange)
    }

    func testRepeatedTextResolvesToTheOccurrenceWithMatchingContext() throws {
        let repeated = "See the definition above."
        let strings = ["First topic: contraction maps. \(repeated) Second topic: tangent lines. \(repeated) Done."]
        let page = PageText(index: 0, string: strings[0])
        let ns = strings[0] as NSString
        let first = ns.range(of: repeated)
        let second = ns.range(of: repeated, range: NSRange(location: first.upperBound, length: ns.length - first.upperBound))
        let a = AnchorEngine.makeAnchor(page: page, range: try XCTUnwrap(page.normalizedRange(for: second)))

        let r = AnchorEngine.resolve(a, in: pageTexts(strings))
        XCTAssertEqual(r.status, .exact)
        XCTAssertEqual(r.pageRange, second)
    }

    func testChangingCaseKeepsTheWholeWord() throws {
        // "Many equations" becomes "In practice, many equations": the
        // highlight must cover "many equations", not "any equations".
        let opening = "Many equations can be rewritten as a fixed-point problem and solved by iteration."
        let strings = ["Fixed-point iteration, a short introduction for the exam. \(opening) \(key)"]
        let a = try anchor(for: "Many equations", of: strings)
        let edited = ["Fixed-point iteration, a short introduction for the exam. In practice, many equations can be rewritten as a fixed-point problem and solved by iteration. \(key)"]
        let r = AnchorEngine.resolve(a, in: pageTexts(edited))
        XCTAssertEqual(r.status, .fuzzy)
        XCTAssertEqual(resolvedText(r, in: edited), "many equations")
    }
}

