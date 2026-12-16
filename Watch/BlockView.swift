import SwiftUI
import UIKit

/// One block of the document, drawn as text that wraps to the screen.
struct BlockView: View {
    let block: ReadingBlock
    var topLevel = false

    var body: some View {
        switch block {
        case .text(let kind, let align, let lines):
            Text(Styled.text(lines, base: kind == .caption ? .footnote : .body))
                .foregroundStyle(kind == .caption ? .secondary : .primary)
                .multilineTextAlignment(align)
                .frame(maxWidth: .infinity, alignment: align.frame)
                .fixedSize(horizontal: false, vertical: true)

        case .heading(let level, let lines):
            Text(Styled.text(lines, base: level <= 1 ? .title3 : (level == 2 ? .headline : .subheadline), bold: true))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, topLevel ? 6 : 2)
                .accessibilityAddTraits(.isHeader)

        case .math(let rows, let linear, let number):
            MathView(rows: rows, linear: linear, number: number)

        case .list(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items.indices, id: \.self) { i in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(Styled.text([items[i].marker], base: .body))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(items[i].blocks.indices, id: \.self) { j in
                                BlockView(block: items[i].blocks[j])
                            }
                        }
                    }
                }
            }

        case .table(let columns, let bordered, let cells):
            if RecordsView.tooWide(columns: columns, cells: cells) {
                RecordsView(cells: cells)
            } else {
                TableView(columns: columns, bordered: bordered, cells: cells)
            }

        case .code(let lines):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(Styled.text(lines, base: .footnote, mono: true))
                    .fixedSize()
                    .padding(8)
            }
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

        case .box(let fill, let bar, let border, let blocks):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(blocks.indices, id: \.self) { i in
                    BlockView(block: blocks[i])
                }
            }
            .padding(.vertical, 8)
            .padding(.trailing, 8)
            .padding(.leading, bar == nil ? 8 : 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
                shape.fill(fill ?? .clear)
                    .overlay(alignment: .leading) {
                        if let bar { Rectangle().fill(bar).frame(width: 3) }
                    }
                    .clipShape(shape)
                    .overlay {
                        if let border { shape.strokeBorder(border.opacity(0.8), lineWidth: 1) }
                    }
            }

        case .rule:
            Divider()

        case .image(let data, let width, let alt):
            if let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(3)
                    // Images are drawn for paper: keep them on white.
                    .background(.white, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .containerRelativeFrame(.horizontal) { length, _ in length * max(0.5, width) }
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(alt ?? "Image")
            }

        case .placeholder(let what):
            Label(what, systemImage: "scribble.variable")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(8)
                .frame(maxWidth: .infinity)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

        case .page(let n):
            HStack(spacing: 6) {
                line
                Text("\(n)").font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                line
            }
            .accessibilityLabel("Page \(n)")
        }
    }

    private var line: some View {
        Rectangle().fill(.quaternary).frame(height: 1)
    }
}

private extension TextAlignment {
    var frame: Alignment {
        switch self {
        case .center: .center
        case .trailing: .trailing
        default: .leading
        }
    }
}

/// A table: columns side by side when they fit, scrolled sideways when not.
private struct TableView: View {
    let columns: Int
    let bordered: Bool
    let cells: [ReadingCell]

    var body: some View {
        let rows = (cells.map(\.y).max() ?? -1) + 1
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(0..<rows, id: \.self) { y in
                    GridRow {
                        ForEach(cells.filter { $0.y == y }.sorted { $0.x < $1.x }.indices, id: \.self) { i in
                            let cell = cells.filter { $0.y == y }.sorted { $0.x < $1.x }[i]
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(cell.blocks.indices, id: \.self) { j in
                                    BlockView(block: cell.blocks[j])
                                }
                            }
                            .font(.footnote)
                            .fixedSize()
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .background(y == 0 && bordered ? Color.white.opacity(0.08) : .clear)
                            .overlay {
                                if bordered { Rectangle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5) }
                            }
                            .gridCellColumns(max(1, cell.span))
                        }
                    }
                    if !bordered && y == 0 && rows > 1 {
                        Divider().gridCellUnsizedAxes(.horizontal)
                    }
                }
            }
        }
    }
}

/// A wide table on a narrow screen: one card per row, its first cell as the
/// title and the others under the column headings.
private struct RecordsView: View {
    let cells: [ReadingCell]

    /// Whether the columns side by side would need more than the screen.
    static func tooWide(columns: Int, cells: [ReadingCell]) -> Bool {
        if columns > 2 { return true }
        var widest: [Int: Int] = [:]
        for cell in cells where cell.span == 1 {
            let longest = cell.blocks.map(\.plainText).flatMap { $0.split(separator: " ") }.count > 3
                ? 22 : cell.blocks.map(\.plainText.count).max() ?? 0
            widest[cell.x] = max(widest[cell.x] ?? 0, longest)
        }
        return widest.values.reduce(0, +) > 22 || cells.contains { $0.blocks.contains { !$0.isText } }
    }

    var body: some View {
        let rows = Dictionary(grouping: cells, by: \.y).mapValues { $0.sorted { $0.x < $1.x } }
        // The first row names the columns when it's all in bold.
        let first = rows[0] ?? []
        let hasHeader = rows.count > 1 && !first.isEmpty && first.allSatisfy { $0.blocks.allSatisfy(\.isBold) }
        let header = hasHeader ? first : []
        VStack(alignment: .leading, spacing: 6) {
            ForEach(rows.keys.sorted().filter { $0 > 0 || !hasHeader }, id: \.self) { y in
                let row = rows[y] ?? []
                VStack(alignment: .leading, spacing: 3) {
                    if let first = row.first {
                        CellBlocks(blocks: first.blocks).font(.headline)
                    }
                    ForEach(row.dropFirst().indices, id: \.self) { i in
                        let cell = row[i]
                        VStack(alignment: .leading, spacing: 0) {
                            if let label = header.first(where: { $0.x == cell.x }) {
                                Text(label.blocks.map(\.plainText).joined(separator: " "))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            CellBlocks(blocks: cell.blocks)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
        }
    }
}

private struct CellBlocks: View {
    let blocks: [ReadingBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(blocks.indices, id: \.self) { i in
                BlockView(block: blocks[i])
            }
        }
    }
}

/// Spans turned into styled text.
enum Styled {
    static func text(_ lines: [ReadingLine], base: Font.TextStyle, bold: Bool = false, mono: Bool = false) -> AttributedString {
        var out = AttributedString()
        for (i, line) in lines.enumerated() {
            if i > 0 { out.append(AttributedString("\n")) }
            for span in line {
                var piece = AttributedString(span.text)
                var font = Font.system(base, design: mono || span.mono ? .monospaced : .default)
                if bold || span.bold { font = font.bold() }
                if span.italic { font = font.italic() }
                piece.font = font
                if let color = span.color { piece.foregroundColor = span.dim ? color.opacity(0.6) : color }
                else if span.dim { piece.foregroundColor = Color.secondary }
                if let bg = span.background { piece.backgroundColor = bg }
                if span.underline { piece.underlineStyle = .single }
                if span.strike { piece.strikethroughStyle = .single }
                out.append(piece)
            }
        }
        return out
    }
}
