import SwiftUI
import UniformTypeIdentifiers

@main
struct PostillaApp: App {
    @StateObject private var workspace = Workspace()
    @StateObject private var watch = WatchSync.shared
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS) && DEBUG
    @NSApplicationDelegateAdaptor(SnapshotDelegate.self) private var snapshot
    #endif

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(workspace)
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active { workspace.saveAll() }
                    if phase == .active { watch.refresh(workspace) }
                }
                .onReceive(watch.$isAvailable) { available in
                    guard available else { return }
                    #if DEBUG
                    // Only for testing during development: `-watchFile <relative path>`
                    // shows that document on the watch.
                    if let path = UserDefaults.standard.string(forKey: "watchFile"), !watch.contains(path),
                       let url = workspace.files.first(where: { workspace.relativePath($0) == path }) {
                        watch.toggle(url, in: workspace)
                    }
                    #endif
                    watch.refresh(workspace)
                }
        }
        #if os(macOS)
        .defaultSize(width: 1400, height: 900)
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
    @ObservedObject private var watch = WatchSync.shared
    @State private var pickingFolder = false
    @State private var creatingNotebook = false
    @State private var creatingDeck = false
    @State private var importing: ImportKind?
    @State private var deleting: WorkspaceItem?
    #if DEBUG
    @State private var columns: NavigationSplitViewVisibility =
        UserDefaults.standard.bool(forKey: "hideSidebar") ? .detailOnly
            : UserDefaults.standard.bool(forKey: "showSidebar") ? .doubleColumn : .automatic
    #else
    @State private var columns: NavigationSplitViewVisibility = .automatic
    #endif

    enum ImportKind: Identifiable {
        case pdfNotebook, reviewFile, reviewFolder
        var id: Self { self }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
                .modifier(OwnSidebarToggle(active: workspace.session != nil || workspace.notebook != nil))
        } detail: {
            detail
                .environment(\.toggleSidebar) {
                    withAnimation {
                        columns = (columns == .all || columns == .doubleColumn) ? .detailOnly : .doubleColumn
                    }
                }
        }
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { workspace.open(folder: url) }
        }
        .fileImporter(isPresented: Binding(get: { importing != nil }, set: { if !$0 { importing = nil } }),
                      allowedContentTypes: importTypes) { [importing] result in
            guard case .success(let url) = result else { return }
            switch importing {
            case .pdfNotebook: workspace.importPDFNotebook(from: url)
            case .reviewFile, .reviewFolder: workspace.importDeck(from: url)
            case nil: break
            }
        }
        .sheet(isPresented: $creatingNotebook) {
            NewNotebookSheet { title, cover, paper, size in
                workspace.createNotebook(title: title, cover: cover, paper: paper, size: size)
            }
        }
        .sheet(isPresented: $creatingDeck) {
            NewDeckSheet { title in workspace.createDeck(title: title) }
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let deleting { workspace.delete(deleting) }
                deleting = nil
            }
        } message: {
            Text("This can't be undone.")
        }
        #if DEBUG
        .onAppear {
            // Only for testing during development: `-demoNewNotebook YES` opens the sheet.
            if UserDefaults.standard.bool(forKey: "demoNewNotebook") { creatingNotebook = true }
        }
        #endif
        .alert("Error", isPresented: Binding(get: { workspace.error != nil }, set: { if !$0 { workspace.error = nil } })) {
            Button("OK") { workspace.error = nil }
        } message: {
            Text(workspace.error ?? "")
        }
    }

    private var importTypes: [UTType] {
        switch importing {
        case .pdfNotebook: [.pdf]
        case .reviewFolder: [.folder]
        default: [.json]
        }
    }

    private var deleteTitle: String {
        guard let deleting else { return "" }
        return String(localized: "Delete “\(deleting.name)”?")
    }

    @ViewBuilder
    private var detail: some View {
        if let session = workspace.session {
            DocumentView(session: session)
                .id(session.id)
        } else if let notebook = workspace.notebook {
            NotebookView(session: notebook)
                .id(notebook.id)
        } else if let deck = workspace.deck {
            ReviewDeckView(session: deck)
                .id(deck.id)
        } else if workspace.folder == nil {
            WelcomeView { pickingFolder = true }
        } else {
            ContentUnavailableView {
                Label("Choose Something to Study", systemImage: "books.vertical")
            } description: {
                Text("Pick a Typst document, a notebook or a review deck in the sidebar.")
            }
        }
    }

    private var sidebar: some View {
        List(selection: $workspace.selection) {
            if let folder = workspace.folder {
                if !workspace.files.isEmpty {
                    Section {
                        ForEach(workspace.files, id: \.self) { url in
                            FileRow(
                                symbol: "doc.richtext", tint: .accentColor,
                                name: url.deletingPathExtension().lastPathComponent,
                                folder: subfolder(of: url),
                                details: workspace.details[url],
                                onWatch: watch.isAvailable && watch.contains(workspace.relativePath(url))
                            )
                            .tag(WorkspaceItem.document(url))
                            .contextMenu { documentMenu(url) }
                        }
                    } header: {
                        Label(folder.lastPathComponent, systemImage: "folder")
                    }
                }
                if !workspace.notebooks.isEmpty {
                    Section("Notebooks") {
                        ForEach(workspace.notebooks, id: \.self) { url in
                            NotebookRow(url: url, folder: subfolder(of: url))
                                .tag(WorkspaceItem.notebook(url))
                                .contextMenu { itemMenu(.notebook(url)) }
                        }
                    }
                }
                if !workspace.decks.isEmpty {
                    Section("Review") {
                        ForEach(workspace.decks, id: \.self) { url in
                            DeckRow(url: url, folder: subfolder(of: url))
                                .tag(WorkspaceItem.deck(url))
                                .contextMenu { itemMenu(.deck(url)) }
                        }
                    }
                }
            }
        }
        .overlay {
            if workspace.folder != nil && workspace.isEmpty {
                ContentUnavailableView {
                    Label("Nothing Here Yet", systemImage: "tray")
                } description: {
                    Text("This folder has no Typst files, notebooks or review decks.")
                } actions: {
                    Button("New Notebook") { creatingNotebook = true }
                    Button("Import Review Questions") { importing = .reviewFolder }
                    Button("Choose Another Folder") { pickingFolder = true }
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
                .help("Open a folder")
            }
            if workspace.folder != nil {
                ToolbarItem {
                    Menu {
                        Section("Notebooks") {
                            Button("New Notebook…", systemImage: "book.closed") { creatingNotebook = true }
                            Button("Notebook from PDF…", systemImage: "doc.badge.plus") { importing = .pdfNotebook }
                        }
                        Section("Review") {
                            Button("New Review Deck…", systemImage: "rectangle.stack.badge.plus") { creatingDeck = true }
                            Button("Import Questions from Folder…", systemImage: "folder") { importing = .reviewFolder }
                            Button("Import Questions from JSON…", systemImage: "curlybraces") { importing = .reviewFile }
                        }
                    } label: {
                        Label("New", systemImage: "plus")
                    }
                    .help("New notebook or review deck")
                }
                ToolbarItem {
                    Button {
                        workspace.rescan()
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .help("Look for new files")
                }
            }
        }
    }

    @ViewBuilder
    private func documentMenu(_ url: URL) -> some View {
        if watch.isAvailable {
            if watch.contains(workspace.relativePath(url)) {
                Button("Remove from Apple Watch", systemImage: "applewatch.slash") { watch.toggle(url, in: workspace) }
            } else {
                Button("Show on Apple Watch", systemImage: "applewatch") { watch.toggle(url, in: workspace) }
            }
            Divider()
        }
        itemMenu(.document(url))
    }

    @ViewBuilder
    private func itemMenu(_ item: WorkspaceItem) -> some View {
        #if os(macOS)
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        Divider()
        #endif
        Button("Delete…", role: .destructive) { deleting = item }
    }

    private func subfolder(of url: URL) -> String? {
        let path = workspace.relativePath(url)
        let parent = (path as NSString).deletingLastPathComponent
        return parent.isEmpty ? nil : parent
    }
}

/// A notebook in the sidebar: its cover color and number of pages.
private struct NotebookRow: View {
    let url: URL
    let folder: String?

    var body: some View {
        let file = try? NotebookStore.read(url)
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill((file?.cover ?? .blue).coverColor.gradient)
                .overlay(alignment: .leading) {
                    Rectangle().fill(.black.opacity(0.18)).frame(width: 3)
                }
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .frame(width: 20, height: 26)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(file?.title ?? url.deletingPathExtension().lastPathComponent)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if let folder {
                        Text(folder).lineLimit(1).truncationMode(.middle)
                        Text(verbatim: "·")
                    }
                    Text("\(file?.pages.count ?? 0) pages")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}

/// A review deck in the sidebar: how many questions are waiting today.
private struct DeckRow: View {
    let url: URL
    let folder: String?

    var body: some View {
        let deck = try? ReviewDeck.read(from: url)
        let due = deck.map { d in
            ReviewScheduler.queue(cards: d.cards.map(\.id), progress: d.progress, newPerDay: d.newPerDay).today.count
        } ?? 0
        HStack(spacing: 10) {
            Image(systemName: "rectangle.stack.fill")
                .font(.title3)
                .foregroundStyle(.orange)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(deck?.title ?? WorkspaceItem.deck(url).name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if let folder {
                        Text(folder).lineLimit(1).truncationMode(.middle)
                        Text(verbatim: "·")
                    }
                    Text("\(deck?.cards.count ?? 0) questions")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if due > 0 {
                Text(due, format: .number)
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.orange, in: Capsule())
                    .help("Questions to review today")
            }
        }
        .padding(.vertical, 3)
    }
}

/// One document in the sidebar: name, subfolder, last change and number of annotations.
private struct FileRow: View {
    let symbol: String
    let tint: Color
    let name: String
    let folder: String?
    let details: Workspace.FileDetails?
    var onWatch = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if let folder {
                        Text(folder).lineLimit(1).truncationMode(.middle)
                        Text(verbatim: "·")
                    }
                    if let modified = details?.modified {
                        Text(modified, format: .relative(presentation: .named))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if onWatch {
                Image(systemName: "applewatch")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("On Apple Watch")
            }
            if let count = details?.annotations, count > 0 {
                Text(count, format: .number)
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .help("Annotations")
            }
        }
        .padding(.vertical, 3)
    }
}

/// First launch: what the app does and a button to get started.
private struct WelcomeView: View {
    let onOpen: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 32) {
                VStack(spacing: 14) {
                    Image("Logo")
                        .resizable()
                        .frame(width: 112, height: 112)
                        .clipShape(RoundedRectangle(cornerRadius: 25, style: .continuous))
                        .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
                    Text("Welcome to Postilla")
                        .font(.largeTitle.bold())
                    Text("Mark up your Typst documents like paper. Edit them like code.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                VStack(alignment: .leading, spacing: 22) {
                    Feature(symbol: "highlighter", title: "Highlights and notes that stay put",
                            text: "Edit the source and every mark follows its text.")
                    Feature(symbol: "pencil.tip.crop.circle", title: "Write with Apple Pencil",
                            text: "Circle, underline and scribble in the margins.")
                    Feature(symbol: "chevron.left.forwardslash.chevron.right", title: "A real Typst editor",
                            text: "Syntax colors, errors where they are and a live preview.")
                }
                .frame(maxWidth: 420)
                Button(action: onOpen) {
                    Label("Open a Folder", systemImage: "folder")
                        .frame(maxWidth: 260)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Text("Choose the folder that contains your .typ files. Your files are never modified.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            .padding(40)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private struct Feature: View {
        let symbol: String
        let title: LocalizedStringKey
        let text: LocalizedStringKey

        var body: some View {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(text).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Documents and notebooks put their own sidebar button in the toolbar (the
/// inspector hides the system one), so the system button in the sidebar goes:
/// otherwise, with the sidebar open, there are two.
private struct OwnSidebarToggle: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        #if os(iOS)
        if active {
            content.toolbar(removing: .sidebarToggle)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if os(macOS) && DEBUG
import AppKit

/// Only for development: `-snapshot <file.png> -windowSize <w>x<h>` takes a
/// picture of the window and quits. The window is never visible: it sits
/// behind the desktop picture, on the Retina display so the picture is sharp.
/// `-snapshotAppearance light|dark` picks the appearance.
final class SnapshotDelegate: NSObject, NSApplicationDelegate {
    private var path: String? { UserDefaults.standard.string(forKey: "snapshot") }

    func applicationWillFinishLaunching(_ notification: Notification) {
        guard path != nil else { return }
        NSApp.setActivationPolicy(.accessory)
        // Draw the window as if it were in front, without bringing it forward.
        Self.pretendActive(NSWindow.self, #selector(getter: NSWindow.isKeyWindow))
        Self.pretendActive(NSWindow.self, #selector(getter: NSWindow.isMainWindow))
        Self.pretendActive(NSApplication.self, #selector(getter: NSApplication.isActive))
        for name in ["hasKeyAppearance", "hasMainAppearance", "_hasActiveAppearance",
                     "_hasActiveAppearanceIgnoringKeyFocus", "_hasKeyAppearance", "_hasMainAppearance"] {
            Self.pretendActive(NSWindow.self, NSSelectorFromString(name))
        }
        switch UserDefaults.standard.string(forKey: "snapshotAppearance") {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated { (note.object as? NSWindow).map(Self.hide) }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let path else { return }
        let delay = UserDefaults.standard.double(forKey: "snapshotDelay")
        DispatchQueue.main.asyncAfter(deadline: .now() + (delay > 0 ? delay : 6)) {
            MainActor.assumeIsolated { Self.capture(to: path) }
            NSApp.terminate(nil)
        }
    }

    private static func pretendActive(_ cls: AnyClass, _ selector: Selector) {
        guard let method = class_getInstanceMethod(cls, selector) else { return }
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        method_setImplementation(method, imp_implementationWithBlock(yes))
    }

    private static let hiddenLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)

    @MainActor private static func hide(_ window: NSWindow) {
        guard window.level != hiddenLevel else { return }
        window.level = hiddenLevel
        window.ignoresMouseEvents = true
        window.collectionBehavior.insert(.transient)
        let screen = NSScreen.screens.first { $0.backingScaleFactor >= 2 } ?? NSScreen.main
        let size = UserDefaults.standard.string(forKey: "windowSize")?.split(separator: "x").compactMap { Double($0) }
        let (w, h) = size?.count == 2 ? (size![0], size![1]) : (1512, 945)
        let origin = screen?.visibleFrame.origin ?? .zero
        window.setFrame(NSRect(x: origin.x, y: origin.y, width: w, height: h), display: true)
    }

    private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    @MainActor private static func capture(to path: String) {
        guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.frame.width > 400 }),
              let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let symbol = dlsym(handle, "CGWindowListCreateImage")
        else { return }
        let create = unsafeBitCast(symbol, to: CreateImage.self)
        // Just this window, without its shadow, at full resolution.
        let includingWindow: UInt32 = 1 << 3, boundsIgnoreFraming: UInt32 = 1 << 0, bestResolution: UInt32 = 1 << 3
        guard let image = create(.null, includingWindow, UInt32(window.windowNumber), boundsIgnoreFraming | bestResolution)?
            .takeRetainedValue() else { return }
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif
