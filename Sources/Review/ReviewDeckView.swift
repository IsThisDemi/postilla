import SwiftUI
import UniformTypeIdentifiers

/// A review deck: today's queue, progress, weak points and the questions.
/// While reviewing, the review takes the whole view.
struct ReviewDeckView: View {
    @ObservedObject var session: ReviewDeckSession
    @Environment(\.undoManager) private var undoManager
    @State private var editing: ReviewCard?
    @State private var editingGroups = false
    @State private var showingSettings = false
    @State private var search = ""
    @State private var importing: ImportKind?
    @State private var exporting: ExportKind?
    @State private var problem: String?

    enum ImportKind: Identifiable {
        case questionsFolder, questionsFile, progress, sourcePDF
        var id: Self { self }
    }

    enum ExportKind: Identifiable {
        case deck, folder, state
        var id: Self { self }
    }

    var body: some View {
        Group {
            if session.run != nil {
                ReviewSessionView(session: session)
                    .transition(.opacity)
            } else {
                overview
                    .transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.25), value: session.run == nil)
        .navigationTitle(session.deck.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarRole(.editor)
        #else
        .navigationSubtitle(String(localized: "\(session.deck.cards.count) questions"))
        #endif
        .toolbar { if session.run == nil { toolbar } }
        .sheet(item: $editing) { card in
            ReviewCardEditor(session: session, card: card)
        }
        .sheet(isPresented: $editingGroups) {
            ReviewGroupsEditor(session: session)
        }
        .sheet(isPresented: $showingSettings) {
            ReviewDeckSettings(session: session, onChoosePDF: { importing = .sourcePDF })
        }
        .fileImporter(isPresented: Binding(get: { importing != nil }, set: { if !$0 { importing = nil } }),
                      allowedContentTypes: importTypes) { [importing] result in
            guard case .success(let url) = result else { return }
            do {
                switch importing {
                case .questionsFolder, .questionsFile: try session.importCards(from: url)
                case .progress: try session.mergeState(from: url)
                case .sourcePDF:
                    let workspace = session.url.deletingLastPathComponent()
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let target = workspace.appendingPathComponent(url.lastPathComponent)
                    if target.standardizedFileURL != url.standardizedFileURL {
                        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
                        try FileManager.default.copyItem(at: url, to: target)
                    }
                    session.setSourcePDF(target.lastPathComponent)
                case nil: break
                }
            } catch {
                problem = error.localizedDescription
            }
        }
        .fileExporter(isPresented: Binding(get: { exporting != nil }, set: { if !$0 { exporting = nil } }),
                      document: exportDocument, contentType: exportType, defaultFilename: exportName) { _ in }
        .alert("Error", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
        .onAppear { session.undoManager = undoManager }
        .onChange(of: undoManager) { _, manager in session.undoManager = manager }
        .onDisappear { session.save() }
        #if DEBUG
        .task { runDemoHooks() }
        #endif
    }

    private var importTypes: [UTType] {
        switch importing {
        case .questionsFolder: [.folder]
        case .sourcePDF: [.pdf]
        default: [.json]
        }
    }

    private var exportType: UTType {
        exporting == .folder ? .folder : .json
    }

    private var exportName: String {
        switch exporting {
        case .folder: session.deck.title
        case .state: "_stato"
        default: session.deck.title + ".review"
        }
    }

    private var exportDocument: ExportedFiles? {
        switch exporting {
        case .deck: (try? session.deck.encoded()).map { ExportedFiles(wrapper: FileWrapper(regularFileWithContents: $0)) }
        case .state: (try? ReviewExport.stateJSON(session.deck)).map { ExportedFiles(wrapper: FileWrapper(regularFileWithContents: $0)) }
        case .folder: (try? ReviewExport.folder(session.deck)).map { ExportedFiles(wrapper: $0) }
        case nil: nil
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                let id = session.addCard()
                editing = session.deck.card(id)
            } label: {
                Label("New Question", systemImage: "plus")
            }
            .help("Add a question")
            Button {
                editingGroups = true
            } label: {
                Label("Groups", systemImage: "square.stack.3d.up")
            }
            .help("Choose what to train on")
            Menu {
                Section("Import") {
                    Button("Questions from Folder…", systemImage: "folder") { importing = .questionsFolder }
                    Button("Questions from JSON…", systemImage: "curlybraces") { importing = .questionsFile }
                    Button("Progress from _stato.json…", systemImage: "chart.line.uptrend.xyaxis") { importing = .progress }
                }
                Section("Export") {
                    Button("Review Deck (JSON)…", systemImage: "square.and.arrow.up") { session.save(); exporting = .deck }
                    Button("Folder of Text Files…", systemImage: "folder.badge.gearshape") { exporting = .folder }
                    Button("Progress Only (_stato.json)…", systemImage: "chart.bar.doc.horizontal") { exporting = .state }
                }
                Divider()
                Button("Deck Settings…", systemImage: "gearshape") { showingSettings = true }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
        }
    }

    // MARK: - Overview

    /// One centred column: today's cards on top, then the week, how solid the
    /// group is, what keeps being forgotten, and every question.
    private var overview: some View {
        Group {
            if session.deck.cards.isEmpty {
                emptyDeck
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 34) {
                        TodayHero(session: session)
                        OverviewSection("This Week") {
                            WeekStrip(session: session)
                        }
                        OverviewSection("Progress") {
                            SolidityRow(session: session)
                        }
                        if !session.weakPoints.isEmpty {
                            OverviewSection("Often Missed", footer: "Points left out in two or more answers.") {
                                ForEach(Array(session.weakPoints.prefix(5).enumerated()), id: \.element.id) { index, weak in
                                    if index > 0 { RowDivider() }
                                    HStack(alignment: .firstTextBaseline) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(weak.point)
                                            Text(session.deck.card(weak.card)?.title ?? "")
                                                .font(.subheadline)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text("\(weak.times) times")
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 10)
                                }
                            }
                        }
                        OverviewSection("Questions") {
                            let cards = filteredCards
                            if cards.isEmpty {
                                Text("No questions match “\(search)”.")
                                    .foregroundStyle(.secondary)
                                    .padding(.vertical, 12)
                            }
                            LazyVStack(spacing: 0) {
                                ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                                    if index > 0 { RowDivider(inset: 40) }
                                    Button {
                                        editing = card
                                    } label: {
                                        QuestionRow(card: card, progress: session.deck.progress[card.id],
                                                    inGroup: session.group.cards.contains(card.id), today: session.now())
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu { questionMenu(card) }
                                }
                            }
                        }
                        if let error = session.loadError {
                            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 28)
                    .padding(.bottom, 48)
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                }
                .background(Color.groupedBackground)
                .searchable(text: $search, prompt: Text("Search questions"))
            }
        }
    }

