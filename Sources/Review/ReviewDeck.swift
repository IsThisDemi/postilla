import Foundation

/// A set of review questions with the progress made on them, saved as
/// `<name>.review.json` in the working folder.
///
/// Studying works by active recall: only the question is shown, you answer
/// from memory (aloud, on paper or on the scratch pad), then tick the points
/// you covered. The outcome is computed from that, not declared, and decides
/// when the question comes back.
struct ReviewDeck: Codable, Equatable {
    var format = "postilla-review"
    var version = 1
    var title: String
    var cards: [ReviewCard] = []
    /// Subsets to train on, in the order new questions are introduced.
    var groups: [ReviewGroup] = []
    /// Most new questions a day (nil: no limit).
    var newPerDay: Int?
    /// PDF next to the deck that `ReviewCard.crops` refer to.
    var sourcePDF: String?
    /// Typst code put before every answer written in Typst (imports, macros).
    var typstPreamble: String = ""
    /// Progress of each card, by card id.
    var progress: [String: CardProgress] = [:]

    init(title: String, cards: [ReviewCard] = []) {
        self.title = title
        self.cards = cards
    }

    enum CodingKeys: String, CodingKey {
        case format, version, title, cards, groups, newPerDay, sourcePDF, typstPreamble, progress
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        cards = try c.decodeIfPresent([ReviewCard].self, forKey: .cards) ?? []
        groups = try c.decodeIfPresent([ReviewGroup].self, forKey: .groups) ?? []
        newPerDay = try c.decodeIfPresent(Int.self, forKey: .newPerDay)
        sourcePDF = try c.decodeIfPresent(String.self, forKey: .sourcePDF)
        typstPreamble = try c.decodeIfPresent(String.self, forKey: .typstPreamble) ?? ""
        progress = try c.decodeIfPresent([String: CardProgress].self, forKey: .progress) ?? [:]
    }

    static func read(from url: URL) throws -> ReviewDeck {
        try JSONDecoder().decode(ReviewDeck.self, from: Data(contentsOf: url))
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    func write(to url: URL) throws {
        try encoded().write(to: url, options: .atomic)
    }

    func card(_ id: String) -> ReviewCard? { cards.first { $0.id == id } }

    /// The groups to choose from: the deck's own, then all the cards.
    var allGroups: [ReviewGroup] {
        groups.filter { !$0.cards.isEmpty } + [ReviewGroup(name: String(localized: "All Questions"), cards: cards.map(\.id), isAll: true)]
    }

    /// The number the next new card gets.
    var nextNumber: Int { (cards.map(\.number).max() ?? 0) + 1 }
}

struct ReviewCard: Codable, Identifiable, Hashable {
    var id: String = ReviewCard.newID()
    /// Number shown on the card and used by the `ripasso` tools.
    var number: Int
    var title: String
    /// How much it matters: A, B or C (optional).
    var level: String?
    /// Where it comes from in the course material ("§2.3").
    var section: String?
    var question: String = ""
    /// What a complete answer must cover, ticked off after answering.
    var points: [ReviewPoint] = []
    var answer: String = ""
    var answerFormat: AnswerFormat = .plain
    /// Shown only after the answer is revealed: traps, links to other topics.
    var notes: String = ""
    /// Parts of the original PDF that hold the answer.
    var crops: [PageCrop] = []

    enum AnswerFormat: String, Codable, CaseIterable, Identifiable {
        case plain, typst
        var id: String { rawValue }
    }

    init(id: String = ReviewCard.newID(), number: Int, title: String, level: String? = nil, section: String? = nil,
         question: String = "", points: [ReviewPoint] = [], answer: String = "", answerFormat: AnswerFormat = .plain,
         notes: String = "", crops: [PageCrop] = []) {
        self.id = id
        self.number = number
        self.title = title
        self.level = level
        self.section = section
        self.question = question
        self.points = points
        self.answer = answer
        self.answerFormat = answerFormat
        self.notes = notes
        self.crops = crops
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? Self.newID()
        number = try c.decodeIfPresent(Int.self, forKey: .number) ?? 0
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        level = try c.decodeIfPresent(String.self, forKey: .level)
        section = try c.decodeIfPresent(String.self, forKey: .section)
        question = try c.decodeIfPresent(String.self, forKey: .question) ?? ""
        points = try c.decodeIfPresent([ReviewPoint].self, forKey: .points) ?? []
        answer = try c.decodeIfPresent(String.self, forKey: .answer) ?? ""
        answerFormat = try c.decodeIfPresent(AnswerFormat.self, forKey: .answerFormat) ?? .plain
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        crops = try c.decodeIfPresent([PageCrop].self, forKey: .crops) ?? []
    }

    static func newID() -> String { String(UUID().uuidString.prefix(8)).lowercased() }
}

struct ReviewPoint: Codable, Hashable, Identifiable {
    var id: String = ReviewCard.newID()
    var title: String
    /// The part of the answer about this point (optional).
    var detail: String = ""

