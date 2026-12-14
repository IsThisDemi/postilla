import Foundation

/// Reads review questions from:
/// - a Postilla deck (`.review.json`);
/// - a folder in the format of the `ripasso` tools: one `NN-title.txt` file a
///   question, plus `_selezione.json`, `_stato.json` and `_ritagli.json` if present;
/// - other JSON: the corpus served by `ripassoweb` (`/api/corpus`), or a list
///   of questions with keys in English or Italian.
enum ReviewImport {
    enum ImportError: LocalizedError {
        case nothingFound
        case unreadable

        var errorDescription: String? {
            switch self {
            case .nothingFound: String(localized: "No review questions were found here.")
            case .unreadable: String(localized: "This file can't be read as review questions.")
            }
        }
    }

    static func load(from url: URL) throws -> ReviewDeck {
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        let deck = isDirectory.boolValue ? try loadFolder(url) : try loadJSON(Data(contentsOf: url), name: name(of: url))
        guard !deck.cards.isEmpty else { throw ImportError.nothingFound }
        return deck
    }

    private static func name(of url: URL) -> String {
        let file = url.lastPathComponent
        if file.lowercased().hasSuffix(WorkspaceItem.deckSuffix) { return String(file.dropLast(WorkspaceItem.deckSuffix.count)) }
        return url.deletingPathExtension().lastPathComponent
    }

    // MARK: - Folder of text files

