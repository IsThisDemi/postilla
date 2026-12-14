import XCTest

final class ReviewSchedulerTests: XCTestCase {
    private let today = Day.date("2026-03-10")!.addingTimeInterval(10 * 3600)

    func testOutcomeComesFromPointsAndHelp() {
        XCTAssertEqual(ReviewScheduler.outcome(covered: 5, total: 5, aid: .none), .clean)
        XCTAssertEqual(ReviewScheduler.outcome(covered: 4, total: 5, aid: .none), .partial)
        XCTAssertEqual(ReviewScheduler.outcome(covered: 5, total: 5, aid: .points), .partial)
        XCTAssertEqual(ReviewScheduler.outcome(covered: 2, total: 5, aid: .none), .failed)
        // Reading the answer: with reservations from 80% up, failed below.
        XCTAssertEqual(ReviewScheduler.outcome(covered: 4, total: 5, aid: .answer), .partial)
        XCTAssertEqual(ReviewScheduler.outcome(covered: 3, total: 5, aid: .answer), .failed)
        XCTAssertEqual(ReviewScheduler.outcome(covered: 0, total: 0, aid: .none), .failed)
    }

    func testCleanAnswersMoveAwayUpToAMonth() {
        var p = CardProgress()
        var waits: [Int] = []
        for _ in 0..<7 {
            ReviewScheduler.record(attempt(.clean), in: &p, today: today)
            waits.append(Day.distance(to: p.next!, from: today))
        }
        XCTAssertEqual(waits, [1, 3, 7, 14, 30, 30, 30])
        XCTAssertEqual(p.ok, 7)
        XCTAssertEqual(p.last, "2026-03-10")
        XCTAssertTrue(ReviewScheduler.isSolid(p))
    }

    func testReservationsStepBackAndFailuresRestart() {
        var p = CardProgress()
        for _ in 0..<3 { ReviewScheduler.record(attempt(.clean), in: &p, today: today) }
        XCTAssertEqual(p.step, 2)
        ReviewScheduler.record(attempt(.partial), in: &p, today: today)
        XCTAssertEqual(p.step, 1)
        XCTAssertEqual(p.next, "2026-03-11")
        XCTAssertEqual(p.ok, 3)
        ReviewScheduler.record(attempt(.failed), in: &p, today: today)
        XCTAssertEqual(p.step, -1)
        XCTAssertEqual(p.ok, 0)
        XCTAssertEqual(p.next, "2026-03-11")
        ReviewScheduler.record(attempt(.clean), in: &p, today: today)
        XCTAssertEqual(p.next, "2026-03-11")
    }

    func testOldProgressWithoutDatesIsEstimated() {
        // Written before the tools kept "prossima": it comes from the last outcome.
        let clean = CardProgress(ok: 3, last: "2026-03-01", history: [attempt(.clean)])
        XCTAssertEqual(ReviewScheduler.dueDay(of: clean, today: today), "2026-03-08")
        XCTAssertEqual(ReviewScheduler.step(of: clean), 2)
        let failed = CardProgress(ok: 0, last: "2026-03-01", history: [attempt(.failed)])
        XCTAssertEqual(ReviewScheduler.dueDay(of: failed, today: today), "2026-03-02")
    }

    func testQueueOrderFailedThenPartialThenDueThenNew() {
        let progress: [String: CardProgress] = [
            "a": CardProgress(ok: 2, next: "2026-03-08", history: [attempt(.clean)]),
            "b": CardProgress(ok: 0, next: "2026-03-10", history: [attempt(.failed)]),
            "c": CardProgress(ok: 1, next: "2026-03-09", history: [attempt(.partial)]),
            "d": CardProgress(ok: 3, next: "2026-03-20", history: [attempt(.clean)]),
        ]
        let q = ReviewScheduler.queue(cards: ["a", "b", "c", "d", "e", "f"], progress: progress, newPerDay: nil, today: today)
        XCTAssertEqual(q.today, ["b", "c", "a", "e", "f"])
        XCTAssertEqual(q.ahead, ["d"])
        XCTAssertEqual(q.newCount, 2)
        XCTAssertEqual(q.calendar, [.init(day: "2026-03-20", card: "d")])
    }