    init(id: String = ReviewCard.newID(), title: String, detail: String = "") {
        self.id = id
        self.title = title
        self.detail = detail
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ReviewCard.newID()
        title = try c.decode(String.self, forKey: .title)
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
    }
}

/// A rectangle of a page of the source PDF, in points from the page's
/// top-left corner (as `crea-ritagli` writes them).
struct PageCrop: Codable, Hashable {
    /// Page number, from 1.
    var page: Int
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

struct ReviewGroup: Codable, Hashable, Identifiable {
    var id: String = ReviewCard.newID()
    var name: String
    /// Card ids, in the order new cards are introduced.
    var cards: [String]
    /// Why this group (optional).
    var reason: String = ""
    /// The built-in "All Questions" group (not saved).
    var isAll = false

    enum CodingKeys: String, CodingKey { case id, name, cards, reason }

    init(id: String = ReviewCard.newID(), name: String, cards: [String], reason: String = "", isAll: Bool = false) {
        self.id = isAll ? "all" : id
        self.name = name
        self.cards = cards
        self.reason = reason
        self.isAll = isAll
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ReviewCard.newID()
        name = try c.decode(String.self, forKey: .name)
        cards = try c.decodeIfPresent([String].self, forKey: .cards) ?? []
        reason = try c.decodeIfPresent(String.self, forKey: .reason) ?? ""
    }
}

// MARK: - Progress

enum ReviewOutcome: String, Codable, CaseIterable {
    /// Every point, without help.
    case clean = "pulito"
    /// Most of it, or all of it with help.
    case partial = "riserva"
    /// Less than 60% of the points, or the answer read without knowing it.
    case failed = "fallito"

    var label: String {
        switch self {
        case .clean: String(localized: "Clean")
        case .partial: String(localized: "With Reservations")
        case .failed: String(localized: "Failed")
        }
    }

    var symbol: String {
        switch self {
        case .clean: "checkmark.circle.fill"
        case .partial: "exclamationmark.circle.fill"
        case .failed: "xmark.circle.fill"
        }
    }
}

/// How much help was used before answering.
enum ReviewAid: Int, Codable, Comparable {
    case none = 0
    /// The point titles were shown.
    case points = 1
    /// The whole answer was shown.
    case answer = 2

    static func < (a: ReviewAid, b: ReviewAid) -> Bool { a.rawValue < b.rawValue }
}

/// The progress on one card. The keys are those of `_stato.json`, so the
/// same data can go back to the `ripasso` command-line tools.
struct CardProgress: Codable, Equatable {
    /// Clean answers in a row.
    var ok = 0
    /// Day of the last attempt ("2026-12-14").
    var last: String?
    /// Position in `ReviewScheduler.steps` (-1: back at the start).
    var step: Int?
    /// Day the card comes back.
    var next: String?
    var history: [ReviewAttempt] = []

    enum CodingKeys: String, CodingKey {
        case ok, last, history = "storico", step = "passo", next = "prossima"
    }

    init(ok: Int = 0, last: String? = nil, step: Int? = nil, next: String? = nil, history: [ReviewAttempt] = []) {
        self.ok = ok
        self.last = last
        self.step = step
        self.next = next
        self.history = history
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Int.self, forKey: .ok) ?? 0
        last = try c.decodeIfPresent(String.self, forKey: .last)
        step = try c.decodeIfPresent(Int.self, forKey: .step)
        next = try c.decodeIfPresent(String.self, forKey: .next)
        history = try c.decodeIfPresent([ReviewAttempt].self, forKey: .history) ?? []
    }
}

struct ReviewAttempt: Codable, Equatable {
    /// When ("2026-12-14T21:30").
    var date: String
    var outcome: ReviewOutcome
    var covered: Int
    var total: Int
    var aid: ReviewAid
    /// Titles of the points not covered.
    var missing: [String] = []
    var seconds: Int = 0

    enum CodingKeys: String, CodingKey {
        case date = "data", outcome = "esito", covered = "coperti", total = "totale"
        case aid = "aiuto", missing = "mancanti", seconds = "secondi"
    }

    init(date: String, outcome: ReviewOutcome, covered: Int, total: Int, aid: ReviewAid, missing: [String] = [], seconds: Int = 0) {
        self.date = date
        self.outcome = outcome
        self.covered = covered
        self.total = total
        self.aid = aid
        self.missing = missing
        self.seconds = seconds
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(String.self, forKey: .date)
        outcome = (try? c.decode(ReviewOutcome.self, forKey: .outcome)) ?? .failed
        covered = try c.decodeIfPresent(Int.self, forKey: .covered) ?? 0
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? 0
        aid = ReviewAid(rawValue: (try? c.decode(Int.self, forKey: .aid)) ?? 0) ?? .none
        missing = try c.decodeIfPresent([String].self, forKey: .missing) ?? []
        seconds = (try? c.decode(Int.self, forKey: .seconds)) ?? Int((try? c.decode(Double.self, forKey: .seconds)) ?? 0)
    }
}
