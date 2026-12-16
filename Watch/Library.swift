import Foundation
import WatchConnectivity
import os

private let log = Logger(subsystem: "app.postilla.watch", category: "sync")

/// A document on the watch.
struct LibraryEntry: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    var updated: Date
    var pages: Int = 1
    /// Where reading stopped: the row at the top of the screen and its page.
    var row: Int?
    var page: Int?
    var opened: Date?
}

/// The documents the iPhone sent, stored in the app's folder, and where
/// reading stopped in each one.
@MainActor
final class Library: NSObject, ObservableObject {
    static let shared = Library()

    @Published private(set) var entries: [LibraryEntry] = []

    private let folder: URL
    private var indexURL: URL { folder.appendingPathComponent("library.json") }

    override init() {
        folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Documents", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        super.init()
        if let data = try? Data(contentsOf: indexURL),
           let stored = try? JSONDecoder().decode([LibraryEntry].self, from: data) {
            entries = stored
        }
        #if DEBUG
        loadDemo()
        #endif
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    /// Most recently read first, then the newest.
    var sorted: [LibraryEntry] {
        entries.sorted { ($0.opened ?? .distantPast, $0.updated) > ($1.opened ?? .distantPast, $1.updated) }
    }

    func fileURL(for id: String) -> URL {
        folder.appendingPathComponent("\(id).json")
    }

    func document(for id: String) -> ReadingDocument? {
        guard let data = try? Data(contentsOf: fileURL(for: id)) else { return nil }
        return try? JSONDecoder().decode(ReadingDocument.self, from: data)
    }

    func remember(id: String, row: Int, page: Int) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].row = row
        entries[i].page = page
        entries[i].opened = .now
        save()
    }

    func setPages(_ pages: Int, for id: String) {
        guard let i = entries.firstIndex(where: { $0.id == id }), entries[i].pages != pages else { return }
        entries[i].pages = pages
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    // MARK: - From the iPhone

    fileprivate func received(file: URL, id: String, title: String) {
        let target = fileURL(for: id)
        try? FileManager.default.removeItem(at: target)
        guard (try? FileManager.default.moveItem(at: file, to: target)) != nil else { return }
        let pages = document(for: id)?.pages ?? 1
        if let i = entries.firstIndex(where: { $0.id == id }) {
            entries[i].title = title
            entries[i].updated = .now
            entries[i].pages = pages
        } else {
            entries.append(LibraryEntry(id: id, title: title, updated: .now, pages: pages))
        }
        save()
    }

    /// Keeps only the documents the iPhone still sends to the watch.
    fileprivate func keep(ids: Set<String>) {
        for entry in entries where !ids.contains(entry.id) {
            try? FileManager.default.removeItem(at: fileURL(for: entry.id))
        }
        entries.removeAll { !ids.contains($0.id) }
        save()
    }

    #if DEBUG
    /// Only for testing during development: `-demoDocument <path to JSON>`
    /// adds the file as "Root Finding".
    private func loadDemo() {
        guard let path = UserDefaults.standard.string(forKey: "demoDocument") else { return }
        let id = "demo"
        try? FileManager.default.removeItem(at: fileURL(for: id))
        try? FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: fileURL(for: id))
        let title = UserDefaults.standard.string(forKey: "demoTitle") ?? "Root Finding"
        if !entries.contains(where: { $0.id == id }) {
            entries.append(LibraryEntry(id: id, title: title, updated: .now, pages: document(for: id)?.pages ?? 1))
        }
    }
    #endif
}

extension Library: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let context = session.receivedApplicationContext
        if let ids = context["documents"] as? [String] {
            Task { @MainActor in self.keep(ids: Set(ids)) }
        }
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        log.notice("Received \(file.fileURL.lastPathComponent, privacy: .public)")
        guard let id = file.metadata?["id"] as? String else { return }
        let title = file.metadata?["title"] as? String ?? "Document"
        // The file is deleted when this method returns: move it out first.
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: file.fileURL, to: temporary)
        } catch {
            log.error("Couldn't keep a received document: \(error.localizedDescription, privacy: .public)")
            return
        }
        Task { @MainActor in self.received(file: temporary, id: id, title: title) }
    }

    #if targetEnvironment(simulator)
    /// Documents in pieces, sent this way only in the simulator (see WatchSync).
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let id = message["id"] as? String, let part = message["part"] as? Int,
              let parts = message["parts"] as? Int, let data = message["data"] as? Data else { return }
        let title = message["title"] as? String ?? "Document"
        let pieces = FileManager.default.temporaryDirectory.appendingPathComponent("pieces-\(id)", isDirectory: true)
        try? FileManager.default.createDirectory(at: pieces, withIntermediateDirectories: true)
        try? data.write(to: pieces.appendingPathComponent("\(part)"))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: pieces.path)) ?? []
        guard names.count == parts else { return }
        var whole = Data()
        for i in 0..<parts {
            whole.append((try? Data(contentsOf: pieces.appendingPathComponent("\(i)"))) ?? Data())
        }
        try? FileManager.default.removeItem(at: pieces)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        guard (try? whole.write(to: file)) != nil else { return }
        log.notice("Received \(id, privacy: .public) in \(parts) pieces")
        Task { @MainActor in self.received(file: file, id: id, title: title) }
    }
    #endif

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        guard let ids = context["documents"] as? [String] else { return }
        Task { @MainActor in self.keep(ids: Set(ids)) }
    }
}
