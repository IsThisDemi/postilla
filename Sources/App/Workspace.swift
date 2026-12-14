import Foundation
import SwiftUI

/// Something in the working folder that can be opened.
enum WorkspaceItem: Hashable {
    /// A Typst document (`.typ`).
    case document(URL)
    /// A handwritten notebook (a `.postillanote` folder).
    case notebook(URL)
    /// A set of review questions (`.review.json`).
    case deck(URL)

    var url: URL {
        switch self {
        case .document(let url), .notebook(let url), .deck(let url): url
        }
    }

    static let notebookExtension = "postillanote"
    static let deckSuffix = ".review.json"

    /// The kind of item `url` is, if Postilla can open it.
    init?(url: URL) {
        let name = url.lastPathComponent.lowercased()
        if url.pathExtension.lowercased() == "typ" {
            self = .document(url)
        } else if url.pathExtension.lowercased() == Self.notebookExtension {
            self = .notebook(url)
        } else if name.hasSuffix(Self.deckSuffix) {
            self = .deck(url)
        } else {
            return nil
        }
    }

    /// Name shown in the sidebar, without extensions.
    var name: String {
        let file = url.lastPathComponent
        switch self {
        case .deck: return String(file.dropLast(Self.deckSuffix.count))
        default: return url.deletingPathExtension().lastPathComponent
        }
    }
}

/// Working folder chosen by the user, and the open document.
///
/// On iPad, access to a Files/iCloud folder is granted only after picking it
/// with the picker; the permission is remembered with a "bookmark".
@MainActor
final class Workspace: ObservableObject {
    @Published private(set) var folder: URL?
    /// Typst documents.
    @Published private(set) var files: [URL] = []
    /// Handwritten notebooks.
    @Published private(set) var notebooks: [URL] = []
    /// Review question sets.
    @Published private(set) var decks: [URL] = []
    /// Last change and number of annotations of each file, for the sidebar.
    @Published private(set) var details: [URL: FileDetails] = [:]

    struct FileDetails: Equatable {
        var modified: Date?
        var annotations = 0
    }
    @Published var selection: WorkspaceItem? {
        didSet { if selection != oldValue { openSelected() } }
    }
    @Published private(set) var session: DocumentSession?
    @Published private(set) var notebook: NotebookSession?
    @Published private(set) var deck: ReviewDeckSession?
    @Published var error: String?

    private static let bookmarkKey = "folderBookmark"
    private static let lastFileKey = "lastFile"

    init() {
        #if DEBUG
        // Only for testing during development: `-openFolder <path> -openFile <relative>`.
        if let path = UserDefaults.standard.string(forKey: "openFolder") {
            open(folder: URL(fileURLWithPath: path, isDirectory: true))
            if let rel = UserDefaults.standard.string(forKey: "openFile") {
                selection = allItems.first { relativePath($0.url) == rel }
            }
            return
        }
        // `-welcome YES` starts as on first launch.
        if UserDefaults.standard.bool(forKey: "welcome") { return }
        #endif
        restore()
    }

    func open(folder url: URL) {
        stopAccess()
        guard url.startAccessingSecurityScopedResource() || FileManager.default.isReadableFile(atPath: url.path) else {
            error = String(localized: "No permission to open this folder.")
            return
        }
        if let data = try? url.bookmarkData(options: Self.bookmarkOptions, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        }
        saveAll()
        session = nil
        notebook = nil
        deck = nil
        selection = nil
        folder = url
        rescan()
    }

    var allItems: [WorkspaceItem] {
        files.map(WorkspaceItem.document) + notebooks.map(WorkspaceItem.notebook) + decks.map(WorkspaceItem.deck)
    }

    var isEmpty: Bool { files.isEmpty && notebooks.isEmpty && decks.isEmpty }

