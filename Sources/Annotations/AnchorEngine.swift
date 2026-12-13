import Foundation
import PDFKit

/// A page's text in "normalized" form: only the visible characters
/// (no spaces, line breaks or hyphenation hyphens), each with its
/// position in the PDFKit page string.
struct PageText {
    let index: Int
    /// Normalized UTF-16 units.
    let units: [UInt16]
    /// For each normalized unit, its index in the page string.
    let origin: [Int]

    static let ignored: Set<UInt16> = [0x20, 0x09, 0x0A, 0x0D, 0xA0, 0x202F, 0x200B, 0xAD, 0xFEFF]
    static let hyphens: Set<UInt16> = [0x2D, 0x2010]

    init(index: Int, string: String) {
        self.index = index
        let raw = Array(string.utf16)
        var units: [UInt16] = []
        var origin: [Int] = []
        units.reserveCapacity(raw.count)
        origin.reserveCapacity(raw.count)
        for (i, u) in raw.enumerated() {
            if Self.ignored.contains(u) { continue }
            // Hyphenation hyphen at the end of a line: it depends on the layout,
            // not on the text, so it must not become part of the fingerprint.
            if Self.hyphens.contains(u), i + 1 < raw.count, raw[i + 1] == 0x0A || raw[i + 1] == 0x0D {
                continue
            }
            units.append(u)
            origin.append(i)
        }
        self.units = units
        self.origin = origin
    }

    /// Range in the page string that covers the normalized units
    /// `range` (including the spaces in between).
    func pageRange(for range: Range<Int>) -> NSRange? {
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= origin.count else { return nil }
        let start = origin[range.lowerBound]
        let end = origin[range.upperBound - 1] + 1
        return NSRange(location: start, length: end - start)
    }

    /// Normalized units that fall within `range` of the page string.
    func normalizedRange(for range: NSRange) -> Range<Int>? {
        let lo = range.location, hi = range.location + range.length
        guard let first = origin.firstIndex(where: { $0 >= lo }) else { return nil }
        var last = first
        while last < origin.count, origin[last] < hi { last += 1 }
        return last > first ? first..<last : nil
    }
}

extension PDFDocument {
    func pageTexts() -> [PageText] {
        (0..<pageCount).map { i in
            PageText(index: i, string: page(at: i)?.string ?? "")
        }
    }
}

/// Where an annotation ended up in the compiled document.
struct AnchorResolution: Hashable {
    enum Status: String { case exact, fuzzy, notFound }

    var status: Status
    var score: Double
    var page: Int
    /// Range in the page string (for `PDFPage.selection(for:)`).
    var pageRange: NSRange?

    static let notFound = AnchorResolution(status: .notFound, score: 0, page: -1, pageRange: nil)
}

enum AnchorEngine {
    static let contextLength = 90
    static let minimumScore = 0.6

    /// Builds the fingerprint for the selected text.
    static func makeAnchor(page: PageText, range: Range<Int>) -> TextAnchor {
        let u = page.units
        let pre = max(0, range.lowerBound - contextLength)..<range.lowerBound
        let suf = range.upperBound..<min(u.count, range.upperBound + contextLength)
        return TextAnchor(
            text: string(u[range]),
            pageHint: page.index,
            prefix: string(u[pre]),
            suffix: string(u[suf])
        )
    }

