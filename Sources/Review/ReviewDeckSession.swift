import Foundation
import SwiftUI

/// An open review deck: editing it, and the review in progress.
@MainActor
final class ReviewDeckSession: ObservableObject, Identifiable {
    let id = UUID()
    let url: URL
    @Published private(set) var deck: ReviewDeck
    @Published private(set) var loadError: String?
    /// The review in progress, if any.
    @Published private(set) var run: ReviewRun?
    /// Group chosen for reviewing (by id; "all" for every card).
    @Published var groupID: String {
        didSet { UserDefaults.standard.set(groupID, forKey: "reviewGroup." + url.lastPathComponent) }
    }
    weak var undoManager: UndoManager?
    /// For tests and demos: the day the review happens.
    var now: () -> Date = { .now }

    private var dirty = false
    private var saveTask: Task<Void, Never>?

    init(url: URL) {
        self.url = url
        do {
            deck = try ReviewDeck.read(from: url)
        } catch {
            deck = ReviewDeck(title: url.deletingPathExtension().deletingPathExtension().lastPathComponent)
            loadError = String(localized: "This review deck can't be read.")
        }
        groupID = UserDefaults.standard.string(forKey: "reviewGroup." + url.lastPathComponent) ?? ""
        if !deck.allGroups.contains(where: { $0.id == groupID }) { groupID = deck.allGroups.first?.id ?? "all" }
    }

    var group: ReviewGroup {
        deck.allGroups.first { $0.id == groupID } ?? deck.allGroups.last!
    }

    var queue: ReviewScheduler.Queue {
        ReviewScheduler.queue(cards: group.cards, progress: deck.progress, newPerDay: deck.newPerDay, today: now())
    }

    /// Solid cards of the group, and how many cards it has.
    var solidCount: (solid: Int, total: Int) {
        (group.cards.filter { ReviewScheduler.isSolid(deck.progress[$0]) }.count, group.cards.count)
    }

    var weakPoints: [ReviewScheduler.WeakPoint] { ReviewScheduler.weakPoints(progress: deck.progress) }

    // MARK: - Editing (undoable)

    private func change(_ name: String, _ edit: (inout ReviewDeck) -> Void) {
        var new = deck
        edit(&new)
        guard new != deck else { return }
        let before = deck
        undoManager?.registerUndo(withTarget: self) { session in
            MainActor.assumeIsolated { session.change(name) { $0 = before } }
        }
        undoManager?.setActionName(name)
        deck = new
        if !deck.allGroups.contains(where: { $0.id == groupID }) { groupID = deck.allGroups.first?.id ?? "all" }
        dirty = true
        scheduleSave()
    }

    func update(_ card: ReviewCard) {
        guard let i = deck.cards.firstIndex(where: { $0.id == card.id }), deck.cards[i] != card else { return }
        change(String(localized: "Edit Question")) { $0.cards[i] = card }
    }

    /// Adds an empty question and returns its id.
    @discardableResult
    func addCard(title: String = "") -> String {
        let card = ReviewCard(number: deck.nextNumber, title: title.isEmpty ? String(localized: "New Question") : title)
        change(String(localized: "Add Question")) { $0.cards.append(card) }
        return card.id
    }

    func duplicate(_ id: String) {
        guard let i = deck.cards.firstIndex(where: { $0.id == id }) else { return }
        var copy = deck.cards[i]
        copy.id = ReviewCard.newID()
        copy.number = deck.nextNumber
        copy.title += " " + String(localized: "(Copy)")
        change(String(localized: "Duplicate Question")) { $0.cards.insert(copy, at: i + 1) }
    }

    func delete(_ ids: Set<String>) {
        change(String(localized: "Delete Question")) { deck in
            deck.cards.removeAll { ids.contains($0.id) }
            for id in ids { deck.progress[id] = nil }
            for g in deck.groups.indices { deck.groups[g].cards.removeAll { ids.contains($0) } }
        }
    }

    func move(from source: IndexSet, to destination: Int) {
        change(String(localized: "Move Question")) { $0.cards.move(fromOffsets: source, toOffset: destination) }
    }

    func setTitle(_ title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        change(String(localized: "Rename")) { $0.title = clean }
    }

    func setNewPerDay(_ n: Int?) {
        change(String(localized: "New Questions a Day")) { $0.newPerDay = n }
    }

    func setPreamble(_ text: String) {
        change(String(localized: "Typst Preamble")) { $0.typstPreamble = text }
    }

    func setGroups(_ groups: [ReviewGroup]) {
        change(String(localized: "Edit Groups")) { $0.groups = groups }
    }

    func setSourcePDF(_ name: String?) {
        change(String(localized: "Original PDF")) { $0.sourcePDF = name }
    }

    func resetProgress(of ids: Set<String>? = nil) {
        change(String(localized: "Reset Progress")) { deck in
            if let ids { for id in ids { deck.progress[id] = nil } } else { deck.progress = [:] }
        }
    }

