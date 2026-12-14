import SwiftUI

// MARK: - Question

/// Everything about one question: text, points to cover, answer, notes and history.
struct ReviewCardEditor: View {
    @ObservedObject var session: ReviewDeckSession
    @State var card: ReviewCard
    @Environment(\.dismiss) private var dismiss
    @State private var previewTypst = false
    @State private var confirmingDelete = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $card.title, prompt: Text("Short title"))
                        .font(.headline)
                    HStack {
                        TextField("Number", value: $card.number, format: .number)
                            .frame(maxWidth: 90)
                        #if os(iOS)
                            .keyboardType(.numberPad)
                        #endif
                        TextField("Section", text: Binding(get: { card.section ?? "" }, set: { card.section = $0.isEmpty ? nil : $0 }),
                                  prompt: Text("§ in the notes"))
                        Picker("Level", selection: Binding(get: { card.level ?? "" }, set: { card.level = $0.isEmpty ? nil : $0 })) {
                            Text("None").tag("")
                            Text(verbatim: "A").tag("A")
                            Text(verbatim: "B").tag("B")
                            Text(verbatim: "C").tag("C")
                        }
                        .fixedSize()
                    }
                }
                Section {
                    TextEditor(text: $card.question)
                        .frame(minHeight: 70)
                } header: {
                    Text("Question")
                } footer: {
                    Text("Only this is shown while you answer.")
                }
                pointsSection
                Section {
                    Picker("Format", selection: $card.answerFormat) {
                        Text("Plain Text").tag(ReviewCard.AnswerFormat.plain)
                        Text(verbatim: "Typst").tag(ReviewCard.AnswerFormat.typst)
                    }
                    .pickerStyle(.segmented)
                    if card.answerFormat == .typst && previewTypst {
                        TypstAnswerView(source: card.answer, preamble: session.deck.typstPreamble,
                                        root: session.url.deletingLastPathComponent())
                    } else {
                        TextEditor(text: $card.answer)
                            .font(card.answerFormat == .typst ? .system(.body, design: .monospaced) : .body)
                            .frame(minHeight: 160)
                    }
                    if card.answerFormat == .typst {
                        Toggle("Preview", isOn: $previewTypst)
                    }
                } header: {
                    Text("Answer")
                } footer: {
                    Text(card.answerFormat == .typst ? "Formulas and formatting as in a Typst document, e.g. $integral_a^b f(x) dif x$." : "Shown after you finish answering.")
                }
                Section {
                    TextEditor(text: $card.notes)
                        .frame(minHeight: 60)
                } header: {
                    Text("Notes")
                } footer: {
                    Text("Traps and links to other topics, shown with the answer.")
                }
                if !card.crops.isEmpty {
                    Section("Original Page") {
                        Text("\(card.crops.count) parts of pages \(Set(card.crops.map(\.page)).sorted().map(String.init).joined(separator: ", ")) of the original PDF.")
                            .foregroundStyle(.secondary)
                        Button("Remove", role: .destructive) { card.crops = [] }
                    }
                }
                historySection
                Section {
                    Button("Delete Question", role: .destructive) { confirmingDelete = true }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(card.title.isEmpty ? String(localized: "Question") : card.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        card.points.removeAll { $0.title.trimmingCharacters(in: .whitespaces).isEmpty }
                        session.update(card)
                        dismiss()
                    }
                }
            }
            .confirmationDialog("Delete this question and its progress?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    session.delete([card.id])
                    dismiss()
                }
            }
        }
        #if os(macOS)
        .frame(width: 620, height: 720)
        #endif
    }

    private var pointsSection: some View {
        Section {
            ForEach($card.points) { $point in
                HStack(alignment: .top, spacing: 10) {
                    let index = card.points.firstIndex { $0.id == point.id } ?? 0
                    Text("\(index + 1).")
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 26, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 4) {
                        TextField("Point", text: $point.title, prompt: Text("What the answer must say"))
                        TextField("Detail", text: $point.detail, prompt: Text("Detail (optional)"), axis: .vertical)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1...4)
                    }
                    #if os(macOS)
                    Button {
                        card.points.removeAll { $0.id == point.id }
                    } label: {
                        Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                    #endif
                }
            }
            .onDelete { card.points.remove(atOffsets: $0) }
            .onMove { card.points.move(fromOffsets: $0, toOffset: $1) }
            Button {
                card.points.append(ReviewPoint(title: ""))
            } label: {
                Label("Add Point", systemImage: "plus.circle.fill")
            }
            if card.points.isEmpty && !card.answer.isEmpty && !ReviewImport.headingPoints(card.answer).isEmpty {
                Button {
                    card.points = ReviewImport.headingPoints(card.answer)
                } label: {
                    Label("Use the Answer's Headings", systemImage: "text.badge.checkmark")
                }
            }
        } header: {
            Text("Points")
        } footer: {
            Text("After answering you tick the ones you covered. All of them, without help, is a clean answer.")
        }
    }

    @ViewBuilder
    private var historySection: some View {
        if let progress = session.deck.progress[card.id], !progress.history.isEmpty {
            Section {
                HStack {
                    let status = ReviewScheduler.status(of: progress)
                    Text(status.label).foregroundStyle(status.color).fontWeight(.semibold)
                    Spacer()
                    Text("Back \(relativeDay(ReviewScheduler.dueDay(of: progress)))")
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(progress.history.enumerated().reversed()), id: \.offset) { _, attempt in
                    HStack(spacing: 10) {
                        Image(systemName: attempt.outcome.symbol).foregroundStyle(attempt.outcome.color)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Day.date(attempt.date) ?? .now, format: .dateTime.day().month().year())
                            if !attempt.missing.isEmpty {
                                Text("Missed: \(attempt.missing.joined(separator: ", "))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("\(attempt.covered)/\(attempt.total)").monospacedDigit()
                            HStack(spacing: 4) {
                                if attempt.aid != .none { Image(systemName: "eye.fill").foregroundStyle(.orange) }
                                Text(String(format: "%d:%02d", attempt.seconds / 60, attempt.seconds % 60)).monospacedDigit()
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                Button("Reset Progress", role: .destructive) { session.resetProgress(of: [card.id]) }
            } header: {
                Text("History")
            }
        }
    }
}

// MARK: - Groups

/// Groups choose what to train on, and in which order new questions come in.
struct ReviewGroupsEditor: View {
    @ObservedObject var session: ReviewDeckSession
    @Environment(\.dismiss) private var dismiss
    @State private var groups: [ReviewGroup] = []
    @State private var newPerDay: Int?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach($groups) { $group in
                        NavigationLink {
                            GroupDetail(group: $group, cards: session.deck.cards)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.name.isEmpty ? String(localized: "Untitled Group") : group.name)
                                Text("\(group.cards.count) questions")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { groups.remove(atOffsets: $0) }
                    .onMove { groups.move(fromOffsets: $0, toOffset: $1) }
                    Button {
                        groups.append(ReviewGroup(name: String(localized: "Group \(groups.count + 1)"), cards: []))
                    } label: {
                        Label("New Group", systemImage: "plus.circle.fill")
                    }
                } header: {
                    Text("Groups")
                } footer: {
                    Text("Start with a small core and widen it as it becomes solid. “All Questions” is always there too.")
                }
                Section {
                    Toggle("Limit New Questions", isOn: Binding(get: { newPerDay != nil }, set: { newPerDay = $0 ? 2 : nil }))
                    if let n = newPerDay {
                        Stepper("\(n) a day", value: Binding(get: { n }, set: { newPerDay = max(0, $0) }), in: 0...50)
                    }
                } header: {
                    Text("New Questions")
                } footer: {
                    Text("Questions never answered come in at most this many a day, in the group's order.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Groups")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        session.setGroups(groups)
                        if newPerDay != session.deck.newPerDay { session.setNewPerDay(newPerDay) }
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            groups = session.deck.groups
            newPerDay = session.deck.newPerDay
        }
        #if os(macOS)
        .frame(width: 520, height: 560)
        #endif
    }

    private struct GroupDetail: View {
        @Binding var group: ReviewGroup
        let cards: [ReviewCard]

        var body: some View {
            Form {
                Section {
                    TextField("Name", text: $group.name)
                    TextField("Why", text: $group.reason, prompt: Text("Why this group (optional)"), axis: .vertical)
                }
                if !group.cards.isEmpty {
                    Section {
                        ForEach(group.cards, id: \.self) { id in
                            if let card = cards.first(where: { $0.id == id }) {
                                Label { Text(card.title) } icon: { Text(card.number, format: .number).monospacedDigit() }
                            }
                        }
                        .onMove { group.cards.move(fromOffsets: $0, toOffset: $1) }
                        .onDelete { group.cards.remove(atOffsets: $0) }
                    } header: {
                        Text("Order")
                    } footer: {
                        Text("New questions are introduced in this order.")
                    }
                }
                Section("Questions") {
                    ForEach(cards) { card in
                        let on = group.cards.contains(card.id)
                        Button {
                            if on { group.cards.removeAll { $0 == card.id } } else { group.cards.append(card.id) }
                        } label: {
                            HStack {
                                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(on ? Color.accentColor : .secondary)
                                Text("\(card.number). \(card.title)")
                                    .foregroundStyle(.primary)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(group.name)
        }
    }
}

// MARK: - Settings

struct ReviewDeckSettings: View {
    @ObservedObject var session: ReviewDeckSession
    let onChoosePDF: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var preamble = ""
    @State private var confirmingReset = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Title") {
                    TextField("Title", text: $title)
                }
                Section {
                    if let pdf = session.deck.sourcePDF {
                        LabeledContent("PDF", value: pdf)
                        Button("Choose Another…") { dismiss(); onChoosePDF() }
                        Button("Remove", role: .destructive) { session.setSourcePDF(nil) }
                    } else {
                        Button("Choose PDF…") { dismiss(); onChoosePDF() }
                    }
                } header: {
                    Text("Original PDF")
                } footer: {
                    let withCrops = session.deck.cards.filter { !$0.crops.isEmpty }.count
                    if withCrops > 0 {
                        Text("\(withCrops) questions point to parts of the PDF they were taken from: choose it to see the original pages, with all the formulas.")
                    } else {
                        Text("Questions imported with _ritagli.json can show the original pages of this PDF.")
                    }
                }
                Section {
                    TextEditor(text: $preamble)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 100)
                } header: {
                    Text("Typst Preamble")
                } footer: {
                    Text("Put before every answer written in Typst: imports, macros, text settings.")
                }
                Section {
                    Button("Reset All Progress", role: .destructive) { confirmingReset = true }
                } footer: {
                    Text("Every question goes back to new. The questions stay.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Deck Settings")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if title != session.deck.title { session.setTitle(title) }
                        if preamble != session.deck.typstPreamble { session.setPreamble(preamble) }
                        dismiss()
                    }
                }
            }
            .confirmationDialog("Reset the progress of every question?", isPresented: $confirmingReset, titleVisibility: .visible) {
                Button("Reset", role: .destructive) { session.resetProgress() }
            }
        }
        .onAppear {
            title = session.deck.title
            preamble = session.deck.typstPreamble
        }
        #if os(macOS)
        .frame(width: 520, height: 560)
        #endif
    }
}
