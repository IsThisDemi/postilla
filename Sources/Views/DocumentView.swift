import PDFKit
import SwiftUI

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
            SourceEditor(text: $session.text, jump: jump, issues: session.editorIssues)
        case .split:
            HStack(spacing: 0) {
                SourceEditor(text: $session.text, jump: jump, issues: session.editorIssues)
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
                onErase: { id in session.delete(id) }
            )
            .overlay { quickMenu }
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
                let width: CGFloat = 300, height: CGFloat = 48
                let above = menu.rect.minY - height / 2 - 10
                let y = above > height / 2 ? above : menu.rect.maxY + height / 2 + 10
                AnnotationQuickMenu(
                    annotation: annotation,
                    onColor: { session.setColor($0, of: annotation.id) },
                    onNote: {
                        pdf.menu = nil
                        showPanel = true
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
            Button {
                showPanel.toggle()
            } label: {
                Label("Annotations", systemImage: "list.bullet.rectangle")
            }
            .help("Show annotations")
            status
        }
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
    /// shows the quick menu of the first annotation as if it had been tapped.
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

