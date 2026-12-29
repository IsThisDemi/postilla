import Foundation

/// Which part of the source each spot of the PDF comes from, in reading order.
/// Positions are pages (from 0) plus how far down the page (0 to 1).
struct SourceMap {
    private(set) var positions: [Double] = []
    /// UTF-16 offsets in the source, never decreasing.
    private(set) var offsets: [Int] = []

    /// Between two known lines: how far (0 to 1) from the first to the second.
    struct Place: Equatable {
        let from: Int
        let to: Int
        let fraction: Double
    }

    /// - Parameters:
    ///   - lines: position and source offset of every line, in page order.
    ///   - pageCount: pages in the PDF.
    ///   - length: length of the source, in UTF-16 units.
    init(lines: [(position: Double, offset: Int)], pageCount: Int, length: Int) {
        positions = [0]
        offsets = [0]
        // Page headers, an outline or notes show text written elsewhere in the
        // source: only the lines that follow each other are kept.
        for i in Self.longestRun(lines.map(\.offset)) where lines[i].offset <= length {
            if lines[i].position > positions[positions.count - 1] {
                positions.append(lines[i].position)
                offsets.append(lines[i].offset)
            }
        }
        if Double(pageCount) > positions[positions.count - 1] {
            positions.append(Double(pageCount))
            offsets.append(length)
        }
    }

    /// The source shown at `position`.
    func place(at position: Double) -> Place {
        // First known line after `position`.
        var lo = 0, hi = positions.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if positions[mid] > position { hi = mid } else { lo = mid + 1 }
        }
        guard lo > 0 else { return Place(from: offsets[0], to: offsets[0], fraction: 0) }
        guard lo < positions.count else { return Place(from: offsets[lo - 1], to: offsets[lo - 1], fraction: 0) }
        let start = positions[lo - 1], end = positions[lo]
        return Place(from: offsets[lo - 1], to: offsets[lo], fraction: (position - start) / (end - start))
    }

    /// Indices of the longest subsequence of `values` that never decreases.
    static func longestRun(_ values: [Int]) -> [Int] {
        // tails[n]: index of the smallest value ending a run of n + 1 values.
        var tails: [Int] = []
        var previous = [Int](repeating: -1, count: values.count)
        for (i, value) in values.enumerated() {
            var lo = 0, hi = tails.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if values[tails[mid]] > value { hi = mid } else { lo = mid + 1 }
            }
            if lo > 0 { previous[i] = tails[lo - 1] }
            if lo == tails.count { tails.append(i) } else { tails[lo] = i }
        }
        var run: [Int] = []
        var i = tails.last ?? -1
        while i >= 0 {
            run.append(i)
            i = previous[i]
        }
        return run.reversed()
    }
}