    func testNewCardsADayCountThoseStartedToday() {
        let started = CardProgress(ok: 1, next: "2026-03-11", history: [ReviewAttempt(date: "2026-03-10T09:00", outcome: .clean, covered: 1, total: 1, aid: .none)])
        let q = ReviewScheduler.queue(cards: ["a", "b", "c", "d"], progress: ["a": started], newPerDay: 2, today: today)
        // One already started today: one more new card fits; the others wait.
        XCTAssertEqual(q.today, ["b"])
        XCTAssertEqual(q.ahead, ["a", "c", "d"])
    }

    func testWeakPointsAreThoseMissedTwiceOrMore() {
        var a = attempt(.partial)
        a.missing = ["Uniqueness", "Error bound"]
        var b = attempt(.partial)
        b.missing = ["Uniqueness"]
        let weak = ReviewScheduler.weakPoints(progress: ["x": CardProgress(history: [a, b, b])])
        XCTAssertEqual(weak, [.init(card: "x", point: "Uniqueness", times: 3)])
    }

    private func attempt(_ outcome: ReviewOutcome) -> ReviewAttempt {
        ReviewAttempt(date: "2026-03-01T10:00", outcome: outcome, covered: 1, total: 1, aid: .none)
    }
}

final class ReviewImportTests: XCTestCase {
    private let sample = """
    Fixed point iteration
    =====================
    (§2.1 · livello A · 30 righe)

    --- DOMANDA ---
    When does a fixed point iteration
    converge, and how fast?

    --- RISPOSTA ---
    Statement. If g is a contraction on a closed set, the iteration converges.
    and it converges for every starting point.
    Proof: the distance shrinks at every step.
    Speed. Linear, with rate the Lipschitz constant.

    --- NOTE ---
    Don't forget the closed set.
    """

    func testTextFormat() {
        let card = ReviewImport.parseCard(sample, fileName: "07-fixed-point.txt")
        XCTAssertEqual(card.number, 7)
        XCTAssertEqual(card.id, "7")
        XCTAssertEqual(card.title, "Fixed point iteration")
        XCTAssertEqual(card.level, "A")
        XCTAssertEqual(card.section, "§2.1")
        XCTAssertEqual(card.question, "When does a fixed point iteration converge, and how fast?")
        // Without a PUNTI block, the points are the answer's headings.
        XCTAssertEqual(card.points.map(\.title), ["Statement.", "Proof:", "Speed."])
        XCTAssertTrue(card.points[0].detail.contains("every starting point"))
        XCTAssertEqual(card.notes, "Don't forget the closed set.")
    }

    func testExplicitPoints() {
        let text = sample.replacingOccurrences(of: "--- RISPOSTA ---", with: "--- PUNTI ---\n1. Hypotheses\n2) Thesis\n\nCost\n--- RISPOSTA ---")
        let card = ReviewImport.parseCard(text, fileName: "03-x.txt")
        XCTAssertEqual(card.points.map(\.title), ["Hypotheses", "Thesis", "Cost"])
    }

    func testFolderWithSelectionProgressAndCrops() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try sample.write(to: folder.appendingPathComponent("01-fixed-point.txt"), atomically: true, encoding: .utf8)
        try sample.replacingOccurrences(of: "Fixed point iteration", with: "Newton's method")
            .write(to: folder.appendingPathComponent("02-newton.txt"), atomically: true, encoding: .utf8)
        try "index".write(to: folder.appendingPathComponent("_indice.txt"), atomically: true, encoding: .utf8)
        try #"{"gruppi":[{"nome":"core","numeri":[2,1]}],"nuove_al_giorno":1}"#
            .write(to: folder.appendingPathComponent("_selezione.json"), atomically: true, encoding: .utf8)
        try #"{"2":{"ok":1,"last":"2026-03-01","passo":0,"prossima":"2026-03-02","storico":[{"data":"2026-03-01T10:00","esito":"pulito","coperti":3,"totale":3,"aiuto":0,"mancanti":[],"secondi":95}]}}"#
            .write(to: folder.appendingPathComponent("_stato.json"), atomically: true, encoding: .utf8)
        try #"{"pagina":{"w":595,"h":842},"ritagli":{"1":[{"pagina":2,"x":36.5,"y":400,"w":520,"h":300}]}}"#
            .write(to: folder.appendingPathComponent("_ritagli.json"), atomically: true, encoding: .utf8)

