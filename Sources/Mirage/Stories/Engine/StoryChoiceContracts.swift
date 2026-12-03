// ============================================================
// File Purpose: Validate choice promises and audit recorded consequences through the pinned web implementation.
// Primary Components: StoryChoiceContracts
// Inputs/Outputs: Choice/scene values and prior world; never applies effects, performs I/O or rolls.
// ============================================================
import Foundation

enum StoryChoiceContracts {
    static let kinds: Set<String> = [
        "state", "relationship", "meter", "inventory", "trigger", "plot", "location", "time",
    ]
    static let directions: Set<String> = [
        "increase", "decrease", "set", "add", "remove", "arm", "disarm", "hit", "change",
    ]
    static func validate(_ choice: StoryChoice, axes: Set<String>) throws {
        guard let raw = choice.extensions["contract"], raw != .null else { return }
        guard let row = StoryMechanics.object(raw), Set(row.keys).isSubset(of: ["id", "intent", "stakes", "effects"]),
            text(row["id"], limit: 80), text(row["intent"], limit: 240)
        else { throw invalid }
        if let stakes = row["stakes"], !text(stakes, limit: 180, empty: true) { throw invalid }
        let effects: [JSONValue]
        if let raw = row["effects"], raw != .null {
            guard case .array(let rows) = raw, rows.count <= 4 else { throw invalid }
            effects = rows
        } else {
            effects = []
        }
        for raw in effects {
            guard let effect = StoryMechanics.object(raw),
                Set(effect.keys).isSubset(of: ["kind", "direction", "name", "character", "axis", "item", "id"]),
                let kind = StoryMechanics.string(effect["kind"]), kinds.contains(kind)
            else { throw invalid }
            if let direction = effect["direction"], !directions.contains(StoryMechanics.string(direction) ?? "") {
                throw invalid
            }
            for key in ["name", "character", "axis", "item", "id"] where effect[key] != nil {
                guard text(effect[key], limit: 80) else { throw invalid }
            }
            let required: [String]
            switch kind {
            case "state": required = ["name"]
            case "relationship": required = ["character"]
            case "meter": required = ["character", "axis"]
            case "inventory": required = ["item"]
            case "trigger", "plot": required = ["id"]
            default: required = []
            }
            guard required.allSatisfy({ text(effect[$0], limit: 80) }) else { throw invalid }
            if kind == "meter", !axes.contains(StoryMechanics.string(effect["axis"]) ?? "") { throw invalid }
        }
    }
    static func validateFulfillment(_ scene: StoryScene) throws {
        guard let raw = scene.extensions["choiceContractFulfillment"], raw != .null else { return }
        guard let row = StoryMechanics.object(raw), Set(row.keys).isSubset(of: ["contractId", "evidence"]),
            text(row["contractId"], limit: 80), text(row["evidence"], limit: 2000)
        else { throw StoryMechanicsError.invalid("The choiceContractFulfillment metadata is unsupported.") }
    }
    static func audit(_ choice: StoryChoice, scene: StoryScene, prior: StoryMechanicsState) throws -> JSONValue {
        try audit(
            choice: StoryContractRuntime.json(choice), scene: StoryContractRuntime.json(scene),
            world: .object(["locationName": .string(prior.locationName), "timeOfDay": .string(prior.timeOfDay)]))
    }
    static func audit(choice: JSONValue, scene: JSONValue, world: JSONValue) throws -> JSONValue {
        try StoryContractRuntime.call(
            "auditChoiceContract(input.choice,input.scene,{world:input.world})",
            input: .object(["choice": choice, "scene": scene, "world": world]))
    }
    static func prompt(_ choice: StoryChoice) -> String? {
        guard let contract = choice.extensions["contract"], contract != .null,
            let data = try? JSONEncoder().encode(contract), let text = String(data: data, encoding: .utf8)
        else { return nil }
        return
            "SELECTED CHOICE CONTRACT: Honor this action's promised consequences with earned ordinary scene deltas. Do not grant an effect twice. Report choiceContractFulfillment:{contractId:the recorded id,evidence:a concise concrete consequence}. The engine audits this claim against recorded effects.\n"
            + text
    }
    private static func text(_ value: JSONValue?, limit: Int, empty: Bool = false) -> Bool {
        guard let text = StoryMechanics.string(value), text.count <= limit,
            !text.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
        else { return false }
        return empty || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private static var invalid: StoryMechanicsError {
        .invalid("A choice contract contains unsupported promises or fulfillment metadata.")
    }
}
