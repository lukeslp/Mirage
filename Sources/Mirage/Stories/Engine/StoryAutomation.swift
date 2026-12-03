// ============================================================
// File Purpose: Execute pinned web automation with value-only native state and recorded outcomes.
// Primary Components: StoryAutomation, StoryAutomationSession
// Inputs/Outputs: Canonical facts/scenes and isolated JSON; no provider, storage or native JS callbacks.
// ============================================================
import Foundation
import JavaScriptCore

enum StoryAutomation {
    static let profile = "native-shared-contracts-v3"
    static func mode(_ document: StoryDocument) -> String {
        let mode = document.facts.endingMode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["sandbox", "arc", "authored"].contains(mode) { return mode }
        return document.facts.plotPoints.compactMap(StoryMechanics.object).contains {
            StoryMechanics.string($0["strength"]) == "forced"
                && ((StoryMechanics.number($0["at"]) ?? 0) >= 1
                    || ["midpoint", "dark_moment", "climax", "payoff"].contains(StoryMechanics.string($0["role"]) ?? ""))
        } ? "arc" : "sandbox"
    }
    static func reserved(_ name: String) -> Bool {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return key == "ending_ready" || ["ach:", "ach_prog:", "end:"].contains(where: key.hasPrefix)
    }
    static func prepare(
        _ scene: StoryScene, document: StoryDocument, random: () -> Double = { Double.random(in: 0..<1) },
        threadID: () -> String = { "thr_" + UUID().uuidString.lowercased() }
    ) throws -> StoryScene {
        var result = scene
        if case .array(let changes)? = result.extensions["threadChanges"] {
            result.extensions["threadChanges"] = .array(
                changes.map { raw in
                    guard var row = StoryMechanics.object(raw) else { return raw }
                    if StoryMechanics.string(row["op"]) == "open", StoryMechanics.string(row["id"])?.isEmpty != false {
                        row["id"] = .string(threadID())
                    }
                    return .object(row)
                })
        }
        var state = try StoryMechanics.project(document: document)
        if let action = document.scenes.last?.chosen, let choice = document.scenes.last?.choices.first(where: { $0.text == action }) {
            let audit = try StoryChoiceContracts.audit(choice, scene: result, prior: state)
            if audit != .null { result.extensions["choiceContractAudit"] = audit }
        }
        StoryMechanics.apply(scene, number: document.scenes.count + 1, to: &state)
        let session = try StoryAutomationSession()
        try session.settle(&result, document: document, state: &state, replay: false, random: random)
        guard result.isEnding || (2...4).contains(result.choices.count) else {
            throw StoryMechanicsError.invalid(
                "The story has not met its ending conditions. Retry for a scene with choices.")
        }
        if result.isEnding { result.choices = [] }
        return result
    }
}

/// One context per projection, reused for its scene prefix. No shared mutable JS state.
final class StoryAutomationSession {
    private let context: JSContext
    private let function: JSValue
    init() throws {
        let context = try StoryContractRuntime.makeContext()
        guard context.exception == nil,
            let function = context.evaluateScript(
                "(function(text){return JSON.stringify(NativeStoryAutomation.run(JSON.parse(text)));})"),
            context.exception == nil
        else { throw Self.unavailable }
        self.context = context
        self.function = function
    }
    private static var unavailable: StoryMechanicsError {
        .invalid("The story automation engine is unavailable. Reopen the app before continuing.")
    }

