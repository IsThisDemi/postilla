import PDFKit
import PencilKit
import SwiftUI
import UniformTypeIdentifiers

/// A handwritten notebook: pages to write on, page overview and export.
struct NotebookView: View {
    @ObservedObject var session: NotebookSession
    @State private var writing = true
    @State private var inkTool = InkTool()
    @State private var showPages = false
    @State private var exportFile: PDFFile?
    @State private var insertingPDF = false
    @State private var renaming = false
    @State private var newTitle = ""
    @StateObject private var navigator = NotebookNavigator()
    @Environment(\.undoManager) private var undoManager
    @Environment(\.toggleSidebar) private var toggleSidebar

    var body: some View {
        ZStack(alignment: .bottom) {
            NotebookCanvas(session: session, writing: writing, inkTool: inkTool, navigator: navigator)
                .ignoresSafeArea(edges: .bottom)
            #if os(macOS)
            if writing {
                InkToolPalette(tool: $inkTool)
                    .padding(.bottom, 14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            #endif
            if let error = session.loadError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .padding(12)
                    .background(.regularMaterial, in: Capsule())
                    .padding()
            }
        }
        .animation(.snappy(duration: 0.2), value: writing)
        .navigationTitle(session.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarRole(.editor)
        #else
        .navigationSubtitle(pageStatus)
        #endif
        .toolbar { toolbar }
        .inspector(isPresented: $showPages) {
            PageOverview(session: session) { navigator.go(to: $0) }
                .inspectorColumnWidth(min: 200, ideal: 240, max: 340)
        }
        .fileExporter(
            isPresented: Binding(get: { exportFile != nil }, set: { if !$0 { exportFile = nil } }),
            document: exportFile, contentType: .pdf, defaultFilename: session.title
        ) { _ in }
        .fileImporter(isPresented: $insertingPDF, allowedContentTypes: [.pdf]) { result in
            guard case .success(let url) = result else { return }
            try? session.insertPDF(url)
        }
        .alert("Rename Notebook", isPresented: $renaming) {
            TextField("Title", text: $newTitle)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { session.rename(newTitle) }
        }
        .onAppear { session.undoManager = undoManager }
        .onChange(of: undoManager) { _, manager in session.undoManager = manager }
        .onDisappear { session.save() }
        #if DEBUG
        .task { runDemoHooks() }
        #endif
    }

    private var pageStatus: String {
        String(localized: "Page \(session.currentPage + 1) of \(session.pages.count)")
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        #if os(iOS)
        if let toggleSidebar {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: toggleSidebar) {
                    Label("Documents", systemImage: "sidebar.left")
                }
                .help("Show or hide the documents")
            }
        }
        ToolbarItem(placement: .secondaryAction) {
            Text(pageStatus)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        #endif
        ToolbarItemGroup(placement: .primaryAction) {
            #if os(iOS)
            let _ = session.inkRevision
            Button {
                undoManager?.undo()
            } label: {
                Label("Undo", systemImage: "arrow.uturn.backward")
            }
            .disabled(!(undoManager?.canUndo ?? false))
            Button {
                undoManager?.redo()
            } label: {
                Label("Redo", systemImage: "arrow.uturn.forward")
            }
            .disabled(!(undoManager?.canRedo ?? false))
            #endif
            Button {
                writing.toggle()
            } label: {
                Label("Handwrite", systemImage: writing ? "pencil.tip.crop.circle.fill" : "pencil.tip.crop.circle")
            }
            #if os(macOS)
            .help("Write by hand with the mouse or trackpad")
            .keyboardShortcut("d", modifiers: [.command, .shift])
            #else
            .help("Write by hand with Apple Pencil")
            #endif
            addPageMenu
            Button {
                showPages.toggle()
            } label: {
                Label("Pages", systemImage: "square.grid.2x2")
            }
            .help("Show all pages")
            moreMenu
        }
    }

    private var addPageMenu: some View {
        Menu {
            Section("Paper") {
                ForEach(PaperStyle.Pattern.allCases) { pattern in
                    Button {
                        addPage(pattern: pattern)
                    } label: {
                        Label(pattern.label, systemImage: pattern.symbol)
                    }
                }
            }
            Button("Insert PDF Pages…", systemImage: "doc.badge.plus") { insertingPDF = true }
        } label: {
            Label("Add Page", systemImage: "plus.rectangle.portrait")
        } primaryAction: {
            addPage(pattern: nil)
        }
        .help("Add a page after this one")
        #if os(macOS)
        .keyboardShortcut("n", modifiers: [.command, .shift])
        #endif
    }

    private func addPage(pattern: PaperStyle.Pattern?) {
        var paper: PaperStyle?
        if let pattern {
            let current = session.pages.indices.contains(session.currentPage) ? session.pages[session.currentPage] : nil
            paper = PaperStyle(pattern: pattern, tint: current?.background == nil ? current?.paper.tint ?? .white : .white)
        }
        let index = session.addPage(paper: paper)
        DispatchQueue.main.async { navigator.go(to: index) }
    }

    private var moreMenu: some View {
        Menu {
            if session.pages.indices.contains(session.currentPage), session.pages[session.currentPage].background == nil {
                let page = session.pages[session.currentPage]
                Menu("Paper of This Page", systemImage: "doc.richtext") {
                    Picker("Pattern", selection: Binding(get: { page.paper.pattern }, set: {
                        session.setPaper(PaperStyle(pattern: $0, tint: page.paper.tint), at: session.currentPage)
                    })) {
                        ForEach(PaperStyle.Pattern.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
                    }
                    Picker("Color", selection: Binding(get: { page.paper.tint }, set: {
                        session.setPaper(PaperStyle(pattern: page.paper.pattern, tint: $0), at: session.currentPage)
                    })) {
                        ForEach(PaperStyle.Tint.allCases) { Text($0.label).tag($0) }
                    }
                }
            }
            Button("Duplicate Page", systemImage: "plus.square.on.square") { session.duplicatePage(session.currentPage) }
            Button("Delete Page", systemImage: "trash", role: .destructive) { session.deletePage(session.currentPage) }
                .disabled(session.pages.count < 2)
            Divider()
            Picker("Cover", selection: Binding(get: { session.file.cover }, set: { session.setCover($0) })) {
                ForEach(HighlightColor.presets) { color in
                    Label { Text(color.label) } icon: { color.swatch }.tag(color)
                }
            }
            Button("Rename…", systemImage: "pencil") {
                newTitle = session.title
                renaming = true
            }
            Divider()
            Button("Export PDF…", systemImage: "square.and.arrow.up") {
                session.save()
                exportFile = PDFFile(data: session.exportPDF())
            }
            #if os(macOS)
            .keyboardShortcut("e", modifiers: [.command, .shift])
            #endif
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
    }

    #if DEBUG
    /// Only for testing during development: `-demoNotebookInk YES` writes on
    /// the first page, `-demoPages YES` opens the page overview.
    private func runDemoHooks() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "demoNotebookInk"), session.drawing(at: 0).strokes.isEmpty {
            session.setDrawing(DemoInk.notebookPage(), at: 0)
        }
        if defaults.bool(forKey: "demoPages") { showPages = true }
        if defaults.bool(forKey: "demoReading") { writing = false }
    }
    #endif
}

// MARK: - Page overview

/// Every page as a thumbnail: tap to go there, drag to reorder, menu to
/// duplicate, delete or change the paper.
private struct PageOverview: View {
    @ObservedObject var session: NotebookSession
    let onSelect: (Int) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 14)], spacing: 16) {
                    ForEach(Array(session.pages.enumerated()), id: \.element.id) { index, page in
                        PageThumbnail(session: session, index: index, selected: index == session.currentPage)
                            .id(page.id)
                            .onTapGesture { onSelect(index) }
                            .draggable(page.id)
                            .dropDestination(for: String.self) { items, _ in
                                guard let id = items.first, let from = session.pages.firstIndex(where: { $0.id == id }) else { return false }
                                session.movePage(from, to: index)
                                return true
                            }
                            .contextMenu {
                                Button("Add Page After", systemImage: "plus") { session.addPage(after: index) }
                                Button("Duplicate", systemImage: "plus.square.on.square") { session.duplicatePage(index) }
                                if index > 0 {
                                    Button("Move Up", systemImage: "arrow.up") { session.movePage(index, to: index - 1) }
                                }
                                if index < session.pages.count - 1 {
                                    Button("Move Down", systemImage: "arrow.down") { session.movePage(index, to: index + 1) }
                                }
                                if page.background == nil {
                                    Menu("Paper", systemImage: "doc.richtext") {
                                        ForEach(PaperStyle.Pattern.allCases) { pattern in
                                            Button(pattern.label, systemImage: pattern.symbol) {
                                                session.setPaper(PaperStyle(pattern: pattern, tint: page.paper.tint), at: index)
                                            }
                                        }
                                    }
                                }
                                Divider()
                                Button("Delete", systemImage: "trash", role: .destructive) { session.deletePage(index) }
                                    .disabled(session.pages.count < 2)
                            }
                    }
                }
                .padding(14)
            }
            .onAppear { proxy.scrollTo(session.pages[safe: session.currentPage]?.id, anchor: .center) }
        }
        .safeAreaInset(edge: .top) {
            HStack {
                Text("Pages").font(.headline)
                Spacer()
                Text("\(session.pages.count) pages").font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar)
        }
    }
}