    @ViewBuilder
    private func questionMenu(_ card: ReviewCard) -> some View {
        Button("Review Now", systemImage: "play") { session.start(card: card.id) }
        Button("Edit…", systemImage: "pencil") { editing = card }
        Button("Duplicate", systemImage: "plus.square.on.square") { session.duplicate(card.id) }
        Button("Reset Progress", systemImage: "arrow.counterclockwise") { session.resetProgress(of: [card.id]) }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { session.delete([card.id]) }
    }

    private var emptyDeck: some View {
        ContentUnavailableView {
            Label("No Questions Yet", systemImage: "rectangle.stack")
        } description: {
            Text("Write the questions you want to answer from memory, with the points a complete answer must cover.")
        } actions: {
            Button("New Question") {
                let id = session.addCard()
                editing = session.deck.card(id)
            }
            .buttonStyle(.borderedProminent)
            Button("Import from Folder…") { importing = .questionsFolder }
            Button("Import from JSON…") { importing = .questionsFile }
        }
    }

    private var filteredCards: [ReviewCard] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return session.deck.cards }
        return session.deck.cards.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.question.localizedCaseInsensitiveContains(q)
                || String($0.number) == q
        }
    }

    #if DEBUG
    /// Only for testing during development: `-demoReview YES` starts today's
    /// review, `-demoReviewStep points|answer|check` goes further into it.
    private func runDemoHooks() {
        let defaults = UserDefaults.standard
        if let day = defaults.string(forKey: "demoToday"), let date = Day.date(day) {
            session.now = { date.addingTimeInterval(15 * 3600) }
        }
        guard defaults.bool(forKey: "demoReview") else { return }
        session.start()
        switch defaults.string(forKey: "demoReviewStep") {
        case "points": session.useAid(.points); session.toggle(point: 0)
        case "answer": session.useAid(.answer)
        case "check":
            session.finishAnswering()
            session.toggle(point: 0)
            session.toggle(point: 1)
        default: break
        }
    }
    #endif
}