    static func resolve(_ anchor: TextAnchor, in pages: [PageText]) -> AnchorResolution {
        let needle = Array(anchor.text.utf16)
        guard !needle.isEmpty, !pages.isEmpty else { return .notFound }
        let hint = min(max(anchor.pageHint, 0), pages.count - 1)
        let order = (0..<pages.count).sorted { (abs($0 - hint), $0) < (abs($1 - hint), $1) }

        // 1) Identical text: first the original page, then the nearby ones.
        //    If it appears more than once, the occurrence with the right context wins.
        for p in order {
            let hits = occurrences(of: needle, in: pages[p].units)
            guard !hits.isEmpty else { continue }
            let best = hits.max { contextScore(anchor, pages[p], $0, needle.count) < contextScore(anchor, pages[p], $1, needle.count) }!
            return resolution(.exact, 1, pages[p], best, needle.count)
        }

        var best: (page: Int, start: Int, length: Int, score: Double)?
        func consider(_ p: Int, _ start: Int, _ length: Int, _ score: Double) {
            let total = score - Double(min(abs(p - hint), 6)) * 0.015
            if best == nil || total > best!.score { best = (p, start, length, total) }
        }

        // 2) The text changed but the context did not: search before/after.
        let prefix = Array(anchor.prefix.utf16), suffix = Array(anchor.suffix.utf16)
        let prefixProbe = prefix.count >= 25 ? Array(prefix.suffix(40)) : []
        let suffixProbe = suffix.count >= 25 ? Array(suffix.prefix(40)) : []
        for p in order {
            let units = pages[p].units
            let starts = occurrences(of: prefixProbe, in: units).map { $0 + prefixProbe.count }
            let ends = occurrences(of: suffixProbe, in: units)
            // Context found on both sides: the annotated text is exactly
            // what lies in between, even if it got longer or shorter.
            for s in starts {
                for e in ends where e > s && e - s <= needle.count * 3 + 40 {
                    consider(p, s, e - s, spanScore(needle, Array(units[s..<e])) + 0.05)
                }
            }
            // Context found on one side only: try different lengths and keep
            // the best match (the text may have grown). Also when both sides
            // matched, unless that was nearly perfect: words added just before
            // the annotation should not end up inside it.
            if (best?.score ?? 0) >= 0.97 { continue }
            let n = needle.count
            let lengths = Array(stride(from: max(1, n / 2), through: n * 3 / 2 + 10, by: max(1, n > 400 ? n / 40 : n / 120)))
            for s in starts {
                for len in lengths where s + len <= units.count {
                    consider(p, s, len, spanScore(needle, Array(units[s..<(s + len)])))
                }
            }
            for e in ends {
                for len in lengths where e - len >= 0 {
                    consider(p, e - len, len, spanScore(needle, Array(units[(e - len)..<e])))
                }
            }
        }

        // 3) Approximate search across all pages: a fast filter picks the
        //    candidate windows, then a precise comparison decides.
        if (best?.score ?? 0) < 0.8 {
            for (p, start) in candidates(for: needle, in: pages, limit: 24) {
                consider(p, start, needle.count, windowScore(needle, pages[p].units, around: start))
            }
        }

        guard let best, best.score >= minimumScore else { return .notFound }
        let page = pages[best.page]
        let length = min(best.length, page.units.count)
        let start = max(0, min(best.start, page.units.count - length))
        return resolution(.fuzzy, min(best.score, 0.99), page, start, length)
    }

    /// Similarity between the saved segment and a specific segment of the page.
    static func spanScore(_ needle: [UInt16], _ span: [UInt16]) -> Double {
        guard !span.isEmpty else { return 0 }
        let common = lcsLength(needle, span)
        return 0.5 * (2 * Double(common) / Double(needle.count + span.count)) + 0.5 * Double(common) / Double(needle.count)
    }

    // MARK: - Details

    private static func string<C: Collection>(_ units: C) -> String where C.Element == UInt16 {
        String(decoding: Array(units), as: UTF16.self)
    }

    private static func resolution(_ status: AnchorResolution.Status, _ score: Double, _ page: PageText, _ start: Int, _ length: Int) -> AnchorResolution {
        AnchorResolution(status: status, score: score, page: page.index, pageRange: page.pageRange(for: start..<(start + length)))
    }

    static func occurrences(of needle: [UInt16], in hay: [UInt16]) -> [Int] {
        guard !needle.isEmpty, hay.count >= needle.count else { return [] }
        var out: [Int] = []
        let first = needle[0], n = needle.count
        hay.withUnsafeBufferPointer { h in
            needle.withUnsafeBufferPointer { s in
                var i = 0
                while i <= h.count - n {
                    if h[i] == first {
                        var j = 1
                        while j < n, h[i + j] == s[j] { j += 1 }
                        if j == n { out.append(i) }
                    }
                    i += 1
                }
            }
        }
        return out
    }

