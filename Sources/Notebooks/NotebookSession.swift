import Foundation
import PDFKit
import PencilKit
import SwiftUI

/// An open notebook: its pages, the handwriting on each, and the PDF shown
/// on screen (paper or imported pages, one for each notebook page).
@MainActor
final class NotebookSession: ObservableObject, Identifiable {
    let id = UUID()
    let url: URL
    @Published private(set) var file: NotebookFile
    @Published private(set) var drawings: [String: PKDrawing] = [:]
    /// Pages to show, rebuilt when pages are added, removed or moved.
    @Published private(set) var document = PDFDocument()
    /// Changes every time the handwriting changes, for redrawing.
    @Published private(set) var inkRevision = 0
    @Published private(set) var loadError: String?
    /// Page in view, to add pages after it and show "3 of 12".
    @Published var currentPage = 0
    weak var undoManager: UndoManager?

    private var dirtyInk: Set<String> = []
    private var manifestDirty = false
    private var saveTask: Task<Void, Never>?
    private var pdfs: [String: PDFDocument] = [:]

    init(url: URL) {
        self.url = url
        do {
            file = try NotebookStore.read(url)
        } catch {
            file = NotebookFile(title: url.deletingPathExtension().lastPathComponent, cover: .blue, pages: [])
            loadError = String(localized: "This notebook can't be read.")
        }
        for page in file.pages {
            if let drawing = NotebookStore.readInk(url, page: page.id) { drawings[page.id] = drawing }
        }
        rebuild()
    }

    var title: String { file.title }
    var pages: [NotebookPage] { file.pages }

    // MARK: - Pages on screen

    private func pdf(named name: String) -> PDFDocument? {
        if let cached = pdfs[name] { return cached }
        let document = PDFDocument(url: url.appendingPathComponent("pdfs").appendingPathComponent(name))
        pdfs[name] = document
        return document
    }

    /// The page as shown: an imported PDF page, or paper.
    func pdfPage(for page: NotebookPage) -> PDFPage {
        if let background = page.background, let source = pdf(named: background.file)?.page(at: background.page),
           let copy = source.copy() as? PDFPage {
            return copy
        }
        return PaperPage(size: page.size, style: page.paper)
    }

    private func rebuild() {
        let document = PDFDocument()
        for (i, page) in file.pages.enumerated() {
            document.insert(pdfPage(for: page), at: i)
        }
        self.document = document
        currentPage = min(currentPage, max(0, file.pages.count - 1))
    }

    /// Handwriting of page `index`, in page points (y down).
    func drawing(at index: Int) -> PKDrawing {
        guard file.pages.indices.contains(index) else { return PKDrawing() }
        return drawings[file.pages[index].id] ?? PKDrawing()
    }

    // MARK: - Handwriting

    /// New handwriting for page `index`. The undo is kept here, not by
    /// PencilKit: its canvases come and go as the pages scroll.
    func setDrawing(_ drawing: PKDrawing, at index: Int, undoable: Bool = false) {
        guard file.pages.indices.contains(index) else { return }
        let id = file.pages[index].id
        if undoable, let undoManager {
            let before = drawings[id] ?? PKDrawing()
            undoManager.registerUndo(withTarget: self) { session in
                MainActor.assumeIsolated { session.restoreDrawing(before, page: id) }
            }
            undoManager.setActionName(String(localized: "Handwriting"))
        }
        drawings[id] = drawing
        dirtyInk.insert(id)
        inkRevision += 1
        scheduleSave()
    }

    private func restoreDrawing(_ drawing: PKDrawing, page id: String) {
        guard let index = file.pages.firstIndex(where: { $0.id == id }) else { return }
        setDrawing(drawing, at: index, undoable: true)
    }

    // MARK: - Page operations (undoable)

    private func change(_ name: String, _ edit: (inout NotebookFile, inout [String: PKDrawing]) -> Void) {
        let before = (file, drawings)
        undoManager?.registerUndo(withTarget: self) { session in
            MainActor.assumeIsolated { session.restore(before.0, before.1, name: name) }
        }
        undoManager?.setActionName(name)
        var newFile = file, newDrawings = drawings
        edit(&newFile, &newDrawings)
        apply(newFile, newDrawings)
    }

    private func restore(_ file: NotebookFile, _ drawings: [String: PKDrawing], name: String) {
        change(name) { f, d in f = file; d = drawings }
    }

