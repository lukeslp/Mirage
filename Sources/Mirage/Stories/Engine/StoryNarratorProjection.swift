// ============================================================
// File Purpose: Project recorded story state without losing continuity to large casts.
// Primary Components: StoryNarratorProjection
// Inputs/Outputs: Replayed mechanics and current intent; bounded, deterministic JSON.
// ============================================================
import Foundation

enum StoryNarratorProjection {
    private static let prefix = "CURRENT RECORDED MECHANICS (relationships are directional; missing values are unknown. A compacted projection omits or shortens context, never resets saved values. storyBible statuses and IDs are authoritative; resolved/superseded entries are history):\n"

    static func build(_ state: StoryMechanicsState, profileFields: Set<String>, maximumBytes: Int, relevance: String) -> String {
        guard maximumBytes > 0 else { return "" }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        func render(_ rows: [String: JSONValue]) -> String? {
            var projected = rows
            var counts = StoryMechanics.object(projected["projection"]) ?? [:]
            counts["charactersIncluded"] = .number(Double(StoryMechanics.object(rows["characters"])?.count ?? 0))
            counts["bibleIncluded"] = .number(Double(StoryMechanics.array(rows["storyBible"]).count))
            projected["projection"] = .object(counts)
            guard let bytes = try? encoder.encode(JSONValue.object(projected)), prefix.utf8.count + bytes.count <= maximumBytes,
                  let json = String(data: bytes, encoding: .utf8) else { return nil }
            return prefix + json
        }
        let query = relevance.lowercased()
        func mentioned(_ name: String) -> Bool { !name.isEmpty && query.contains(name.lowercased()) }
        let bible = state.bible.sorted { lhs, rhs in
            func rank(_ entry: StoryBibleEntry) -> Int {
                let kind = ["rule": 100, "promise": 90, "transformation": 75, "fact": 70, "event": 10][entry.kind] ?? 0
                return kind + (entry.status == "active" ? 80 : 0) + (entry.subjects.contains(where: mentioned) ? 120 : 0)
            }
            let l = rank(lhs), r = rank(rhs)
            if l != r { return l > r }
            if lhs.updatedScene != rhs.updatedScene { return lhs.updatedScene > rhs.updatedScene }
            return lhs.id < rhs.id
        }
        func bibleRow(_ entry: StoryBibleEntry) -> JSONValue {
            .object(["id": .string(entry.id), "kind": .string(entry.kind), "text": .string(entry.text), "status": .string(entry.status), "subjects": .array(entry.subjects.map(JSONValue.string)), "sourceScene": .number(Double(entry.sourceScene)), "updatedScene": .number(Double(entry.updatedScene)), "legacy": .bool(entry.legacy)])
        }
        let profiles = state.characters.mapValues { JSONValue.object($0.filter { profileFields.contains($0.key) }) }
        let axes = state.axes.mapValues { JSONValue.object(["label": .string($0.label), "minimum": .number($0.low), "maximum": .number(100), "meaning": .string($0.narratorHint)]) }
        var full: [String: JSONValue] = [
            "you": .object(state.you.filter { profileFields.contains($0.key) }), "characters": .object(profiles),
            "axes": .object(axes), "vars": .object(state.vars.filter { !StoryAutomation.reserved($0.key) }.mapValues(\.value)),
            "relationships": .object(state.relationships.mapValues(JSONValue.number)),
            "meters": .object(state.meters.mapValues { .object($0.mapValues(JSONValue.number)) }),
            "playerRelationships": .object(state.playerRelationships.mapValues { .object($0.mapValues(JSONValue.number)) }),
            "guardScopes": .object(state.guardScopes.mapValues { .object($0.mapValues(JSONValue.number)) }),
            "inventory": .array(state.inventory.map { .object(["item": .string($0.item), "desc": .string($0.desc)]) }),
            "locationName": .string(state.locationName), "timeOfDay": .string(state.timeOfDay),
            "special": state.special ?? .null, "storyBible": .array(bible.prefix(32).map(bibleRow)),
            "projection": .object(["compacted": .bool(false), "charactersTotal": .number(Double(profiles.count)), "bibleTotal": .number(Double(bible.count))]),
        ]
        if bible.count <= 32, let text = render(full) { return text }

        // Compact only this disposable read model. Admit small current-state records
        // before descriptive prose, and consider every record even when one is too big.
        full = ["projection": .object(["compacted": .bool(true), "charactersTotal": .number(Double(profiles.count)), "bibleTotal": .number(Double(bible.count))])]
        func put(_ key: String, _ value: JSONValue) {
            var candidate = full; candidate[key] = value
            if render(candidate) != nil { full = candidate }
        }
        func putMember(_ bag: String, _ key: String, _ value: JSONValue) {
            var members = StoryMechanics.object(full[bag]) ?? [:]; members[key] = value
            var candidate = full; candidate[bag] = .object(members)
            if render(candidate) != nil { full = candidate }
        }
        func shortened(_ value: JSONValue, limit: Int = 256) -> JSONValue {
            switch value {
            case .string(let text): return .string(text.count > limit ? String(text.prefix(limit)) + "… [shortened]" : text)
            case .object(let rows): return .object(rows.mapValues { shortened($0, limit: limit) })
            case .array(let rows): return .array(rows.map { shortened($0, limit: limit) })
            default: return value
            }
        }
        put("locationName", shortened(.string(state.locationName)))
        put("timeOfDay", shortened(.string(state.timeOfDay)))
        put("special", shortened(state.special ?? .null))
        put("you", shortened(.object(state.you.filter { profileFields.contains($0.key) })))

        // Reserve most of the projection for live mechanics/cast; this is a view of
        // up to 32 relevant bible entries, never a second authoritative ledger.
        var bibleRows: [JSONValue] = []
        for entry in bible.prefix(32) {
            let candidate = bibleRows + [bibleRow(entry)]
            if let bytes = try? encoder.encode(JSONValue.array(candidate)), bytes.count <= min(9_000, maximumBytes / 3) { bibleRows = candidate }
        }
        put("storyBible", .array(bibleRows))
        let variableNames = state.vars.keys.filter { !StoryAutomation.reserved($0) }.sorted { a, b in
            if mentioned(a) != mentioned(b) { return mentioned(a) }
            return a < b
        }
        for name in variableNames { putMember("vars", name, shortened(state.vars[name]!.value)) }
        var inventory: [JSONValue] = []
        for item in state.inventory.sorted(by: { a, b in
            if mentioned(a.item) != mentioned(b.item) { return mentioned(a.item) }
            return a.item < b.item
        }) {
            let row: JSONValue = .object(["item": .string(item.item), "desc": shortened(.string(item.desc))])
            let candidate = inventory + [row]
            let old = full["inventory"]; put("inventory", .array(candidate))
            if full["inventory"] != old { inventory = candidate }
        }
        let names = Set(state.characters.keys).union(state.relationships.keys).union(state.meters.keys).union(state.playerRelationships.keys).union(state.guardScopes.keys).sorted { a, b in
            if mentioned(a) != mentioned(b) { return mentioned(a) }
            let ap = state.characters[a]?["present"] == .bool(true), bp = state.characters[b]?["present"] == .bool(true)
            if ap != bp { return ap }
            return a < b
        }
        // Social values retain direction and known zero; unknowns are never filled.
        for name in names {
            if let profile = StoryMechanics.object(profiles[name]) {
                let compact = profile.filter { ["name", "present", "inFrame", "look", "role", "gender"].contains($0.key) }
                putMember("characters", name, shortened(.object(compact), limit: 96))
            }
            if let value = state.relationships[name] { putMember("relationships", name, .number(value)) }
            if let values = state.meters[name] { putMember("meters", name, .object(values.mapValues(JSONValue.number))) }
            if let values = state.playerRelationships[name] { putMember("playerRelationships", name, .object(values.mapValues(JSONValue.number))) }
            if let values = state.guardScopes[name] { putMember("guardScopes", name, .object(values.mapValues(JSONValue.number))) }
        }
        for key in axes.keys.sorted() { putMember("axes", key, shortened(axes[key]!)) }
        for name in names {
            guard let profile = StoryMechanics.object(profiles[name]) else { continue }
            // Add fields independently; one long biography cannot exclude a look.
            for field in profile.keys.sorted() where !["name", "present", "inFrame"].contains(field) {
                var current = StoryMechanics.object(StoryMechanics.object(full["characters"])?[name]) ?? [:]
                current[field] = shortened(profile[field]!)
                putMember("characters", name, .object(current))
            }
        }
        if let text = render(full) { return text }
        let notice = "Mechanics omitted: selected context budget has no room. Missing values remain unknown."
        return notice.utf8.count <= maximumBytes ? notice : ""
    }
}
