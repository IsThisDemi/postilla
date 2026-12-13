import SwiftUI

/// The document's highlights and notes, grouped by page.
struct AnnotationsPanel: View {
    @ObservedObject var session: DocumentSession
    @ObservedObject var pdf: PDFController
    @State private var filter = ""
    @State private var scope: Scope = .all

    enum Scope: String, CaseIterable, Identifiable {
        case all, highlights, notes
        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: String(localized: "All")
            case .highlights: String(localized: "Highlights")
            case .notes: String(localized: "Notes")
            }
        }
    }

    /// Annotations that pass the filters, by page; `nil` collects the ones
    /// whose text is no longer in the document.
    private var groups: [(page: Int?, items: [StudyAnnotation])] {
        let query = filter.trimmingCharacters(in: .whitespaces)
        let visible = session.annotations.filter { a in
            let hasNote = !a.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            switch scope {
            case .all: break
            case .highlights: if hasNote { return false }
            case .notes: if !hasNote { return false }
            }
            return query.isEmpty || session.displayText(for: a).localizedStandardContains(query)
                || a.body.localizedStandardContains(query)
        }
        let byPage = Dictionary(grouping: visible) { a -> Int? in
            guard let r = session.resolutions[a.id], r.status != .notFound, r.page >= 0 else { return nil }
            return r.page
        }
        return byPage
            .map { page, items in
                (page, items.sorted { (session.resolutions[$0.id]?.pageRange?.location ?? 0) < (session.resolutions[$1.id]?.pageRange?.location ?? 0) })
            }
            .sorted { ($0.page ?? .max) < ($1.page ?? .max) }
    }

    var body: some View {
        Group {
            if session.annotations.isEmpty && session.ink.isEmpty {
                ContentUnavailableView {
                    Label("No Annotations", systemImage: "highlighter")
                } description: {
                    Text("Select some text in the PDF and pick a color, or add a note.")
                }
            } else {
                list
            }
        }
        .navigationTitle("Annotations")
    }

    private var list: some View {
        List(selection: $session.selectedAnnotationID) {
            Section {
                VStack(spacing: 10) {
                    Picker("Show", selection: $scope) {
                        ForEach(Scope.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    SearchField(text: $filter)
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .selectionDisabled()
            }

            let groups = groups
            if groups.isEmpty {
                Text(filter.isEmpty ? String(localized: "Nothing here yet.") : String(localized: "No annotations match “\(filter)”."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
                    .selectionDisabled()
            }
            ForEach(groups, id: \.page) { group in
                Section {
                    ForEach(group.items) { annotation in
                        AnnotationRow(
                            annotation: annotation,
                            text: session.displayText(for: annotation),
                            resolution: session.resolutions[annotation.id],
                            isSelected: annotation.id == session.selectedAnnotationID,
                            onChange: session.update,
                            onDelete: { session.delete(annotation.id) }
                        )
                        .tag(annotation.id)
                        .listRowBackground(annotation.id == session.selectedAnnotationID
                                           ? annotation.color.color.opacity(0.16) : nil)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { session.delete(annotation.id) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    if let page = group.page {
                        Text("Page \(page + 1)")
                    } else {
                        Label("Not Found in the Document", systemImage: "questionmark.circle")
                    }
                }
            }

            if !session.ink.isEmpty {
                Section("Handwriting") {
                    Label(inkSummary, systemImage: "pencil.tip")
                        .font(.callout)
                        .foregroundStyle(session.detachedInkCount > 0 ? .orange : .secondary)
                        .selectionDisabled()
                }
            }
        }
        #if os(macOS)
        .listStyle(.inset)
        #else
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .systemGroupedBackground))
        #endif
    }

    private var inkSummary: String {
        let n = session.ink.count
        let total = n == 1 ? String(localized: "1 handwritten mark") : String(localized: "\(n) handwritten marks")
        let detached = session.detachedInkCount
        guard detached > 0 else { return total }
        return total + " · " + (detached == 1
            ? String(localized: "1 lost its line and stayed where it was")
            : String(localized: "\(detached) lost their line and stayed where they were"))
    }
}

private struct SearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Filter annotations", text: $text)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Clear"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct AnnotationRow: View {
    let annotation: StudyAnnotation
    let text: String
    let resolution: AnchorResolution?
    let isSelected: Bool
    let onChange: (StudyAnnotation) -> Void
    let onDelete: () -> Void

    private var note: String { annotation.body.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Capsule()
                    .fill(annotation.color.color)
                    .frame(width: 4)
                VStack(alignment: .leading, spacing: 6) {
                    Text(text)
                        .font(.system(.callout, design: .serif))
                        .lineLimit(isSelected ? 10 : 3)
                    if !note.isEmpty, !isSelected {
                        Label {
                            Text(note).lineLimit(3)
                        } icon: {
                            Image(systemName: "text.bubble.fill").foregroundStyle(annotation.color.color)
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                    if resolution?.status == .fuzzy {
                        Label("Text changed, re-attached", systemImage: "arrow.triangle.branch")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            if isSelected { editor }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .contextMenu {
            Menu {
                ForEach(HighlightColor.allCases) { color in
                    Button { recolor(color) } label: { Label { Text(color.label) } icon: { color.swatch } }
                }
            } label: {
                Label("Color", systemImage: "paintpalette")
            }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
        }
    }

    private func recolor(_ color: HighlightColor) {
        var copy = annotation
        copy.color = color
        onChange(copy)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ForEach(HighlightColor.allCases) { color in
                    Button { recolor(color) } label: {
                        Circle()
                            .fill(color.color)
                            .frame(width: 22, height: 22)
                            .overlay(Circle().strokeBorder(.primary.opacity(annotation.color == color ? 0.75 : 0), lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(color.label)
                }
                Spacer()
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.red)
                .help("Delete")
            }
            TextField(
                annotation.kind == .note ? "Note" : "Add a note…",
                text: Binding(
                    get: { annotation.body },
                    set: { value in
                        var copy = annotation
                        copy.body = value
                        copy.kind = value.isEmpty ? .highlight : .note
                        onChange(copy)
                    }
                ),
                axis: .vertical
            )
            .lineLimit(2...10)
            .font(.callout)
            .padding(10)
            .background(.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.quaternary))
            .textFieldStyle(.plain)
        }
    }
}
