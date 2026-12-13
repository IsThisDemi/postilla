import Foundation
import SwiftUI

/// Working folder chosen by the user, and the open document.
///
/// On iPad, access to a Files/iCloud folder is granted only after picking it
/// with the picker; the permission is remembered with a "bookmark".
@MainActor
final class Workspace: ObservableObject {
    @Published private(set) var folder: URL?
    @Published private(set) var files: [URL] = []
    /// Last change and number of annotations of each file, for the sidebar.
    @Published private(set) var details: [URL: FileDetails] = [:]

    struct FileDetails: Equatable {
        var modified: Date?
        var annotations = 0
    }
    @Published var selectedFile: URL? {
        didSet { if selectedFile != oldValue { openSelected() } }
    }
    @Published private(set) var session: DocumentSession?
    @Published var error: String?

    private static let bookmarkKey = "folderBookmark"
    private static let lastFileKey = "lastFile"

    init() {
        #if DEBUG
        // Only for testing during development: `-openFolder <path> -openFile <relative>`.
        if let path = UserDefaults.standard.string(forKey: "openFolder") {
            open(folder: URL(fileURLWithPath: path, isDirectory: true))
            if let rel = UserDefaults.standard.string(forKey: "openFile") {
                selectedFile = files.first { relativePath($0) == rel }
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
        session?.save()
        session = nil
        selectedFile = nil
        folder = url
        rescan()
    }

    func rescan() {
        guard let folder else { files = []; return }
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return }
        var found: [URL] = []
        for case let url as URL in enumerator {
            if enumerator.level > 4 { enumerator.skipDescendants(); continue }
            if url.pathExtension.lowercased() == "typ" { found.append(url) }
        }
        files = found.sorted { relativePath($0).localizedStandardCompare(relativePath($1)) == .orderedAscending }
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
    }

    private func openSelected() {
        session?.save()
        refreshDetails()
        guard let selectedFile, let folder else { session = nil; return }
        session = DocumentSession(url: selectedFile, root: folder)
        UserDefaults.standard.set(relativePath(selectedFile), forKey: Self.lastFileKey)
    }

    private func restore() {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: Self.resolveOptions, relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return
        }
        open(folder: url)
        if let last = UserDefaults.standard.string(forKey: Self.lastFileKey) {
            let candidate = url.appendingPathComponent(last)
            if files.contains(where: { $0.standardizedFileURL == candidate.standardizedFileURL }) {
                selectedFile = files.first { $0.standardizedFileURL == candidate.standardizedFileURL }
            }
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