    func settle(
        _ scene: inout StoryScene, document: StoryDocument, state: inout StoryMechanicsState, replay: Bool,
        random: () -> Double = { 0 }
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func json<T: Encodable>(_ value: T) throws -> JSONValue {
            try JSONDecoder().decode(JSONValue.self, from: encoder.encode(value))
        }
        let world: JSONValue = .object([
            "locationName": .string(state.locationName), "timeOfDay": .string(state.timeOfDay),
            "period": .string(state.period),
            "inventory": .array(state.inventory.map { .object(["item": .string($0.item), "desc": .string($0.desc)]) }),
            "characters": .object(state.characters.mapValues(JSONValue.object)),
        ])
        var input: [String: JSONValue] = [
            "facts": try json(state.authoredFacts ?? document.facts), "scene": try json(scene), "replay": .bool(replay),
            "protagonist": .string(document.facts.protagonist),
            "defaults": .object(state.axes.mapValues { .number($0.defaultValue) }),
            "state": .object([
                "vars": try json(state.vars), "relationships": try json(state.relationships),
                "meters": try json(state.meters),
                "characterAliases": .object(state.characterAliases.mapValues(JSONValue.string)),
                "world": world, "sceneCount": .number(Double(state.sceneCount)), "encounterLog": state.encounterHistory,
                "triggers": .object(state.triggers), "threads": .array(state.threads),
            ]),
            "triggerOrder": .array(state.triggerOrder.map(JSONValue.string)),
            "triggerRolls": .array(replay ? [] : (0..<8).map { _ in .number(random()) }),
            "random": .array(
                replay
                    ? []
                    : (0...StoryMechanics.array(document.facts.extensions["encounters"]).count).map { _ in
                        .number(random())
                    }),
        ]
        if let plots = state.plotLifecycle { input["plots"] = .array(plots) }
        if !replay, let action = document.scenes.last?.chosen,
            let choice = document.scenes.last?.choices.first(where: { $0.text == action })
        {
            input["choice"] = try json(choice)
            input["choiceRoll"] = .number(random())
            input["action"] = .string(action)
        }
        guard let text = String(data: try encoder.encode(input), encoding: .utf8),
            let output = function.call(withArguments: [text]), context.exception == nil, output.isString,
            let bytes = output.toString()?.data(using: .utf8)
        else { throw Self.unavailable }
        let result = try JSONDecoder().decode([String: JSONValue].self, from: bytes)
        state.triggers = StoryMechanics.object(result["triggers"]) ?? [:]
        state.triggerOrder = StoryMechanics.array(result["triggerOrder"]).compactMap(StoryMechanics.string)
        state.threads = StoryMechanics.array(result["threads"])
        state.pendingEventDirection = StoryMechanics.string(result["pendingDirection"]) ?? ""
        state.plotLifecycle = StoryMechanics.array(result["plots"])
        state.vars = try JSONDecoder().decode(
            [String: StoryAuthorVariable].self, from: encoder.encode(result["vars"] ?? .object([:])))
        state.encounterHistory = result["encounterLog"] ?? .object([:])
        state.pendingAmbient = StoryMechanics.string(result["pendingAmbient"]) ?? ""
        state.pendingLuck = StoryMechanics.string(result["pendingLuck"]) ?? ""
        if !replay {
            let changes = try JSONDecoder().decode(
                [StoryStateChange].self, from: encoder.encode(result["addedChanges"] ?? .array([])))
            scene.stateChanges += changes
            scene.extensions["fired"] = result["fired"] ?? .array([])
            scene.extensions["threadChanges"] = result["threadChanges"] ?? .array([])
            scene.extensions["plotPointsHit"] = result["hits"] ?? .array([])
            scene.extensions["plotPointsResolved"] = result["resolved"] ?? .array([])
            scene.extensions["encounter"] = result["encounter"] ?? .null
            scene.extensions["luck"] = result["luck"] ?? .null
            scene.isEnding = result["isEnding"] == .bool(true)
        }
    }
}

/// Bounded narrator read model; never a second durable automation snapshot.
enum StoryAutomationPrompt {
    static func build(document: StoryDocument, state: StoryMechanicsState) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var rows: [String: JSONValue] = [
            "mode": .string(StoryAutomation.mode(document)), "scene": .number(Double(state.sceneCount + 1)),
            "targetScenes": .number(Double(document.facts.targetScenes)),
        ]
        func put(_ key: String, _ value: JSONValue) {
            var candidate = rows
            candidate[key] = value
            if let data = try? encoder.encode(candidate), data.count <= 6_000 { rows = candidate }
        }
        put("nextEvent", .string(String(state.pendingEventDirection.prefix(1800))))
        put("nextAmbient", .string(state.pendingAmbient))
        put(
            "armedEvents",
            .object(
                state.triggers.mapValues { raw in
                    .object(
                        (StoryMechanics.object(raw) ?? [:]).mapValues { value in
                            if let text = StoryMechanics.string(value) { return .string(String(text.prefix(500))) }
                            return value
                        })
                }))
        put(
            "openThreads",
            .array(
                state.threads.filter { StoryMechanics.object($0)?["status"] != .string("resolved") }.map { raw in
                    .object(
                        (StoryMechanics.object(raw) ?? [:]).mapValues { value in
                            if let text = StoryMechanics.string(value) { return .string(String(text.prefix(500))) }
                            return value
                        })
                }))
        put("nextLuck", .string(state.pendingLuck))
        put("endings", document.facts.extensions["endings"] ?? .array([]))
        var points: [JSONValue] = []
        for raw in state.plotLifecycle ?? document.facts.plotPoints {
            guard var row = StoryMechanics.object(raw), row["fired"] != .bool(true) else { continue }
            row.removeValue(forKey: "grants")
            if let text = StoryMechanics.string(row["beat"]) { row["beat"] = .string(String(text.prefix(500))) }
            let candidate = points + [.object(row)]
            let old = rows["plotPoints"]
            put("plotPoints", .array(candidate))
            if rows["plotPoints"] != old { points = candidate }
        }
        let data = (try? encoder.encode(rows)) ?? Data()
        return
            "STORY AUTOMATION: plotPointsHit lists only stable IDs whose initiating beat or completion is depicted now. Staged points close only after their recorded condition and minimum duration; the engine applies grants. Never write ach:, ach_prog:, end: or ending_ready variables. Honor the following pacing, ending conditions and next-turn guidance. Do not expose internal numbers in prose.\n"
            + String(decoding: data, as: UTF8.self)
    }
}