    private func apply(_ newFile: NotebookFile, _ newDrawings: [String: PKDrawing]) {
        let pagesChanged = newFile.pages != file.pages
        for (id, drawing) in newDrawings where drawings[id] != drawing { dirtyInk.insert(id) }
        for id in drawings.keys where newDrawings[id] == nil { dirtyInk.insert(id) }
        file = newFile
        drawings = newDrawings
        manifestDirty = true
        if pagesChanged { rebuild() }
        inkRevision += 1
        scheduleSave()
    }

    /// The paper of the page in view, for new pages.
    private var currentPaper: (PaperStyle, CGSize) {
        guard file.pages.indices.contains(currentPage) else { return (PaperStyle(), PaperSize.a4Portrait.size) }
        let page = file.pages[currentPage]
        return (page.background == nil ? page.paper : PaperStyle(), page.size)
    }

    /// Adds a page after `index` (default: the page in view) and returns its index.
    @discardableResult
    func addPage(after index: Int? = nil, paper: PaperStyle? = nil, size: CGSize? = nil) -> Int {
        let at = min((index ?? currentPage) + 1, file.pages.count)
        let (style, pageSize) = currentPaper
        change(String(localized: "Add Page")) { f, _ in
            f.pages.insert(NotebookPage(size: size ?? pageSize, paper: paper ?? style), at: at)
        }
        return at
    }

    func duplicatePage(_ index: Int) {
        guard file.pages.indices.contains(index) else { return }
        change(String(localized: "Duplicate Page")) { f, d in
            var copy = f.pages[index]
            let old = copy.id
            copy.id = NotebookPage.newID()
            f.pages.insert(copy, at: index + 1)
            d[copy.id] = d[old]
        }
    }

    func deletePage(_ index: Int) {
        guard file.pages.indices.contains(index), file.pages.count > 1 else { return }
        change(String(localized: "Delete Page")) { f, d in
            let removed = f.pages.remove(at: index)
            d[removed.id] = nil
        }
    }

    func movePage(_ index: Int, to destination: Int) {
        guard file.pages.indices.contains(index), file.pages.indices.contains(destination), index != destination else { return }
        change(String(localized: "Move Page")) { f, _ in
            let page = f.pages.remove(at: index)
            f.pages.insert(page, at: destination)
        }
    }

    func setPaper(_ paper: PaperStyle, at index: Int) {
        guard file.pages.indices.contains(index), file.pages[index].background == nil else { return }
        change(String(localized: "Change Paper")) { f, _ in f.pages[index].paper = paper }
    }

    /// Inserts the pages of a PDF after `index`.
    func insertPDF(_ pdf: URL, after index: Int? = nil) throws {
        let access = pdf.startAccessingSecurityScopedResource()
        defer { if access { pdf.stopAccessingSecurityScopedResource() } }
        let pages = try NotebookStore.importPages(of: pdf, into: url)
        let at = min((index ?? currentPage) + 1, file.pages.count)
        change(String(localized: "Insert PDF")) { f, _ in f.pages.insert(contentsOf: pages, at: at) }
    }

    func rename(_ title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != file.title else { return }
        change(String(localized: "Rename")) { f, _ in f.title = clean }
    }

    func setCover(_ color: HighlightColor) {
        guard color != file.cover else { return }
        change(String(localized: "Change Cover")) { f, _ in f.cover = color }
    }

    // MARK: - Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func save() {
        guard loadError == nil, manifestDirty || !dirtyInk.isEmpty else { return }
        do {
            if manifestDirty {
                try NotebookStore.write(file, to: url)
                manifestDirty = false
            }
            for id in dirtyInk {
                try NotebookStore.writeInk(drawings[id] ?? PKDrawing(), to: url, page: id)
            }
            dirtyInk.removeAll()
            NotebookStore.removeUnused(in: url, keeping: file)
        } catch {
            loadError = String(localized: "Couldn't save the notebook: \(error.localizedDescription)")
        }
    }

    // MARK: - Export

    /// The notebook as a PDF: every page with its handwriting drawn on it.
    func exportPDF() -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { return Data() }
        for (i, page) in file.pages.enumerated() {
            let shown = document.page(at: i) ?? pdfPage(for: page)
            var box = shown.bounds(for: .mediaBox)
            box.origin = .zero
            let rotated = shown.rotation % 180 != 0
            if rotated { box.size = CGSize(width: box.height, height: box.width) }
            context.beginPage(mediaBox: &box)
            context.saveGState()
            shown.draw(with: .mediaBox, to: context)
            context.restoreGState()
            context.saveGState()
            // Handwriting is saved with y pointing down.
            context.translateBy(x: 0, y: box.height)
            context.scaleBy(x: 1, y: -1)
            InkRenderer.draw(drawing(at: i).strokes, in: context)
            context.restoreGState()
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}