    static func loadFolder(_ folder: URL) throws -> ReviewDeck {
        let files = (try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))
            .filter { $0.pathExtension.lowercased() == "txt" && !$0.lastPathComponent.hasPrefix("_") }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var cards = files.compactMap { url -> ReviewCard? in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return parseCard(text, fileName: url.lastPathComponent)
        }
        cards.sort { $0.number < $1.number }
        var deck = ReviewDeck(title: folder.lastPathComponent, cards: cards)
        if let data = try? Data(contentsOf: folder.appendingPathComponent("_selezione.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            applySelection(json, to: &deck)
        }
        if let data = try? Data(contentsOf: folder.appendingPathComponent("_stato.json")) {
            mergeState(data, into: &deck)
        }
        if let data = try? Data(contentsOf: folder.appendingPathComponent("_ritagli.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let crops = json["ritagli"] as? [String: Any] {
            for i in deck.cards.indices {
                deck.cards[i].crops = parseCrops(crops[String(deck.cards[i].number)])
            }
        }
        return deck
    }

    private static let marker = try! NSRegularExpression(pattern: #"^---\s*(DOMANDA|PUNTI|RISPOSTA|NOTE)\b.*$"#, options: .anchorsMatchLines)
    /// A section heading: a short sentence at the start of a line, ending in a period or colon.
    private static let heading = try! NSRegularExpression(pattern: #"^([A-ZÈÌÀÙ«][^.:]{2,44}[.:])(\s|$)"#)

    /// One question in the text format:
    ///
    ///     Title
    ///     =====
    ///     (§2.3 · livello A)
    ///     --- DOMANDA ---
    ///     ...
    ///     --- PUNTI ---         (optional: otherwise the answer's headings)
    ///     1. First point
    ///     --- RISPOSTA ---
    ///     ...
    ///     --- NOTE ---          (optional)
    static func parseCard(_ text: String, fileName: String) -> ReviewCard {
        let ns = text as NSString
        let matches = marker.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var head = text
        var blocks: [String: String] = [:]
        if let first = matches.first {
            head = ns.substring(to: first.range.location)
            for (i, m) in matches.enumerated() {
                let end = i + 1 < matches.count ? matches[i + 1].range.location : ns.length
                let start = m.range.location + m.range.length
                let body = ns.substring(with: NSRange(location: start, length: end - start))
                blocks[ns.substring(with: m.range(at: 1))] = body.trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
            }
        }
        let lines = head.components(separatedBy: "\n").filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && !t.allSatisfy { $0 == "=" || $0 == "-" }
        }
        let title = lines.first?.trimmingCharacters(in: .whitespaces) ?? fileName
        let meta = lines.dropFirst().joined(separator: " ")
        let prefix = fileName.prefix(2)
        let number = prefix.allSatisfy(\.isNumber) ? Int(prefix) ?? 0 : fileName.count

        let answer = blocks["RISPOSTA"] ?? ""
        let points = blocks["PUNTI"].map(explicitPoints) ?? headingPoints(answer)
        let question = (blocks["DOMANDA"] ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return ReviewCard(
            id: String(number), number: number, title: title,
            level: firstMatch(#"livello\s+([ABC])"#, in: meta),
            section: firstMatch(#"§\s*([\d.]+)"#, in: meta).map { "§" + $0 },
            question: question, points: points, answer: answer, notes: blocks["NOTE"] ?? ""
        )
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) else { return nil }
        return (text as NSString).substring(with: m.range(at: 1))
    }

    /// The `--- PUNTI ---` block: one point a line, numbering optional.
    static func explicitPoints(_ block: String) -> [ReviewPoint] {
        block.components(separatedBy: "\n").compactMap { line in
            let t = line.replacingOccurrences(of: #"^\s*\d+[.)]\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? nil : ReviewPoint(title: t)
        }
    }

    /// The section headings of the answer, each with the text that follows it.
    static func headingPoints(_ body: String) -> [ReviewPoint] {
        var out: [(title: String, lines: [String])] = []
        for line in body.components(separatedBy: "\n") {
            let ns = line as NSString
            if let m = heading.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                out.append((ns.substring(with: m.range(at: 1)), [line]))
            } else if !out.isEmpty {
                out[out.count - 1].lines.append(line)
            }
        }
        return out.map { ReviewPoint(title: $0.title, detail: $0.lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// `_selezione.json`: `{"gruppi": [{"nome", "numeri"}], "nuove_al_giorno"}`,
    /// or a single group `{"nome", "numeri"}`.
    static func applySelection(_ json: [String: Any], to deck: inout ReviewDeck) {
        let raw = (json["gruppi"] as? [[String: Any]]) ?? (json["numeri"] != nil ? [json] : [])
        let ids = Dictionary(deck.cards.map { ($0.number, $0.id) }, uniquingKeysWith: { a, _ in a })
        deck.groups = raw.compactMap { g in
            let numbers = (g["numeri"] as? [Any])?.compactMap(int) ?? []
            let cards = numbers.compactMap { ids[$0] }
            guard !cards.isEmpty else { return nil }
            return ReviewGroup(name: g["nome"] as? String ?? String(localized: "Selection"), cards: cards,
                               reason: g["perche"] as? String ?? "")
        }
        if let n = json["nuove_al_giorno"].flatMap(int) { deck.newPerDay = n }
    }

    private static func int(_ value: Any) -> Int? {
        if let n = value as? Int { return n }
        if let n = value as? Double { return Int(n) }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func parseCrops(_ value: Any?) -> [PageCrop] {
        ((value as? [[String: Any]]) ?? []).compactMap { r in
            guard let page = r["pagina"].flatMap(int) ?? r["page"].flatMap(int) else { return nil }
            func number(_ key: String, _ alt: String) -> Double {
                (r[key] as? Double) ?? (r[key] as? Int).map(Double.init) ?? (r[alt] as? Double) ?? 0
            }
            return PageCrop(page: page, x: number("x", "x"), y: number("y", "y"), width: number("w", "width"), height: number("h", "height"))
        }
    }

    /// Adds the progress of `_stato.json` (keyed by question number) to the deck.
    /// Attempts already there are not added twice.
    static func mergeState(_ data: Data, into deck: inout ReviewDeck) {
        guard let state = try? JSONDecoder().decode([String: CardProgress].self, from: data) else { return }
        mergeState(state, into: &deck)
    }

    static func mergeState(_ state: [String: CardProgress], into deck: inout ReviewDeck) {
        let ids = Dictionary(deck.cards.map { (String($0.number), $0.id) }, uniquingKeysWith: { a, _ in a })
        for (number, incoming) in state {
            guard let id = ids[number] else { continue }
            guard var current = deck.progress[id], !current.history.isEmpty else {
                deck.progress[id] = incoming
                continue
            }
            let known = Set(current.history.map { $0.date + $0.outcome.rawValue })
            let added = incoming.history.filter { !known.contains($0.date + $0.outcome.rawValue) }
            guard !added.isEmpty else { continue }
            current.history = (current.history + added).sorted { $0.date < $1.date }
            // The most recent of the two decides the schedule.
            if (incoming.last ?? "") >= (current.last ?? "") {
                current.ok = incoming.ok
                current.last = incoming.last
                current.step = incoming.step
                current.next = incoming.next
            }
            deck.progress[id] = current
        }
    }

    // MARK: - JSON

    static func loadJSON(_ data: Data, name: String) throws -> ReviewDeck {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { throw ImportError.unreadable }
        if let object = json as? [String: Any], object["format"] as? String == "postilla-review" || object["cards"] is [Any] {
            var deck = try JSONDecoder().decode(ReviewDeck.self, from: data)
            if deck.title.isEmpty { deck.title = name }
            return deck
        }
        let items: [[String: Any]]
        var object: [String: Any] = [:]
        if let list = json as? [[String: Any]] {
            items = list
        } else if let o = json as? [String: Any], let list = (o["facciate"] ?? o["domande"] ?? o["questions"]) as? [[String: Any]] {
            items = list
            object = o
        } else {
            throw ImportError.unreadable
        }
        var cards: [ReviewCard] = []
        for (i, item) in items.enumerated() {
            if let card = genericCard(item, fallbackNumber: i + 1) { cards.append(card) }
        }
        var deck = ReviewDeck(title: (object["nome"] as? String) ?? (object["title"] as? String) ?? name, cards: cards)
        if object["gruppi"] != nil || object["nuove_al_giorno"] != nil {
            var selection = object
            // ripassoweb always adds "tutte" (all of them) at the end.
            if var groups = selection["gruppi"] as? [[String: Any]] {
                groups.removeAll { ($0["nome"] as? String) == "tutte" }
                selection["gruppi"] = groups
            }
            applySelection(selection, to: &deck)
        }
        if let state = object["stato"], let stateData = try? JSONSerialization.data(withJSONObject: state) {
            mergeState(stateData, into: &deck)
        }
        return deck
    }

    private static func string(_ item: [String: Any], _ keys: String...) -> String? {
        for key in keys {
            if let s = item[key] as? String { return s }
        }
        return nil
    }

    private static func genericCard(_ item: [String: Any], fallbackNumber: Int) -> ReviewCard? {
        let question = string(item, "domanda", "question", "front", "q") ?? ""
        let title = string(item, "titolo", "title", "name") ?? ""
        guard !question.isEmpty || !title.isEmpty else { return nil }
        let number = (item["n"] ?? item["number"] ?? item["numero"]).flatMap(int) ?? fallbackNumber
        let answer = string(item, "risposta", "corpo", "answer", "back", "a") ?? ""
        var points: [ReviewPoint] = []
        if let raw = (item["punti"] ?? item["points"]) as? [Any] {
            points = raw.compactMap { p in
                if let s = p as? String { return ReviewPoint(title: s) }
                if let o = p as? [String: Any], let t = string(o, "titolo", "title") {
                    return ReviewPoint(title: t, detail: string(o, "testo", "detail", "text") ?? "")
                }
                return nil
            }
        } else if !answer.isEmpty {
            points = headingPoints(answer)
        }
        let format = string(item, "answerFormat", "formato").flatMap(ReviewCard.AnswerFormat.init) ?? .plain
        return ReviewCard(
            id: String(number), number: number, title: title.isEmpty ? question : title,
            level: string(item, "livello", "level"),
            section: string(item, "par", "section").map { $0.hasPrefix("§") ? $0 : "§" + $0 },
            question: question, points: points, answer: answer, answerFormat: format,
            notes: string(item, "note", "notes") ?? "",
            crops: parseCrops(item["ritagli"] ?? item["crops"])
        )
    }
}

/// Writes a deck back in the format of the `ripasso` tools.
enum ReviewExport {
    /// `_stato.json`: the progress keyed by question number.
    static func stateJSON(_ deck: ReviewDeck) throws -> Data {
        var state: [String: CardProgress] = [:]
        for card in deck.cards {
            if let p = deck.progress[card.id] { state[String(card.number)] = p }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(state)
    }

    /// A question in the text format read by `ReviewImport.parseCard`.
    static func text(of card: ReviewCard) -> String {
        var out = card.title + "\n" + String(repeating: "=", count: max(card.title.count, 3)) + "\n"
        let meta = [card.section, card.level.map { "livello " + $0 }].compactMap { $0 }
        if !meta.isEmpty { out += "(" + meta.joined(separator: " · ") + ")\n" }
        out += "\n--- DOMANDA ---\n" + card.question + "\n"
        if !card.points.isEmpty {
            out += "\n--- PUNTI ---\n"
            for (i, p) in card.points.enumerated() { out += "\(i + 1). \(p.title)\n" }
        }
        out += "\n--- RISPOSTA ---\n" + card.answer + "\n"
        if !card.notes.isEmpty { out += "\n--- NOTE ---\n" + card.notes + "\n" }
        return out
    }

    /// File name of a question: "07-title-in-short.txt".
    static func fileName(of card: ReviewCard) -> String {
        let folded = card.title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        let slug = folded.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .replacingOccurrences(of: #"-+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return String(format: "%02d-", card.number) + String(slug.prefix(32)) + ".txt"
    }

    /// The whole deck as a folder: text files, `_selezione.json`, `_stato.json`
    /// and `_ritagli.json`.
    static func folder(_ deck: ReviewDeck) throws -> FileWrapper {
        var files: [String: FileWrapper] = [:]
        for card in deck.cards {
            files[fileName(of: card)] = FileWrapper(regularFileWithContents: Data(text(of: card).utf8))
        }
        let numbers = Dictionary(deck.cards.map { ($0.id, $0.number) }, uniquingKeysWith: { a, _ in a })
        var selection: [String: Any] = [
            "gruppi": deck.groups.map { ["nome": $0.name, "numeri": $0.cards.compactMap { numbers[$0] }] as [String: Any] }
        ]
        if let n = deck.newPerDay { selection["nuove_al_giorno"] = n }
        if !deck.groups.isEmpty || deck.newPerDay != nil {
            files["_selezione.json"] = FileWrapper(regularFileWithContents:
                try JSONSerialization.data(withJSONObject: selection, options: [.prettyPrinted, .sortedKeys]))
        }
        files["_stato.json"] = FileWrapper(regularFileWithContents: try stateJSON(deck))
        let crops = deck.cards.filter { !$0.crops.isEmpty }
        if !crops.isEmpty {
            let ritagli = Dictionary(crops.map { card in
                (String(card.number), card.crops.map { ["pagina": $0.page, "x": $0.x, "y": $0.y, "w": $0.width, "h": $0.height] as [String: Any] })
            }, uniquingKeysWith: { a, _ in a })
            files["_ritagli.json"] = FileWrapper(regularFileWithContents:
                try JSONSerialization.data(withJSONObject: ["ritagli": ritagli], options: [.prettyPrinted, .sortedKeys]))
        }
        return FileWrapper(directoryWithFileWrappers: files)
    }
}
