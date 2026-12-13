import Foundation
import TypstBridge

/// Typst syntax highlighting, computed by the engine bundled with the app
/// (the same one used by Typst editors).
enum TypstSyntax {
    /// Categories, in the same order as `Tag::LIST` in the Rust library.
    enum Category: Int {
        case comment, punctuation, escape, strong, emph, link, raw, label, ref, heading
        case listMarker, listTerm, mathDelimiter, mathOperator, mathGroupingParens
        case keyword, `operator`, number, string, function, interpolated, error
        case math = 99
    }

    struct Span {
        let range: NSRange
        let category: Category
    }

    /// Highlighted parts of the text, from outermost to innermost.
    /// Pure function: it can be called from any thread.
    static func spans(for text: String) -> [Span] {
        guard let raw = typst_bridge_highlight(text) else { return [] }
        defer { typst_bridge_string_free(raw) }
        guard let values = try? JSONDecoder().decode([Int].self, from: Data(bytes: raw, count: strlen(raw))) else { return [] }
        var out: [Span] = []
        out.reserveCapacity(values.count / 3)
        var i = 0
        while i + 2 < values.count {
            if let category = Category(rawValue: values[i + 2]), values[i + 1] > values[i] {
                out.append(Span(range: NSRange(location: values[i], length: values[i + 1] - values[i]), category: category))
            }
            i += 3
        }
        return out
    }
}
