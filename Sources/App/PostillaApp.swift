import SwiftUI

@main
struct PostillaApp: App {
    @StateObject private var workspace = Workspace()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(workspace)
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active { workspace.saveAll() }
                }
        }
        #if os(macOS)
        .commands {
            CommandGroup(replacing: .saveItem) {
                Button("Save") { workspace.saveAll() }
                    .keyboardShortcut("s")
            }
        }
        #endif
    }
}

struct RootView: View {
    @EnvironmentObject private var workspace: Workspace
    @State private var pickingFolder = false
    #if DEBUG
    @State private var columns: NavigationSplitViewVisibility =
        UserDefaults.standard.bool(forKey: "hideSidebar") ? .detailOnly : .automatic
    #else
    @State private var columns: NavigationSplitViewVisibility = .automatic
    #endif

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            if let session = workspace.session {
                DocumentView(session: session)
                    .id(session.id)
            } else {
                ContentUnavailableView(
                    workspace.folder == nil ? "Open a Folder" : "Choose a Document",
                    systemImage: "doc.text",
                    description: Text(workspace.folder == nil
                        ? "Choose the folder that contains your .typ files."
                        : "Select a .typ file in the sidebar.")
                )
            }
        }
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { workspace.open(folder: url) }
        }
        .alert("Error", isPresented: Binding(get: { workspace.error != nil }, set: { if !$0 { workspace.error = nil } })) {
            Button("OK") { workspace.error = nil }
        } message: {
            Text(workspace.error ?? "")
        }
    }

    private var sidebar: some View {
        List(selection: $workspace.selectedFile) {
            if let folder = workspace.folder {
                Section(folder.lastPathComponent) {
                    ForEach(workspace.files, id: \.self) { url in
                        Label(workspace.relativePath(url), systemImage: "doc.plaintext")
                            .lineLimit(2)
                            .tag(url)
                    }
                    if workspace.files.isEmpty {
                        Text("No .typ files in this folder").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Postilla")
        .toolbar {
            ToolbarItem {
                Button {
                    pickingFolder = true
                } label: {
                    Label("Open Folder", systemImage: "folder.badge.plus")
                }
            }
            if workspace.folder != nil {
                ToolbarItem {
                    Button {
                        workspace.rescan()
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
            }
        }
    }
}
