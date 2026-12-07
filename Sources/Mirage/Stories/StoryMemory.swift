import Foundation

/// What the narrator is told each turn, assembled in layers so that small local models keep the story straight.
///
/// The layers follow what long-running interactive fiction tools converged on: a short always-present MEMORY block at
/// the top (AI Dungeon's Memory, NovelAI's Memory), keyword-triggered LOREBOOK entries that only appear when the people
/// or places they describe are in play (World Info), a layered CHRONICLE of chapter summaries plus recent scene
/// summaries (Talemate's layered history), the last scene verbatim, and a short NOW block right before the task
/// (Author's Note placement), since the end of the prompt weighs most with small models.
///
/// The narrator writes prose only. A second, much smaller "scribe" call reads the finished scene and records what
/// changed as plain JSON; the engine then applies only the explicit, validated changes. Separating the two keeps the
/// writing fluent and the record-keeping checkable.
enum StoryMemory {
    static let chronicleField = "mirage.chronicle.v1"
    static let chapterSize = 8
    static let narratorReplyTokens = 1100
    static let scribeReplyTokens = 700

    struct Budget {
        var contextTokens: Int
        var replyTokens: Int
        var promptTokens: Int { max(1500, contextTokens - replyTokens - 64) }
    }

    // MARK: Narrator

    static func narratorSystem(document: StoryDocument) -> String {
        let sandbox = StoryAutomation.mode(document) == "sandbox"
        let ending = sandbox
            ? "The story never ends: always offer choices. Follow wherever the player steers, even away from the premise."
            : "If the story reaches a true ending, write the final scene and put THE END alone on the last line instead of choices."
        return """
        You are the narrator of an interactive story. Write in second person, present tense: the protagonist is YOU. Honor the tone exactly.

        Each turn, write the next scene in 3 to 5 short paragraphs (about 250 to 400 words). Open by showing the immediate result of the player's action. Keep every fact in MEMORY and NOW true. Never contradict the CHRONICLE. Write fresh prose; never repeat the last scene.

        End with exactly this block:
        CHOICES:
        1. (a concrete action, in the player's own voice)
        2. ...
        3. ...
        Offer 3 choices, sometimes 2 or 4. No other text after the choices.

        \(ending)

        Keep what YOU and everyone else are wearing as NOW and the LOREBOOK say, unless this scene changes it; when clothing changes, show it plainly.

        Do not narrate the player's choice for them beyond its immediate result. Do not list numbers, stats or rules. Do not summarize.
        \(contentPolicy(document))
        """
    }

    static func narratorUser(document: StoryDocument, state: StoryMechanicsState?, action: String?, budget: Budget) -> String {
        var fixed: [String] = []   // always sent
        fixed.append(memoryBlock(document: document, state: state))
        let now = nowBlock(document: document, state: state)
        let task: String
        if document.scenes.isEmpty {
            task = """
            TASK: Write the opening scene. First give the reader footing: where YOU are, the ordinary situation, what brought you here. Then let the premise arrive as the first disturbance or invitation. End with CHOICES.
            """
        } else {
            let chosen = action?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            task = "PLAYER ACTION: \(chosen.isEmpty ? "(continue)" : chosen)\n\nTASK: Write the next scene. Begin with the direct consequence of the player action, then move the story forward. End with CHOICES."
        }

        // Optional layers, highest value first. Each is dropped whole when it does not fit.
        var optional: [(priority: Int, text: String)] = []
        if let last = document.scenes.last {
            optional.append((1, "LAST SCENE (for continuity only; do not repeat it):\n\(clip(last.narration, 2200))"))
        }
        let recent = recentSummaries(document: document)
        if !recent.isEmpty { optional.append((2, "CHRONICLE, recent scenes:\n\(recent)")) }
        let lore = lorebook(document: document, state: state, action: action)
        if !lore.isEmpty { optional.append((3, "LOREBOOK (true facts about what is in play):\n\(lore)")) }
        let chapters = chapterSummaries(document: document)
        if !chapters.isEmpty { optional.append((4, "CHRONICLE, earlier chapters:\n\(chapters)")) }

        let base = (fixed + [now, task]).joined(separator: "\n\n")
        var used = tokens(base)
        var kept: [(priority: Int, text: String)] = []
        for layer in optional.sorted(by: { $0.priority < $1.priority }) {
            let cost = tokens(layer.text) + 2
            if used + cost <= budget.promptTokens { kept.append(layer); used += cost }
        }
        // Prompt order: memory, chapters, lorebook, recent, last scene, now, task. Rebuild in reading order.
        let order = [4, 3, 2, 1]
        let middle = order.compactMap { p in kept.first { $0.priority == p }?.text }
        return (fixed + middle + [now, task]).joined(separator: "\n\n")
    }

