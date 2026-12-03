// ============================================================
// File Purpose: Apply explicit recorded cast transformations without rewriting authored identity or billing for portraits.
// Primary Components: StoryCanonicalChanges
// Inputs/Outputs: Validated named identity deltas and derived mechanics state; no I/O or generation.
// ============================================================
import Foundation

enum StoryCanonicalChanges {
    static let fields: Set<String> = [
        "gender", "age", "look", "height", "hair", "breasts", "bodyType", "portraitBg", "portraitAngle",
    ]
    static func validate(_ value: JSONValue) throws {
        guard case .array(let rows) = value else { throw invalid }
        for raw in rows {
            guard let row = StoryMechanics.object(raw), let name = StoryMechanics.string(row["name"]),
                !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 120,
                !["__proto__", "prototype", "constructor"].contains(name.lowercased()),
                Set(row.keys).isSubset(of: fields.union(["name", "reason"]))
            else { throw invalid }
            var writes = false
            for field in fields {
                guard let value = row[field], value != .null else { continue }
                if case .string(let text) = value {
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { writes = true }
                } else if field == "age", StoryMechanics.number(value) != nil {
                    writes = true
                } else {
                    throw invalid
                }
            }
            if let reason = row["reason"], StoryMechanics.string(reason) == nil { throw invalid }
            guard writes else { throw invalid }
        }
    }
    static func apply(_ value: JSONValue?, to state: inout StoryMechanicsState) {
        for change in StoryMechanics.array(value).compactMap(StoryMechanics.object) {
            guard let rawName = StoryMechanics.string(change["name"]) else { continue }
            let name = StoryMechanics.resolveAlias(rawName, state: state)
            guard var person = state.characters[name] else { continue }
            var changed = false
            for field in fields {
                guard let raw = change[field], raw != .null else { continue }
                let next: JSONValue
                if field == "age" {
                    next = raw
                } else if let text = StoryMechanics.string(raw) {
                    next = .string(text.trimmingCharacters(in: .whitespacesAndNewlines))
                } else {
                    continue
                }
                if StoryMechanics.string(next)?.isEmpty == true { continue }
                if text(person[field]) != text(next) {
                    person[field] = next
                    changed = true
                }
                state.clearedIdentityFields[name]?.remove(field)
            }
            if changed {
                for field in ["ref", "refHash", "liveRef", "sceneRefSig"] { person[field] = .string("") }
                if let upload = StoryMechanics.string(person["uploadRef"]), !upload.isEmpty {
                    person["uploadRef"] = .string("")
                }
                person["sceneRefAt"] = .number(0)
                state.invalidatedPortraits.insert(name)
            }
            state.characters[name] = person
        }
    }
    private static func text(_ value: JSONValue?) -> String {
        if let text = StoryMechanics.string(value) { return text }
        if let number = StoryMechanics.number(value) { return StoryPresentationValue.numberText(number) }
        return ""
    }
    private static var invalid: StoryMechanicsError {
        .invalid("A canonicalChanges transformation needs a named character and supported identity values.")
    }
}
