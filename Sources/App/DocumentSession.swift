import Foundation
import PDFKit
import PencilKit
import SwiftUI

/// State of an open `.typ` document: text, compiled PDF, annotations.
@MainActor
final class DocumentSession: ObservableObject, Identifiable {
    let url: URL
    let root: URL
    nonisolated var id: URL { url }
    var title: String { url.deletingPathExtension().lastPathComponent }

    /// Text in the editor (may contain changes not yet saved).
    @Published var text: String {
        didSet { if text != oldValue { textChanged() } }
    }
    @Published private(set) var pdf: PDFDocument?
    @Published private(set) var pageTexts: [PageText] = []
    @Published private(set) var diagnostics: [TypstDiagnostic] = []
    @Published private(set) var lastCompileMs: Double = 0
    @Published private(set) var isCompiling = false
    @Published private(set) var hasUnsavedChanges = false
    /// The file changed outside the app while there were unsaved changes.
    @Published private(set) var externalConflict = false
    @Published private(set) var loadError: String?
    /// Typst packages being downloaded right now ("@preview/name:1.0.0").
    @Published private(set) var downloadingPackages: [String] = []
    /// Why the last package download failed, if it did.
    @Published private(set) var packageError: String?
    /// Packages not retried on every keystroke after a failure.
    private var failedPackages: Set<String> = []

    @Published private(set) var annotations: [StudyAnnotation] = []
    @Published private(set) var resolutions: [String: AnchorResolution] = [:]
    @Published var selectedAnnotationID: String?
    @Published private(set) var ink: [InkAnnotation] = []
    @Published private(set) var inkPlacements: [String: InkPlacement] = [:]

    var errors: [TypstDiagnostic] { diagnostics.filter(\.isError) }

    /// Undo stack for annotation changes (set by the view from its environment).
    weak var undoManager: UndoManager? {
        didSet { observeUndoManager() }
    }
    /// Bumped whenever the undo stack changes, so toolbar buttons refresh.
    @Published private(set) var undoRevision = 0
    private var undoObservers: [NSObjectProtocol] = []

    /// Errors and warnings about this file, to underline in the editor.
    var editorIssues: [EditorIssue] {
        let main = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return diagnostics.compactMap { d in
            guard let start = d.utf16Start, let end = d.utf16End, d.file == nil || d.file == main else { return nil }
            return EditorIssue(range: NSRange(location: start, length: max(0, end - start)), isError: d.isError, message: d.message)
        }
    }

    private let engine: TypstEngine?
    private var compileTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var watchTask: Task<Void, Never>?
    private var savedText = ""
    private var savedModificationDate: Date?
    private var pendingCompile = false
    private var lineCache: [Int: [InkLayout.Line]] = [:]
    /// The annotation file as last read or written, and when: changes made
    /// meanwhile by another app (Lectern) are merged, not overwritten.
    private var annotationBase = AnnotationFile()
    private var annotationDate: Date?

    init(url: URL, root: URL) {
        self.url = url
        self.root = root
        let initial = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        text = initial
        savedText = initial
        savedModificationDate = Self.modificationDate(of: url)
        engine = TypstEngine(root: root, main: url)
        if engine == nil { loadError = String(localized: "Couldn't set up the compiler for this file.") }
        let stored = AnnotationFile.load(for: url)
        annotations = stored.annotations
        ink = stored.ink
        annotationBase = stored
        annotationDate = AnnotationFile.modificationDate(for: url)
        compileNow()
        startWatching()
    }

    deinit {
        watchTask?.cancel()
        compileTask?.cancel()
        saveTask?.cancel()
        undoObservers.forEach(NotificationCenter.default.removeObserver)
        // The undo manager belongs to the window and outlives this document.
        undoManager?.removeAllActions(withTarget: self)
    }

    // MARK: - Compilation

    private func textChanged() {
        hasUnsavedChanges = text != savedText
        scheduleCompile(after: .milliseconds(250))
        scheduleSave()
    }

