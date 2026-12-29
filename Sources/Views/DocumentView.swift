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

/// Note being written in the note sheet: on new text (the selection is
/// captured, as it might change in the meantime) or on an existing highlight.
private struct NoteDraft: Identifiable {
    let id = UUID()
    var selection: PDFSelection?
    var annotationID: String?
    let quote: String
    var body = ""
    var color: HighlightColor?
}

struct DocumentView: View {
    @ObservedObject var session: DocumentSession
    @StateObject private var pdf = PDFController()
    @AppStorage("layout") private var layout: DocumentLayout = .study
    @AppStorage("color") private var activeColor: HighlightColor = .yellow
    /// Highlighter on: every selection is highlighted right away (and on
    /// iPad the Pencil highlights by sweeping over the text).
    @State private var highlighting = false
    /// Custom colors used recently, shown next to the ready-made ones.
    @AppStorage("customColors") private var recentColors = ""
    @State private var pickingCustomColor = false
    @State private var jump: EditorJump?
    @State private var showPanel = false
    @State private var noteDraft: NoteDraft?
    @State private var tappedInPDF = false
    /// Handwriting with Apple Pencil (iPad only).
    @State private var drawing = false
    @State private var inkTool = InkTool()
    @Environment(\.undoManager) private var undoManager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.toggleSidebar) private var toggleSidebar
    @State private var editor = EditorController()
    /// Going from Study to Split: the source opens at the page being read.
    @State private var followOnSplit = false
    @State private var searching = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var exportFile: PDFFile?

    var body: some View {
        VStack(spacing: 0) {
            banners
            content
            if !visibleErrors.isEmpty {
                DiagnosticsBar(diagnostics: visibleErrors, onSelect: goTo)
            }
        }
        .navigationTitle(session.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarRole(.editor)
        .sensoryFeedback(.impact(weight: .light), trigger: session.annotations.count)
        #else
        .navigationSubtitle(statusText)
        #endif
        .toolbar { toolbar }
        .customColorPicker(isPresented: $pickingCustomColor, initial: activeColor) { color in
            activeColor = color
            highlighting = true
        }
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
            NoteSheet(quote: draft.quote, color: draft.color ?? activeColor, text: draft.body,
                      isNew: draft.annotationID == nil) { body, color in
                if let id = draft.annotationID {
                    session.setNote(body, color: color, of: id)
                } else if let selection = draft.selection {
                    activeColor = color
                    session.annotate(selection: selection, kind: .note, color: color, body: body)
                    pdf.clearSelection()
                }
            }
        }
        #if DEBUG
        .task(id: session.pdf == nil) { await runDemoHooks() }
        #endif
        .onAppear { session.undoManager = undoManager }
        .onChange(of: undoManager) { _, manager in session.undoManager = manager }
        .onChange(of: drawing) { _, on in
            pdf.menu = nil
            if on { highlighting = false }
        }
        .onChange(of: highlighting) { _, on in
            guard on else { return }
            drawing = false
            // Text already selected gets highlighted right away.
            if pdf.hasSelection { highlight(activeColor) }
        }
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

    /// Errors, minus "package not found" for packages being downloaded.
    private var visibleErrors: [TypstDiagnostic] {
        let downloading = session.downloadingPackages
        guard !downloading.isEmpty else { return session.errors }
        return session.errors.filter { error in !downloading.contains { error.message.contains($0) } }
    }

    // MARK: - Content

    @ViewBuilder private var content: some View {
        switch layout {
        case .study:
            pdfPane
        case .source:
            SourceEditor(text: $session.text, jump: jump, issues: session.editorIssues, controller: editor)
        case .split:
            HStack(spacing: 0) {
                SourceEditor(text: $session.text, jump: jump, issues: session.editorIssues, controller: editor)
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
                highlighter: highlighting && layout != .source ? activeColor : nil,
                controller: pdf,
                onTapAnnotation: { id in
                    tappedInPDF = id != nil
                    session.selectedAnnotationID = id
                },
                onInkChanged: { page, drawing, undoable in
                    session.setInk(page: page, drawing: drawing, undoable: undoable)
                },
                onErase: { id in session.delete(id) },
                onHighlight: { selection in
                    session.annotate(selection: selection, kind: .highlight, color: activeColor)
                    pdf.clearSelection()
                },
                inkTool: inkTool,
                onScroll: scrollSourceAlong,
                onReady: {
                    if followOnSplit { scrollSourceAlong() }
                    followOnSplit = false
                },
                onJumpToSource: { page, point in Task { await showInSource(page: page, point: point) } }
            )
            .overlay { quickMenu }
            #if os(macOS)
            .overlay(alignment: .bottom) {
                if drawing { InkToolPalette(tool: $inkTool).transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            .animation(.snappy(duration: 0.2), value: drawing)
            #endif
            .overlay(alignment: .bottom) {
                // While the highlighter is on, its colors stay at hand.
                if highlighting && layout != .source {
                    HighlighterPalette(color: $activeColor)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.2), value: highlighting)
            .overlay(alignment: .top) {
                if searching { searchBar }
            }
            .task(id: searching ? query : nil) {
                guard searching else { return }
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                pdf.search(query)
            }
        } else if !session.downloadingPackages.isEmpty {
            ProgressView("Downloading packages…").frame(maxWidth: .infinity, maxHeight: .infinity)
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
        if !session.downloadingPackages.isEmpty {
            Banner(color: .accentColor, symbol: nil,
                   text: String(localized: "Downloading \(session.downloadingPackages.joined(separator: ", "))…")) {
                ProgressView().controlSize(.small)
            }
        }
        if let error = session.packageError {
            Banner(color: .orange, text: error) {
                Button("Try Again") { session.retryPackages() }
            }
        }
    }

    /// Colors, note and delete, right above the annotation that was tapped.
    @ViewBuilder private var quickMenu: some View {
        GeometryReader { geo in
            if let menu = pdf.menu, let annotation = session.annotations.first(where: { $0.id == menu.id }) {
                // Five buttons, the dots and the custom color well.
                let dots = HighlightColor.palette(recent: recentColors).count
                let width: CGFloat = 150 + CGFloat(dots) * 34 + 40, height: CGFloat = 48
                let above = menu.rect.minY - height / 2 - 10
                let y = above > height / 2 ? above : menu.rect.maxY + height / 2 + 10
                AnnotationQuickMenu(
                    annotation: annotation,
                    onColor: { session.setColor($0, of: annotation.id) },
                    onNote: {
                        pdf.menu = nil
                        noteDraft = NoteDraft(annotationID: annotation.id, quote: session.displayText(for: annotation),
                                              body: annotation.body, color: annotation.color)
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
        // On iPad the title stays on the left and the view switcher sits in the middle.
        #if os(iOS)
        let layoutPlacement = ToolbarItemPlacement.secondaryAction
        #else
        let layoutPlacement = ToolbarItemPlacement.principal
        #endif
        #if os(iOS)
        if let toggleSidebar {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: toggleSidebar) {
                    Label("Documents", systemImage: "sidebar.left")
                }
                .help("Show or hide the documents")
            }
        }
        #endif
        ToolbarItem(placement: layoutPlacement) {
            Picker("View", selection: Binding(get: { layout }, set: { new in
                followOnSplit = layout == .study && new == .split
                layout = new
            })) {
                ForEach(DocumentLayout.allCases) { Label($0.label, systemImage: $0.icon).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelStyle(.titleOnly)
            .fixedSize()
        }
        ToolbarItemGroup(placement: .primaryAction) {
            #if os(iOS)
            if session.isCompiling {
                ProgressView().controlSize(.small)
            }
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
            #endif
            if layout != .source {
                Button {
                    drawing.toggle()
                } label: {
                    Label("Handwrite", systemImage: drawing ? "pencil.tip.crop.circle.fill" : "pencil.tip.crop.circle")
                }
                #if os(macOS)
                .help("Write by hand with the mouse or trackpad")
                .keyboardShortcut("d", modifiers: [.command, .shift])
                #else
                .help("Write by hand with Apple Pencil")
                #endif
            }
            if layout != .source && !drawing {
                highlighterMenu
                Button {
                    if let selection = pdf.selection {
                        noteDraft = NoteDraft(selection: selection, quote: selection.string ?? "")
                    }
                } label: {
                    Label("Note", systemImage: "text.bubble")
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
                Label("Annotations", systemImage: "sidebar.right")
            }
            .help("Show annotations")
            moreMenu
        }
    }

    /// One tap turns the highlighter on or off; while it is on, the colors
    /// float above the page. Holding it (or clicking the arrow on Mac) also
    /// picks the color, and turns it on.
    private var highlighterMenu: some View {
        Menu {
            Picker("Color", selection: Binding(get: { activeColor }, set: { activeColor = $0; highlighting = true })) {
                ForEach(HighlightColor.palette(recent: recentColors)) { color in
                    Label { Text(color.label) } icon: { color.swatch }
                        .tag(color)
                }
            }
            .pickerStyle(.inline)
            Button {
                pickingCustomColor = true
            } label: {
                Label("Custom Color…", systemImage: "paintpalette")
            }
        } label: {
            Label { Text("Highlighter") } icon: { activeColor.highlighterIcon(dark: colorScheme == .dark, on: highlighting) }
        } primaryAction: {
            highlighting.toggle()
        }
        .help(highlighting ? String(localized: "Highlighter on: select text to highlight it in \(activeColor.label.lowercased())")
                           : String(localized: "Turn on the highlighter"))
        .accessibilityValue(highlighting ? String(localized: "On") : String(localized: "Off"))
        #if os(macOS)
        .keyboardShortcut("h", modifiers: [.command, .shift])
        #endif
    }

    private var moreMenu: some View {
        Menu {
            #if os(iOS)
            Section(statusText) {}
            #endif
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

    /// Saved, being compiled or edited: shown under the title on Mac, in the ⋯ menu on iPad.
    private var statusText: String {
        if session.isCompiling { return String(localized: "Compiling…") }
        if session.hasUnsavedChanges { return String(localized: "Edited") }
        return String(localized: "Saved · compiled in \(Int(session.lastCompileMs)) ms")
    }

    #if DEBUG
    /// Only for screenshots and testing during development: `-demoSelect <text>` selects
    /// that text in the PDF, `-demoNote YES` also opens the note sheet, `-demoMenu YES`
    /// shows the quick menu of the first annotation as if it had been tapped,
    /// `-demoSearch <text>` searches the PDF, `-demoJump <text>` jumps from the PDF
    /// to the source and back, `-demoBreak <text>` inserts broken source after the first compile.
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
                editor.range = NSRange(location: offset, length: 0)
                await showInPDF()
            }
        }
        if let text = defaults.string(forKey: "demoBreak"),
           let at = session.text.range(of: "= Newton") {
            // An error after a good compile: the last good preview stays.
            try? await Task.sleep(for: .milliseconds(500))
            session.text.insert(contentsOf: text + "\n\n", at: at.lowerBound)
        }
        if let text = defaults.string(forKey: "demoZoomAt") {
            try? await Task.sleep(for: .milliseconds(500))
            pdf.demoZoom(CGFloat(max(1, defaults.double(forKey: "demoZoom"))), at: text)
        }
        if defaults.bool(forKey: "demoHighlighter") { highlighting = true }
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

    /// In Split, the source follows the PDF as it is scrolled.
    private func scrollSourceAlong() {
        guard layout == .split else { return }
        guard let map = session.sourceMap else { return session.loadSourceMap(then: scrollSourceAlong) }
        guard let spot = pdf.readingSpot() else { return }
        editor.scroll(to: map.place(at: spot.position), height: spot.height)
    }

    /// Selects in the editor the source of the text at `point` of page `page`.
    private func showInSource(page: Int, point: CGPoint) async {
        guard let offset = await session.sourceOffset(page: page, point: point) else { return }
        if layout == .study { layout = .split }
        jump = EditorJump(range: Self.wordRange(at: offset, in: session.text), focus: false)
    }

    /// Shows in the PDF the text where the editor's cursor is.
    private func showInPDF() async {
        let positions = await session.pdfPositions(sourceOffset: editor.range.location)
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
    var symbol: String? = "exclamationmark.triangle.fill"
    let text: String
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if let symbol {
                    Image(systemName: symbol)
                        .foregroundStyle(color)
                        .font(.body.weight(.semibold))
                }
                Text(text).font(.callout)
                Spacer(minLength: 8)
                actions
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(color.opacity(0.10))
            Divider()
        }
    }
}

/// Compile errors, docked under the content. Tapping one selects it in the source.
private struct DiagnosticsBar: View {
    let diagnostics: [TypstDiagnostic]
    let onSelect: (TypstDiagnostic) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                Text(diagnostics.count == 1 ? String(localized: "1 error") : String(localized: "\(diagnostics.count) errors"))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("The preview shows the last version without errors.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(diagnostics) { d in
                        Button { onSelect(d) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(d.message).font(.callout)
                                    ForEach(d.hints, id: \.self) { hint in
                                        Label(hint, systemImage: "lightbulb")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 8)
                                if !d.location.isEmpty {
                                    Text(d.location)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(.red.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 10)
            }
            .frame(maxHeight: 132)
        }
        .background(.bar)
    }
}

private struct NoteSheet: View {
    let quote: String
    @State var color: HighlightColor
    let onSave: (String, HighlightColor) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    let isNew: Bool
    private let original: String

    init(quote: String, color: HighlightColor, text: String = "", isNew: Bool = true,
         onSave: @escaping (String, HighlightColor) -> Void) {
        self.quote = quote
        _color = State(initialValue: color)
        _text = State(initialValue: text)
        original = text
        self.isNew = isNew
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(alignment: .top, spacing: 12) {
                        Capsule()
                            .fill(color.color)
                            .frame(width: 4)
                        Text(quote)
                            .font(.system(.body, design: .serif))
                            .foregroundStyle(.secondary)
                            .lineLimit(6)
                    }
                    .padding(.vertical, 2)
                    HighlightColorDots(selected: color, size: 26) { color = $0 }
                } header: {
                    Text(isNew ? LocalizedStringKey("Selected Text") : LocalizedStringKey("Highlighted Text"))
                }
                Section("Note") {
                    TextField("Write your note…", text: $text, axis: .vertical)
                        .lineLimit(5...12)
                        .focused($focused)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? String(localized: "New Note") : original.isEmpty ? String(localized: "Add Note") : String(localized: "Edit Note"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(text, color); dismiss() }
                        // An existing note can be emptied: it goes back to a plain highlight.
                        .disabled(isNew && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { focused = true }
        }
        .frame(minWidth: 420, minHeight: 360)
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
            HighlightColorDots(selected: annotation.color, size: 24, onPick: onColor)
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

/// The highlighter's colors, floating above the page while it is on.
struct HighlighterPalette: View {
    @Binding var color: HighlightColor

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "highlighter")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            HighlightColorDots(selected: color, size: 26) { color = $0 }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        .padding(.bottom, 18)
        .animation(.snappy(duration: 0.15), value: color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Highlighter Color"))
    }
}

extension HighlightColor {
    /// A small colored dot for menus, which otherwise draw icons in one color.
    var swatch: Image {
        #if os(iOS)
        let size = CGSize(width: 20, height: 20)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            platformColor.setFill()
            UIBezierPath(ovalIn: CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)).fill()
        }
        return Image(uiImage: image.withRenderingMode(.alwaysOriginal))
        #else
        let image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            platformColor.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return Image(nsImage: image)
        #endif
    }
}

extension HighlightColor {
    /// Highlighter symbol with a bar in this color underneath, like the text
    /// color button in Pages: it shows which color one tap will use.
    /// The highlighter symbol over a bar of the color; when the highlighter
    /// is on, it sits on a rounded square of the color, like a pressed button.
    func highlighterIcon(dark: Bool, on: Bool = false) -> Image {
        #if os(iOS)
        let config = UIImage.SymbolConfiguration(pointSize: 17, weight: on ? .semibold : .regular)
        let ink = dark ? UIColor.white : UIColor.black
        guard let symbol = UIImage(systemName: "highlighter", withConfiguration: config)?
            .withTintColor(ink.withAlphaComponent(0.85), renderingMode: .alwaysOriginal) else { return Image(systemName: "highlighter") }
        let pad: CGFloat = 5
        let size = CGSize(width: max(symbol.size.width, 22) + pad * 2, height: symbol.size.height + 6 + pad * 2)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            if on {
                platformColor.withAlphaComponent(dark ? 0.45 : 0.4).setFill()
                UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 8).fill()
            }
            symbol.draw(at: CGPoint(x: (size.width - symbol.size.width) / 2, y: pad))
            platformColor.setFill()
            UIBezierPath(roundedRect: CGRect(x: pad + 2, y: size.height - pad - 4, width: size.width - pad * 2 - 4, height: 4), cornerRadius: 2).fill()
        }
        return Image(uiImage: image.withRenderingMode(.alwaysOriginal))
        #else
        guard let symbol = NSImage(systemSymbolName: "highlighter", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: on ? .semibold : .regular)) else { return Image(systemName: "highlighter") }
        let pad: CGFloat = 3
        let size = NSSize(width: max(symbol.size.width, 18) + pad * 2, height: symbol.size.height + 5 + pad * 2)
        let image = NSImage(size: size, flipped: false) { _ in
            if on {
                self.platformColor.withAlphaComponent(dark ? 0.45 : 0.4).setFill()
                NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: 6, yRadius: 6).fill()
            }
            let tinted = symbol.copy() as! NSImage
            tinted.lockFocus()
            (dark ? NSColor.white : NSColor.black).withAlphaComponent(0.8).set()
            NSRect(origin: .zero, size: tinted.size).fill(using: .sourceAtop)
            tinted.unlockFocus()
            tinted.draw(at: NSPoint(x: (size.width - symbol.size.width) / 2, y: 5 + pad), from: .zero, operation: .sourceOver, fraction: 1)
            self.platformColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: pad + 2, y: pad, width: size.width - pad * 2 - 4, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
            return true
        }
        image.isTemplate = false
        return Image(nsImage: image)
        #endif
    }
}

