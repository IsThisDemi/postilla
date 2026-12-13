import SwiftUI

@main
struct PostillaApp: App {
    @StateObject private var workspace = Workspace()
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
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
        } detail: {
            if let session = workspace.session {
                DocumentView(session: session)
                    .id(session.id)
                    .environment(\.toggleSidebar) {
                        withAnimation {
                            columns = (columns == .all || columns == .doubleColumn) ? .detailOnly : .doubleColumn
                        }
                    }
            } else if workspace.folder == nil {
                WelcomeView { pickingFolder = true }
            } else {
                ContentUnavailableView {
                    Label("Choose a Document", systemImage: "doc.text")
                } description: {
                    Text("Select a Typst file in the sidebar to start studying it.")
                }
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
                Section {
                    ForEach(workspace.files, id: \.self) { url in
                        FileRow(
                            name: url.deletingPathExtension().lastPathComponent,
                            folder: subfolder(of: url),
                            details: workspace.details[url]
                        )
                        .tag(url)
                    }
                } header: {
                    Label(folder.lastPathComponent, systemImage: "folder")
                }
            }
        }
        .overlay {
            if workspace.folder != nil && workspace.files.isEmpty {
                ContentUnavailableView {
                    Label("No Typst Files", systemImage: "doc.questionmark")
                } description: {
                    Text("This folder has no .typ files.")
                } actions: {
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

    private func subfolder(of url: URL) -> String? {
        let path = workspace.relativePath(url)
        let parent = (path as NSString).deletingLastPathComponent
        return parent.isEmpty ? nil : parent
    }
}

/// One document in the sidebar: name, subfolder, last change and number of annotations.
private struct FileRow: View {
    let name: String
    let folder: String?
    let details: Workspace.FileDetails?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.richtext")
                .font(.title3)
                .foregroundStyle(.tint)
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