private struct PageThumbnail: View {
    @ObservedObject var session: NotebookSession
    let index: Int
    let selected: Bool

    var body: some View {
        VStack(spacing: 6) {
            let page = session.pages[index]
            Group {
                if let image = render(page) {
                    Image(decorative: image, scale: 2)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Rectangle().fill(.white)
                        .aspectRatio(page.width / page.height, contentMode: .fit)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 3)
                    .padding(-4)
            }
            Text(index + 1, format: .number)
                .font(.caption.monospacedDigit().weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.accentColor : .secondary)
        }
    }

    private func render(_ page: NotebookPage) -> CGImage? {
        let _ = session.inkRevision
        let width: CGFloat = 180
        let scale = width / page.width
        let size = CGSize(width: width, height: page.height * scale)
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.scaleBy(x: scale, y: scale)
        let shown = session.document.page(at: index) ?? session.pdfPage(for: page)
        context.saveGState()
        shown.draw(with: .mediaBox, to: context)
        context.restoreGState()
        context.translateBy(x: 0, y: page.height)
        context.scaleBy(x: 1, y: -1)
        InkRenderer.draw(session.drawing(at: index).strokes, in: context)
        return context.makeImage()
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

extension HighlightColor {
    /// A deeper version of the color, for notebook covers.
    var coverColor: Color {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        #if os(macOS)
        (platformColor.usingColorSpace(.sRGB) ?? platformColor).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        #else
        platformColor.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        #endif
        return Color(hue: h, saturation: min(1, s * 1.5 + 0.15), brightness: b * 0.82)
    }
}

// MARK: - New notebook

struct NewNotebookSheet: View {
    let onCreate: (String, HighlightColor, PaperStyle, PaperSize) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var cover: HighlightColor = .blue
    @State private var paper = PaperStyle()
    @State private var size: PaperSize = .a4Portrait

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 18) {
                        CoverPreview(title: title, color: cover)
                        VStack(alignment: .leading, spacing: 12) {
                            TextField("Title", text: $title, prompt: Text("Notebook title"))
                                .font(.title3)
                            HStack(spacing: 10) {
                                ForEach(HighlightColor.presets) { color in
                                    Button {
                                        cover = color
                                    } label: {
                                        Circle().fill(color.coverColor)
                                            .frame(width: 24, height: 24)
                                            .overlay(Circle().strokeBorder(.primary.opacity(cover == color ? 0.8 : 0), lineWidth: 2).padding(-3))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(color.label)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
                Section("Paper") {
                    HStack(spacing: 12) {
                        ForEach(PaperStyle.Pattern.allCases) { pattern in
                            Button {
                                paper.pattern = pattern
                            } label: {
                                VStack(spacing: 6) {
                                    PaperSwatch(style: PaperStyle(pattern: pattern, tint: paper.tint))
                                        .frame(width: 58, height: 76)
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .strokeBorder(paper.pattern == pattern ? Color.accentColor : .secondary.opacity(0.3),
                                                              lineWidth: paper.pattern == pattern ? 2.5 : 1)
                                        }
                                    Text(pattern.label).font(.caption)
                                        .foregroundStyle(paper.pattern == pattern ? Color.accentColor : .secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    Picker("Color", selection: $paper.tint) {
                        ForEach(PaperStyle.Tint.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Size", selection: $size) {
                        ForEach(PaperSize.allCases) { Text($0.label).tag($0) }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("New Notebook")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        onCreate(clean.isEmpty ? String(localized: "Notebook") : clean, cover, paper, size)
                        dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(width: 460, height: 460)
        #endif
    }
}

/// A notebook cover with its title, like a book in Books.
struct CoverPreview: View {
    let title: String
    let color: HighlightColor

    var body: some View {
        UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 3, bottomTrailingRadius: 8, topTrailingRadius: 8,
                               style: .continuous)
            .fill(color.coverColor.gradient)
            .overlay(alignment: .leading) {
                // The spine.
                Rectangle().fill(.black.opacity(0.12)).frame(width: 7)
            }
            .overlay(alignment: .topLeading) {
                Text(title.isEmpty ? String(localized: "Notebook") : title)
                    .font(.system(size: 13, weight: .semibold, design: .serif))
                    .foregroundStyle(.white)
                    .lineLimit(4)
                    .minimumScaleFactor(0.6)
                    .padding(.leading, 15)
                    .padding(.trailing, 8)
                    .padding(.top, 12)
            }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 3, bottomTrailingRadius: 8,
                                              topTrailingRadius: 8, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 3, x: 1, y: 2)
            .frame(width: 90, height: 120)
    }
}

/// A small piece of paper drawn with its pattern.
private struct PaperSwatch: View {
    let style: PaperStyle

    var body: some View {
        Canvas { context, size in
            context.withCGContext { cg in
                // Patterns are drawn at page scale: show them a bit bigger.
                cg.translateBy(x: 0, y: size.height)
                cg.scaleBy(x: 0.55, y: -0.55)
                PaperPage.drawPaper(style, in: CGRect(x: 0, y: 0, width: size.width / 0.55, height: size.height / 0.55), context: cg)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

// MARK: - New review deck

struct NewDeckSheet: View {
    let onCreate: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $title, prompt: Text("Exam or subject"))
                } footer: {
                    Text("You can add questions one by one, or import them from a folder of text files or a JSON file.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("New Review Deck")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        onCreate(clean.isEmpty ? String(localized: "Review") : clean)
                        dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(width: 420, height: 220)
        #endif
    }
}