    // MARK: Scribe

    static let scribeSystem = """
    You are the scribe of an interactive story. You read one scene and record what changed, as one JSON object and nothing else. Record only what the scene states or clearly shows. Never invent. Use the exact names already used in the story. Leave a field empty when nothing applies.
    {"summary":"1 to 2 sentences: what happened and what changed","location":"short place name","time":"time of day or empty","present":["people other than the protagonist who are physically present"],"newPeople":[{"name":"","look":"one line","wearing":"what they wear"}],"youWearing":"","wearing":[{"name":"","wearing":""}],"inventory":[{"item":"","op":"add"}],"bonds":[{"character":"","delta":0}],"facts":["lasting fact, promise or rule established in this scene"],"image":"one sentence describing the scene as a picture seen through the protagonist's eyes","choices":["three concrete actions the player could take next"]}
    delta is an integer from -4 to 4 for how the person's feeling toward the protagonist moved. op is add or remove. Omit the protagonist from present and newPeople.
    Clothing: youWearing is the protagonist's whole outfit as it is at the end of the scene, and each wearing row is another person's. Fill them only when the scene changes or first describes someone's clothing (dressing, undressing, a garment taken off, torn, soaked, borrowed or swapped, a disguise); otherwise leave youWearing empty and wearing as []. Write the complete outfit as it is now, starting from WEARING NOW, not just the change: "grey coat, wet through; no hat", not "took off hat".
    """

    static func scribeUser(narration: String, document: StoryDocument, state: StoryMechanicsState?, action: String?) -> String {
        var rows: [String] = []
        rows.append("KNOWN PEOPLE: \(knownNames(document: document, state: state).joined(separator: ", ").nilIfEmpty ?? "none yet")")
        if let state, !state.inventory.isEmpty { rows.append("CARRYING: \(state.inventory.map(\.item).joined(separator: ", "))") }
        if let state, !state.locationName.isEmpty { rows.append("LAST LOCATION: \(state.locationName)") }
        if let state {
            let worn = wardrobe(state: state, everyone: true)
            if !worn.isEmpty { rows.append("WEARING NOW:\n" + worn.joined(separator: "\n")) }
        }
        if let action, !action.isEmpty { rows.append("PLAYER ACTION: \(action)") }
        rows.append("SCENE:\n\(clip(narration, 4000))")
        rows.append("Return the JSON object now.")
        return rows.joined(separator: "\n\n")
    }

    static func chapterSystem() -> String {
        "You compress story summaries into one paragraph of at most 120 words that keeps every name, place, promise and change of status. Plain prose, no list, no preamble."
    }

    // MARK: Blocks

    static func memoryBlock(document: StoryDocument, state: StoryMechanicsState?) -> String {
        let facts = document.facts
        var rows = ["MEMORY (always true):", "Title: \(document.title)"]
        let premise = document.opening.trimmingCharacters(in: .whitespacesAndNewlines)
        if !premise.isEmpty { rows.append("Premise: \(clip(premise, 600))") }
        let tone = (facts.tone.nilIfEmpty ?? document.tone)
        if !tone.isEmpty { rows.append("Tone: \(tone)") }
        if let look = facts.protagonistLook.nilIfEmpty { rows.append("You: \(look)") }
        if let companion = facts.companion.nilIfEmpty { rows.append("Companion: \(companion)") }
        let explicitness = facts.explicitness.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicitness.isEmpty { rows.append("Content: \(explicitness)") }
        // Standing rules and promises are the part of the bible that must never drift, so they are always present.
        if let state {
            let standing = state.bible.filter { $0.status == "active" && ($0.kind == "rule" || $0.kind == "promise") }
            for entry in standing.suffix(8) { rows.append("Rule: \(clip(entry.text, 200))") }
        }
        return rows.joined(separator: "\n")
    }

