import PDFKit
import XCTest

/// Typst packages, without the network: archives are built in the test and
/// "Typst Universe" is a local folder.
final class PackageTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("postilla-packages-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
        TypstPackages.downloadFolderOverride = nil
        TypstPackages.universe = URL(string: "https://packages.typst.org")!
    }

    /// A .tar.gz package archive, laid out like the ones on Typst Universe.
    private func makeArchive(name: String, version: String, body: String) throws -> Data {
        let dir = scratch.appendingPathComponent("src-\(name)-\(version)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try """
        [package]
        name = "\(name)"
        version = "\(version)"
        entrypoint = "lib.typ"
        """.write(to: dir.appendingPathComponent("typst.toml"), atomically: true, encoding: .utf8)
        try body.write(to: dir.appendingPathComponent("lib.typ"), atomically: true, encoding: .utf8)
        let archive = scratch.appendingPathComponent("\(name)-\(version).tar.gz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", archive.path, "-C", dir.path, "."]
        try tar.run()
        tar.waitUntilExit()
        XCTAssertEqual(tar.terminationStatus, 0)
        return try Data(contentsOf: archive)
    }

    func testMissingPackageIsReportedThenInstalled() async throws {
        let project = try TemporaryProject(source: "")
        let cache = scratch.appendingPathComponent("cache")
        let engine = try XCTUnwrap(TypstEngine(root: project.root, main: project.document, packageFolders: [cache]))
        let source = "#import \"@preview/greet:0.1.0\": hello\n#hello(\"Ada\")"

        let first = await engine.compile(source)
        XCTAssertNil(first.pdf)
        XCTAssertEqual(first.missingPackages, ["@preview/greet:0.1.0"])

        let archive = try makeArchive(name: "greet", version: "0.1.0", body: "#let hello(name) = [Hello, #name, from a package.]")
        let error = await engine.install(package: "@preview/greet:0.1.0", archive: archive)
        XCTAssertNil(error)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.appendingPathComponent("preview/greet/0.1.0/lib.typ").path))

        let second = await engine.compile(source)
        XCTAssertTrue(second.missingPackages.isEmpty)
        let text = second.pdf.flatMap(PDFDocument.init(data:))?.string ?? ""
        XCTAssertTrue(text.contains("Hello, Ada, from a package."), text)
    }

    func testPackagesAlreadyOnDiskNeedNoDownload() async throws {
        // Like the folders of the Typst command-line tool on Mac.
        let existing = scratch.appendingPathComponent("typst-data")
        let lib = existing.appendingPathComponent("local/notes/1.0.0")
        try FileManager.default.createDirectory(at: lib, withIntermediateDirectories: true)
        try "[package]\nname = \"notes\"\nversion = \"1.0.0\"\nentrypoint = \"lib.typ\"\n"
            .write(to: lib.appendingPathComponent("typst.toml"), atomically: true, encoding: .utf8)
        try "#let tip = [Local package.]".write(to: lib.appendingPathComponent("lib.typ"), atomically: true, encoding: .utf8)

        let project = try TemporaryProject(source: "")
        let engine = try XCTUnwrap(TypstEngine(root: project.root, main: project.document,
                                               packageFolders: [scratch.appendingPathComponent("cache"), existing]))
        let result = await engine.compile("#import \"@local/notes:1.0.0\": tip\n#tip")
        XCTAssertTrue(result.missingPackages.isEmpty)
        XCTAssertTrue(result.pdf.flatMap(PDFDocument.init(data:))?.string?.contains("Local package.") ?? false)
    }

    func testBrokenArchiveIsRejected() async throws {
        let project = try TemporaryProject(source: "")
        let engine = try XCTUnwrap(TypstEngine(root: project.root, main: project.document,
                                               packageFolders: [scratch.appendingPathComponent("cache")]))
        let error = await engine.install(package: "@preview/greet:0.1.0", archive: Data("not an archive".utf8))
        XCTAssertNotNil(error)
    }

    func testSpecsAreParsed() {
        let spec = TypstPackages.Spec("@preview/cetz:0.3.4")
        XCTAssertEqual(spec?.namespace, "preview")
        XCTAssertEqual(spec?.name, "cetz")
        XCTAssertEqual(spec?.version, "0.3.4")
        XCTAssertNil(TypstPackages.Spec("cetz:0.3.4"))
    }

    @MainActor
    func testSessionDownloadsPackagesAndCompiles() async throws {
        // "Typst Universe" served from a local folder.
        let universe = scratch.appendingPathComponent("universe")
        try FileManager.default.createDirectory(at: universe.appendingPathComponent("preview"), withIntermediateDirectories: true)
        // A package that imports another one: both must be fetched.
        try makeArchive(name: "outer", version: "1.0.0", body: "#import \"@preview/inner:2.0.0\": core\n#let shout = [#core!]")
            .write(to: universe.appendingPathComponent("preview/outer-1.0.0.tar.gz"))
        try makeArchive(name: "inner", version: "2.0.0", body: "#let core = [Nested packages work]")
            .write(to: universe.appendingPathComponent("preview/inner-2.0.0.tar.gz"))
        TypstPackages.universe = universe
        TypstPackages.downloadFolderOverride = scratch.appendingPathComponent("downloads")

        let project = try TemporaryProject(source: "#import \"@preview/outer:1.0.0\": shout\n#shout")
        let session = DocumentSession(url: project.document, root: project.root)
        await waitUntil { session.pdf?.string?.contains("Nested packages work!") == true }
        XCTAssertNil(session.packageError)
        XCTAssertTrue(session.downloadingPackages.isEmpty)
    }

    @MainActor
    func testUnknownPackageShowsAnError() async throws {
        let universe = scratch.appendingPathComponent("universe")
        try FileManager.default.createDirectory(at: universe.appendingPathComponent("preview"), withIntermediateDirectories: true)
        TypstPackages.universe = universe
        TypstPackages.downloadFolderOverride = scratch.appendingPathComponent("downloads")

        let project = try TemporaryProject(source: "#import \"@preview/nope:9.9.9\": x\nText.")
        let session = DocumentSession(url: project.document, root: project.root)
        await waitUntil { session.packageError != nil }
        XCTAssertTrue(session.packageError?.contains("@preview/nope:9.9.9") ?? false, session.packageError ?? "")
    }
}
