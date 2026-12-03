// ============================================================
// File Purpose: Fail closed on automation outside the pinned web grammar and classify import restrictions.
// Primary Components: StoryAutomationCompatibility, StoryTransferPolicy
// Inputs/Outputs: Canonical JSON metadata; compatibility messages and explicit reassessment copies.
// ============================================================
import Foundation

enum StoryAutomationCompatibility {
    private static func row(_ value: JSONValue?) -> [String: JSONValue] { StoryMechanics.object(value) ?? [:] }
    private static func text(_ value: JSONValue?) -> String { StoryMechanics.string(value) ?? "" }
    private static func list(_ value: JSONValue?) -> [JSONValue] { StoryMechanics.array(value) }
    static func period(_ text: String) -> String? {
        for (key, pattern) in [("night", #"\b(midnight|night|late[\s-]?night)\b"#), ("evening", #"\b(evening|dusk|sunset|twilight|after[\s-]?dark)\b"#), ("afternoon", #"\b(afternoon|midday|noon|lunch)\b"#), ("morning", #"\b(morning|dawn|sunrise|breakfast|brunch)\b"#)] {
            if text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil { return key }
        }
        return nil
    }
    static func reasons(_ document: StoryDocument) -> [String] {
        var reasons: [String] = []
        func issue(_ message: String) { if !reasons.contains(message) { reasons.append(message) } }
        func condition(_ value: JSONValue?, kinds: Set<String>) -> Bool {
            let r = row(value), kind = text(r["kind"])
            guard kinds.contains(kind), !text(r["name"]).isEmpty,
                  Set(r.keys).isSubset(of: ["kind", "name", "op", "value", "axis", "subValue", "count"]),
                  r["op"] == nil || [">", ">=", "<", "<=", "==", "is"].contains(text(r["op"])) else { return false }
            if kind == "meter" {
                let axis = text(r["axis"])
                let custom = list(row(document.facts.extensions["kit"])["meters"]).compactMap { StoryMechanics.string(row($0)["key"]) }
                guard ["attraction", "anger", "resolve", "arousal", "guard", "mood", "trust", "energy", "shields"].contains(axis) || custom.contains(axis) else { return false }
            }
            return true
        }
        func grants(_ value: JSONValue?) -> Bool {
            guard value != nil, value != .null else { return true }
            guard case .array(let entries) = value else { return false }
            return entries.allSatisfy { raw in
                let r = row(raw), name = text(r["name"])
                return !name.isEmpty && name.count <= 160 && !StoryAutomation.reserved(name)
                    && Set(r.keys).isSubset(of: ["name", "op", "value", "type", "desc"])
                    && (r["op"] == nil || ["add", "set"].contains(text(r["op"]))) && r["value"] != nil
            }
        }
        for field in ["encounters", "endings"] {
            if let raw = document.facts.extensions[field], raw != .null, case .array = raw {} else if document.facts.extensions[field] != nil && document.facts.extensions[field] != .null { issue("The \(field) table must be an array.") }
        }
        let mode = document.facts.endingMode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !["", "sandbox", "arc", "authored", "open", "open-ended", "none"].contains(mode) { issue("This story uses an unsupported ending mode.") }
        var ids = Set<String>()
        for raw in document.facts.plotPoints {
            let p = row(raw), id = text(p["id"]), rw = row(p["resolvesWhen"])
            if id.isEmpty || !ids.insert(id).inserted || text(p["beat"]).isEmpty
                || !Set(p.keys).isSubset(of: [
                    "id", "at", "beat", "role", "strength", "fired", "opened", "openedAt", "resolved", "resolvedAt",
                    "resolvesWhen", "minScenesOpen", "expiresAfter", "grants", "timing", "deadlineAtOpen",
                ]) || !grants(p["grants"])
            {
                issue("A plot point has unsupported fields, rewards or identity.")
            }
            if !rw.isEmpty, text(rw["kind"]) != "narrator", !condition(p["resolvesWhen"], kinds: ["flag", "var", "rel", "meter"]) { issue("A plot completion condition is unsupported.") }
        }
        for (key, entries) in [("achievement", document.facts.achievements), ("ending", list(document.facts.extensions["endings"]))] {
            var ids = Set<String>()
            for raw in entries {
                let p = row(raw), id = text(p["id"])
                let fields: Set<String> = key == "achievement" ? ["id", "title", "desc", "requirement", "reward", "icon", "hidden"] : ["id", "title", "desc", "requirement", "kind", "setsEndingReady"]
                let kinds: Set<String> = key == "achievement" ? ["flag", "var", "rel", "item", "plotPoint", "count"] : ["flag", "var", "rel", "item", "plotPoint"]
                if id.isEmpty || !ids.insert(id).inserted || !Set(p.keys).isSubset(of: fields) || !condition(p["requirement"], kinds: kinds) || !grants(p["reward"]) { issue("An automatic \(key) definition is unsupported.") }
            }
        }
        for raw in list(document.facts.extensions["encounters"]) {
            let p = row(raw), when = row(p["when"])
            if text(p["id"]).isEmpty || (text(p["guidance"]).isEmpty && text(p["consequence"]).isEmpty)
                || !Set(p.keys).isSubset(of: ["id", "guidance", "consequence", "when", "chance", "weight", "cooldown", "maxFires"])
                || !Set(when.keys).isSubset(of: ["location", "timeOfDay", "period", "charPresent", "flag", "var", "rel"])
                || (!row(when["rel"]).isEmpty && !Set(row(when["rel"]).keys).isSubset(of: ["name", "op", "value"])) { issue("An automatic encounter definition is unsupported.") }
        }
        for (index, scene) in document.scenes.enumerated() {
            if let luck = scene.extensions["luck"], luck != .null {
                let r = row(luck)
                if !["med", "medium", "high"].contains(text(r["band"])) || !["favor", "cost"].contains(text(r["outcome"])) || !Set(r.keys).isSubset(of: ["band", "outcome", "face", "pFavor"]) { issue("Scene \(index + 1) has unsupported luck weather.") }
            }
        }
        return reasons
    }
}

enum StoryTransferPolicy {
    static func isSourceRestricted(_ document: StoryDocument) -> Bool {
        if StoryMechanics.object(document.extensions["standalone"])?["generation"] == .bool(false) { return true }
        guard let policy = StoryMechanics.object(document.extensions["transferPolicy"]) else { return false }
        if policy["sourceReadOnly"] == .bool(true) { return true }
        if policy["sourceReadOnly"] == .bool(false), StoryMechanics.number(policy["version"]) == 2 { return false }
        guard policy["readOnly"] == .bool(true) else { return false }
        // Only the old native importer's known compatibility rejection is migratable.
        // An unclassified read-only flag, including a source-provided one, stays restricted.
        let reasons = StoryMechanics.array(policy["reasons"]).compactMap(StoryMechanics.string)
        let formats = ["Canonical JSON", "Portable playthrough", "Draft JSON"]
        let local = policy["version"] == .number(1) && Set(policy.keys).isSubset(of: ["version", "generation", "readOnly", "sourceFormat", "reasons"]) && policy["generation"] == .string("manual") && formats.contains(StoryMechanics.string(policy["sourceFormat"]) ?? "") && !reasons.isEmpty
        let known = reasons.allSatisfy { $0 == "This story has active plot automation outside the supported profile." || $0 == "Automatic encounter selection is not supported in this workspace." || $0 == "Automatic achievements are not supported in this workspace." || $0 == "This story has ending automation outside the open-ended native profile." || $0.hasPrefix("Scene ") || $0.hasPrefix("The story contains an unrecognized extension: ") || $0.hasPrefix("The story contains an unrecognized setup extension: ") }
        return !(local && known)
    }
    static func assessmentDocument(_ document: StoryDocument) -> StoryDocument {
        var copy = document
        if !isSourceRestricted(copy) { copy.extensions.removeValue(forKey: "transferPolicy") }
        return copy
    }
    static func assessed(_ document: StoryDocument, sourceFormat: String? = nil) -> StoryDocument {
        var copy = document
        let restricted = isSourceRestricted(document)
        let report = StoryMechanics.compatibility(of: assessmentDocument(document))
        let format = sourceFormat ?? StoryMechanics.string(StoryMechanics.object(document.extensions["transferPolicy"])?["sourceFormat"]) ?? "Canonical JSON"
        copy.extensions["transferPolicy"] = .object(["version": .number(2), "generation": .string("manual"), "sourceReadOnly": .bool(restricted), "readOnly": .bool(restricted || !report.canContinue), "profile": .string(StoryAutomation.profile), "reasons": .array(report.reasons.map(JSONValue.string)), "sourceFormat": .string(format)])
        return copy
    }
}