/// A file or folder ready to be saved with the system's file dialog.
struct ExportedFiles: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .folder] }
    let wrapper: FileWrapper

    init(wrapper: FileWrapper) { self.wrapper = wrapper }

    init(configuration: ReadConfiguration) throws {
        wrapper = configuration.file
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { wrapper }
}

extension Color {
    static var groupedBackground: Color {
        #if os(iOS)
        Color(uiColor: .systemGroupedBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }

    static var cardBackground: Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }
}

extension ReviewOutcome {
    var color: Color {
        switch self {
        case .clean: .green
        case .partial: .orange
        case .failed: .red
        }
    }
}

extension ReviewScheduler.Status {
    var color: Color {
        switch self {
        case .new: .secondary
        case .toRedo: .red
        case .partial: .orange
        case .settling: .accentColor
        case .solid: .accentColor
        }
    }
}

/// "today", "tomorrow", "in 5 days", "3 days ago".
func relativeDay(_ day: String, from today: Date = .now) -> String {
    let d = Day.distance(to: day, from: today)
    switch d {
    case 0: return String(localized: "today")
    case 1: return String(localized: "tomorrow")
    case 2...: return String(localized: "in \(d) days")
    case -1: return String(localized: "yesterday")
    default: return String(localized: "\(-d) days ago")
    }
}

// MARK: - Overview pieces

/// A titled, rounded group, like a section in Settings.
private struct OverviewSection<Content: View>: View {
    let title: LocalizedStringKey
    var footer: LocalizedStringKey?
    @ViewBuilder var content: Content

    init(_ title: LocalizedStringKey, footer: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.title3.weight(.semibold))
                .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(macOS)
            // Like the sections in System Settings: a faint fill, no border.
            .background(.quinary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            #else
            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            #endif
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
        }
    }
}

private struct RowDivider: View {
    var inset: CGFloat = 0
    var body: some View { Divider().padding(.leading, inset) }
}

/// What's due today, with the cards themselves: a little stack of ruled
/// index cards, the first one showing its question.
private struct TodayHero: View {
    @ObservedObject var session: ReviewDeckSession

    var body: some View {
        let queue = session.queue
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 36) {
                text(queue)
                Spacer(minLength: 0)
                IndexCardStack(cards: stackCards(queue), done: queue.today.isEmpty)
                    .padding(.trailing, 14)
            }
            VStack(alignment: .leading, spacing: 28) {
                IndexCardStack(cards: stackCards(queue), done: queue.today.isEmpty)
                    .frame(maxWidth: .infinity)
                text(queue)
            }
        }
        .padding(.top, 6)
    }

    private func text(_ queue: ReviewScheduler.Queue) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(session.now().formatted(.dateTime.weekday(.wide).day().month(.wide)).capitalizedFirst)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(headline(queue))
                    .font(.largeTitle.bold())
                Text(detail(queue))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 14) {
                if !queue.today.isEmpty {
                    Button {
                        session.start()
                    } label: {
                        Label("Start Review", systemImage: "play.fill")
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                } else if !queue.ahead.isEmpty {
                    Button("Review Ahead") { session.start(ahead: true) }
                        .buttonStyle(.bordered)
                }
                groupMenu
            }
            .controlSize(.large)
        }
        .frame(maxWidth: 380, alignment: .leading)
    }

    private var groupMenu: some View {
        Menu {
            Picker("Group", selection: $session.groupID) {
                ForEach(session.deck.allGroups) { g in
                    Text(g.name).tag(g.id)
                }
            }
            .pickerStyle(.inline)
        } label: {
            #if os(iOS)
            HStack(spacing: 5) {
                Text(session.group.name)
                Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
            }
            #else
            Text(session.group.name)
            #endif
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .fixedSize()
        .help("Choose which questions to train on")
    }

    private func stackCards(_ queue: ReviewScheduler.Queue) -> [ReviewCard] {
        let ids = queue.today.isEmpty ? queue.calendar.map(\.card) : queue.today
        return ids.prefix(3).compactMap { session.deck.card($0) }
    }

    private func headline(_ queue: ReviewScheduler.Queue) -> String {
        switch queue.today.count {
        case 0: String(localized: "All done for today")
        case 1: String(localized: "1 question today")
        default: String(localized: "\(queue.today.count) questions today")
        }
    }

    /// "1 to redo and 1 with reservations."
    private func detail(_ queue: ReviewScheduler.Queue) -> String {
        if queue.today.isEmpty {
            if let first = queue.calendar.first {
                return String(localized: "The next one comes back \(relativeDay(first.day, from: session.now())).")
            }
            return queue.ahead.isEmpty ? String(localized: "Nothing is scheduled.") : String(localized: "New questions come in tomorrow.")
        }
        let due = queue.today.compactMap { session.deck.progress[$0] }
        let redo = due.filter { $0.history.last?.outcome == .failed }.count
        let partial = due.filter { $0.history.last?.outcome == .partial }.count
        let review = due.count - redo - partial
        var parts: [String] = []
        if redo > 0 { parts.append(String(localized: "\(redo) to redo")) }
        if partial > 0 { parts.append(String(localized: "\(partial) with reservations")) }
        if review > 0 { parts.append(String(localized: "\(review) to review")) }
        if queue.newCount > 0 { parts.append(String(localized: "\(queue.newCount) new")) }
        return parts.formatted(.list(type: .and)).capitalizedFirst + "."
    }
}