    func rescan() {
        guard let folder else { files = []; notebooks = []; decks = []; return }
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return }
        var documents: [URL] = [], notebooks: [URL] = [], decks: [URL] = []
        for case let url as URL in enumerator {
            if enumerator.level > 4 { enumerator.skipDescendants(); continue }
            switch WorkspaceItem(url: url) {
            case .document(let u): documents.append(u)
            case .notebook(let u):
                notebooks.append(u)
                // A notebook is a folder, but its contents are its own business.
                enumerator.skipDescendants()
            case .deck(let u): decks.append(u)
            case nil: break
            }
        }
        let order = { (a: URL, b: URL) in self.relativePath(a).localizedStandardCompare(self.relativePath(b)) == .orderedAscending }
        files = documents.sorted(by: order)
        self.notebooks = notebooks.sorted(by: order)
        self.decks = decks.sorted(by: order)
        refreshDetails()
    }

    func refreshDetails() {
        var out: [URL: FileDetails] = [:]
        for url in files {
            let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let saved = AnnotationFile.load(for: url)
            out[url] = FileDetails(modified: modified, annotations: saved.annotations.count + saved.ink.count)
        }
        details = out
    }

    func relativePath(_ url: URL) -> String {
        guard let folder else { return url.lastPathComponent }
        let base = folder.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : url.lastPathComponent
    }

    func saveAll() {
        session?.save()
        notebook?.save()
        deck?.save()
    }

    private func openSelected() {
        saveAll()
        refreshDetails()
        session = nil
        notebook = nil
        deck = nil
        guard let selection, let folder else { return }
        switch selection {
        case .document(let url): session = DocumentSession(url: url, root: folder)
        case .notebook(let url): notebook = NotebookSession(url: url)
        case .deck(let url): deck = ReviewDeckSession(url: url)
        }
        UserDefaults.standard.set(relativePath(selection.url), forKey: Self.lastFileKey)
    }

    // MARK: - Creating and importing

    /// A file name in the folder that isn't taken yet: "Name", "Name 2", ...
    func freeURL(named name: String, suffix: String, isDirectory: Bool = false) -> URL? {
        guard let folder else { return nil }
        let clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = clean.isEmpty ? String(localized: "Untitled") : clean
        for i in 1...999 {
            let candidate = folder.appendingPathComponent((i == 1 ? base : "\(base) \(i)") + suffix, isDirectory: isDirectory)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    /// Adds a newly written item to the sidebar and opens it.
    func didCreate(_ item: WorkspaceItem) {
        rescan()
        selection = allItems.first { $0.url.standardizedFileURL == item.url.standardizedFileURL } ?? item
    }

    func createNotebook(title: String, cover: HighlightColor, paper: PaperStyle, size: PaperSize) {
        guard let url = freeURL(named: title, suffix: "." + WorkspaceItem.notebookExtension, isDirectory: true) else { return }
        do {
            try NotebookStore.create(at: url, title: title, cover: cover, paper: paper, size: size)
            didCreate(.notebook(url))
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// A new notebook whose pages are the pages of a PDF, to write on.
    func importPDFNotebook(from pdf: URL) {
        let access = pdf.startAccessingSecurityScopedResource()
        defer { if access { pdf.stopAccessingSecurityScopedResource() } }
        let title = pdf.deletingPathExtension().lastPathComponent
        guard let url = freeURL(named: title, suffix: "." + WorkspaceItem.notebookExtension, isDirectory: true) else { return }
        do {
            try NotebookStore.create(fromPDF: pdf, at: url, title: title)
            didCreate(.notebook(url))
        } catch {
            self.error = error.localizedDescription
        }
    }

    func createDeck(title: String) {
        guard let url = freeURL(named: title, suffix: WorkspaceItem.deckSuffix) else { return }
        do {
            try ReviewDeck(title: title).write(to: url)
            didCreate(.deck(url))
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Imports review questions: a JSON file, or a folder of `.txt` files in
    /// the format of the `ripasso` command-line tool.
    func importDeck(from source: URL, sourcePDF: URL? = nil) {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        do {
            var deck = try ReviewImport.load(from: source)
            guard let url = freeURL(named: deck.title, suffix: WorkspaceItem.deckSuffix) else { return }
            if let sourcePDF { deck.sourcePDF = try copySourcePDF(sourcePDF, for: url) }
            try deck.write(to: url)
            didCreate(.deck(url))
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Copies the PDF the questions were cut from next to the deck; returns its name.
    func copySourcePDF(_ pdf: URL, for deckURL: URL) throws -> String {
        let access = pdf.startAccessingSecurityScopedResource()
        defer { if access { pdf.stopAccessingSecurityScopedResource() } }
        let target = deckURL.deletingLastPathComponent().appendingPathComponent(pdf.lastPathComponent)
        if target.standardizedFileURL != pdf.standardizedFileURL {
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            try FileManager.default.copyItem(at: pdf, to: target)
        }
        return target.lastPathComponent
    }

    /// Deletes a notebook or deck (Typst documents are left alone).
    func delete(_ item: WorkspaceItem) {
        if selection == item { selection = nil }
        do {
            try FileManager.default.removeItem(at: item.url)
        } catch {
            self.error = error.localizedDescription
        }
        rescan()
    }

    private func restore() {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: Self.resolveOptions, relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return
        }
        open(folder: url)
        if let last = UserDefaults.standard.string(forKey: Self.lastFileKey) {
            let candidate = url.appendingPathComponent(last).standardizedFileURL
            selection = allItems.first { $0.url.standardizedFileURL == candidate }
        }
    }

    private func stopAccess() {
        folder?.stopAccessingSecurityScopedResource()
    }

    #if os(macOS)
    private static let bookmarkOptions: URL.BookmarkCreationOptions = []
    private static let resolveOptions: URL.BookmarkResolutionOptions = []
    #else
    private static let bookmarkOptions: URL.BookmarkCreationOptions = []
    private static let resolveOptions: URL.BookmarkResolutionOptions = []
    #endif
}
