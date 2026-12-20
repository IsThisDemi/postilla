import Foundation
import SwiftUI

/// Highlighter colors: six ready-made ones, or any color picked by the user.
///
/// In the annotation files the ready-made colors are saved by name ("yellow")
/// and the others as hex ("#7B61FF").
enum HighlightColor: Hashable, Identifiable, RawRepresentable, Codable {
    case yellow, green, blue, pink, orange, purple
    case custom(String)

    static let presets: [HighlightColor] = [.yellow, .green, .blue, .pink, .orange, .purple]

    init?(rawValue: String) {
        if let preset = Self.presets.first(where: { $0.rawValue == rawValue }) {
            self = preset
        } else if let hex = Self.normalizedHex(rawValue) {
            self = .custom(hex)
        } else {
            return nil
        }
    }

    var rawValue: String {
        switch self {
        case .yellow: "yellow"
        case .green: "green"
        case .blue: "blue"
        case .pink: "pink"
        case .orange: "orange"
        case .purple: "purple"
        case .custom(let hex): hex
        }
    }

    var id: String { rawValue }

    var isCustom: Bool {
        if case .custom = self { return true }
        return false
    }

    var label: String {
        switch self {
        case .yellow: String(localized: "Yellow")
        case .green: String(localized: "Green")
        case .blue: String(localized: "Blue")
        case .pink: String(localized: "Pink")
        case .orange: String(localized: "Orange")
        case .purple: String(localized: "Purple")
        case .custom(let hex): String(localized: "Custom (\(hex))")
        }
    }

    var platformColor: PlatformColor {
        switch self {
        case .yellow: PlatformColor(red: 0.99, green: 0.88, blue: 0.29, alpha: 1)
        case .green: PlatformColor(red: 0.53, green: 0.94, blue: 0.65, alpha: 1)
        case .blue: PlatformColor(red: 0.58, green: 0.82, blue: 0.99, alpha: 1)
        case .pink: PlatformColor(red: 0.98, green: 0.65, blue: 0.72, alpha: 1)
        case .orange: PlatformColor(red: 0.99, green: 0.73, blue: 0.45, alpha: 1)
        case .purple: PlatformColor(red: 0.78, green: 0.66, blue: 0.98, alpha: 1)
        case .custom(let hex): ColorHex.platformColor(hex)
        }
    }

    var color: Color { Color(platformColor) }

    /// The color picked in a color picker (transparency is ignored: the
    /// highlight has its own).
    init(picked color: Color) {
        self = .custom(ColorHex.hex(color))
    }

    /// "#rrggbb" or "rrggbb" as "#RRGGBB"; nil if it isn't a color.
    static func normalizedHex(_ string: String) -> String? { ColorHex.normalized(string) }

    /// Ready-made colors plus the custom ones used recently.
    static func palette(recent: String) -> [HighlightColor] {
        presets + recentCustom(recent)
    }

    /// Custom colors used recently, newest first, saved as "#AAAAAA,#BBBBBB".
    static func recentCustom(_ saved: String) -> [HighlightColor] {
        saved.split(separator: ",").compactMap { HighlightColor(rawValue: String($0)) }.filter(\.isCustom)
    }

    /// `saved` with `color` in front (custom colors only), at most three.
    static func remembering(_ color: HighlightColor, in saved: String) -> String {
        guard color.isCustom else { return saved }
        return ([color] + recentCustom(saved).filter { $0 != color }).prefix(3).map(\.rawValue).joined(separator: ",")
    }
}

enum AnnotationKind: String, Codable {
    case highlight, note
}

/// Fingerprint of the annotated text: the normalized segment (without spaces)
/// plus the context before and after it. Page coordinates are not saved:
/// they are recomputed on every compile, so the annotation follows the text.
struct TextAnchor: Codable, Hashable {
    var text: String
    var pageHint: Int
    var prefix: String
    var suffix: String

    enum CodingKeys: String, CodingKey {
        case text, prefix, suffix
        case pageHint = "page_hint"
    }
}

struct StudyAnnotation: Codable, Identifiable, Hashable {
    var id: String
    var kind: AnnotationKind
    var color: HighlightColor
    var createdAt: String
    var anchor: TextAnchor
    /// Note text (empty for plain highlights).
    var body: String
    /// Last page it was found on (informational only).
    var resolvedPage: Int?

    /// Has a note written on it (not just a highlight).
    var hasNote: Bool { !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    enum CodingKeys: String, CodingKey {
        case id, kind, color, anchor, body
        case createdAt = "created_at"
        case resolvedPage = "resolved_page"
    }

    init(kind: AnnotationKind, color: HighlightColor, anchor: TextAnchor, body: String = "") {
        id = String(UUID().uuidString.prefix(8)).lowercased()
        self.kind = kind
        self.color = color
        createdAt = ISO8601DateFormatter().string(from: .now)
        self.anchor = anchor
        self.body = body
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(AnnotationKind.self, forKey: .kind)
        color = (try? c.decode(HighlightColor.self, forKey: .color)) ?? .yellow
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
        anchor = try c.decode(TextAnchor.self, forKey: .anchor)
        body = (try? c.decode(String.self, forKey: .body)) ?? ""
        resolvedPage = try? c.decode(Int.self, forKey: .resolvedPage)
    }
}

/// Handwriting (Apple Pencil): a group of nearby strokes, attached to the
/// closest line of text. Strokes are saved relative to the top-left corner
/// of that line, so when the line moves the handwriting follows it.
struct InkAnnotation: Codable, Identifiable, Hashable {
    var id: String
    /// Reference line; `nil` if there was no text on the page.
    var anchor: TextAnchor?
    /// Page and origin at the time of writing (used if the line disappears).
    var page: Int
    var origin: CGPoint
    /// `PKDrawing.dataRepresentation()`, in PDF points with the y axis pointing
    /// down, relative to `origin`.
    var drawing: Data
    var createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, anchor, page, origin, drawing
        case createdAt = "created_at"
    }

