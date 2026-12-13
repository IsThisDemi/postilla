import Foundation

/// Typst packages (`#import "@preview/name:1.0.0"`).
///
/// The compiler never touches the network: when a document imports a package
/// that is not on disk, the compile reports it as missing, the app downloads
/// it from Typst Universe and installs it, then compiles again.
enum TypstPackages {
    /// Where downloaded packages are kept. They can be downloaded again at any
    /// time, so they live in the caches folder.
    static var downloadFolder: URL {
        if let downloadFolderOverride { return downloadFolderOverride }
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #if os(macOS)
        return base.appendingPathComponent("app.postilla.mac/packages", isDirectory: true)
        #else
        return base.appendingPathComponent("packages", isDirectory: true)
        #endif
    }

    /// For tests: download somewhere else.
    nonisolated(unsafe) static var downloadFolderOverride: URL?

    /// Package folders in order of priority; downloads go into the first one.
    /// On Mac the folders of the Typst command-line tool come next, so packages
    /// it already downloaded (and `@local` ones) work offline too.
    static var searchFolders: [URL] {
        var folders = [downloadFolder]
        #if os(macOS)
        let home = FileManager.default.homeDirectoryForCurrentUser
        folders.append(home.appendingPathComponent("Library/Application Support/typst/packages", isDirectory: true))
        folders.append(home.appendingPathComponent("Library/Caches/typst/packages", isDirectory: true))
        #endif
        return folders
    }

    struct Spec: Hashable {
        let namespace: String
        let name: String
        let version: String

        /// Parses "@namespace/name:version".
        init?(_ string: String) {
            guard string.hasPrefix("@"), let slash = string.firstIndex(of: "/"),
                  let colon = string.lastIndex(of: ":"), slash < colon else { return nil }
            namespace = String(string[string.index(after: string.startIndex)..<slash])
            name = String(string[string.index(after: slash)..<colon])
            version = String(string[string.index(after: colon)...])
            guard !namespace.isEmpty, !name.isEmpty, !version.isEmpty else { return nil }
        }

        var description: String { "@\(namespace)/\(name):\(version)" }
    }

    enum DownloadError: LocalizedError {
        case notOnUniverse(String)
        case notFound(String)
        case server(String, Int)

        var errorDescription: String? {
            switch self {
            case .notOnUniverse(let spec):
                String(localized: "\(spec) isn’t on Typst Universe. Put it in the Typst packages folder to use it.")
            case .notFound(let spec):
                String(localized: "\(spec) doesn’t exist on Typst Universe. Check the name and version.")
            case .server(let spec, let status):
                String(localized: "Couldn’t download \(spec) (error \(status)).")
            }
        }
    }

    nonisolated(unsafe) static var universe = URL(string: "https://packages.typst.org")!

    /// Downloads the package archive (.tar.gz) from Typst Universe. Only the
    /// `preview` namespace is published there.
    static func download(_ spec: Spec, session: URLSession = .shared) async throws -> Data {
        guard spec.namespace == "preview" else { throw DownloadError.notOnUniverse(spec.description) }
        let url = universe.appendingPathComponent("preview/\(spec.name)-\(spec.version).tar.gz")
        let (data, response) = try await session.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        if status == 404 { throw DownloadError.notFound(spec.description) }
        guard (200..<300).contains(status) else { throw DownloadError.server(spec.description, status) }
        return data
    }
}