    /// How closely the context around `start` matches the saved one.
    private static func contextScore(_ anchor: TextAnchor, _ page: PageText, _ start: Int, _ length: Int) -> Int {
        let u = page.units
        let pre = Array(anchor.prefix.utf16.suffix(30)), suf = Array(anchor.suffix.utf16.prefix(30))
        var score = 0
        for (k, c) in pre.reversed().enumerated() where start - 1 - k >= 0 && u[start - 1 - k] == c { score += 1 }
        for (k, c) in suf.enumerated() where start + length + k < u.count && u[start + length + k] == c { score += 1 }
        return score
    }

    /// Similarity between `needle` and the page text starting near
    /// `start`: average of the similarity ratio and the segment coverage.
    static func windowScore(_ needle: [UInt16], _ hay: [UInt16], around start: Int) -> Double {
        let slack = needle.count / 2 + 8
        let lo = max(0, start - slack / 2), hi = min(hay.count, start + needle.count + slack / 2)
        guard hi > lo else { return 0 }
        let window = Array(hay[lo..<hi])
        let common = lcsLength(needle, window)
        let ratio = 2 * Double(common) / Double(needle.count + window.count)
        let coverage = Double(common) / Double(needle.count)
        return 0.5 * ratio + 0.5 * coverage
    }

    /// Length of the longest common subsequence. Upper and lower case count
    /// as the same letter: "Many" that became "many" is still the same word.
    static func lcsLength(_ a: [UInt16], _ b: [UInt16]) -> Int {
        if a.isEmpty || b.isEmpty { return 0 }
        let a = a.map(foldCase), b = b.map(foldCase)
        var prev = [Int32](repeating: 0, count: b.count + 1)
        var cur = prev
        for i in 1...a.count {
            let ai = a[i - 1]
            for j in 1...b.count {
                cur[j] = ai == b[j - 1] ? prev[j - 1] + 1 : max(prev[j], cur[j - 1])
            }
            swap(&prev, &cur)
        }
        return Int(prev[b.count])
    }

    /// Lowercase for Latin (including accented letters), Greek and Cyrillic
    /// capitals, which is what lecture notes contain. Other characters are unchanged.
    @inline(__always) static func foldCase(_ u: UInt16) -> UInt16 {
        switch u {
        case 0x41...0x5A, 0xC0...0xD6, 0xD8...0xDE, 0x391...0x3A1, 0x3A3...0x3A9, 0x410...0x42F: u + 32
        default: u
        }
    }

    /// Promising windows: compares the segment's character histogram with
    /// that of a sliding window (linear cost in the page length).
    static func candidates(for needle: [UInt16], in pages: [PageText], limit: Int) -> [(Int, Int)] {
        var target: [UInt16: Int] = [:]
        for u in needle { target[u, default: 0] += 1 }
        let n = needle.count
        let step = max(4, n / 8)
        var scored: [(score: Int, page: Int, start: Int)] = []

        for page in pages where page.units.count >= n {
            let u = page.units
            var window: [UInt16: Int] = [:]
            var overlap = 0
            func add(_ c: UInt16) {
                let have = window[c, default: 0]
                if have < target[c, default: 0] { overlap += 1 }
                window[c] = have + 1
            }
            func remove(_ c: UInt16) {
                let have = window[c, default: 0]
                if have <= target[c, default: 0] { overlap -= 1 }
                window[c] = have - 1
            }
            for i in 0..<n { add(u[i]) }
            var start = 0
            while true {
                if start % step == 0 { scored.append((overlap, page.index, start)) }
                if start + n >= u.count { break }
                remove(u[start]); add(u[start + n]); start += 1
            }
        }
        scored.sort { $0.score > $1.score }
        var picked: [(Int, Int)] = []
        for s in scored where picked.count < limit {
            if !picked.contains(where: { $0.0 == s.page && abs($0.1 - s.start) < n / 2 }) {
                picked.append((s.page, s.start))
            }
        }
        return picked
    }
}
