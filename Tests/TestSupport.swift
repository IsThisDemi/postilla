import Foundation
import PDFKit
import PencilKit
import XCTest

/// A temporary project folder with one Typst document, removed after the test.
final class TemporaryProject {
    let root: URL
    let document: URL

    init(source: String, name: String = "notes.typ") throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PostillaTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        document = root.appendingPathComponent(name)
        try source.write(to: document, atomically: true, encoding: .utf8)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }
}

/// A small but realistic Typst document: several paragraphs over more than one page.
enum SampleDocument {
    static let fixedPoint = "The key idea is that the iteration converges when the map pulls points closer together."
    static let newton = "Near a simple root the method converges quadratically and the number of correct digits roughly doubles at every step."
    static let stopping = "Always combine a tolerance on the step with a maximum number of iterations."

    static var source: String {
        let filler = (1...6).map { i in
            "Paragraph \(i) of background material, written only to take up space on the page and push the next sections further down."
        }.joined(separator: "\n\n")
        return """
        #set page(width: 12cm, height: 12cm, margin: 1cm)
        #set text(size: 10pt)

        = Fixed-point iteration

        Many equations can be rewritten as a fixed-point problem. \(fixedPoint) Every step shrinks the error by a constant factor.

        = Newton's method

        Newton's method follows the tangent line down to the axis. \(newton) It needs a good starting point.

        \(filler)

        = Stopping criteria

        \(stopping) Neither test alone is safe.
        """
    }
}

/// Builds page texts the way the app does, straight from strings.
func pageTexts(_ strings: [String]) -> [PageText] {
    strings.enumerated().map { PageText(index: $0.offset, string: $0.element) }
}

/// Anchor for the first occurrence of `text` on page `index` of `strings`.
func anchor(for text: String, onPage index: Int = 0, of strings: [String],
            file: StaticString = #filePath, line: UInt = #line) throws -> TextAnchor {
    let page = PageText(index: index, string: strings[index])
    let range = (strings[index] as NSString).range(of: text)
    XCTAssertNotEqual(range.location, NSNotFound, "text not on page", file: file, line: line)
    let normalized = try XCTUnwrap(page.normalizedRange(for: range), file: file, line: line)
    return AnchorEngine.makeAnchor(page: page, range: normalized)
}

/// Text that a resolution points to.
func resolvedText(_ resolution: AnchorResolution, in strings: [String]) -> String? {
    guard let range = resolution.pageRange, strings.indices.contains(resolution.page) else { return nil }
    return (strings[resolution.page] as NSString).substring(with: range)
}

/// A pen stroke through the given points (page coordinates, y pointing down).
func penStroke(_ points: [CGPoint], width: CGFloat = 3) -> PKStroke {
    let controlPoints = points.enumerated().map { i, p in
        PKStrokePoint(location: p, timeOffset: Double(i) * 0.01, size: CGSize(width: width, height: width),
                      opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
    }
    return PKStroke(ink: PKInk(.pen, color: .red), path: PKStrokePath(controlPoints: controlPoints, creationDate: Date()))
}

extension XCTestCase {
    /// Waits on the main actor until `condition` holds, failing after `timeout` seconds.
    @MainActor
    func waitUntil(timeout: TimeInterval = 15, _ message: String = "condition not met in time",
                   file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail(message, file: file, line: line)
                return
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
    }
}
