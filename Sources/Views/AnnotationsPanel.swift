import SwiftUI

/// List of the document's highlights and notes, in page order.
struct AnnotationsPanel: View {
    @ObservedObject var session: DocumentSession
    @ObservedObject var pdf: PDFController
    @State private var filter = ""

    private var sorted: [StudyAnnotation] {
        let query = filter.trimmingCharacters(in: .whitespaces)
        return session.annotations.filter {
            query.isEmpty || session.displayText(for: $0).localizedStandardContains(query)
                || $0.body.localizedStandardContains(query)
        }
        .sorted {
            let a = session.resolutions[$0.id], b = session.resolutions[$1.id]
            let pa = a.map { $0.page >= 0 ? $0.page : Int.max } ?? Int.max
            let pb = b.map { $0.page >= 0 ? $0.page : Int.max } ?? Int.max
            if pa != pb { return pa < pb }
            return (a?.pageRange?.location ?? 0) < (b?.pageRange?.location ?? 0)
        }
    }

    var body: some View {
        Group {
            if session.annotations.isEmpty && session.ink.isEmpty {
                ContentUnavailableView(
                    "No Annotations",
                    systemImage: "highlighter",
                    description: Text("Select some text in the PDF and pick a color, or add a note.")
                )
            } else {
                List(selection: $session.selectedAnnotationID) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Filter annotations", text: $filter)
                            .textFieldStyle(.plain)
                            .autocorrectionDisabled()
                        if !filter.isEmpty {
                            Button { filter = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                                .buttonStyle(.plain)
                                .accessibilityLabel(String(localized: "Clear"))
                        }
                    }
                    .selectionDisabled()
                    if sorted.isEmpty && !filter.isEmpty {
                        Text("No annotations match “\(filter)”.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .selectionDisabled()
                    }
                    ForEach(sorted) { annotation in
                        AnnotationRow(
                            annotation: annotation,
                            text: session.displayText(for: annotation),
                            resolution: session.resolutions[annotation.id],
                            isSelected: annotation.id == session.selectedAnnotationID,
                            onChange: session.update,
                            onDelete: { session.delete(annotation.id) }
                        )
                        .tag(annotation.id)
                    }
                    if !session.ink.isEmpty {
                        Section {
                            Label(inkSummary, systemImage: "pencil.tip")
                                .font(.callout)
                                .foregroundStyle(session.detachedInkCount > 0 ? .orange : .secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Annotations")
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

private struct AnnotationRow: View {
    let annotation: StudyAnnotation
    let text: String
    let resolution: AnchorResolution?
    let isSelected: Bool
    let onChange: (StudyAnnotation) -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(annotation.color.color)
                    .frame(width: 4)
                VStack(alignment: .leading, spacing: 4) {
                    Text(text)
                        .font(.callout)
                        .lineLimit(isSelected ? 8 : 3)
                    if annotation.kind == .note, !annotation.body.isEmpty, !isSelected {
                        Label(annotation.body, systemImage: "note.text")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                    statusLine
                }
            }
            if isSelected { editor }
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
        }
    }

    @ViewBuilder private var statusLine: some View {
        switch resolution?.status {
        case .exact?:
            Text("Page \(resolution!.page + 1)").font(.caption2).foregroundStyle(.secondary)
        case .fuzzy?:
            Label("Page \(resolution!.page + 1) · text changed, re-attached", systemImage: "arrow.triangle.branch")
                .font(.caption2).foregroundStyle(.orange)
        case .notFound?:
            Label("Text no longer in the document", systemImage: "questionmark.circle")
                .font(.caption2).foregroundStyle(.red)
        case nil:
            EmptyView()
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ForEach(HighlightColor.allCases) { color in
                    Button {
                        var copy = annotation
                        copy.color = color
                        onChange(copy)
                    } label: {
                        Circle()
                            .fill(color.color)
                            .frame(width: 20, height: 20)
                            .overlay(Circle().stroke(.primary, lineWidth: annotation.color == color ? 2 : 0))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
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
            .textFieldStyle(.roundedBorder)
        }
    }
}