/// Ruled index cards, slightly fanned, like the ones on a desk before an exam.
private struct IndexCardStack: View {
    let cards: [ReviewCard]
    let done: Bool
    private let size = CGSize(width: 290, height: 182)

    var body: some View {
        ZStack {
            ForEach(Array(cards.enumerated().reversed()), id: \.element.id) { index, card in
                IndexCard(card: index == 0 ? card : nil, done: done)
                    .frame(width: size.width, height: size.height)
                    .rotationEffect(.degrees([0, -4, 3.5][min(index, 2)]), anchor: .bottom)
                    .offset(x: [0, -10, 12][min(index, 2)], y: CGFloat(index) * -7)
            }
            if cards.isEmpty {
                IndexCard(card: nil, done: true)
                    .frame(width: size.width, height: size.height)
            }
        }
        .frame(width: size.width + 30, height: size.height + 26)
        .accessibilityHidden(true)
    }
}

private struct IndexCard: View {
    let card: ReviewCard?
    let done: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let paper = colorScheme == .dark ? Color(white: 0.16) : Color(red: 1, green: 0.995, blue: 0.985)
        let rule = Color(red: 0.55, green: 0.68, blue: 0.86).opacity(colorScheme == .dark ? 0.25 : 0.38)
        let margin = Color(red: 0.88, green: 0.36, blue: 0.36).opacity(colorScheme == .dark ? 0.45 : 0.6)
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(paper)
            .overlay {
                Canvas { ctx, size in
                    ctx.fill(Path(CGRect(x: 0, y: 40, width: size.width, height: 1)), with: .color(margin))
                    var y: CGFloat = 40 + 22
                    while y < size.height - 6 {
                        ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 0.75)), with: .color(rule))
                        y += 22
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                if let card {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Question \(card.number)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .frame(height: 40, alignment: .center)
                        Text(card.question.isEmpty ? card.title : card.question)
                            .font(.system(size: 16, design: .serif))
                            .lineSpacing(22 - 16 * 1.2)
                            .foregroundStyle(.primary.opacity(0.88))
                            .lineLimit(5)
                            .padding(.top, 3)
                    }
                    .padding(.horizontal, 16)
                } else if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(Color.accentColor)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.5 : 0.10), radius: 1, y: 1)
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.4 : 0.08), radius: 10, y: 6)
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// The next seven days, like a week in Calendar: pick a day to see what
/// comes back.
private struct WeekStrip: View {
    @ObservedObject var session: ReviewDeckSession
    @State private var selected = 0

