import Foundation

/// Outcome, spacing and daily queue of the review mode. The rules are those
/// of the `ripasso` tools, so progress can move between them.
enum ReviewScheduler {
    /// Days of wait after each clean answer in a row. A card that always goes
    /// well moves away, but never more than a month: with an exam ahead even
    /// the best known one should come back at least every thirty days.
    static let steps = [1, 3, 7, 14, 30]

    /// A card is solid from the 7-day step on.
    static let solidStep = 2

    // MARK: Outcome

    /// Computed from the facts, not declared.
    ///
    /// Reading the answer no longer means failing outright: after covering
    /// at least 80% of the points it means "with reservations".
    static func outcome(covered: Int, total: Int, aid: ReviewAid) -> ReviewOutcome {
        let share = total > 0 ? Double(covered) / Double(total) : 0
        if share < 0.6 { return .failed }
        if aid >= .answer { return share >= 0.8 ? .partial : .failed }
        if covered == total && aid == .none { return .clean }
        return .partial
    }

    // MARK: Spacing

    /// Records an attempt: counters, history and the day the card comes back.
    ///
    /// - clean: one step further (1, 3, 7, 14, 30 days)
    /// - with reservations: one step back, and again tomorrow
    /// - failed: back to the start, and again tomorrow
    ///
    /// Tomorrow and not tonight: a proof redone right after getting it wrong
    /// is remembered by inertia, not recalled. And a session must be able to end.
    static func record(_ attempt: ReviewAttempt, in progress: inout CardProgress, today: Date = .now) {
        switch attempt.outcome {
        case .clean: progress.ok += 1
        case .failed: progress.ok = 0
        case .partial: break
        }
        progress.last = Day.string(today)
        var step = progress.step ?? -1
        let wait: Int
        switch attempt.outcome {
        case .clean:
            step = min(step + 1, steps.count - 1)
            wait = steps[step]
        case .partial:
            step = max(step - 1, -1)
            wait = 1
        case .failed:
            step = -1
            wait = 1
        }
        progress.step = step
        progress.next = Day.string(Day.adding(wait, to: today))
        progress.history.append(attempt)
    }

    /// The step of a card: older progress (without steps) is estimated from `ok`.
    static func step(of progress: CardProgress?) -> Int? {
        guard let progress, !progress.history.isEmpty else { return nil }
        return progress.step ?? progress.ok - 1
    }

    static func isSolid(_ progress: CardProgress?) -> Bool {
        (step(of: progress) ?? -1) >= solidStep
    }

    /// The day the card comes back. Progress written before the dates were
    /// kept has none: it comes from the last outcome.
    static func dueDay(of progress: CardProgress, today: Date = .now) -> String {
        if let next = progress.next { return String(next.prefix(10)) }
        let base = progress.last.flatMap(Day.date) ?? today
        if progress.history.last?.outcome == .clean {
            let i = min(max(progress.ok - 1, 0), steps.count - 1)
            return Day.string(Day.adding(steps[i], to: base))
        }
        return Day.string(Day.adding(1, to: base))
    }

    // MARK: Queue

    struct Queue: Equatable {
        /// To do today: overdue cards first (failed, then with reservations,
        /// then the most overdue), then new ones in the group's order.
        var today: [String]
        /// The others, closest first, for reviewing ahead.
        var ahead: [String]
        /// New cards among those of today.
        var newCount: Int
        /// When each card of `ahead` that was already studied comes back.
        var calendar: [Upcoming]
    }

    struct Upcoming: Equatable, Hashable {
        var day: String
        var card: String
    }

    static func queue(cards: [String], progress: [String: CardProgress], newPerDay: Int?, today: Date = .now) -> Queue {
        let todayString = Day.string(today)
        var due: [(band: Int, day: String, tie: UInt64, card: String)] = []
        var later: [(day: String, tie: UInt64, card: String)] = []
        var fresh: [String] = []
        let startedToday = progress.values.filter { $0.history.first.map { String($0.date.prefix(10)) == todayString } ?? false }.count
        let budget = newPerDay.map { max($0 - startedToday, 0) }

        for card in cards {
            guard let p = progress[card], !p.history.isEmpty else {
                fresh.append(card)
                continue
            }
            let day = dueDay(of: p, today: today)
            // Ties are broken in an order that changes every day but stays put during it.
            let tie = Self.tie(card, todayString)
            if day <= todayString {
                let band = p.history.last?.outcome == .failed ? 0 : p.history.last?.outcome == .partial ? 1 : 2
                due.append((band, day, tie, card))
            } else {
                later.append((day, tie, card))
            }
        }
        due.sort { ($0.band, $0.day, $0.tie) < ($1.band, $1.day, $1.tie) }
        later.sort { ($0.day, $0.tie) < ($1.day, $1.tie) }
        let admitted = budget.map { Array(fresh.prefix($0)) } ?? fresh
        return Queue(
            today: due.map(\.card) + admitted,
            ahead: later.map(\.card) + fresh.filter { !admitted.contains($0) },
            newCount: admitted.count,
            calendar: later.map { Upcoming(day: $0.day, card: $0.card) }
        )
    }

    private static func tie(_ card: String, _ day: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in (card + "|" + day).utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
        }
        return hash
    }

    // MARK: Weak points

    struct WeakPoint: Equatable, Identifiable {
        var card: String
        var point: String
        var times: Int
        var id: String { card + "|" + point }
    }

    /// The points forgotten most often (at least twice), across all cards.
    static func weakPoints(progress: [String: CardProgress], limit: Int = 12) -> [WeakPoint] {
        var counts: [String: WeakPoint] = [:]
        for (card, p) in progress {
            for attempt in p.history {
                for point in attempt.missing {
                    counts[card + "|" + point, default: WeakPoint(card: card, point: point, times: 0)].times += 1
                }
            }
        }
        return counts.values.filter { $0.times >= 2 }
            .sorted { ($1.times, $0.card, $0.point) < ($0.times, $1.card, $1.point) }
            .prefix(limit).map { $0 }
    }

    // MARK: Status

    enum Status: Equatable {
        case new, toRedo, partial, settling, solid

        var label: String {
            switch self {
            case .new: String(localized: "New")
            case .toRedo: String(localized: "To Redo")
            case .partial: String(localized: "With Reservations")
            case .settling: String(localized: "Settling In")
            case .solid: String(localized: "Solid")
            }
        }
    }

    static func status(of progress: CardProgress?) -> Status {
        guard let progress, let last = progress.history.last else { return .new }
        switch last.outcome {
        case .failed: return .toRedo
        case .partial: return .partial
        case .clean: return isSolid(progress) ? .solid : .settling
        }
    }
}

/// Days as "yyyy-MM-dd" in the local calendar, as the progress files keep them.
enum Day {
    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c
    }()

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = calendar
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let minuteFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = calendar
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f
    }()

    static func string(_ date: Date) -> String { formatter.string(from: date) }

    /// Date and time to the minute ("2026-12-14T21:30").
    static func minute(_ date: Date) -> String { minuteFormatter.string(from: date) }

    static func date(_ string: String) -> Date? { formatter.date(from: String(string.prefix(10))) }

    static func adding(_ days: Int, to date: Date) -> Date {
        calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: date)) ?? date
    }

    /// Days from `today` to `day` (negative if past).
    static func distance(to day: String, from today: Date = .now) -> Int {
        guard let date = date(day) else { return 0 }
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: today), to: date).day ?? 0
    }
}