    private func scheduleCompile(after delay: Duration) {
        compileTask?.cancel()
        compileTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.compileNow()
        }
    }

    func compileNow() {
        guard let engine else { return }
        if isCompiling { pendingCompile = true; return }
        isCompiling = true
        let source = text
        Task {
            // Compile and extract the text off the main thread,
            // so the UI stays smooth while typing.
            let anchors = self.annotations.map { ($0.id, $0.anchor) }
            let ink = self.ink
            let (result, newPDF, texts, resolved, placed) = await Task.detached(priority: .userInitiated) {
                let result = await engine.compile(source)
                guard let data = result.pdf, let document = PDFDocument(data: data) else {
                    return (result, PDFDocument?.none, [PageText](), [String: AnchorResolution](), [String: InkPlacement]())
                }
                let texts = document.pageTexts()
                return (result, Optional(document), texts, Self.resolve(anchors, in: texts),
                        InkLayout.placements(for: ink, in: document, texts: texts))
            }.value
            self.apply(result: result, pdf: newPDF, texts: texts, resolved: resolved, placed: placed)
        }
    }

    private func apply(result: TypstResult, pdf newPDF: PDFDocument?, texts: [PageText],
                       resolved: [String: AnchorResolution], placed: [String: InkPlacement]) {
        diagnostics = result.diagnostics
        lastCompileMs = result.elapsedMs
        if let newPDF {
            // With errors, the last valid version keeps being shown.
            pdf = newPDF
            pageTexts = texts
            sourceMap = nil
            resolutions = resolved
            lineCache = [:]
            inkPlacements = placed
            // Handwriting added while compiling: place it now.
            let missing = ink.filter { inkPlacements[$0.id] == nil }
            if !missing.isEmpty {
                inkPlacements.merge(InkLayout.placements(for: missing, in: newPDF, texts: texts)) { $1 }
            }
            // Annotations created while compiling: resolve them now.
            for a in annotations where resolutions[a.id] == nil {
                resolutions[a.id] = AnchorEngine.resolve(a.anchor, in: pageTexts)
            }
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "selectFirstAnnotation"), selectedAnnotationID == nil {
                selectedAnnotationID = annotations.first?.id
            }
            #endif
        }
        isCompiling = false
        if newPDF != nil {
            WatchSync.shared.documentCompiled(self, path: relativePath)
        }
        if !result.missingPackages.isEmpty {
            fetchPackages(result.missingPackages)
        }
        if pendingCompile {
            pendingCompile = false
            compileNow()
        }
    }

    /// The document as the Apple Watch reads it (see `WatchSync`).
    func readingJSON() async -> Data? {
        await engine?.readingJSON()
    }

    private var relativePath: String {
        let base = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : url.lastPathComponent
    }

    // MARK: - Packages

    /// Downloads and installs the packages the document imports, then compiles
    /// again (which may ask for the packages those packages import).
    private func fetchPackages(_ specs: [String]) {
        let todo = specs.filter { !failedPackages.contains($0) && !downloadingPackages.contains($0) }
        guard !todo.isEmpty, let engine else { return }
        downloadingPackages += todo
        Task {
            var installed = false
            await withTaskGroup(of: (String, Error?).self) { group in
                for spec in todo {
                    group.addTask {
                        do {
                            guard let parsed = TypstPackages.Spec(spec) else {
                                throw TypstPackages.DownloadError.notFound(spec)
                            }
                            let archive = try await TypstPackages.download(parsed)
                            if let message = await engine.install(package: spec, archive: archive) {
                                throw InstallError(message: message)
                            }
                            return (spec, nil)
                        } catch {
                            return (spec, error)
                        }
                    }
                }
                for await (spec, error) in group {
                    if let error {
                        failedPackages.insert(spec)
                        packageError = error is TypstPackages.DownloadError
                            ? error.localizedDescription
                            : String(localized: "Couldn’t download \(spec): \(error.localizedDescription)")
                    } else {
                        installed = true
                    }
                }
            }
            downloadingPackages.removeAll { todo.contains($0) }
            if installed { compileNow() }
        }
    }

    private struct InstallError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Tries the packages that failed to download again.
    func retryPackages() {
        failedPackages.removeAll()
        packageError = nil
        compileNow()
    }

    // MARK: - Saving and external changes

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func save() {
        guard text != savedText else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            savedText = text
            savedModificationDate = Self.modificationDate(of: url)
            hasUnsavedChanges = false
            externalConflict = false
        } catch {
            loadError = String(localized: "Save failed: \(error.localizedDescription)")
        }
    }

    /// Checks every second whether the file was modified by another app
    /// (for example VS Code) and, if so, reloads the text.
    private func startWatching() {
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.checkExternalChanges()
            }
        }
    }

    private func checkExternalChanges() {
        checkExternalAnnotations()
        guard let date = Self.modificationDate(of: url), date != savedModificationDate else { return }
        guard let disk = try? String(contentsOf: url, encoding: .utf8) else { return }
        savedModificationDate = date
        if disk == savedText { return }
        if hasUnsavedChanges {
            externalConflict = true
        } else {
            savedText = disk
            text = disk
            hasUnsavedChanges = false
        }
        // Included files or images may have changed too.
        compileNow()
    }

    /// Highlights, notes or handwriting changed by another app: shown right
    /// away, merged with anything changed here in the meantime.
    private func checkExternalAnnotations() {
        guard let date = AnnotationFile.modificationDate(for: url), date != annotationDate,
              let disk = AnnotationFile.loadIfPresent(for: url) else { return }
        let mine = AnnotationFile(annotations: annotations, ink: ink)
        let merged = AnnotationFile.merged(base: annotationBase, mine: mine, theirs: disk)
        annotationBase = disk
        annotationDate = date
        adopt(merged)
        // The undo stack holds snapshots from before: undoing them would drop
        // what the other app did.
        undoManager?.removeAllActions(withTarget: self)
        undoRevision &+= 1
    }

    /// Shows these annotations and handwriting instead of the current ones.
    private func adopt(_ file: AnnotationFile) {
        annotations = file.annotations
        ink = file.ink
        let ids = Set(annotations.map(\.id))
        // Every anchor again: the other app may have moved one (a highlight
        // trimmed by a new one keeps its id).
        resolutions = Dictionary(annotations.map { ($0.id, AnchorEngine.resolve($0.anchor, in: pageTexts)) },
                                 uniquingKeysWith: { first, _ in first })
        if let pdf {
            inkPlacements = InkLayout.placements(for: ink, in: pdf, texts: pageTexts)
        }
        if let id = selectedAnnotationID, !ids.contains(id) { selectedAnnotationID = nil }
    }

    /// Discards the changes in the app and uses the version on disk.
    func reloadFromDisk() {
        guard let disk = try? String(contentsOf: url, encoding: .utf8) else { return }
        savedText = disk
        text = disk
        hasUnsavedChanges = false
        externalConflict = false
    }

    /// Keeps the app's changes and overwrites the file.
    func keepMine() {
        externalConflict = false
        savedText = ""
        save()
    }

    private static func modificationDate(of url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    // MARK: - Annotations

    nonisolated private static func resolve(_ anchors: [(String, TextAnchor)], in texts: [PageText]) -> [String: AnchorResolution] {
        var out: [String: AnchorResolution] = [:]
        for (id, anchor) in anchors {
            out[id] = AnchorEngine.resolve(anchor, in: texts)
        }
        return out
    }

    /// Highlights (or adds a note to) the selected text, with one annotation
    /// for each page the selection touches.
    ///
    /// Highlights never pile up: where the new one covers plain highlights,
    /// those are trimmed (or removed) and the new color wins. Highlights with
    /// a note are kept whole, and a new highlight goes around them.
    @discardableResult
    func annotate(selection: PDFSelection, kind: AnnotationKind, color: HighlightColor, body: String = "") -> [StudyAnnotation] {
        guard let pdf else { return [] }
        let ranges: [(index: Int, range: Range<Int>)] = selection.pages.compactMap { page in
            let index = pdf.index(for: page)
            guard pageTexts.indices.contains(index) else { return nil }
            let count = selection.numberOfTextRanges(on: page)
            let ranges = (0..<count).map { selection.range(at: $0, on: page) }.filter { $0.location != NSNotFound && $0.length > 0 }
            guard let lo = ranges.map(\.location).min(), let hi = ranges.map({ $0.location + $0.length }).max(),
                  let normalized = pageTexts[index].normalizedRange(for: NSRange(location: lo, length: hi - lo))
            else { return nil }
            return (index, normalized)
        }
        guard !ranges.isEmpty else { return [] }
        registerUndo(kind == .note ? String(localized: "Add Note") : String(localized: "Highlight"))
        var created: [StudyAnnotation] = []
        for (index, range) in ranges {
            let pageText = pageTexts[index]
            // What is already highlighted on this page, in the same units.
            let existing: [(annotation: StudyAnnotation, range: Range<Int>)] = annotations.compactMap { a in
                guard let r = resolutions[a.id], r.status != .notFound, r.page == index, let pr = r.pageRange,
                      let nr = pageText.normalizedRange(for: pr), nr.overlaps(range) else { return nil }
                return (a, nr)
            }
            // A new highlight goes around the ones with a note.
            var pieces = [range]
            if kind == .highlight {
                for item in existing where item.annotation.hasNote {
                    pieces = pieces.flatMap { Self.subtract(item.range, from: $0) }
                }
                pieces = pieces.filter { $0.count >= 2 || $0 == range }
            }
            // Plain highlights under the new one are trimmed.
            for item in existing where !item.annotation.hasNote {
                annotations.removeAll { $0.id == item.annotation.id }
                resolutions[item.annotation.id] = nil
                for (i, rest) in Self.subtract(range, from: item.range).filter({ $0.count >= 2 }).enumerated() {
                    var kept = item.annotation
                    if i > 0 { kept = StudyAnnotation(kind: kept.kind, color: kept.color, anchor: kept.anchor) }
                    kept.anchor = AnchorEngine.makeAnchor(page: pageText, range: rest)
                    kept.resolvedPage = index
                    annotations.append(kept)
                    resolutions[kept.id] = AnchorEngine.resolve(kept.anchor, in: pageTexts)
                }
            }
            for piece in pieces {
                var annotation = StudyAnnotation(kind: kind, color: color, anchor: AnchorEngine.makeAnchor(page: pageText, range: piece), body: body)
                annotation.resolvedPage = index
                annotations.append(annotation)
                created.append(annotation)
                resolutions[annotation.id] = AnchorEngine.resolve(annotation.anchor, in: pageTexts)
            }
        }
        persistAnnotations()
        // A new note shows up in the panel; a plain highlight just stays on the page.
        if kind == .note, let last = created.last { selectedAnnotationID = last.id }
        return created
    }

    /// `range` minus `cut`: zero, one or two pieces.
    static func subtract(_ cut: Range<Int>, from range: Range<Int>) -> [Range<Int>] {
        guard cut.overlaps(range) else { return [range] }
        var out: [Range<Int>] = []
        if range.lowerBound < cut.lowerBound { out.append(range.lowerBound..<cut.lowerBound) }
        if cut.upperBound < range.upperBound { out.append(cut.upperBound..<range.upperBound) }
        return out
    }

    /// Writes or changes the note of an annotation (an empty note makes it a plain highlight).
    func setNote(_ body: String, color: HighlightColor? = nil, of id: String) {
        guard var annotation = annotations.first(where: { $0.id == id }) else { return }
        registerUndo(annotation.hasNote ? String(localized: "Edit Note") : String(localized: "Add Note"))
        annotation.body = body
        annotation.kind = annotation.hasNote ? .note : .highlight
        if let color { annotation.color = color }
        guard let i = annotations.firstIndex(where: { $0.id == id }) else { return }
        annotations[i] = annotation
        persistAnnotations()
    }

    func update(_ annotation: StudyAnnotation) {
        guard let i = annotations.firstIndex(where: { $0.id == annotation.id }) else { return }
        // Color changes can be undone; typing in a note uses the text field's own undo.
        if annotations[i].color != annotation.color { registerUndo(String(localized: "Change Color")) }
        annotations[i] = annotation
        persistAnnotations()
    }

    func setColor(_ color: HighlightColor, of id: String) {
        guard var annotation = annotations.first(where: { $0.id == id }), annotation.color != color else { return }
        annotation.color = color
        update(annotation)
    }

    func delete(_ id: String) {
        guard let annotation = annotations.first(where: { $0.id == id }) else { return }
        registerUndo(annotation.kind == .note ? String(localized: "Delete Note") : String(localized: "Delete Highlight"))
        annotations.removeAll { $0.id == id }
        resolutions[id] = nil
        if selectedAnnotationID == id { selectedAnnotationID = nil }
        persistAnnotations()
    }

    // MARK: - Jumps between PDF and source

    /// Source position (UTF-16 offset) of the text at `point` (from the page's
    /// top-left corner, in points) on page `page`.
    func sourceOffset(page: Int, point: CGPoint) async -> Int? {
        await engine?.sourceOffset(page: page, point: point)
    }

    /// Where the source text at `offset` appears in the PDF.
    func pdfPositions(sourceOffset offset: Int) async -> [(page: Int, point: CGPoint)] {
        await engine?.pdfPositions(sourceOffset: offset) ?? []
    }

    /// Which source each spot of the current PDF comes from. Worked out when
    /// it is first needed after a compile: see `loadSourceMap`.
    private(set) var sourceMap: SourceMap?
    private var isLoadingSourceMap = false

    /// Works out `sourceMap`, then calls `done`.
    func loadSourceMap(then done: @escaping () -> Void) {
        guard !isLoadingSourceMap, let engine, let current = pdf else { return }
        isLoadingSourceMap = true
        let length = (text as NSString).length
        Task {
            let map = await Task.detached(priority: .userInitiated) {
                SourceMap(lines: await engine.sourceLines(), pageCount: current.pageCount, length: length)
            }.value
            isLoadingSourceMap = false
            // Compiled again in the meantime: the next scroll asks again.
            guard pdf === current else { return }
            sourceMap = map
            done()
        }
    }

    // MARK: - Undo

    /// Records the current annotations so the next change can be undone.
    /// Undoing restores this snapshot and records the state it replaced, for redo.
    private func registerUndo(_ name: String) {
        guard let undoManager else { return }
        let snapshot = annotations
        undoManager.registerUndo(withTarget: self) { session in
            MainActor.assumeIsolated { session.restore(snapshot, actionName: name) }
        }
        undoManager.setActionName(name)
    }

    private func restore(_ snapshot: [StudyAnnotation], actionName: String) {
        registerUndo(actionName)
        annotations = snapshot
        for a in snapshot where resolutions[a.id] == nil {
            resolutions[a.id] = AnchorEngine.resolve(a.anchor, in: pageTexts)
        }
        if let id = selectedAnnotationID, !snapshot.contains(where: { $0.id == id }) {
            selectedAnnotationID = nil
        }
        persistAnnotations()
    }

    /// Like `registerUndo`, for handwriting.
    private func registerInkUndo() {
        guard let undoManager else { return }
        let snapshot = ink, placements = inkPlacements
        undoManager.registerUndo(withTarget: self) { [weak pdf] session in
            // In the same PDF the strokes go back exactly where they were.
            MainActor.assumeIsolated { session.restoreInk(snapshot, placements: pdf === session.pdf ? placements : nil) }
        }
        undoManager.setActionName(String(localized: "Handwriting"))
    }

    private func restoreInk(_ snapshot: [InkAnnotation], placements: [String: InkPlacement]?) {
        registerInkUndo()
        ink = snapshot
        if let placements {
            inkPlacements = placements
        } else if let pdf {
            inkPlacements = InkLayout.placements(for: snapshot, in: pdf, texts: pageTexts)
        }
        persistAnnotations()
    }

    private func observeUndoManager() {
        undoObservers.forEach(NotificationCenter.default.removeObserver)
        undoObservers = []
        guard let undoManager else { return }
        // Not NSUndoManagerCheckpoint: reading `canUndo` posts it, and the toolbar
        // reads `canUndo` when it refreshes, which would loop forever.
        let names: [Notification.Name] = [.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange,
                                           .NSUndoManagerDidRedoChange]
        undoObservers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: undoManager, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.undoRevision &+= 1 }
            }
        }
    }

    // MARK: - Handwriting

    /// Replaces a page's handwriting with the page's current drawing
    /// (strokes in PDF points, y pointing down). Each group of nearby strokes
    /// is attached to the closest line of text.
    ///
    /// Undoing is kept here together with the highlights, not left to PencilKit:
    /// its canvases come and go as the pages scroll, and take their undo with them.
    func setInk(page index: Int, drawing: PKDrawing, undoable: Bool = false) {
        guard let pdf, let page = pdf.page(at: index), pageTexts.indices.contains(index) else { return }
        if undoable { registerInkUndo() }
        let lines = lineCache[index] ?? InkLayout.lines(of: page, text: pageTexts[index])
        lineCache[index] = lines

        ink.removeAll { inkPlacements[$0.id]?.page == index }
        for group in InkLayout.clusters(of: drawing.strokes) {
            let bounds = group.reduce(CGRect.null) { $0.union($1.renderBounds) }
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            var anchor: TextAnchor?
            var origin = CGPoint.zero
            if let line = InkLayout.nearestLine(to: center, in: lines) {
                anchor = AnchorEngine.makeAnchor(page: pageTexts[index], range: line.range)
                origin = line.rect.origin
            }
            let relative = PKDrawing(strokes: group).transformed(using: CGAffineTransform(translationX: -origin.x, y: -origin.y))
            let item = InkAnnotation(anchor: anchor, page: index, origin: origin, drawing: relative.dataRepresentation())
            ink.append(item)
            inkPlacements[item.id] = InkPlacement(page: index, origin: origin, attached: true)
        }
        persistAnnotations()
    }

    /// Handwriting whose reference line is no longer in the document.
    var detachedInkCount: Int {
        ink.filter { inkPlacements[$0.id]?.attached == false }.count
    }

    private func persistAnnotations() {
        for i in annotations.indices {
            if let r = resolutions[annotations[i].id], r.status != .notFound {
                annotations[i].resolvedPage = r.page
            }
        }
        var file = AnnotationFile(annotations: annotations, ink: ink)
        // Another app saved since this one last looked: keep its changes too.
        if let date = AnnotationFile.modificationDate(for: url), date != annotationDate,
           let disk = AnnotationFile.loadIfPresent(for: url) {
            file = AnnotationFile.merged(base: annotationBase, mine: file, theirs: disk)
            adopt(file)
        }
        do {
            try file.save(for: url)
            annotationBase = file
            annotationDate = AnnotationFile.modificationDate(for: url)
        } catch {
            loadError = String(localized: "Annotations not saved: \(error.localizedDescription)")
        }
    }

    func annotation(id: String?) -> StudyAnnotation? {
        annotations.first { $0.id == id }
    }

    /// Readable text of the annotation (from the current PDF, with spaces).
    func displayText(for annotation: StudyAnnotation) -> String {
        guard let r = resolutions[annotation.id], let range = r.pageRange,
              let page = pdf?.page(at: r.page), let string = page.string as NSString?,
              range.location + range.length <= string.length
        else { return annotation.anchor.text }
        return string.substring(with: range).replacingOccurrences(of: "\n", with: " ")
    }
}