    /// Entries about people and places that appear in the last two scenes or the player's action.
    static func lorebook(document: StoryDocument, state: StoryMechanicsState?, action: String?) -> String {
        guard let state else { return "" }
        let window = (document.scenes.suffix(2).map(\.narration) + [action ?? "", state.locationName]).joined(separator: "\n").lowercased()
        var rows: [String] = []
        // People: who they are, how they feel about you, where they were last seen.
        for name in state.relationshipOrder where triggered(name, in: window) {
            var parts: [String] = []
            if let look = StoryMechanics.string(state.characters[name.lowercased()]?["look"]) ?? StoryMechanics.string(state.characters[name]?["look"]), !look.isEmpty { parts.append(clip(look, 160)) }
            if let wearing = outfit(of: name, in: state) { parts.append("last seen wearing \(clip(wearing, 160))") }
            if let bond = state.relationships[name] { parts.append(bondWords(bond)) }
            rows.append("\(name): \(parts.joined(separator: "; ").nilIfEmpty ?? "known")")
        }
        for (key, raw) in state.characters where !state.relationshipOrder.contains(where: { $0.lowercased() == key.lowercased() }) {
            let name = StoryMechanics.string(raw["name"]) ?? key
            guard triggered(name, in: window) else { continue }
            var parts: [String] = []
            if let look = StoryMechanics.string(raw["look"])?.nilIfEmpty { parts.append(clip(look, 160)) }
            if let wearing = StoryMechanics.string(raw["wearing"])?.nilIfEmpty { parts.append("last seen wearing \(clip(wearing, 160))") }
            guard !parts.isEmpty else { continue }
            rows.append("\(name): \(parts.joined(separator: "; "))")
        }
        // Facts, events and transformations whose subjects are in play; rules and promises live in MEMORY.
        for entry in state.bible where entry.status == "active" && entry.kind != "rule" && entry.kind != "promise" {
            let subjectsHit = entry.subjects.contains { triggered($0, in: window) }
            let textHit = entry.subjects.isEmpty && entry.text.lowercased().split(separator: " ").contains { $0.count > 5 && window.contains($0) }
            if subjectsHit || textHit { rows.append("Fact: \(clip(entry.text, 220))") }
        }
        // Native canon facts are keyed; include the ones whose key or value names something in play.
        for (key, value) in state.nativeCanon.facts.sorted(by: { $0.key < $1.key }) where triggered(key, in: window) || triggered(value, in: window) {
            rows.append("Fact: \(clip(value, 220))")
        }
        for place in state.placeOrder where place.lowercased() != state.locationName.lowercased() && triggered(place, in: window) {
            if let desc = state.places[place], !desc.isEmpty { rows.append("Place, \(place): \(clip(desc, 160))") }
        }
        return rows.prefix(24).joined(separator: "\n")
    }

    static func nowBlock(document: StoryDocument, state: StoryMechanicsState?) -> String {
        guard let state, !document.scenes.isEmpty else { return "NOW: the story is about to begin." }
        var rows = ["NOW (current state; keep it true):"]
        var place = state.locationName
        if !state.timeOfDay.isEmpty { place += place.isEmpty ? state.timeOfDay : ", \(state.timeOfDay)" }
        if !place.isEmpty { rows.append("Where: \(place)") }
        if !state.setting.isEmpty { rows.append("Scene: \(clip(state.setting, 200))") }
        // `present` is the scribe's physical-presence field. `inFrame` is a camera field that a departure leaves set.
        let present = state.characters.values.filter { StoryMechanics.boolean($0["present"]) }
            .compactMap { StoryMechanics.string($0["name"]) }
        if !present.isEmpty { rows.append("With you: \(present.joined(separator: ", "))") }
        // Outfits sit in NOW, not in the droppable layers, so a folded or trimmed chronicle cannot lose them.
        rows += wardrobe(state: state, everyone: false)
        if !state.inventory.isEmpty { rows.append("Carrying: \(state.inventory.map(\.item).joined(separator: ", "))") }
        let feelings = state.relationshipOrder.compactMap { name -> String? in
            guard let bond = state.relationships[name], present.contains(where: { $0.lowercased() == name.lowercased() }) else { return nil }
            return "\(name) is \(bondWords(bond))"
        }
        if !feelings.isEmpty { rows.append("Feelings: \(feelings.joined(separator: "; "))") }
        let open = state.threads.compactMap { StoryMechanics.object($0) }.filter { StoryMechanics.string($0["status"]) != "resolved" }
            .compactMap { StoryMechanics.string($0["title"]) }
        if !open.isEmpty { rows.append("Unresolved: \(open.prefix(5).joined(separator: "; "))") }
        if let special = StoryMechanics.object(state.special), let label = StoryMechanics.string(special["label"]), !label.isEmpty {
            rows.append("Your signature ability: \(label)")
        }
        return rows.joined(separator: "\n")
    }

    /// "You wear: …" and "Mara wears: …" rows: the protagonist and everyone present, or everyone known.
    static func wardrobe(state: StoryMechanicsState, everyone: Bool) -> [String] {
        var rows: [String] = []
        if let mine = StoryMechanics.string(state.you["wearing"])?.nilIfEmpty { rows.append("You wear: \(clip(mine, 160))") }
        let people = state.characters.values
            .filter { everyone || StoryMechanics.boolean($0["present"]) }
            .compactMap { row -> (String, String)? in
                guard let name = StoryMechanics.string(row["name"])?.nilIfEmpty, let wearing = StoryMechanics.string(row["wearing"])?.nilIfEmpty else { return nil }
                return (name, wearing)
            }
            .sorted { $0.0 < $1.0 }
        for (name, wearing) in people.prefix(12) { rows.append("\(name) wears: \(clip(wearing, 160))") }
        return rows
    }

