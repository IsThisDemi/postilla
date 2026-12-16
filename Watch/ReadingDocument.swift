import SwiftUI

/// A document as the iPhone sends it: blocks of styled text, already laid
/// out for reading (see `lectern::json` in the Typst bridge).
struct ReadingDocument: Decodable {
    let pages: Int
    let blocks: [ReadingBlock]
}

struct ReadingSpan: Decodable, Hashable {
    let text: String
    let flags: String
    let color: Color?
    let background: Color?

    enum CodingKeys: String, CodingKey { case s, f, c, g }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .s)
        flags = try c.decodeIfPresent(String.self, forKey: .f) ?? ""
        color = try c.decodeIfPresent(String.self, forKey: .c).flatMap(Color.init(hex:))
        background = try c.decodeIfPresent(String.self, forKey: .g).flatMap(Color.init(hex:))
    }

    var bold: Bool { flags.contains("b") }
    var italic: Bool { flags.contains("i") }
    var mono: Bool { flags.contains("m") }
    var underline: Bool { flags.contains("u") }
    var strike: Bool { flags.contains("s") }
    var dim: Bool { flags.contains("d") }
}

typealias ReadingLine = [ReadingSpan]

struct ReadingListItem: Decodable {
    let marker: ReadingLine
    let blocks: [ReadingBlock]
    enum CodingKeys: String, CodingKey { case marker = "m", blocks = "b" }
}

struct ReadingCell: Decodable {
    let x: Int
    let y: Int
    let span: Int
    let blocks: [ReadingBlock]
    enum CodingKeys: String, CodingKey { case x, y, span = "w", blocks = "b" }
}

indirect enum ReadingBlock: Decodable {
    enum Kind { case paragraph, caption }

    case text(Kind, TextAlignment, [ReadingLine])
    case heading(level: Int, [ReadingLine])
    case math(rows: [ReadingLine], linear: ReadingLine, number: String?)
    case list([ReadingListItem])
    case table(columns: Int, bordered: Bool, cells: [ReadingCell])
    case code([ReadingLine])
    case box(fill: Color?, bar: Color?, border: Color?, blocks: [ReadingBlock])
    case rule
    case image(Data, width: Double, alt: String?)
    case placeholder(String)
    case page(Int)

    enum CodingKeys: String, CodingKey {
        case t, a, l, lines, rows, lin, n, items, cols, bord, cells, fill, bar, border, b, png, w, alt, s
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let color = { (key: CodingKeys) in try c.decodeIfPresent(String.self, forKey: key).flatMap(Color.init(hex:)) }
        switch try c.decode(String.self, forKey: .t) {
        case "h":
            self = .heading(level: try c.decodeIfPresent(Int.self, forKey: .l) ?? 1,
                            try c.decode([ReadingLine].self, forKey: .lines))
        case "p", "c":
            let align: TextAlignment = switch try c.decodeIfPresent(String.self, forKey: .a) {
            case "c": .center
            case "r": .trailing
            default: .leading
            }
            let kind: Kind = try c.decode(String.self, forKey: .t) == "c" ? .caption : .paragraph
            self = .text(kind, align, try c.decode([ReadingLine].self, forKey: .lines))
        case "m":
            self = .math(rows: try c.decode([ReadingLine].self, forKey: .rows),
                         linear: try c.decodeIfPresent(ReadingLine.self, forKey: .lin) ?? [],
                         number: try c.decodeIfPresent(String.self, forKey: .n))
        case "list":
            self = .list(try c.decode([ReadingListItem].self, forKey: .items))
        case "table":
            self = .table(columns: try c.decode(Int.self, forKey: .cols),
                          bordered: try c.decodeIfPresent(Bool.self, forKey: .bord) ?? false,
                          cells: try c.decode([ReadingCell].self, forKey: .cells))
        case "code":
            self = .code(try c.decode([ReadingLine].self, forKey: .lines))
        case "box":
            self = .box(fill: try color(.fill), bar: try color(.bar), border: try color(.border),
                        blocks: try c.decode([ReadingBlock].self, forKey: .b))
        case "img":
            let data = Data(base64Encoded: try c.decode(String.self, forKey: .png)) ?? Data()
            self = .image(data, width: try c.decodeIfPresent(Double.self, forKey: .w) ?? 1,
                          alt: try c.decodeIfPresent(String.self, forKey: .alt))
        case "ph":
            self = .placeholder(try c.decodeIfPresent(String.self, forKey: .s) ?? "")
        case "pg":
            self = .page(try c.decode(Int.self, forKey: .n))
        default:
            self = .rule
        }
    }

    /// Text or a heading, as opposed to boxes, lists, formulas and images.
    var isText: Bool {
        switch self {
        case .text, .heading: true
        default: false
        }
    }

    /// Text entirely in bold (the heading row of a table, for one).
    var isBold: Bool {
        switch self {
        case .heading: true
        case .text(_, _, let lines): lines.allSatisfy { $0.allSatisfy { $0.bold || $0.text.trimmingCharacters(in: .whitespaces).isEmpty } }
        default: false
        }
    }

    /// Plain text of the first lines, for titles in the contents.
    var plainText: String {
        switch self {
        case .text(_, _, let lines), .heading(_, let lines), .code(let lines):
            lines.map { $0.map(\.text).joined() }.joined(separator: " ")
        default: ""
        }
    }
}

/// What the reader scrolls through: the document's blocks, with long lists
/// split into one row per item so the reading position stays precise.
struct ReadingLayout {
    struct Row: Identifiable {
        let id: Int
        let block: ReadingBlock
        /// Page of the PDF the row is on, from 1.
        let page: Int
    }

    struct Heading: Identifiable {
        let id: Int
        let row: Int
        let level: Int
        let title: String
        /// The heading as written, with its colors and labels.
        let lines: [ReadingLine]
        let page: Int
    }

    let rows: [Row]
    let headings: [Heading]
    let pages: Int

    init(_ document: ReadingDocument) {
        var rows: [Row] = []
        var headings: [Heading] = []
        var page = 1
        func add(_ block: ReadingBlock) {
            let row = rows.count
            rows.append(Row(id: row, block: block, page: page))
            func collect(_ block: ReadingBlock) {
                switch block {
                case .heading(let level, let lines):
                    let title = block.plainText.trimmingCharacters(in: .whitespaces)
                    if !title.isEmpty {
                        headings.append(Heading(id: headings.count, row: row, level: level, title: title,
                                                lines: lines, page: page))
                    }
                case .box(_, _, _, let inner): inner.forEach(collect)
                default: break
                }
            }
            collect(block)
        }
        for block in document.blocks {
            switch block {
            case .page(let n):
                page = n
                add(block)
            case .list(let items) where items.count > 1:
                items.forEach { add(.list([$0])) }
            default:
                add(block)
            }
        }
        self.rows = rows
        self.headings = headings
        self.pages = max(document.pages, page)
    }

    /// The heading whose section contains `row`.
    func section(of row: Int) -> Heading? {
        headings.last { $0.row <= row }
    }
}

extension Color {
    init?(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(red: Double(value >> 16 & 0xFF) / 255,
                  green: Double(value >> 8 & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }
}
