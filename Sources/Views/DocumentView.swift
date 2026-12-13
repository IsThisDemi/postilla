import PDFKit
import SwiftUI
import UniformTypeIdentifiers

enum DocumentLayout: String, CaseIterable, Identifiable {
    case study, split, source
    var id: String { rawValue }

    var label: String {
        switch self {
        case .study: String(localized: "Study")
        case .split: String(localized: "Split")
        case .source: String(localized: "Source")
        }
    }

    var icon: String {
        switch self {
        case .study: "doc.richtext"
        case .split: "rectangle.split.2x1"
        case .source: "chevron.left.forwardslash.chevron.right"
        }
    }
}

/// Selection captured when creating a note (the note is written in a separate
/// sheet, and in the meantime the selection in the PDF might change).
private struct NoteDraft: Identifiable {
    let id = UUID()
    let selection: PDFSelection
    let quote: String
    var body = ""
}

struct DocumentView: View {
    @ObservedObject var session: DocumentSession
    @StateObject private var pdf = PDFController()
    @AppStorage("layout") private var layout: DocumentLayout = .study
    @AppStorage("color") private var activeColor: HighlightColor = .yellow
    @State private var jump: EditorJump?
    @State private var showPanel = false
    @State private var noteDraft: NoteDraft?
    @State private var tappedInPDF = false
    /// Handwriting with Apple Pencil (iPad only).
    @State private var drawing = false
    @Environment(\.undoManager) private var undoManager
    @State private var cursor = EditorCursor()
    @State private var searching = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var exportFile: PDFFile?

    var body: some View {
        VStack(spacing: 0) {
            banners
            content
            if !session.errors.isEmpty {
                DiagnosticsBar(diagnostics: session.errors, onSelect: goTo)
            }
        }
        .navigationTitle(session.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar { toolbar }
        .inspector(isPresented: $showPanel) {
            AnnotationsPanel(session: session, pdf: pdf)
                .inspectorColumnWidth(min: 260, ideal: 320, max: 420)
        }
        .fileExporter(
            isPresented: Binding(get: { exportFile != nil }, set: { if !$0 { exportFile = nil } }),
            document: exportFile, contentType: .pdf,
            defaultFilename: String(localized: "\(session.title) (annotated)")
        ) { _ in }
        .sheet(item: $noteDraft) { draft in
            NoteSheet(quote: draft.quote, color: activeColor) { body in
                session.annotate(selection: draft.selection, kind: .note, color: activeColor, body: body)
                pdf.clearSelection()
            }
        }
        #if DEBUG
        .task(id: session.pdf == nil) { await runDemoHooks() }
        #endif
        .onAppear { session.undoManager = undoManager }
        .onChange(of: undoManager) { _, manager in session.undoManager = manager }
        .onChange(of: drawing) { _, _ in pdf.menu = nil }
        .onChange(of: layout) { _, _ in pdf.menu = nil }
        .onChange(of: session.selectedAnnotationID) { _, id in
            if pdf.menu?.id != id { pdf.menu = nil }
            guard let id else { return }
            // Tapped in the PDF: it is already visible and the quick menu is showing.
            if tappedInPDF { tappedInPDF = false; return }
            showPanel = true
            guard let r = session.resolutions[id], r.status != .notFound else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                pdf.reveal(page: r.page, range: r.pageRange)
            }
        }
    }

    // MARK: - Content

    @ViewBuilder private var content: some View {
        switch layout {
        case .study:
            pdfPane
        case .source:
            SourceEditor(text: $session.text, jump: jump, issues: session.editorIssues, cursor: cursor)
        case .split:
            HStack(spacing: 0) {
                SourceEditor(text: $session.text, jump: jump, issues: session.editorIssues, cursor: cursor)
                    .frame(minWidth: 280)
                Divider()
                pdfPane
                    .frame(minWidth: 320)
            }
        }
    }

    @ViewBuilder private var pdfPane: some View {
        if let document = session.pdf {
            PDFStudyView(
                document: document,
                annotations: session.annotations,
                resolutions: session.resolutions,
                selectedID: session.selectedAnnotationID,
                ink: session.ink,
                inkPlacements: session.inkPlacements,
                drawingEnabled: drawing,
                controller: pdf,
                onTapAnnotation: { id in
                    tappedInPDF = id != nil
                    session.selectedAnnotationID = id
                },
                onInkChanged: { page, drawing in session.setInk(page: page, drawing: drawing) },
                onErase: { id in session.delete(id) },
                onJumpToSource: { page, point in Task { await showInSource(page: page, point: point) } }
            )
            .overlay { quickMenu }
            .overlay(alignment: .top) {
                if searching { searchBar }
            }
            .task(id: searching ? query : nil) {
                guard searching else { return }
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                pdf.search(query)
            }
        } else if session.isCompiling {
            ProgressView("Compiling…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView(
                "No Preview",
                systemImage: "exclamationmark.triangle",
                description: Text(session.errors.isEmpty ? "The document is empty." : "Fix the errors to see the PDF.")
            )
        }
    }

