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
}

/// Typst compiler bundled with the app (Rust library in TypstBridge).
///
/// One instance per open document: it keeps fonts and caches in memory, so
/// recompiling after an edit is incremental. Calls are serialized on a
/// dedicated queue because the compiler is not thread-safe.
final class TypstEngine: @unchecked Sendable {
    private let handle: OpaquePointer
    private let queue = DispatchQueue(label: "postilla.typst", qos: .userInitiated)

    init?(root: URL, main: URL) {
        guard let handle = typst_bridge_new(root.path, main.path) else { return nil }
        self.handle = handle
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
        return TypstResult(pdf: pdf, diagnostics: diagnostics, elapsedMs: typst_bridge_output_elapsed_ms(output))
    }
}