    var body: some View {
        let today = session.now()
        let days = (0..<7).map { offset -> (offset: Int, date: Date, cards: [String]) in
            let date = Day.adding(offset, to: today)
            let key = Day.string(date)
            let cards = offset == 0
                ? session.queue.today
                : session.queue.calendar.filter { $0.day == key }.map(\.card)
            return (offset, date, cards)
        }
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(days, id: \.offset) { day in
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { selected = day.offset }
                    } label: {
                        VStack(spacing: 6) {
                            Text(day.date.formatted(.dateTime.weekday(.abbreviated)).capitalizedFirst)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(day.date.formatted(.dateTime.day()))
                                .font(.title3.weight(selected == day.offset ? .semibold : .regular).monospacedDigit())
                                .foregroundStyle(selected == day.offset ? Color.white : day.offset == 0 ? Color.accentColor : .primary)
                                .frame(width: 36, height: 36)
                                .background {
                                    if selected == day.offset {
                                        Circle().fill(day.offset == 0 ? Color.accentColor : Color.primary)
                                    }
                                }
                            HStack(spacing: 3) {
                                ForEach(0..<min(day.cards.count, 4), id: \.self) { _ in
                                    Circle().frame(width: 5, height: 5)
                                }
                            }
                            .foregroundStyle(Color.accentColor.opacity(0.8))
                            .frame(height: 5)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("\(day.date.formatted(date: .complete, time: .omitted)), \(day.cards.count) questions"))
                }
            }
            .padding(.vertical, 12)
            RowDivider()
            let cards = days[selected].cards.compactMap { session.deck.card($0) }
            if cards.isEmpty {
                Text(selected == 0 ? "Nothing left for today." : "Nothing comes back this day.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
            } else {
                ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                    if index > 0 { RowDivider(inset: 40) }
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(card.number, format: .number)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 22, alignment: .trailing)
                        Text(card.title)
                        Spacer()
                        let status = ReviewScheduler.status(of: session.deck.progress[card.id])
                        Text(status.label)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 11)
                }
            }
        }
    }
}

/// How the group is doing: one bar in the accent colour, with orange and
/// red only for what needs work.
private struct SolidityRow: View {
    @ObservedObject var session: ReviewDeckSession
    private static let order: [ReviewScheduler.Status] = [.solid, .settling, .partial, .toRedo, .new]

    var body: some View {
        let statuses = session.group.cards.map { ReviewScheduler.status(of: session.deck.progress[$0]) }
        let counts = Self.order.map { s in (status: s, count: statuses.filter { $0 == s }.count) }
        let total = max(statuses.count, 1)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(session.solidCount.solid)")
                    .font(.title.weight(.semibold).monospacedDigit())
                Text("of \(session.solidCount.total) solid in \(session.group.name)")
                    .foregroundStyle(.secondary)
            }
            GeometryReader { proxy in
                let shown = counts.filter { $0.count > 0 }
                let width = proxy.size.width - CGFloat(max(shown.count - 1, 0)) * 2
                HStack(spacing: 2) {
                    ForEach(shown, id: \.status.label) { item in
                        Rectangle()
                            .fill(item.status.tone)
                            .frame(width: width * CGFloat(item.count) / CGFloat(total))
                    }
                }
            }
            .frame(height: 10)
            .clipShape(Capsule())
            HStack(alignment: .top, spacing: 0) {
                ForEach(counts, id: \.status.label) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Circle().fill(item.status.tone).frame(width: 7, height: 7)
                            Text(item.status.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Text(item.count, format: .number)
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(item.count == 0 ? .tertiary : .primary)
                            .padding(.leading, 12)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.vertical, 14)
    }
}

extension ReviewScheduler.Status {
    /// Calm colours for the overview: shades of the accent for what's going
    /// well, warm ones only for what needs work.
    var tone: Color {
        switch self {
        case .solid: .accentColor
        case .settling: .accentColor.opacity(0.45)
        case .partial: .orange
        case .toRedo: .red
        case .new: .secondary.opacity(0.22)
        }
    }
}

private struct QuestionRow: View {
    let card: ReviewCard
    let progress: CardProgress?
    let inGroup: Bool
    let today: Date

    var body: some View {
        let status = ReviewScheduler.status(of: progress)
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(card.number, format: .number)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 22, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.title)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(status.tone)
                        .frame(width: 8, height: 8)
                    Text(status.label)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if let progress, !progress.history.isEmpty {
                    Text(relativeDay(ReviewScheduler.dueDay(of: progress, today: today), from: today).capitalizedFirst)
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .opacity(inGroup ? 1 : 0.45)
    }

    private var subtitle: String {
        var parts: [String] = []
        if let section = card.section { parts.append(section) }
        if let level = card.level { parts.append(String(localized: "level \(level)")) }
        parts.append(card.points.count == 1 ? String(localized: "1 point") : String(localized: "\(card.points.count) points"))
        return parts.joined(separator: ", ")
    }
}