    @ViewBuilder private var banners: some View {
        if session.externalConflict {
            Banner(color: .orange, text: String(localized: "The file was changed by another app while you had unsaved changes.")) {
                Button("Use Version on Disk") { session.reloadFromDisk() }
                Button("Keep Mine") { session.keepMine() }
            }
        }
        if let error = session.loadError {
            Banner(color: .red, text: error) { EmptyView() }
        }
    }

    /// Colors, note and delete, right above the annotation that was tapped.
    @ViewBuilder private var quickMenu: some View {
        GeometryReader { geo in
            if let menu = pdf.menu, let annotation = session.annotations.first(where: { $0.id == menu.id }) {
                let width: CGFloat = 340, height: CGFloat = 48
                let above = menu.rect.minY - height / 2 - 10
                let y = above > height / 2 ? above : menu.rect.maxY + height / 2 + 10
                AnnotationQuickMenu(
                    annotation: annotation,
                    onColor: { session.setColor($0, of: annotation.id) },
                    onNote: {
                        pdf.menu = nil
                        showPanel = true
                    },
                    onSource: {
                        pdf.menu = nil
                        guard let r = session.resolutions[annotation.id],
                              let start = pdf.startPoint(page: r.page, range: r.pageRange) else { return }
                        Task { await showInSource(page: start.page, point: start.point) }
                    },
                    onDelete: {
                        pdf.menu = nil
                        session.delete(annotation.id)
                    }
                )
                .frame(height: height)
                .position(x: min(max(menu.rect.midX, width / 2 + 8), geo.size.width - width / 2 - 8),
                          y: min(y, geo.size.height - height / 2 - 8))
                .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.15), value: pdf.menu)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search in document", text: $query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit { pdf.showNextResult() }
                .frame(width: 220)
                #if os(iOS)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                #endif
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(pdf.searchResults.isEmpty
                     ? String(localized: "No results")
                     : String(localized: "\(pdf.searchIndex + 1) of \(pdf.searchResults.count)"))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Button { pdf.showNextResult(-1) } label: { Image(systemName: "chevron.up") }
                .disabled(pdf.searchResults.isEmpty)
                .help("Previous match")
                .keyboardShortcut("g", modifiers: [.command, .shift])
            Button { pdf.showNextResult() } label: { Image(systemName: "chevron.down") }
                .disabled(pdf.searchResults.isEmpty)
                .help("Next match")
                .keyboardShortcut("g", modifiers: .command)
            Button { closeSearch() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                .help("Close search")
                .keyboardShortcut(.cancelAction)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
        .padding(.top, 10)
        .fixedSize()
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("View", selection: $layout) {
                ForEach(DocumentLayout.allCases) { Label($0.label, systemImage: $0.icon).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelStyle(.titleOnly)
            .fixedSize()
        }
        ToolbarItemGroup(placement: .primaryAction) {
            #if os(iOS)
            // On Mac, Edit ▸ Undo and ⌘Z do the same.
            let _ = session.undoRevision
            Button {
                undoManager?.undo()
            } label: {
                Label("Undo", systemImage: "arrow.uturn.backward")
            }
            .help(undoManager?.undoMenuItemTitle ?? String(localized: "Undo"))
            .disabled(!(undoManager?.canUndo ?? false))
            Button {
                undoManager?.redo()
            } label: {
                Label("Redo", systemImage: "arrow.uturn.forward")
            }
            .help(undoManager?.redoMenuItemTitle ?? String(localized: "Redo"))
            .disabled(!(undoManager?.canRedo ?? false))
            if layout != .source {
                Button {
                    drawing.toggle()
                } label: {
                    Label("Handwrite", systemImage: drawing ? "pencil.tip.crop.circle.fill" : "pencil.tip.crop.circle")
                }
                .help("Write by hand with Apple Pencil")
            }
            #endif
            if layout != .source && !drawing {
                ForEach(HighlightColor.allCases) { color in
                    Button {
                        activeColor = color
                        highlight(color)
                    } label: {
                        Image(systemName: activeColor == color ? "highlighter" : "circle.fill")
                            .foregroundStyle(color.color)
                    }
                    .help("Highlight in \(color.label.lowercased())")
                    .disabled(!pdf.hasSelection)
                }
                Button {
                    if let selection = pdf.selection {
                        noteDraft = NoteDraft(selection: selection, quote: selection.string ?? "")
                    }
                } label: {
                    Label("Note", systemImage: "note.text.badge.plus")
                }
                .help("Add a note to the selected text")
                .disabled(!pdf.hasSelection)
            }
            if layout != .source {
                Button {
                    if searching { searchFocused = true } else { searching = true; searchFocused = true }
                } label: {
                    Label("Search", systemImage: "magnifyingglass")
                }
                .help("Search in document")
                .keyboardShortcut("f", modifiers: .command)
            }
            Button {
                showPanel.toggle()
            } label: {
                Label("Annotations", systemImage: "list.bullet.rectangle")
            }
            .help("Show annotations")
            moreMenu
            status
        }
    }

    private var moreMenu: some View {
        Menu {
            Button {
                guard let selection = pdf.selection, let start = pdf.startPoint(of: selection) else { return }
                Task { await showInSource(page: start.page, point: start.point) }
            } label: {
                Label("Show Selection in Source", systemImage: "chevron.left.forwardslash.chevron.right")
            }
            .disabled(!pdf.hasSelection || layout == .source)
            .keyboardShortcut("j", modifiers: [.command, .shift])
            Button {
                Task { await showInPDF() }
            } label: {
                Label("Show Cursor in PDF", systemImage: "doc.text.magnifyingglass")
            }
            .disabled(layout == .study)
            .keyboardShortcut("j", modifiers: .command)
            Divider()
            Button {
                exportAnnotatedPDF()
            } label: {
                Label("Export Annotated PDF…", systemImage: "square.and.arrow.up")
            }
            .disabled(session.pdf == nil)
            .keyboardShortcut("e", modifiers: [.command, .shift])
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .help("More")
    }

    private var status: some View {
        Group {
            if session.isCompiling {
                ProgressView().controlSize(.small)
            } else if session.hasUnsavedChanges {
                Image(systemName: "pencil.circle").foregroundStyle(.secondary).help("Changes not saved yet")
            } else {
                Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
                    .help("Saved · compiled in \(Int(session.lastCompileMs)) ms")
            }
        }
    }

    #if DEBUG
    /// Only for screenshots and testing during development: `-demoSelect <text>` selects
    /// that text in the PDF, `-demoNote YES` also opens the note sheet, `-demoMenu YES`
    /// shows the quick menu of the first annotation as if it had been tapped,
    /// `-demoSearch <text>` searches the PDF, `-demoJump <text>` jumps from the PDF
    /// to the source and back.
    private func runDemoHooks() async {
        guard session.pdf != nil else { return }
        let defaults = UserDefaults.standard
        if let text = defaults.string(forKey: "demoInk"), session.ink.isEmpty,
           let found = session.pdf?.findString(text, withOptions: []).first, let page = found.pages.first,
           let index = session.pdf?.index(for: page) {
            session.setInk(page: index, drawing: DemoInk.marks(around: InkLayout.toTopDown(found.bounds(for: page), on: page)))
        }
        if let text = defaults.string(forKey: "demoSelect") {
            try? await Task.sleep(for: .milliseconds(600))
            if let found = pdf.document?.findString(text, withOptions: []).first {
                pdf.select(found)
                if defaults.bool(forKey: "demoNote") {
                    noteDraft = NoteDraft(selection: found, quote: found.string ?? "")
                }
            }
        }
        if defaults.bool(forKey: "demoMenu") {
            try? await Task.sleep(for: .milliseconds(900))
        }
        if defaults.bool(forKey: "demoMenu"), let first = session.annotations.first,
           let r = session.resolutions[first.id], let page = pdf.document?.page(at: r.page) {
            tappedInPDF = true
            session.selectedAnnotationID = first.id
            pdf.showMenu(for: first.id, on: page)
        }
        if let text = defaults.string(forKey: "demoSearch") {
            try? await Task.sleep(for: .milliseconds(600))
            searching = true
            query = text
        }
        if defaults.string(forKey: "demoJump") != nil {
            try? await Task.sleep(for: .milliseconds(900))
        }
        if let text = defaults.string(forKey: "demoJump"),
           let found = pdf.document?.findString(text, withOptions: []).first,
           let start = pdf.startPoint(of: found) {
            await showInSource(page: start.page, point: start.point)
            try? await Task.sleep(for: .milliseconds(500))
            let offset = (session.text as NSString).range(of: text).location
            if offset != NSNotFound {
                cursor.range = NSRange(location: offset, length: 0)
                await showInPDF()
            }
        }
        if defaults.bool(forKey: "demoDraw") {
            try? await Task.sleep(for: .milliseconds(400))
            pdf.clearSelection()
            drawing = true
        }
    }
    #endif

    // MARK: - Actions

    private func highlight(_ color: HighlightColor) {
        guard let selection = pdf.selection else { return }
        session.annotate(selection: selection, kind: .highlight, color: color)
        pdf.clearSelection()
    }

    private func closeSearch() {
        searching = false
        searchFocused = false
        pdf.endSearch()
    }

    /// Selects in the editor the source of the text at `point` of page `page`.
    private func showInSource(page: Int, point: CGPoint) async {
        guard let offset = await session.sourceOffset(page: page, point: point) else { return }
        if layout == .study { layout = .split }
        jump = EditorJump(range: Self.wordRange(at: offset, in: session.text), focus: false)
    }

    /// Shows in the PDF the text where the editor's cursor is.
    private func showInPDF() async {
        let positions = await session.pdfPositions(sourceOffset: cursor.range.location)
        guard let first = positions.first else { return }
        if layout == .source {
            layout = .split
            try? await Task.sleep(for: .milliseconds(400))
        }
        // Typst gives the baseline: move up into the line.
        pdf.flash(page: first.page, point: CGPoint(x: first.point.x, y: first.point.y - 3))
    }

    /// The word around `offset`, so the jump is visible in the editor.
    static func wordRange(at offset: Int, in text: String) -> NSRange {
        let ns = text as NSString
        let n = ns.length
        var lo = max(0, min(offset, n)), hi = lo
        func isWord(_ i: Int) -> Bool {
            guard let scalar = UnicodeScalar(ns.character(at: i)) else { return true }
            return CharacterSet.alphanumerics.contains(scalar)
        }
        while lo > 0, isWord(lo - 1) { lo -= 1 }
        while hi < n, isWord(hi) { hi += 1 }
        return NSRange(location: lo, length: hi - lo)
    }

    private func exportAnnotatedPDF() {
        guard let document = session.pdf,
              let data = AnnotatedPDF.make(from: document, annotations: session.annotations, resolutions: session.resolutions,
                                           ink: session.ink, placements: session.inkPlacements)
        else { return }
        exportFile = PDFFile(data: data)
    }

    private func goTo(_ diagnostic: TypstDiagnostic) {
        guard let start = diagnostic.utf16Start else { return }
        if layout == .study { layout = .split }
        let end = max(start, diagnostic.utf16End ?? start)
        jump = EditorJump(range: NSRange(location: start, length: end - start))
    }
}

// MARK: - Components

private struct Banner<Actions: View>: View {
    let color: Color
    let text: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(color)
            Text(text).font(.callout)
            Spacer()
            actions
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(color.opacity(0.12))
    }
}

private struct DiagnosticsBar: View {
    let diagnostics: [TypstDiagnostic]
    let onSelect: (TypstDiagnostic) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(diagnostics) { d in
                        Button { onSelect(d) } label: {
                            HStack(alignment: .firstTextBaseline) {
                                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(d.message).font(.callout)
                                    if !d.location.isEmpty {
                                        Text(d.location).font(.caption).foregroundStyle(.secondary)
                                    }
                                    ForEach(d.hints, id: \.self) { Text("hint: \($0)").font(.caption).foregroundStyle(.secondary) }
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
            }
            .frame(maxHeight: 120)
        }
        .background(.red.opacity(0.06))
    }
}

private struct NoteSheet: View {
    let quote: String
    let color: HighlightColor
    let onSave: (String) -> Void
    @State private var body_ = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Selected Text") {
                    Text(quote).font(.callout).foregroundStyle(.secondary).lineLimit(6)
                }
                Section("Note") {
                    TextField("Write your note…", text: $body_, axis: .vertical)
                        .lineLimit(4...12)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("New Note")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(body_); dismiss() }
                }
            }
        }
        .frame(minWidth: 380, minHeight: 320)
    }
}

