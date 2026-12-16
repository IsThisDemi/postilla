import SwiftUI

@main
struct PostillaWatchApp: App {
    @StateObject private var library = Library.shared

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(library)
        }
    }
}

/// The documents sent from the iPhone, the one being read first.
struct LibraryView: View {
    @EnvironmentObject private var library: Library
    @State private var path: [String] = []
    /// The document left open, reopened when the app starts again.
    @SceneStorage("openDocument") private var openDocument = ""

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(library.sorted) { entry in
                    NavigationLink(value: entry.id) {
                        EntryRow(entry: entry)
                    }
                }
            }
            .overlay {
                if library.entries.isEmpty {
                    ContentUnavailableView {
                        Label("No Documents", systemImage: "doc.text")
                    } description: {
                        Text("In Postilla on your iPhone, touch and hold a document and choose Show on Apple Watch.")
                    }
                }
            }
            .navigationTitle("Postilla")
            .navigationDestination(for: String.self) { id in
                ReaderView(id: id)
            }
        }
        .onAppear {
            #if DEBUG
            // Only for testing during development.
            if let id = UserDefaults.standard.string(forKey: "demoOpen") { openDocument = id }
            if UserDefaults.standard.bool(forKey: "demoLibrary") { return }
            #endif
            if !openDocument.isEmpty, library.entries.contains(where: { $0.id == openDocument }) {
                path = [openDocument]
            }
        }
        .onChange(of: path) { _, path in
            openDocument = path.last ?? ""
        }
    }
}

private struct EntryRow: View {
    let entry: LibraryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.title)
                .font(.headline)
                .lineLimit(2)
            if let page = entry.page {
                HStack(spacing: 6) {
                    ProgressView(value: Double(page), total: Double(max(entry.pages, page)))
                        .tint(.orange)
                        .frame(width: 36)
                    Text("Page \(page) of \(max(entry.pages, page))")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            } else {
                Text(entry.pages == 1 ? "1 page" : "\(entry.pages) pages")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