        let deck = try ReviewImport.load(from: folder)
        XCTAssertEqual(deck.cards.map(\.title), ["Fixed point iteration", "Newton's method"])
        XCTAssertEqual(deck.groups.map(\.name), ["core"])
        XCTAssertEqual(deck.groups.first?.cards, ["2", "1"])
        XCTAssertEqual(deck.newPerDay, 1)
        XCTAssertEqual(deck.progress["2"]?.history.first?.seconds, 95)
        XCTAssertEqual(deck.progress["2"]?.step, 0)
        XCTAssertEqual(deck.cards[0].crops, [PageCrop(page: 2, x: 36.5, y: 400, width: 520, height: 300)])
    }

    func testCorpusServedByTheWebTool() throws {
        let json = #"""
        {"nome": "numerics", "facciate": [
          {"n": 4, "titolo": "Conditioning", "livello": "B", "par": "3.2", "domanda": "Define it.",
           "punti": [{"titolo": "Definition.", "testo": "Definition. The ratio."}, {"titolo": "Example", "testo": ""}],
           "corpo": "Definition. The ratio.", "note": "", "ritagli": []}],
         "stato": {"4": {"ok": 0, "last": "2026-03-01", "storico": [{"data": "2026-03-01T10:00", "esito": "fallito", "coperti": 0, "totale": 2, "aiuto": 2}]}},
         "gruppi": [{"nome": "tutte", "numeri": [4]}], "nuove_al_giorno": null}
        """#
        let deck = try ReviewImport.loadJSON(Data(json.utf8), name: "x")
        XCTAssertEqual(deck.title, "numerics")
        XCTAssertEqual(deck.cards.first?.section, "§3.2")
        XCTAssertEqual(deck.cards.first?.points.map(\.title), ["Definition.", "Example"])
        XCTAssertEqual(deck.cards.first?.answer, "Definition. The ratio.")
        // "tutte" is added by the app itself.
        XCTAssertTrue(deck.groups.isEmpty)
        XCTAssertEqual(deck.progress["4"]?.history.first?.aid, .answer)
    }

    func testSimpleQuestionList() throws {
        let json = #"[{"question": "What is a group?", "answer": "A set with...", "points": ["Closure", "Identity"]}, {"q": "x"}]"#
        let deck = try ReviewImport.loadJSON(Data(json.utf8), name: "Algebra")
        XCTAssertEqual(deck.title, "Algebra")
        XCTAssertEqual(deck.cards.map(\.number), [1, 2])
        XCTAssertEqual(deck.cards[0].points.map(\.title), ["Closure", "Identity"])
    }

    func testDeckRoundTripAndExportForTheTools() throws {
        var deck = ReviewDeck(title: "Sample", cards: [
            ReviewImport.parseCard(sample, fileName: "07-fixed-point.txt"),
        ])
        deck.groups = [ReviewGroup(name: "core", cards: ["7"])]
        var p = CardProgress()
        ReviewScheduler.record(ReviewAttempt(date: "2026-03-10T10:00", outcome: .clean, covered: 3, total: 3, aid: .none), in: &p)
        deck.progress["7"] = p
        let decoded = try JSONDecoder().decode(ReviewDeck.self, from: deck.encoded())
        XCTAssertEqual(decoded, deck)
        // The same deck read back through the Postilla format, as a file import.
        XCTAssertEqual(try ReviewImport.loadJSON(deck.encoded(), name: "x"), deck)

        let state = try JSONSerialization.jsonObject(with: ReviewExport.stateJSON(deck)) as? [String: [String: Any]]
        XCTAssertEqual(state?["7"]?["passo"] as? Int, 0)
        XCTAssertEqual((state?["7"]?["storico"] as? [[String: Any]])?.first?["esito"] as? String, "pulito")

        // The text written back reads as the same question.
        let text = ReviewExport.text(of: deck.cards[0])
        let again = ReviewImport.parseCard(text, fileName: ReviewExport.fileName(of: deck.cards[0]))
        XCTAssertEqual(ReviewExport.fileName(of: deck.cards[0]), "07-fixed-point-iteration.txt")
        XCTAssertEqual(again.title, deck.cards[0].title)
        XCTAssertEqual(again.question, deck.cards[0].question)
        XCTAssertEqual(again.points.map(\.title), deck.cards[0].points.map(\.title))
        XCTAssertEqual(again.level, "A")
        XCTAssertEqual(again.section, "§2.1")
        XCTAssertEqual(again.notes, deck.cards[0].notes)
    }

    func testMergingProgressDoesNotRepeatAttempts() {
        var deck = ReviewDeck(title: "x", cards: [ReviewCard(id: "a", number: 1, title: "A")])
        let first = ReviewAttempt(date: "2026-03-01T10:00", outcome: .failed, covered: 0, total: 1, aid: .none)
        let second = ReviewAttempt(date: "2026-03-02T10:00", outcome: .clean, covered: 1, total: 1, aid: .none)
        deck.progress["a"] = CardProgress(ok: 0, last: "2026-03-01", step: -1, next: "2026-03-02", history: [first])
        ReviewImport.mergeState(["1": CardProgress(ok: 1, last: "2026-03-02", step: 0, next: "2026-03-03", history: [first, second])], into: &deck)
        XCTAssertEqual(deck.progress["a"]?.history, [first, second])
        XCTAssertEqual(deck.progress["a"]?.next, "2026-03-03")
    }
}

@MainActor
final class ReviewDeckSessionTests: XCTestCase {
    func testAReviewRecordsAndMovesOn() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".review.json")
        defer { try? FileManager.default.removeItem(at: url) }
        var deck = ReviewDeck(title: "x", cards: [
            ReviewCard(id: "a", number: 1, title: "A", points: [ReviewPoint(title: "p1"), ReviewPoint(title: "p2")]),
            ReviewCard(id: "b", number: 2, title: "B", points: [ReviewPoint(title: "q1")]),
        ])
        deck.newPerDay = nil
        try deck.write(to: url)
        let session = ReviewDeckSession(url: url)
        let day = Day.date("2026-03-10")!.addingTimeInterval(9 * 3600)
        session.now = { day }

        session.start()
        XCTAssertEqual(session.currentCard?.id, "a")
        session.finishAnswering()
        session.toggle(point: 0)
        XCTAssertEqual(session.pendingOutcome, .failed)
        session.toggle(point: 1)
        XCTAssertEqual(session.pendingOutcome, .clean)
        session.record()
        XCTAssertEqual(session.deck.progress["a"]?.next, "2026-03-11")
        XCTAssertEqual(session.currentCard?.id, "b")

        // Help counts: showing the answer and covering everything is "with reservations".
        session.useAid(.answer)
        session.toggle(point: 0)
        session.record()
        XCTAssertEqual(session.deck.progress["b"]?.history.last?.outcome, .partial)
        XCTAssertEqual(session.deck.progress["b"]?.history.last?.aid, .answer)
        XCTAssertTrue(session.run?.finished ?? false)
        XCTAssertEqual(session.run?.results.map(\.outcome), [.clean, .partial])

        session.save()
        XCTAssertEqual(try ReviewDeck.read(from: url).progress.count, 2)
    }

    func testSkippedCardsComeBackAtTheEnd() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".review.json")
        defer { try? FileManager.default.removeItem(at: url) }
        try ReviewDeck(title: "x", cards: (1...3).map { ReviewCard(id: "c\($0)", number: $0, title: "\($0)", points: [ReviewPoint(title: "p")]) })
            .write(to: url)
        let session = ReviewDeckSession(url: url)
        session.start()
        session.skip()
        XCTAssertEqual(session.currentCard?.id, "c2")
        session.finishAnswering()
        session.tickAll()
        session.record()
        XCTAssertEqual(session.currentCard?.id, "c3")
        session.finishAnswering()
        session.record()
        XCTAssertEqual(session.currentCard?.id, "c1")
    }

    func testEditingIsUndoable() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".review.json")
        defer { try? FileManager.default.removeItem(at: url) }
        try ReviewDeck(title: "x").write(to: url)
        let session = ReviewDeckSession(url: url)
        let undo = UndoManager()
        undo.groupsByEvent = false
        session.undoManager = undo
        undo.beginUndoGrouping()
        let id = session.addCard(title: "First")
        undo.endUndoGrouping()
        XCTAssertEqual(session.deck.cards.map(\.number), [1])
        var card = try XCTUnwrap(session.deck.card(id))
        card.question = "Why?"
        undo.beginUndoGrouping()
        session.update(card)
        undo.endUndoGrouping()
        undo.undo()
        XCTAssertEqual(session.deck.card(id)?.question, "")
        undo.undo()
        XCTAssertTrue(session.deck.cards.isEmpty)
    }
}
