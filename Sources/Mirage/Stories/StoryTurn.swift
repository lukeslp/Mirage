import Foundation

/// Reads what the narrator and the scribe wrote back. Both parsers are forgiving: small models drift from the
/// requested shape, and a turn should never fail on a stray fence, a missing header or an extra brace.
enum StoryTurn {
    struct Narration: Equatable {
        var text: String
        var choices: [String]
        var ended: Bool
    }

    struct Record: Equatable {
        var summary = ""
        var location = ""
        var time = ""
        var present: [String] = []
        var newPeople: [(name: String, look: String)] = []
        /// What the protagonist wears now, when the scene changed or first described it.
        var youWearing = ""
        /// Whole outfits, as worn now, for other people whose clothing the scene changed or first described.
        var outfits: [(name: String, wearing: String)] = []
        var inventory: [(item: String, add: Bool)] = []
        var bonds: [(character: String, delta: Double)] = []
        var facts: [String] = []
        var image = ""
        var choices: [String] = []

        static func == (a: Record, b: Record) -> Bool {
            a.summary == b.summary && a.location == b.location && a.time == b.time && a.present == b.present
                && a.newPeople.map { $0.name + $0.look } == b.newPeople.map { $0.name + $0.look }
                && a.inventory.map { "\($0.item)\($0.add)" } == b.inventory.map { "\($0.item)\($0.add)" }
                && a.bonds.map { "\($0.character)\($0.delta)" } == b.bonds.map { "\($0.character)\($0.delta)" }
                && a.facts == b.facts && a.image == b.image && a.choices == b.choices && a.youWearing == b.youWearing
                && a.outfits.map { $0.name + "\u{1}" + $0.wearing } == b.outfits.map { $0.name + "\u{1}" + $0.wearing }
        }
    }

    // MARK: Narrator output

    /// Splits a reply into prose and the trailing choice list. Works on partial text too, so the view can show
    /// the prose while the model is still writing the choices.
    static func parseNarration(_ raw: String) -> Narration {
        var text = stripThinking(raw).replacingOccurrences(of: "\r\n", with: "\n")
        if text.hasPrefix("```") { text = text.replacingOccurrences(of: "```[a-z]*\n?", with: "", options: .regularExpression) }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }
        while let last = lines.last, last.isEmpty { lines.removeLast() }

        var ended = false
        if let last = lines.last, isEndMarker(last) { ended = true; lines.removeLast() }

