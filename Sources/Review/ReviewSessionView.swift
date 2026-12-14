import PDFKit
import PencilKit
import SwiftUI

/// One question at a time: answer from memory, then tick what you covered.
///
/// Laid out like a page: the question in a book face, room to write under
/// it, then the points and the answer. Everything else is quiet system chrome.
///
/// Keys: Space "I'm done", H shows the points, ⇧H the answer, 1–9 and 0 tick
/// points, Return records, S skips, Esc ends the review.
struct ReviewSessionView: View {
    @ObservedObject var session: ReviewDeckSession
    @AppStorage("reviewShowsOriginal") private var showsOriginal = true
    @State private var scratch = PKDrawing()
    @State private var written = ""
    @State private var rewrites = 0
    @FocusState private var typing: Bool
    @State private var lastResult: ReviewRun.Result?

    /// A comfortable reading measure.
    private let column: CGFloat = 700

    var body: some View {
        VStack(spacing: 0) {
            header
            if let run = session.run, let card = session.currentCard {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        question(card)
                        ReviewAnswerPad(text: $written, drawing: $scratch, rewrites: $rewrites, typing: $typing)
                        if run.aid >= .points || run.phase == .checking {
                            checklist(card, run: run)
                                .transition(.opacity)
                        }
                        if run.aid >= .answer || run.phase == .checking {
                            answer(card)
                                .transition(.opacity)
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 32)
                    .frame(maxWidth: column + 56)
                    .frame(maxWidth: .infinity)
                    .animation(.easeOut(duration: 0.2), value: run.aid)
                    .animation(.easeOut(duration: 0.2), value: run.phase)
                }
                .id(card.id)
                actionBar(card, run: run)
            } else {
                finished
            }
        }
        .background(Color.pageBackground)
        .overlay(alignment: .top) {
            if let lastResult {
                ResultToast(result: lastResult, title: session.deck.card(lastResult.card)?.title ?? "", today: session.now())
                    .padding(.top, 70)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .onChange(of: session.run?.results.count) { _, _ in
            guard let result = session.run?.results.last else { return }
            withAnimation(.snappy) { lastResult = result }
            Task {
                try? await Task.sleep(for: .seconds(2.2))
                withAnimation(.snappy) { if lastResult == result { lastResult = nil } }
            }
        }
        .onChange(of: session.run?.card) { _, _ in
            // A new question starts on a clean sheet.
            scratch = PKDrawing()
            written = ""
            rewrites = 0
            typing = false
        }
        .background { keyboardShortcuts }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Button {
                    // Esc while typing only leaves the text.
                    if typing { typing = false } else { session.endRun() }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("End Review")
                .help("End the review – Esc")
                .keyboardShortcut(.escape, modifiers: [])
                if let run = session.run {
                    Text(position(run))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    if run.card != nil {
                        if run.aid > .none {
                            Label(run.aid == .points ? String(localized: "Points shown") : String(localized: "Answer shown"),
                                  systemImage: "eye")
                                .font(.subheadline)
                                .foregroundStyle(.orange)
                                .help("Help counts toward the outcome")
                        }
                        timer(run)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            if let run = session.run {
                ProgressView(value: Double(run.done), total: Double(max(total(run), 1)))
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
                    .scaleEffect(x: 1, y: 0.6, anchor: .center)
            }
        }
        .background(.bar)
    }

    private func total(_ run: ReviewRun) -> Int {
        max(run.total, run.done + run.queue.count + (run.card == nil ? 0 : 1))
    }

    private func position(_ run: ReviewRun) -> String {
        let n = min(run.done + 1, total(run))
        return run.ahead ? String(localized: "Ahead, \(n) of \(total(run))") : String(localized: "\(n) of \(total(run))")
    }

    private func timer(_ run: ReviewRun) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let seconds = run.phase == .checking ? run.seconds : max(0, Int(session.now().timeIntervalSince(run.started)))
            Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                .font(.body.monospacedDigit())
                .foregroundStyle(run.phase == .checking ? .secondary : .primary)
                .accessibilityLabel(Text("Time"))
        }
    }

    // MARK: - Question

    private func question(_ card: ReviewCard) -> some View {
        let status = ReviewScheduler.status(of: session.deck.progress[card.id])
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Text("Question \(card.number)")
                if let section = card.section { Text(section) }
                if let level = card.level { Text("Level \(level)") }
                if status != .new {
                    Text(status.label).foregroundStyle(status.color)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            Text(card.title)
                .font(.title2.weight(.semibold))
            Text(card.question.isEmpty ? card.title : card.question)
                .font(.system(size: 27, weight: .regular, design: .serif))
                .lineSpacing(6)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Points

    /// Round checkboxes, as in Reminders.
    private func checklist(_ card: ReviewCard, run: ReviewRun) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(run.phase == .checking ? "What did you cover?" : "Points")
                    .font(.title3.weight(.semibold))
                Spacer()
                Text("\(run.ticked.count) of \(card.points.count)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if card.points.isEmpty {
                Text("This question has no points yet. Edit it to list what a complete answer must cover.")
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
            VStack(spacing: 0) {
                ForEach(Array(card.points.enumerated()), id: \.element.id) { index, point in
                    let on = run.ticked.contains(index)
                    Button {
                        session.toggle(point: index)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                .font(.title2)
                                .foregroundStyle(on ? Color.accentColor : Color.secondary.opacity(0.6))
                                .contentTransition(.symbolEffect(.replace))
                                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 6 }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(point.title)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                if run.phase == .checking, !point.detail.isEmpty, point.detail != point.title {
                                    Text(point.detail)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(3)
                                }
                            }
                            Spacer(minLength: 8)
                            if index < 10 {
                                Text(index == 9 ? "0" : "\(index + 1)")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                                    .help("Press \(index == 9 ? "0" : "\(index + 1)") to tick it")
                            }
                        }
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if index < card.points.count - 1 {
                        Divider().padding(.leading, 40)
                    }
                }
            }
        }
    }

