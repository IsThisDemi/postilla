import Foundation
import os
#if os(iOS)
import WatchConnectivity
#endif

private let log = Logger(subsystem: "app.postilla", category: "watch")

/// Typst documents shown on the Apple Watch.
///
/// The watch can't run the compiler: the iPhone compiles each document and
/// sends it as blocks of styled text (see `TypstEngine.readingJSON`). The
/// copy on the watch is refreshed when the document changes, while it's
/// open here or the next time Postilla becomes active.
@MainActor
final class WatchSync: NSObject, ObservableObject {
    static let shared = WatchSync()

    /// An iPhone with a paired Apple Watch: only then the menu shows up.
    @Published private(set) var isAvailable = false
    /// Relative paths of the documents on the watch, and the date of the
    /// version sent.
    @Published private(set) var sent: [String: Date] {
        didSet { UserDefaults.standard.set(sent, forKey: Self.key) }
    }

    private static let key = "watchDocuments"
    /// Raised when documents are prepared differently (new headings, say):
    /// everything on the watch is sent again.
    private static let format = 2
    private static let formatKey = "watchFormat"
    private var pending: [String: Task<Void, Never>] = [:]
    /// What was last sent of each document, to skip sending it again unchanged.
    private var lastSent: [String: Int] = [:]

    override init() {
        sent = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: Date] ?? [:]
        super.init()
        #if os(iOS)
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
        #endif
    }

    func contains(_ path: String) -> Bool { sent[path] != nil }

    /// Adds the document to the watch, or takes it off.
    func toggle(_ url: URL, in workspace: Workspace) {
        let path = workspace.relativePath(url)
        if contains(path) {
            sent[path] = nil
            lastSent[path] = nil
            pending[path]?.cancel()
            publishList()
        } else {
            sent[path] = .distantPast
            publishList()
            guard let folder = workspace.folder else { return }
            send(url, path: path, root: folder)
        }
    }

    /// Sends again the documents changed since they were sent; forgets the
    /// ones no longer in the folder.
    func refresh(_ workspace: Workspace) {
        guard let folder = workspace.folder, isAvailable else { return }
        let files = Dictionary(workspace.files.map { (workspace.relativePath($0), $0) }, uniquingKeysWith: { a, _ in a })
        let outdated = UserDefaults.standard.integer(forKey: Self.formatKey) < Self.format
        UserDefaults.standard.set(Self.format, forKey: Self.formatKey)
        var changed = false
        for (path, date) in sent {
            guard let url = files[path] else {
                sent[path] = nil
                changed = true
                continue
            }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .now
            if outdated || modified > date { send(url, path: path, root: folder) }
        }
        if changed { publishList() }
    }

    /// After the open document compiled: refresh its copy on the watch, a
    /// few seconds after the last change.
    func documentCompiled(_ session: DocumentSession, path: String) {
        guard contains(path), isAvailable else { return }
        pending[path]?.cancel()
        pending[path] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let json = await session.readingJSON() else { return }
            self?.transfer(json, path: path, title: session.title)
        }
    }

    private func send(_ url: URL, path: String, root: URL) {
        pending[path]?.cancel()
        pending[path] = Task { [weak self] in
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  let engine = TypstEngine(root: root, main: url) else { return }
            _ = await engine.compile(text)
            guard !Task.isCancelled, let json = await engine.readingJSON() else { return }
            self?.transfer(json, path: path, title: url.deletingPathExtension().lastPathComponent)
        }
    }

    private func transfer(_ json: Data, path: String, title: String) {
        guard contains(path), lastSent[path] != json.hashValue else { return }
        lastSent[path] = json.hashValue
        #if os(iOS)
        let id = Self.id(for: path)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("watch-\(id).json")
        guard (try? json.write(to: file, options: .atomic)) != nil else { return }
        // An older version still waiting to go is replaced.
        for t in WCSession.default.outstandingFileTransfers where t.file.metadata?["id"] as? String == id {
            t.cancel()
        }
        #if targetEnvironment(simulator)
        // The simulator can't transfer files: send the document in pieces
        // as messages, only to test during development.
        let size = 48_000
        let parts = max(1, (json.count + size - 1) / size)
        for i in 0..<parts {
            let piece = json.subdata(in: (i * size)..<min(json.count, (i + 1) * size))
            WCSession.default.sendMessage(["id": id, "title": title, "part": i, "parts": parts, "data": piece],
                                          replyHandler: nil) { log.error("\($0.localizedDescription, privacy: .public)") }
        }
        #else
        WCSession.default.transferFile(file, metadata: ["id": id, "title": title])
        #endif
        sent[path] = .now
        #endif
    }

    /// Tells the watch which documents it should keep.
    private func publishList() {
        #if os(iOS)
        guard WCSession.default.activationState == .activated else { return }
        try? WCSession.default.updateApplicationContext(["documents": sent.keys.map(Self.id(for:))])
        #endif
    }

    /// A stable name for the file on the watch (FNV-1a of the path).
    static func id(for path: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}

#if os(iOS)
extension WatchSync: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let available = state == .activated && session.isPaired
        Task { @MainActor in
            self.isAvailable = available
            if available { self.publishList() }
        }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        let available = session.activationState == .activated && session.isPaired
        Task { @MainActor in self.isAvailable = available }
    }

    nonisolated func session(_ session: WCSession, didFinish transfer: WCSessionFileTransfer, error: Error?) {
        if let error {
            log.error("Couldn't send a document to the watch: \(error.localizedDescription, privacy: .public)")
        } else {
            log.notice("Document sent to the watch")
        }
        try? FileManager.default.removeItem(at: transfer.file.fileURL)
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        // Switched to another watch: start talking to it.
        session.activate()
    }
}
#endif
