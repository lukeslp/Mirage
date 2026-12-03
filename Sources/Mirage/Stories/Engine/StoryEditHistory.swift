// ============================================================
// File Purpose: Adapt ordered shared setup boundaries without rewriting recorded scenes.
// Primary Components: StoryEditHistory
// Inputs/Outputs: Canonical documents and JSON edit events; no storage, providers or implicit IDs.
// ============================================================
import Foundation

enum StoryEditHistory {
    static let key = "storyblocks.editHistory.v1"
    static let capabilitiesKey = "storyblocks.capabilities.v1"
    static func validate(_ document: StoryDocument) throws {
        guard let history = document.extensions[key] else { return }
        _ = try StoryContractRuntime.call("StoryBlocksEditHistory.validate(input)", input: history)
        let count = document.scenes.count
        guard let root = StoryMechanics.object(history), let baseline = StoryMechanics.object(root["baseline"]),
              let boundary = StoryMechanics.number(baseline["afterScene"]), boundary <= Double(count),
              StoryMechanics.array(root["events"]).allSatisfy({ (StoryMechanics.number(StoryMechanics.object($0)?["afterScene"]) ?? Double.infinity) <= Double(count) }) else {
            throw StoryMechanicsError.invalid("An edit boundary is outside its recorded story.")
        }
    }
    static func initial(_ document: StoryDocument) throws -> StoryDocument {
        guard let history = StoryMechanics.object(document.extensions[key]), let baseline = StoryMechanics.object(history["baseline"]), let setup = baseline["setup"] else { return document }
        try validate(document)
        var copy = try applyingSetup(setup, to: document)
        if let special = baseline["baseSpecial"] { copy.facts.special = special == .null ? nil : special }
        return copy
    }
    static func applyingSetup(_ setup: JSONValue, to document: StoryDocument) throws -> StoryDocument {
        guard let values = StoryMechanics.object(setup), let authored = StoryMechanics.object(values["facts"]) else { throw StoryContractRuntime.unavailable }
        var copy = document
        let defaults = try StoryContractRuntime.json(StoryFacts(title: "", protagonist: "", goal: "", tone: ""))
        copy.facts = try StoryContractRuntime.decode(.object((StoryMechanics.object(defaults) ?? [:]).merging(authored) { _, new in new }))
        copy.authorCast = try StoryContractRuntime.decode(values["authorCast"] ?? .array([]))
        copy.authorVars = try StoryContractRuntime.decode(values["authorVars"] ?? .object([:]))
        copy.opening = StoryMechanics.string(values["opening"]) ?? ""
        copy.seed = StoryMechanics.string(values["seed"]) ?? ""
        if let title = StoryMechanics.string(authored["title"]), !title.isEmpty { copy.title = title }
        if let tone = StoryMechanics.string(authored["tone"]) { copy.tone = tone }
        if let premise = values["catalogPremise"], premise != .string("") || copy.extensions["catalogPremise"] != nil {
            copy.extensions["catalogPremise"] = premise
        }
        return copy
    }
    static func events(_ document: StoryDocument, afterScene: Int) -> [JSONValue] {
        StoryMechanics.array(StoryMechanics.object(document.extensions[key])?["events"]).filter {
            StoryMechanics.number(StoryMechanics.object($0)?["afterScene"]) == Double(afterScene)
        }
    }
    static func boundaryFacts(_ facts: StoryFacts, event: JSONValue) throws -> StoryFacts {
        let value = try StoryContractRuntime.call("StoryBlocksEditHistory.applyBoundaryFacts(input.facts,input.event,StoryBlocksMechanics.effectivePlotDeadline)", input: .object(["facts": try StoryContractRuntime.json(facts), "event": event]))
        return try StoryContractRuntime.decode(value)
    }
    static func trim(_ document: StoryDocument, through count: Int, preserveFrontierMedia: Bool = false) throws
        -> StoryDocument
    {
        guard let history = document.extensions[key] else { return document }
        var copy = document
        // Earlier legacy setup was never recorded. Preserve that limitation even
        // when a branch starts at a newly numbered observed boundary.
        let result = try StoryContractRuntime.call(
            "(function(){let kept=StoryBlocksEditHistory.trim(input.history,input.count);if(!kept){const baseline=JSON.parse(JSON.stringify(input.history.baseline));baseline.observedSourceScene=baseline.observedSourceScene||baseline.afterScene;baseline.afterScene=0;baseline.historicalSetup='legacy-observed';kept={version:1,baseline,events:[]};}const setup=StoryBlocksEditHistory.project(kept,input.count).setup;if(input.preserveMedia){const media=new Map(input.mediaCast.map(member=>[member.name,member]));setup.authorCast.forEach(member=>{const previous=media.get(member.name);if(previous&&StoryBlocksCharacterPolicy.portraitHash(previous)===StoryBlocksCharacterPolicy.portraitHash(member)){['ref','uploadRef','portraitRef','refHash'].forEach(key=>{if(Object.prototype.hasOwnProperty.call(previous,key))member[key]=previous[key];});}});}return {history:kept,setup};})()",
            input: .object([
                "history": history, "count": .number(Double(count)), "preserveMedia": .bool(preserveFrontierMedia),
                "mediaCast": try StoryContractRuntime.json(document.authorCast),
            ]))
        let values = StoryMechanics.object(result) ?? [:]
        copy.extensions[key] = values["history"]
        return try applyingSetup(values["setup"] ?? .null, to: copy)
    }
    static func start(_ document: StoryDocument, id: String) throws -> StoryDocument {
        let result = try StoryContractRuntime.call(
            "StoryBlocksEditHistory.attach(input.record,StoryBlocksEditHistory.create(input.record,{id:input.id,afterScene:0}))",
            input: .object(["record": try StoryContractRuntime.json(document), "id": .string(id)]))
        return try StoryContractRuntime.decode(result)
    }
    static func observe(_ document: StoryDocument, id: String) throws -> StoryDocument {
        let result = try StoryContractRuntime.call(
            "StoryBlocksEditHistory.attach(input.record,StoryBlocksEditHistory.create(input.record,{id:input.id,afterScene:input.record.scenes.length}))",
            input: .object(["record": try StoryContractRuntime.json(document), "id": .string(id)]))
        return try StoryContractRuntime.decode(result)
    }
    static func setupChange(from previous: StoryDocument, to candidate: StoryDocument, id: String) throws
        -> StoryDocument
    {
        guard previous.extensions[key] != nil else { return candidate }
        let result = try StoryContractRuntime.call(
            "(function(){const H=StoryBlocksEditHistory,history=input.previous[H.KEY],authored=H.project(history,Number.MAX_SAFE_INTEGER),before=H.setupOf(input.previous),requested=H.setupOf(input.candidate);const plan=StoryBlocksCharacterPolicy.plan(input.previous,{scope:'starting-setup',candidate:input.candidate,active:true,origins:input.previous.authorCast.map(row=>row.name)});if(!plan.ok)throw Error('The setup edit was refused.');const setup=H.applyPatch(authored.setup,H.patchSetup(before,requested));if(JSON.stringify(setup)===JSON.stringify(authored.setup))return input.candidate;const effects=H.effectsForSetup(before,requested,plan);return H.attach(input.candidate,H.append(history,{id:input.id,expectedRevision:authored.revision,afterScene:input.previous.scenes.length,setup,effects}));})()",
            input: .object([
                "previous": try StoryContractRuntime.json(previous),
                "candidate": try StoryContractRuntime.json(candidate), "id": .string(id),
            ]))
        return try StoryContractRuntime.decode(result)
    }
    static func appendEffects(_ document: StoryDocument, effects: JSONValue, id: String) throws -> StoryDocument {
        let value = try StoryContractRuntime.call(
            "(function(){const H=StoryBlocksEditHistory,history=input.record[H.KEY],current=H.project(history,Number.MAX_SAFE_INTEGER);const next=H.append(history,{id:input.id,expectedRevision:current.revision,afterScene:input.record.scenes.length,setup:current.setup,effects:input.effects});return H.attach(input.record,next);})()",
            input: .object(["record": try StoryContractRuntime.json(document), "effects": effects, "id": .string(id)]))
        return try StoryContractRuntime.decode(value)
    }
    static func startingRelationships(_ facts: StoryFacts) throws -> [JSONValue] {
        guard let raw = facts.extensions["startingRelationships"] else { return [] }
        let result = try StoryContractRuntime.call("StoryBlocksSocialState.normalizeStartingRelationships(input)", input: raw)
        return StoryMechanics.array(StoryMechanics.object(result)?["characters"])
    }
}