private struct AnnotationQuickMenu: View {
    let annotation: StudyAnnotation
    let onColor: (HighlightColor) -> Void
    let onNote: () -> Void
    let onSource: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            ForEach(HighlightColor.allCases) { color in
                Button { onColor(color) } label: {
                    Circle()
                        .fill(color.color)
                        .frame(width: 24, height: 24)
                        .overlay(Circle().strokeBorder(.primary.opacity(annotation.color == color ? 0.8 : 0), lineWidth: 2.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(color.label)
            }
            Divider().frame(height: 24)
            Button(action: onNote) {
                Image(systemName: annotation.body.isEmpty ? "note.text.badge.plus" : "note.text")
                    .font(.system(size: 17))
            }
            .buttonStyle(.plain)
            .help(annotation.body.isEmpty ? String(localized: "Add a note") : String(localized: "Edit note"))
            .accessibilityLabel(annotation.body.isEmpty ? String(localized: "Add a note") : String(localized: "Edit note"))
            Button(action: onSource) {
                Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: 15, weight: .semibold))
            }
            .buttonStyle(.plain)
            .help(String(localized: "Show in Source"))
            .accessibilityLabel(String(localized: "Show in Source"))
            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash").font(.system(size: 17)).foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .help(String(localized: "Delete"))
            .accessibilityLabel(String(localized: "Delete"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        .fixedSize()
    }
}

/// PDF ready to be saved with the system's file dialog.
struct PDFFile: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

