import CoreGraphics
import Foundation
import TypstBridge

/// Error or warning returned by the Typst compiler.
struct TypstDiagnostic: Decodable, Identifiable, Hashable {
    let severity: String
    let message: String
    let hints: [String]
    /// Path relative to the project folder.
    let file: String?
    let line: Int?
    let column: Int?
    let utf16Start: Int?
    let utf16End: Int?

    enum CodingKeys: String, CodingKey {
        case severity, message, hints, file, line, column
        case utf16Start = "utf16_start"
        case utf16End = "utf16_end"
    }

    var id: String { "\(severity)|\(file ?? "")|\(line ?? 0)|\(column ?? 0)|\(message)" }
    var isError: Bool { severity == "error" }

    var location: String {
        guard let line else { return file ?? "" }
        let position = column.map { String(localized: "line \(line):\($0)") } ?? String(localized: "line \(line)")
        return "\(file.map { "\($0) " } ?? "")\(position)"
    }
}

struct TypstResult {
    let pdf: Data?
    let diagnostics: [TypstDiagnostic]
    let elapsedMs: Double
    /// Packages the document imports that are not on disk yet ("@preview/name:1.0.0").
    var missingPackages: [String] = []
}

/// Typst compiler bundled with the app (Rust library in TypstBridge).
///
/// One instance per open document: it keeps fonts and caches in memory, so
/// recompiling after an edit is incremental. Calls are serialized on a
/// dedicated queue because the compiler is not thread-safe.
final class TypstEngine: @unchecked Sendable {
    private let handle: OpaquePointer
    private let queue = DispatchQueue(label: "postilla.typst", qos: .userInitiated)

    init?(root: URL, main: URL, packageFolders: [URL] = TypstPackages.searchFolders) {
        guard let handle = typst_bridge_new(root.path, main.path) else { return nil }
        self.handle = handle
        let paths = packageFolders.map(\.path)
        if let json = try? JSONEncoder().encode(paths), let string = String(data: json, encoding: .utf8) {
            typst_bridge_set_package_dirs(handle, string)
        }
    }

    /// Installs a downloaded package archive. Returns an error message, or nil.
    func install(package spec: String, archive: Data) async -> String? {
        await withCheckedContinuation { continuation in
            queue.async {
                let error = archive.withUnsafeBytes { bytes in
                    typst_bridge_install_package(self.handle, spec, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
                }
                guard let error else { return continuation.resume(returning: nil) }
                defer { typst_bridge_string_free(error) }
                continuation.resume(returning: String(cString: error))
            }
        }
    }

    deinit {
        typst_bridge_free(handle)
    }

    func compile(_ text: String) async -> TypstResult {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.compileNow(text))
            }
        }
    }

    /// Position in the source (UTF-16 offset) of the text at `point` on page
    /// `page` of the last successful compile. `point` is in points from the
    /// page's top-left corner.
    func sourceOffset(page: Int, point: CGPoint) async -> Int? {
        await withCheckedContinuation { continuation in
            queue.async {
                let offset = typst_bridge_jump_from_click(self.handle, page, point.x, point.y)
                continuation.resume(returning: offset >= 0 ? Int(offset) : nil)
            }
        }
    }

    /// Where the source text at `offset` (UTF-16) appears in the PDF:
    /// page and point from the page's top-left corner.
    func pdfPositions(sourceOffset offset: Int) async -> [(page: Int, point: CGPoint)] {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let json = typst_bridge_jump_from_cursor(self.handle, max(0, offset)) else {
                    return continuation.resume(returning: [])
                }
                defer { typst_bridge_string_free(json) }
                let flat = (try? JSONDecoder().decode([Double].self, from: Data(String(cString: json).utf8))) ?? []
                let positions = stride(from: 0, to: flat.count - 2, by: 3).map {
                    (page: Int(flat[$0]), point: CGPoint(x: flat[$0 + 1], y: flat[$0 + 2]))
                }
                continuation.resume(returning: positions)
            }
        }
    }

    /// Position and source offset of every line of the last successful compile
    /// (see `SourceMap`), headers and repeated text included.
    func sourceLines() async -> [(position: Double, offset: Int)] {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let json = typst_bridge_source_map(self.handle) else {
                    return continuation.resume(returning: [])
                }
                defer { typst_bridge_string_free(json) }
                let flat = (try? JSONDecoder().decode([Double].self, from: Data(String(cString: json).utf8))) ?? []
                continuation.resume(returning: stride(from: 0, to: flat.count - 1, by: 2).map {
                    (position: flat[$0], offset: Int(flat[$0 + 1]))
                })
            }
        }
    }

    /// The last document compiled without errors as blocks of styled text,
    /// in the format the Apple Watch reads (JSON).
    func readingJSON() async -> Data? {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let json = typst_bridge_reading_json(self.handle) else {
                    return continuation.resume(returning: nil)
                }
                defer { typst_bridge_string_free(json) }
                continuation.resume(returning: Data(String(cString: json).utf8))
            }
        }
    }

    private func compileNow(_ text: String) -> TypstResult {
        guard let output = typst_bridge_compile(handle, text) else {
            return TypstResult(pdf: nil, diagnostics: [], elapsedMs: 0)
        }
        defer { typst_bridge_output_free(output) }

        var length = 0
        var pdf: Data?
        if let bytes = typst_bridge_output_pdf(output, &length) {
            pdf = Data(bytes: bytes, count: length)
        }
        var diagnostics: [TypstDiagnostic] = []
        if let json = typst_bridge_output_diagnostics(output) {
            let data = Data(String(cString: json).utf8)
            diagnostics = (try? JSONDecoder().decode([TypstDiagnostic].self, from: data)) ?? []
        }
        var missing: [String] = []
        if let json = typst_bridge_output_missing_packages(output) {
            missing = (try? JSONDecoder().decode([String].self, from: Data(String(cString: json).utf8))) ?? []
        }
        return TypstResult(pdf: pdf, diagnostics: diagnostics, elapsedMs: typst_bridge_output_elapsed_ms(output),
                           missingPackages: missing)
    }
}