        // Walk back over the trailing numbered or bulleted lines.
        var choices: [String] = []
        var cut = lines.count
        while cut > 0 {
            let line = lines[cut - 1]
            if line.isEmpty { cut -= 1; continue }
            if let choice = choiceText(line) { choices.insert(choice, at: 0); cut -= 1 } else { break }
        }
        if choices.isEmpty { cut = lines.count }
        // Drop the header line ("CHOICES:", "What do you do?") and blank lines above the list.
        while cut > 0, lines[cut - 1].isEmpty || isChoiceHeader(lines[cut - 1]) { cut -= 1 }
        var prose = lines[..<cut].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        // A header the model wrote mid-text with choices still to come is not prose either.
        if let range = prose.range(of: #"\n\s*(CHOICES|Choices|choices)\s*:?\s*$"#, options: .regularExpression) { prose.removeSubrange(range) }
        if let last = prose.split(separator: "\n").last, isEndMarker(String(last)) {
            ended = true
            prose = prose.replacingOccurrences(of: String(last), with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Keep choices short and distinct.
        var seen: Set<String> = []
        choices = choices.map(clipChoice).filter { seen.insert($0.lowercased()).inserted }
        return Narration(text: prose, choices: Array(choices.prefix(4)), ended: ended)
    }

    static func choiceText(_ line: String) -> String? {
        guard let match = line.range(of: #"^\s*(?:\(?\d{1,2}[.):\]]|[-*•▪]|[a-dA-D][.)])\s+"#, options: .regularExpression) else { return nil }
        var body = String(line[match.upperBound...]).trimmingCharacters(in: .whitespaces)
        body = body.replacingOccurrences(of: #"^\*\*(.+?)\*\*:?\s*"#, with: "$1 ", options: .regularExpression)
        body = body.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
        if body.hasPrefix("("), body.hasSuffix(")"), !body.dropFirst().contains("(") { body = String(body.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces) }
        // Unwrap quotes only when one pair wraps the whole choice; "Go," you say, "now." keeps its dialogue.
        let quoteMarks: Set<Character> = ["\"", "“", "”"]
        if let first = body.first, let last = body.last, quoteMarks.contains(first), quoteMarks.contains(last), body.filter(quoteMarks.contains).count == 2 {
            body = String(body.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return body.count >= 3 ? body : nil
    }

    /// Choices stay short enough for a button, cut at a word rather than mid-word.
    static func clipChoice(_ text: String) -> String {
        guard text.count > 200 else { return text }
        let head = String(text.prefix(200))
        let cut = head.lastIndex(of: " ").map { String(head[..<$0]) } ?? head
        return cut.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:")) + "…"
    }

    static func isChoiceHeader(_ line: String) -> Bool {
        let lower = line.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " *#:_-"))
        return ["choices", "your choices", "what do you do", "what do you do?", "options", "you can", "do you"].contains(lower)
            || lower.hasPrefix("choices")
    }

    static func isEndMarker(_ line: String) -> Bool {
        let lower = line.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " *#_-~.!"))
        return lower == "the end" || lower == "fin" || lower == "end"
    }

    /// Qwen-style models may leak a reasoning block into the text when the template is not applied; drop it.
    static func stripThinking(_ text: String) -> String {
        var out = text
        if let close = out.range(of: "</think>") { out = String(out[close.upperBound...]) }
        else if out.hasPrefix("<think>") { out = "" }
        return out
    }

    // MARK: Scribe output

    static func parseRecord(_ raw: String) -> Record? {
        let json = extractObject(stripThinking(raw))
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? [String: Any] else { return nil }
        var record = Record()
        record.summary = str(object["summary"]) ?? ""
        record.location = str(object["location"]) ?? ""
        record.time = str(object["time"]) ?? ""
        record.present = strings(object["present"])
        record.facts = strings(object["facts"]).filter { $0.count >= 8 }
        record.image = str(object["image"]) ?? ""
        record.choices = strings(object["choices"]).map(clipChoice)
        for row in (object["newPeople"] as? [Any]) ?? [] {
            guard let row = row as? [String: Any], let name = str(row["name"]), !name.isEmpty else { continue }
            record.newPeople.append((name, str(row["look"]) ?? ""))
            if let wearing = outfit(row["wearing"]) { record.outfits.append((name, wearing)) }
        }
        record.youWearing = outfit(object["youWearing"]) ?? ""
        for row in (object["wearing"] as? [Any]) ?? (object["outfits"] as? [Any]) ?? [] {
            guard let row = row as? [String: Any], let name = str(row["name"]) ?? str(row["character"]), !name.isEmpty,
                  let wearing = outfit(row["wearing"]) ?? outfit(row["outfit"]) else { continue }
            if ["you", "protagonist", "player"].contains(name.lowercased()) { record.youWearing = wearing; continue }
            record.outfits.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            record.outfits.append((name, wearing))
        }
        for row in (object["inventory"] as? [Any]) ?? [] {
            if let row = row as? [String: Any], let item = str(row["item"]), !item.isEmpty {
                let op = (str(row["op"]) ?? "add").lowercased()
                record.inventory.append((item, !(op.hasPrefix("rem") || op.hasPrefix("drop") || op.hasPrefix("lose") || op.hasPrefix("los"))))
            } else if let item = row as? String, !item.isEmpty {
                record.inventory.append((item, true))
            }
        }
        for row in (object["bonds"] as? [Any]) ?? [] {
            guard let row = row as? [String: Any], let name = str(row["character"]) ?? str(row["name"]), !name.isEmpty else { continue }
            let delta = (row["delta"] as? NSNumber)?.doubleValue ?? Double(str(row["delta"]) ?? "") ?? 0
            guard delta != 0, delta.isFinite else { continue }
            record.bonds.append((name, max(-4, min(4, delta.rounded()))))
        }
        return record
    }

    /// An outfit is one line of text. Anything else (an object, a list, "unchanged", "same") records nothing.
    static func outfit(_ value: Any?) -> String? {
        guard let text = str(value) else { return nil }
        let lower = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        guard !["unchanged", "same", "same as before", "no change", "n/a", "none given", "unknown", "empty"].contains(lower) else { return nil }
        return String(text.prefix(160))
    }

    /// Turns the narrator's prose and the scribe's record into a scene the engine will accept.
    /// Only names the story already knows (plus the people the scribe introduced) can carry bond changes.
    static func makeScene(narration: Narration, record: Record?, document: StoryDocument, state: StoryMechanicsState?) -> StoryScene {
        var scene = StoryScene(narration: narration.text, imagePrompt: record?.image ?? "", choices: narration.choices.map { StoryChoice(text: $0) }, isEnding: narration.ended)
        scene.extensions["mechanicsVersion"] = .number(2)
        guard let record else { return scene }
        if !record.location.isEmpty { scene.extensions["locationName"] = .string(String(record.location.prefix(80))) }
        if !record.time.isEmpty { scene.extensions["timeOfDay"] = .string(String(record.time.prefix(40))) }
        if !record.summary.isEmpty { scene.summary = String(record.summary.prefix(600)) }

        let known = StoryMemory.knownNames(document: document, state: state)
        let protagonist = document.facts.protagonist.lowercased()
        func canonical(_ name: String) -> String? {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.lowercased() != "you", trimmed.lowercased() != protagonist else { return nil }
            return known.first { $0.caseInsensitiveCompare(trimmed) == .orderedSame } ?? trimmed
        }
        var outfits: [String: String] = [:]
        for row in record.outfits { if let name = canonical(row.name) { outfits[name.lowercased()] = row.wearing } }
        var characters: [JSONValue] = []
        var listed: Set<String> = []
        func row(_ name: String) -> [String: JSONValue] {
            var row: [String: JSONValue] = ["name": .string(String(name.prefix(60))), "present": .bool(true)]
            if let wearing = outfits[name.lowercased()] { row["wearing"] = .string(wearing) }
            return row
        }
        for person in record.newPeople {
            guard let name = canonical(person.name), listed.insert(name.lowercased()).inserted else { continue }
            var entry = row(name)
            if !person.look.isEmpty { entry["look"] = .string(String(person.look.prefix(200))) }
            characters.append(.object(entry))
        }
        for name in record.present {
            guard let name = canonical(name), listed.insert(name.lowercased()).inserted else { continue }
            characters.append(.object(row(name)))
        }
        // A changed outfit names someone the scribe left out of `present`. Count them present only when the scene
        // itself names them; otherwise the change cannot be placed and is dropped.
        let prose = narration.text.lowercased()
        for name in record.outfits.compactMap({ canonical($0.name) }) where !listed.contains(name.lowercased()) && StoryMemory.triggered(name, in: prose) {
            listed.insert(name.lowercased())
            characters.append(.object(row(name)))
        }
        if !characters.isEmpty { scene.extensions["characters"] = .array(characters) }
        if !record.youWearing.isEmpty { scene.extensions["you"] = .object(["wearing": .string(record.youWearing)]) }

        let introduced = Set(record.newPeople.map { $0.name.lowercased() })
        let bonds: [JSONValue] = record.bonds.compactMap { bond in
            guard let name = canonical(bond.character) else { return nil }
            guard known.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) || introduced.contains(name.lowercased()) || listed.contains(name.lowercased()) else { return nil }
            return .object(["character": .string(name), "op": .string("add"), "value": .number(bond.delta * 2)])
        }
        if !bonds.isEmpty { scene.extensions["relationshipChanges"] = .array(bonds) }

        let inventory: [JSONValue] = record.inventory.prefix(6).map {
            .object(["item": .string(String($0.item.prefix(60))), "op": .string($0.add ? "add" : "remove")])
        }
        if !inventory.isEmpty { scene.extensions["inventoryChanges"] = .array(inventory) }

        let facts: [JSONValue] = record.facts.prefix(4).map { fact in
            let subjects = known.filter { fact.lowercased().contains($0.lowercased()) }.prefix(4).map(JSONValue.string)
            let kind = fact.lowercased().contains("promise") || fact.lowercased().contains("swear") || fact.lowercased().contains("vow") ? "promise" : "fact"
            return .object(["kind": .string(kind), "text": .string(String(fact.prefix(300))), "status": .string("active"), "subjects": .array(Array(subjects))])
        }
        if !facts.isEmpty { scene.extensions["canonChanges"] = .array(facts) }
        return scene
    }

    // MARK: JSON helpers

    static func extractObject(_ response: String) -> String {
        var text = response.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            text = text.replacingOccurrences(of: #"^```[a-zA-Z]*\s*"#, with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: #"\s*```\s*$"#, with: "", options: .regularExpression)
        }
        guard let start = text.firstIndex(of: "{") else { return text }
        var open: [Character] = [], quoted = false, escaped = false
        var index = start
        while index < text.endIndex {
            let c = text[index]
            if quoted {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { quoted = false }
            } else if c == "\"" { quoted = true }
            else if c == "{" || c == "[" { open.append(c) }
            else if c == "}" || c == "]" { _ = open.popLast(); if open.isEmpty { return String(text[start...index]) } }
            index = text.index(after: index)
        }
        // Truncated: close what is open so the summary at least survives. A dangling key or comma is dropped first.
        var repaired = String(text[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if quoted { repaired += "\"" }
        repaired = repaired.replacingOccurrences(of: #"[,:]\s*$"#, with: "", options: .regularExpression)
        repaired = repaired.replacingOccurrences(of: #",\s*"[^"]*"\s*$"#, with: "", options: .regularExpression)
        for bracket in open.reversed() { repaired += bracket == "{" ? "}" : "]" }
        return repaired
    }

    private static func str(_ value: Any?) -> String? {
        if let s = value as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    private static func strings(_ value: Any?) -> [String] {
        if let list = value as? [Any] { return list.compactMap { str($0) ?? ($0 as? [String: Any]).flatMap { str($0["name"]) ?? str($0["text"]) } } }
        if let one = str(value) { return [one] }
        return []
    }
}