    /// Adds the progress in a `_stato.json` file (from the `ripasso` tools).
    func mergeState(from file: URL) throws {
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: file)
        guard (try? JSONDecoder().decode([String: CardProgress].self, from: data)) != nil else {
            throw ReviewImport.ImportError.unreadable
        }
        change(String(localized: "Import Progress")) { ReviewImport.mergeState(data, into: &$0) }
    }

    /// Adds the questions of another file or folder (new numbers if they clash).
    func importCards(from source: URL) throws {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let other = try ReviewImport.load(from: source)
        change(String(localized: "Import Questions")) { deck in
            var used = Set(deck.cards.map(\.number))
            var ids = Set(deck.cards.map(\.id))
            var renamed: [String: String] = [:]
            for var card in other.cards {
                let old = card.id
                if ids.contains(card.id) { card.id = ReviewCard.newID() }
                if used.contains(card.number) { card.number = (used.max() ?? 0) + 1 }
                used.insert(card.number)
                ids.insert(card.id)
                renamed[old] = card.id
                deck.cards.append(card)
                if let p = other.progress[old] { deck.progress[card.id] = p }
            }
            for var g in other.groups {
                g.cards = g.cards.compactMap { renamed[$0] }
                if !g.cards.isEmpty { deck.groups.append(g) }
            }
        }
    }

    // MARK: - Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func save() {
        guard dirty, loadError == nil else { return }
        do {
            try deck.write(to: url)
            dirty = false
        } catch {
            loadError = String(localized: "Couldn't save the review deck: \(error.localizedDescription)")
        }
    }

    // MARK: - Reviewing

    /// Starts today's review of the chosen group (or the cards ahead).
    func start(ahead: Bool = false) {
        let q = queue
        let cards = ahead ? q.ahead : q.today
        run = ReviewRun(queue: cards, ahead: ahead, total: cards.count)
        next()
    }

    /// Reviews one card now, whatever its schedule.
    func start(card id: String) {
        run = ReviewRun(queue: [id], ahead: true, total: 1)
        next()
    }

    func endRun() {
        run = nil
    }

    private func next() {
        guard var r = run else { return }
        r.card = r.queue.isEmpty ? nil : r.queue.removeFirst()
        r.phase = .answering
        r.aid = .none
        r.ticked = []
        r.started = now()
        r.revealed = false
        run = r
    }

    var currentCard: ReviewCard? { run?.card.flatMap(deck.card) }

    func useAid(_ aid: ReviewAid) {
        guard var r = run, r.phase == .answering else { return }
        r.aid = max(r.aid, aid)
        run = r
    }

    /// "I'm done": shows the answer and the checklist.
    func finishAnswering() {
        guard var r = run, r.card != nil, r.phase == .answering else { return }
        r.phase = .checking
        r.revealed = true
        r.seconds = Int(now().timeIntervalSince(r.started))
        run = r
    }

    func toggle(point index: Int) {
        guard var r = run, let card = currentCard, card.points.indices.contains(index) else { return }
        // Ticking is allowed while answering too (it's how points are covered aloud).
        if r.ticked.contains(index) { r.ticked.remove(index) } else { r.ticked.insert(index) }
        run = r
    }

    func tickAll() {
        guard var r = run, let card = currentCard else { return }
        r.ticked = Set(card.points.indices)
        run = r
    }

    /// What recording now would give.
    var pendingOutcome: ReviewOutcome? {
        guard let r = run, let card = currentCard else { return nil }
        return ReviewScheduler.outcome(covered: r.ticked.count, total: card.points.count, aid: r.aid)
    }

    /// Saves the attempt and moves to the next card.
    func record() {
        guard var r = run, let card = currentCard, r.phase == .checking || r.aid > .none else { return }
        let seconds = r.phase == .checking ? r.seconds : Int(now().timeIntervalSince(r.started))
        let covered = r.ticked.count
        let outcome = ReviewScheduler.outcome(covered: covered, total: card.points.count, aid: r.aid)
        let attempt = ReviewAttempt(
            date: Day.minute(now()), outcome: outcome, covered: covered, total: card.points.count, aid: r.aid,
            missing: card.points.indices.filter { !r.ticked.contains($0) }.map { card.points[$0].title },
            seconds: seconds
        )
        var progress = deck.progress[card.id] ?? CardProgress()
        ReviewScheduler.record(attempt, in: &progress, today: now())
        // Progress isn't undoable: it's a record of what happened.
        deck.progress[card.id] = progress
        dirty = true
        scheduleSave()
        r.done += 1
        r.results.append(.init(card: card.id, outcome: outcome, next: progress.next ?? ""))
        if !r.ahead {
            // The card just done has a future date now: the rest of today's
            // queue is computed again (a skipped card stays at the end).
            let skipped = r.queue.filter { r.skipped.contains($0) }
            r.queue = queue.today.filter { !skipped.contains($0) } + skipped
        }
        run = r
        next()
    }

    /// Puts the card at the end of today's queue.
    func skip() {
        guard var r = run, let card = r.card else { return }
        r.queue.append(card)
        r.skipped.insert(card)
        run = r
        next()
    }
}

/// A review in progress.
struct ReviewRun: Equatable {
    enum Phase { case answering, checking }

    var queue: [String]
    /// Reviewing ahead of schedule.
    var ahead: Bool
    var total: Int
    var card: String?
    var phase: Phase = .answering
    var aid: ReviewAid = .none
    var ticked: Set<Int> = []
    var started = Date()
    var seconds = 0
    var revealed = false
    var done = 0
    var skipped: Set<String> = []
    var results: [Result] = []

    struct Result: Equatable {
        var card: String
        var outcome: ReviewOutcome
        var next: String
    }

    var finished: Bool { card == nil }
}