    init(anchor: TextAnchor?, page: Int, origin: CGPoint, drawing: Data) {
        id = String(UUID().uuidString.prefix(8)).lowercased()
        self.anchor = anchor
        self.page = page
        self.origin = origin
        self.drawing = drawing
        createdAt = ISO8601DateFormatter().string(from: .now)
    }
}

/// Where a piece of handwriting should be drawn in the current PDF.
struct InkPlacement: Hashable {
    var page: Int
    /// Origin in PDF points, y axis pointing down.
    var origin: CGPoint
    /// `false` if the reference line was not found (handwriting left in
    /// its original position).
    var attached: Bool
}

/// The `<name>.postilla.json` file next to the `.typ`.
struct AnnotationFile: Codable {
    var version = 1
    var annotations: [StudyAnnotation] = []
    var ink: [InkAnnotation] = []

    init(annotations: [StudyAnnotation] = [], ink: [InkAnnotation] = []) {
        self.annotations = annotations
        self.ink = ink
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decode(Int.self, forKey: .version)) ?? 1
        annotations = (try? c.decode([StudyAnnotation].self, forKey: .annotations)) ?? []
        ink = (try? c.decode([InkAnnotation].self, forKey: .ink)) ?? []
    }

    static func url(for document: URL) -> URL {
        document.deletingPathExtension().appendingPathExtension("postilla.json")
    }

    /// Name used by the first versions of the app.
    private static func legacyURL(for document: URL) -> URL {
        document.deletingPathExtension().appendingPathExtension("watcher.json")
    }

    static func load(for document: URL) -> AnnotationFile {
        // Annotations saved under the old name: rename the file once.
        let fm = FileManager.default
        let legacy = legacyURL(for: document)
        if !fm.fileExists(atPath: url(for: document).path), fm.fileExists(atPath: legacy.path) {
            try? fm.moveItem(at: legacy, to: url(for: document))
        }
        guard let data = try? Data(contentsOf: url(for: document)),
              let file = try? JSONDecoder().decode(AnnotationFile.self, from: data)
        else { return AnnotationFile() }
        return file
    }

    func save(for document: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: Self.url(for: document), options: .atomic)
    }

    /// When the file was last written, by this app or another (Lectern, or
    /// Postilla on another device); nil if there is no file.
    static func modificationDate(for document: URL) -> Date? {
        (try? url(for: document).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// The file as it is on disk; nil if it is missing or can't be read right
    /// now (another app may be writing it).
    static func loadIfPresent(for document: URL) -> AnnotationFile? {
        guard let data = try? Data(contentsOf: url(for: document)) else { return nil }
        return try? JSONDecoder().decode(AnnotationFile.self, from: data)
    }

    /// Joins the changes made here (`mine`) with those another app saved
    /// (`theirs`) since both started from `base`. Each side keeps what it
    /// added, removed or changed; when both changed the same annotation,
    /// the change made here wins.
    static func merged(base: AnnotationFile, mine: AnnotationFile, theirs: AnnotationFile) -> AnnotationFile {
        AnnotationFile(
            annotations: merge(base.annotations, mine.annotations, theirs.annotations) { $0.hasSameContent(as: $1) },
            ink: merge(base.ink, mine.ink, theirs.ink) { $0 == $1 }
        )
    }

    private static func merge<T: Identifiable>(_ base: [T], _ mine: [T], _ theirs: [T], same: (T, T) -> Bool) -> [T] where T.ID == String {
        let old = Dictionary(base.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ours = Dictionary(mine.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let theirIDs = Set(theirs.map(\.id))
        var out: [T] = []
        for item in theirs {
            if let my = ours[item.id] {
                // On both sides: the version changed here, if it was.
                if let before = old[item.id], same(my, before) { out.append(item) } else { out.append(my) }
            } else if let before = old[item.id], same(item, before) {
                // Removed here.
                continue
            } else {
                // Added there (or changed there after it was removed here).
                out.append(item)
            }
        }
        for my in mine where !theirIDs.contains(my.id) {
            // Added here; or removed there, unless it was changed here.
            if let before = old[my.id], same(my, before) { continue }
            out.append(my)
        }
        return out
    }
}

extension StudyAnnotation {
    /// The same highlight or note: where it was last found doesn't count.
    func hasSameContent(as other: StudyAnnotation) -> Bool {
        kind == other.kind && color == other.color && anchor == other.anchor && body == other.body
    }
}

/// Colors written as "#RRGGBB".
enum ColorHex {
    static func normalized(_ string: String) -> String? {
        var hex = string.trimmingCharacters(in: .whitespaces)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, hex.allSatisfy(\.isHexDigit) else { return nil }
        return "#" + hex.uppercased()
    }

    static func platformColor(_ hex: String) -> PlatformColor {
        let v = normalized(hex).flatMap { Int($0.dropFirst(), radix: 16) } ?? 0
        return PlatformColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                             blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    static func hex(_ color: Color) -> String {
        #if os(macOS)
        let c = NSColor(color).usingColorSpace(.sRGB) ?? .black
        let (r, g, b) = (c.redComponent, c.greenComponent, c.blueComponent)
        #else
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        #endif
        let byte = { (x: CGFloat) in Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}