    static func outfit(of name: String, in state: StoryMechanicsState) -> String? {
        let row = state.characters[name] ?? state.characters.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        return row.flatMap { StoryMechanics.string($0["wearing"])?.nilIfEmpty }
    }

    static func recentSummaries(document: StoryDocument) -> String {
        let chaptered = chapteredCount(document)
        let scenes = Array(document.scenes.enumerated().dropFirst(chaptered))
        var rows: [String] = []
        for (index, scene) in scenes {
            guard let summary = scene.summary?.nilIfEmpty else { continue }
            let chose = index > 0 ? document.scenes[index - 1].chosen?.nilIfEmpty : nil
            rows.append("\(index + 1). \(summary)" + (chose.map { " (You chose: \($0))" } ?? ""))
        }
        return rows.joined(separator: "\n")
    }

    static func chapterSummaries(document: StoryDocument) -> String {
        chapters(document).enumerated().map { "Chapter \($0.offset + 1): \($0.element)" }.joined(separator: "\n")
    }

    static func chapters(_ document: StoryDocument) -> [String] {
        guard let object = StoryMechanics.object(document.extensions[chronicleField]) else { return [] }
        return StoryMechanics.array(object["chapters"]).compactMap(StoryMechanics.string)
    }

    static func chapteredCount(_ document: StoryDocument) -> Int {
        guard let object = StoryMechanics.object(document.extensions[chronicleField]) else { return 0 }
        return Int(StoryMechanics.number(object["through"]) ?? 0)
    }

    /// The scene summaries that are old enough to be folded into a chapter, or nil when there are not enough yet.
    static func chapterCandidate(_ document: StoryDocument) -> (through: Int, text: String)? {
        let done = chapteredCount(document)
        // Keep the newest chapterSize scenes verbatim; fold the chapterSize before them.
        guard document.scenes.count - done >= chapterSize * 2 else { return nil }
        let through = done + chapterSize
        let rows = document.scenes[done..<through].enumerated().compactMap { offset, scene -> String? in
            guard let summary = scene.summary?.nilIfEmpty else { return nil }
            let index = done + offset
            let chose = index > 0 ? document.scenes[index - 1].chosen?.nilIfEmpty : nil
            return summary + (chose.map { " (You chose: \($0))" } ?? "")
        }
        guard !rows.isEmpty else { return nil }
        return (through, rows.joined(separator: "\n"))
    }

    static func record(chapter: String, through: Int, in document: inout StoryDocument) {
        var list = chapters(document)
        list.append(chapter.trimmingCharacters(in: .whitespacesAndNewlines))
        document.extensions[chronicleField] = .object(["version": .number(1), "through": .number(Double(through)), "chapters": .array(list.map(JSONValue.string))])
    }

    // MARK: Helpers

    static func knownNames(document: StoryDocument, state: StoryMechanicsState?) -> [String] {
        var names = document.authorCast.map(\.name)
        if let state {
            names += state.relationshipOrder
            names += state.characters.values.compactMap { StoryMechanics.string($0["name"]) }
        }
        var seen: Set<String> = []
        return names.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    static func bondWords(_ bond: Double) -> String {
        switch bond {
        case ..<(-40): return "hostile toward you"
        case ..<(-10): return "cold toward you"
        case ..<20: return "wary of you"
        case ..<45: return "neutral toward you"
        case ..<70: return "warm toward you"
        default: return "devoted to you"
        }
    }

    static func triggered(_ name: String, in window: String) -> Bool {
        let needle = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard needle.count >= 3 else { return false }
        if window.contains(needle) { return true }
        // First name alone is enough: "Mara Voss" is triggered by "Mara".
        if let first = needle.split(separator: " ").first, first.count >= 3, window.contains(first) { return true }
        return false
    }

    /// Roughly three and a half characters per token for English prose, the same estimate the chat tab uses.
    static func tokens(_ text: String) -> Int { ChatContext.estimateTokens(text) }

    static func clip(_ text: String, _ limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func contentPolicy(_ document: StoryDocument) -> String {
        let explicit = !document.facts.explicitness.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return explicit
            ? "CONTENT: Adult and sexual content, graphic detail and strong language are welcome; any sexual content involves consenting adults."
            : "CONTENT: Match the tone. Violence and fear may be vivid when the tone calls for it; keep sexual content off the page."
    }
}

extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
