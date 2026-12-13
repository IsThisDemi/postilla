import Foundation
import SwiftUI

/// Highlighter colors.
enum HighlightColor: String, Codable, CaseIterable, Identifiable {
    case yellow, green, blue, pink, orange

    var id: String { rawValue }

    var label: String {
        switch self {
        case .yellow: String(localized: "Yellow")
        case .green: String(localized: "Green")
        case .blue: String(localized: "Blue")
        case .pink: String(localized: "Pink")
        case .orange: String(localized: "Orange")
        }
    }

    var platformColor: PlatformColor {
        switch self {
        case .yellow: PlatformColor(red: 0.99, green: 0.88, blue: 0.29, alpha: 1)
        case .green: PlatformColor(red: 0.53, green: 0.94, blue: 0.65, alpha: 1)
        case .blue: PlatformColor(red: 0.58, green: 0.82, blue: 0.99, alpha: 1)
        case .pink: PlatformColor(red: 0.98, green: 0.65, blue: 0.72, alpha: 1)
        case .orange: PlatformColor(red: 0.99, green: 0.73, blue: 0.45, alpha: 1)
        }
    }

    var color: Color { Color(platformColor) }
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
}