    // MARK: - Answer

    private func answer(_ card: ReviewCard) -> some View {
        let pdf = session.deck.sourcePDF.map { session.url.deletingLastPathComponent().appendingPathComponent($0) }
        let hasOriginal = !card.crops.isEmpty && pdf.map { FileManager.default.fileExists(atPath: $0.path) } == true
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Answer")
                    .font(.title3.weight(.semibold))
                Spacer()
                if hasOriginal {
                    Picker("Show", selection: $showsOriginal) {
                        Text("Text").tag(false)
                        Text("Original Page").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }
            if hasOriginal, showsOriginal, let pdf {
                OriginalPageView(pdf: pdf, crops: card.crops)
            } else if card.answerFormat == .typst {
                TypstAnswerView(source: card.answer, preamble: session.deck.typstPreamble,
                                root: session.url.deletingLastPathComponent())
            } else if card.answer.isEmpty {
                Text("No answer written yet.").foregroundStyle(.secondary)
            } else {
                Text(card.answer)
                    .font(.system(size: 18, design: .serif))
                    .lineSpacing(5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !card.notes.isEmpty, session.run?.phase == .checking {
                GroupBox {
                    Text(card.notes)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                } label: {
                    Label("Note", systemImage: "lightbulb")
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 6)
            }
        }
    }

    // MARK: - Actions

    private func actionBar(_ card: ReviewCard, run: ReviewRun) -> some View {
        HStack(spacing: 14) {
            if run.phase == .answering {
                Button("Show Points") { session.useAid(.points) }
                    .disabled(run.aid >= .points || card.points.isEmpty)
                    .help("Shows the titles of the points. Counts as help. – H")
                Button("Show Answer") { session.useAid(.answer) }
                    .disabled(run.aid >= .answer)
                    .help("Shows the whole answer. Counts as help. – ⇧H")
                Spacer()
                Button("Skip") { session.skip() }
                    .help("Move it to the end of today's queue – S")
                if run.aid > .none {
                    Button("Record") { session.record() }
                        .help("Record with the points ticked so far – Return")
                }
                Button {
                    session.finishAnswering()
                } label: {
                    Text("I'm Done").padding(.horizontal, 10)
                }
                .buttonStyle(.borderedProminent)
                .help("Show the answer and tick what you covered – Space")
            } else {
                Button("Tick All") { session.tickAll() }
                Spacer()
                if let outcome = session.pendingOutcome {
                    Label(outcome.label, systemImage: outcome.symbol)
                        .foregroundStyle(outcome.color)
                        .contentTransition(.opacity)
                        .animation(.snappy, value: outcome)
                        .help("Computed from the points you ticked and the help you used")
                }
                Button {
                    session.record()
                } label: {
                    Text("Next").padding(.horizontal, 10)
                }
                .buttonStyle(.borderedProminent)
                .help("Record and go to the next question – Return")
            }
        }
        .buttonStyle(.borderless)
        .controlSize(.large)
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    /// Hidden buttons for the keyboard (Mac and iPad with a keyboard).
    private var keyboardShortcuts: some View {
        ZStack {
            Button("") { if session.run?.phase == .answering { session.finishAnswering() } }
                .keyboardShortcut(.space, modifiers: [])
            Button("") { session.record() }
                .keyboardShortcut(.return, modifiers: [])
            Button("") { session.useAid(.points) }
                .keyboardShortcut("h", modifiers: [])
            Button("") { session.useAid(.answer) }
                .keyboardShortcut("h", modifiers: .shift)
            Button("") { if session.run?.phase == .answering { session.skip() } }
                .keyboardShortcut("s", modifiers: [])
            ForEach(0..<10) { i in
                Button("") { session.toggle(point: i) }
                    .keyboardShortcut(KeyEquivalent(Character(i == 9 ? "0" : "\(i + 1)")), modifiers: [])
            }
        }
        .opacity(0)
        .accessibilityHidden(true)
        // While typing the answer, keys are text.
        .disabled(session.run?.card == nil || typing)
    }

    // MARK: - Finished

    private var finished: some View {
        let run = session.run
        let results = run?.results ?? []
        let queue = session.queue
        return List {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(.green)
                        .symbolEffect(.bounce, value: results.count)
                    Text(run?.ahead == true ? "Nothing left ahead" : "Done for today")
                        .font(.title.bold())
                    Text(summary(results))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .listRowBackground(Color.clear)
            }
            if !results.isEmpty {
                Section("This Session") {
                    ForEach(Array(results.enumerated()), id: \.offset) { _, result in
                        LabeledContent {
                            Text(result.outcome.label).foregroundStyle(result.outcome.color)
                        } label: {
                            Text(session.deck.card(result.card)?.title ?? "")
                            Text("Back \(relativeDay(result.next, from: session.now()))")
                        }
                    }
                }
            }
            Section {
                HStack(spacing: 12) {
                    Button("Back to Overview") { session.endRun() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: [])
                    if !queue.ahead.isEmpty && run?.ahead != true {
                        Button("Review Ahead") { session.start(ahead: true) }
                            .buttonStyle(.bordered)
                    }
                }
                .controlSize(.large)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #else
        .listStyle(.inset(alternatesRowBackgrounds: false))
        #endif
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
    }

    /// "3 answered: 2 clean and 1 with reservations."
    private func summary(_ results: [ReviewRun.Result]) -> String {
        guard !results.isEmpty else { return String(localized: "There's nothing to review right now.") }
        let parts = ReviewOutcome.allCases.compactMap { outcome -> String? in
            let n = results.filter { $0.outcome == outcome }.count
            guard n > 0 else { return nil }
            switch outcome {
            case .clean: return String(localized: "\(n) clean")
            case .partial: return String(localized: "\(n) with reservations")
            case .failed: return String(localized: "\(n) failed")
            }
        }
        return String(localized: "\(results.count) answered: \(parts.formatted(.list(type: .and))).")
    }
}

extension Color {
    /// The plain page behind a review, white in light mode.
    static var pageBackground: Color {
        #if os(iOS)
        Color(uiColor: .systemBackground)
        #else
        Color(nsColor: .textBackgroundColor)
        #endif
    }
}

/// "Clean, back in 3 days", for a moment after recording.
private struct ResultToast: View {
    let result: ReviewRun.Result
    let title: String
    let today: Date

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: result.outcome.symbol)
                .font(.title3)
                .foregroundStyle(result.outcome.color)
            VStack(alignment: .leading, spacing: 1) {
                Text(result.outcome.label).font(.subheadline.weight(.semibold))
                Text("\(title), back \(relativeDay(result.next, from: today))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
    }
}

// MARK: - Answer views

/// The parts of the original PDF that hold the answer, one under the other.
struct OriginalPageView: View {
    let pdf: URL
    let crops: [PageCrop]
    @Environment(\.colorScheme) private var colorScheme
    @State private var images: [CGImage] = []

    var body: some View {
        VStack(spacing: 6) {
            ForEach(images.indices, id: \.self) { i in
                Image(decorative: images[i], scale: 3)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(8)
        .background(.white, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.quaternary))
        .task(id: pdf) { images = Self.render(pdf: pdf, crops: crops) }
    }

    static func render(pdf: URL, crops: [PageCrop], scale: CGFloat = 3) -> [CGImage] {
        guard let document = PDFDocument(url: pdf) else { return [] }
        return crops.compactMap { crop in
            guard let page = document.page(at: crop.page - 1) else { return nil }
            let box = page.bounds(for: .mediaBox)
            let size = CGSize(width: crop.width * scale, height: crop.height * scale)
            guard size.width > 1, size.height > 1,
                  let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(origin: .zero, size: size))
            context.scaleBy(x: scale, y: scale)
            // Crops are measured from the top-left corner; PDF pages from the bottom-left.
            context.translateBy(x: -crop.x - box.minX, y: -(box.height - crop.y - crop.height) - box.minY)
            page.draw(with: .mediaBox, to: context)
            return context.makeImage()
        }
    }
}

/// An answer written in Typst, compiled and shown as it would print.
struct TypstAnswerView: View {
    let source: String
    let preamble: String
    let root: URL
    @State private var pages: [CGImage] = []
    @State private var errors: [TypstDiagnostic] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if pages.isEmpty && errors.isEmpty {
                ProgressView().frame(maxWidth: .infinity)
            }
            ForEach(pages.indices, id: \.self) { i in
                Image(decorative: pages[i], scale: 3)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity)
            }
            ForEach(errors) { error in
                Label(error.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(8)
        .background(.white, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.quaternary))
        .task(id: preamble + source) { await compile() }
    }

    static func document(source: String, preamble: String) -> String {
        """
        #set page(width: 16cm, height: auto, margin: 10pt, fill: none)
        #set text(size: 11pt)
        #set par(justify: true)
        \(preamble)
        \(source)
        """
    }

    private func compile() async {
        let text = Self.document(source: source, preamble: preamble)
        let root = self.root
        let result: (pages: [CGImage], errors: [TypstDiagnostic]) = await Task.detached(priority: .userInitiated) {
            guard let engine = TypstEngine(root: root, main: root.appendingPathComponent(".postilla-answer.typ")) else { return ([], []) }
            let result = await engine.compile(text)
            let errors = result.diagnostics.filter { $0.severity == "error" }
            guard let data = result.pdf, let document = PDFDocument(data: data) else { return ([], errors) }
            let images = (0..<document.pageCount).compactMap { i -> CGImage? in
                guard let page = document.page(at: i) else { return nil }
                let box = page.bounds(for: .mediaBox)
                let scale: CGFloat = 3
                guard let context = CGContext(data: nil, width: Int(box.width * scale), height: Int(box.height * scale), bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                context.scaleBy(x: scale, y: scale)
                page.draw(with: .mediaBox, to: context)
                return context.makeImage()
            }
            return (images, errors)
        }.value
        pages = result.pages
        errors = result.errors
    }
}
