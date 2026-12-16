import SwiftUI

/// A document read as text: scroll with the Digital Crown, jump with the
/// contents, and pick up where you stopped.
struct ReaderView: View {
    let id: String
    @EnvironmentObject private var library: Library
    @State private var layout: ReadingLayout?
    @State private var position: Int?
    @State private var showingContents = false
    @State private var failed = false

    var body: some View {
        Group {
            if let layout {
                reader(layout)
            } else if failed {
                ContentUnavailableView("Can’t Open", systemImage: "exclamationmark.triangle",
                                       description: Text("Send the document again from Postilla on your iPhone."))
            } else {
                ProgressView()
            }
        }
        .task(id: entry?.updated) { load() }
    }

    private var entry: LibraryEntry? { library.entries.first { $0.id == id } }

    private func reader(_ layout: ReadingLayout) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(layout.rows) { row in
                    BlockView(block: row.block, topLevel: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id(row.id)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 3)
            .padding(.bottom, 24)
        }
        // The buttons float over the top of the screen: the row being read
        // sits just below them.
        .scrollPosition(id: $position, anchor: UnitPoint(x: 0.5, y: 0.2))
        .onChange(of: position) { _, row in
            guard let row, row < layout.rows.count else { return }
            library.remember(id: id, row: row, page: layout.rows[row].page)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingContents = true
                } label: {
                    Label("Contents", systemImage: "list.bullet")
                }
                .disabled(layout.headings.isEmpty)
            }
        }
        .sheet(isPresented: $showingContents) {
            ContentsView(layout: layout, current: position ?? 0) { row in
                showingContents = false
                withAnimation { position = row }
            }
        }
    }

    private func load() {
        guard let document = library.document(for: id) else {
            failed = true
            return
        }
        let layout = ReadingLayout(document)
        library.setPages(layout.pages, for: id)
        let saved = entry?.row.map { min($0, max(0, layout.rows.count - 1)) }
        self.layout = layout
        var target = saved ?? 0
        #if DEBUG
        let demoRow = UserDefaults.standard.integer(forKey: "demoRow")
        if demoRow > 0 { target = demoRow }
        let demoContents = UserDefaults.standard.bool(forKey: "demoContents")
        #endif
        // Once the rows are laid out, go back where reading stopped.
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            position = target
            #if DEBUG
            if demoContents {
                try? await Task.sleep(for: .milliseconds(400))
                showingContents = true
            }
            #endif
        }
    }
}

/// The document's headings: touch one to go there.
struct ContentsView: View {
    let layout: ReadingLayout
    let current: Int
    let go: (Int) -> Void

    var body: some View {
        let here = layout.section(of: current)?.id
        ScrollViewReader { proxy in
            List(layout.headings) { heading in
                Button {
                    go(heading.row)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(Styled.text(heading.lines, base: heading.level <= 1 ? .headline : (heading.level == 2 ? .body : .footnote),
                                         bold: heading.level <= 1))
                            .lineLimit(3)
                        Spacer(minLength: 2)
                        Text("\(heading.page)")
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, CGFloat(max(0, heading.level - 1)) * 8)
                }
                // Where you are reading now.
                .listItemTint(heading.id == here ? Color.orange : nil)
                .overlay(alignment: .leading) {
                    if heading.id == here {
                        Capsule().fill(.orange).frame(width: 3).padding(.vertical, 4).offset(x: -6)
                    }
                }
                .id(heading.id)
            }
            .navigationTitle("Contents")
            .task {
                // Open on the section being read, once the list is laid out.
                try? await Task.sleep(for: .milliseconds(150))
                if let here { proxy.scrollTo(here, anchor: .center) }
            }
        }
    }
}
