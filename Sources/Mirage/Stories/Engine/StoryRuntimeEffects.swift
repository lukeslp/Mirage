// ============================================================
// File Purpose: Validate imported/generated event and thread grammar before pinned host reducers execute.
// Primary Components: StoryRuntimeEffects
// Inputs/Outputs: Recorded scene metadata and the current meter registry; no state mutation or random calls.
// ============================================================
import Foundation

enum StoryRuntimeEffects {
    static func validate(_ scene: StoryScene, axes: Set<String>, generated: Bool) throws {
        func rows(_ key: String) throws -> [[String: JSONValue]] {
            guard let raw = scene.extensions[key], raw != .null else { return [] }
            guard case .array(let values) = raw, values.allSatisfy({ StoryMechanics.object($0) != nil }) else {
                throw invalid(key)
            }
            return values.compactMap(StoryMechanics.object)
        }
        for row in try rows("triggerChanges") {
            guard name(row["id"]),
                Set(row.keys).isSubset(of: [
                    "id", "op", "label", "type", "consequence", "oneShot", "prob", "scaleVar", "scalePer",
                    "scalePerScene", "var", "meter", "op2", "value",
                ]), ["arm", "disarm"].contains(StoryMechanics.string(row["op"]) ?? "arm")
            else { throw invalid("triggerChanges") }
            if StoryMechanics.string(row["op"]) == "disarm" { continue }
            let type = StoryMechanics.string(row["type"]) ?? "chance"
            guard ["chance", "threshold"].contains(type) else { throw invalid("triggerChanges") }
            for key in ["label", "consequence", "scaleVar", "var"] where row[key] != nil {
                guard StoryMechanics.string(row[key]) != nil else { throw invalid("triggerChanges") }
            }
            for key in ["prob", "scalePer", "scalePerScene"] where row[key] != nil {
                guard StoryMechanics.number(row[key]) != nil else { throw invalid("triggerChanges") }
            }
            if let once = row["oneShot"], once != .bool(true), once != .bool(false) { throw invalid("triggerChanges") }
            if type == "threshold" {
                guard [">", ">=", "<", "<=", "==", "is"].contains(StoryMechanics.string(row["op2"]) ?? ">=") else {
                    throw invalid("triggerChanges")
                }
                if let target = row["value"] {
                    switch target {
                    case .array, .object: throw invalid("triggerChanges")
                    default: break
                    }
                }
                if let meter = StoryMechanics.object(row["meter"]) {
                    guard Set(meter.keys) == ["character", "axis"], name(meter["character"]),
                        let axis = StoryMechanics.string(meter["axis"]), axes.contains(axis), axis != "bond"
                    else { throw invalid("triggerChanges") }
                } else if let value = row["meter"], value != .null {
                    throw invalid("triggerChanges")
                }
            }
        }
        for row in try rows("threadChanges") {
            let op = StoryMechanics.string(row["op"]) ?? ""
            guard ["open", "advance", "stall", "resolve"].contains(op),
                Set(row.keys).isSubset(of: ["id", "op", "title", "note", "quality", "plotPointId"])
            else { throw invalid("threadChanges") }
            if !(generated && op == "open" && row["id"] == nil) {
                guard name(row["id"]) else { throw invalid("threadChanges") }
            }
            for field in ["title", "note", "quality", "plotPointId"] where row[field] != nil {
                guard StoryMechanics.string(row[field]) != nil else { throw invalid("threadChanges") }
            }
        }
        for row in try rows("fired") {
            guard name(row["id"]),
                Set(row.keys).isSubset(of: ["id", "label", "consequence", "oneShot", "plot", "kind"])
            else { throw invalid("fired") }
            for key in ["label", "consequence"] where row[key] != nil {
                guard StoryMechanics.string(row[key]) != nil else { throw invalid("fired") }
            }
            for key in ["oneShot", "plot"] where row[key] != nil {
                guard row[key] == .bool(true) || row[key] == .bool(false) else { throw invalid("fired") }
            }
            if let kind = row["kind"], kind != .string("plot") { throw invalid("fired") }
        }
    }
    private static func name(_ value: JSONValue?) -> Bool {
        guard let text = StoryMechanics.string(value), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            text.count <= 160, !text.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
        else { return false }
        return !["__proto__", "prototype", "constructor", "tostring", "valueof"].contains(text.lowercased())
    }
    private static func invalid(_ field: String) -> StoryMechanicsError {
        .invalid("The \(field) grammar or recorded outcome is unsupported.")
    }
}
