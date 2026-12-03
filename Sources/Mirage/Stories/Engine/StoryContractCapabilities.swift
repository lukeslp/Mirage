// ============================================================
// File Purpose: Validate shared contract requirements independently from recorded source restrictions.
// Primary Components: StoryContractCapabilities
// Inputs/Outputs: Story JSON and explicit supported capability registry; structured first blockers.
// ============================================================
import Foundation

enum StoryContractCapabilities {
    static let supported: Set<String> = [
        "edit-history-v1", "special-turns-v1", "relative-plot-timing-v1", "starting-relationships-v1",
    ]
    static func issues(_ document: StoryDocument) -> [StoryCompatibilityIssue] {
        var issues: [StoryCompatibilityIssue] = []
        func issue(_ message: String, _ path: String, _ scene: Int? = nil) {
            issues.append(.init(code: "capability", path: path, scene: scene, message: message))
        }
        if let raw = document.extensions[StoryEditHistory.capabilitiesKey] {
            let declaration = StoryMechanics.object(raw)
            if declaration?["version"] != .number(1)
                || declaration?["requires"].map({
                    if case .array(let values) = $0 {
                        return values.allSatisfy { StoryMechanics.string($0)?.isEmpty == false }
                    }
                    return false
                }) != true
            {
                issue("The required-capability declaration is unsupported.", "/" + StoryEditHistory.capabilitiesKey)
            } else {
                for name in StoryMechanics.array(declaration?["requires"]).compactMap(StoryMechanics.string)
                where !supported.contains(name) {
                    issue(
                        "This version does not yet support \(name).",
                        "/" + StoryEditHistory.capabilitiesKey + "/requires")
                }
            }
        }
        do { try StoryEditHistory.validate(document) } catch {
            issue(error.localizedDescription, "/" + StoryEditHistory.key)
        }
        do { _ = try StoryEditHistory.startingRelationships(document.facts) } catch {
            issue(error.localizedDescription, "/facts/startingRelationships")
        }
        do {
            try StorySpecial.validate(document.facts.special)
            if let base = document.extensions["baseSpecial"] { try StorySpecial.validate(base == .null ? nil : base) }
        } catch { issue(error.localizedDescription, "/facts/special") }
        for (index, raw) in document.facts.plotPoints.enumerated() {
            guard let point = StoryMechanics.object(raw), let timing = point["timing"], timing != .null else {
                continue
            }
            do {
                let normalized = try StoryContractRuntime.call(
                    "StoryBlocksMechanics.normalizePlotTiming(input)", input: timing)
                if normalized == .null {
                    issue("This plot timing is unsupported.", "/facts/plotPoints/\(index)/timing")
                }
            } catch { issue(error.localizedDescription, "/facts/plotPoints/\(index)/timing") }
        }
        var receiptIDs: Set<String> = []
        for (index, scene) in document.scenes.enumerated() {
            if let raw = scene.extensions[StorySpecial.event] {
                do {
                    let normalized = try StoryContractRuntime.call(
                        "StoryBlocksSpecial.normalizeTurnEvent(input)", input: raw)
                    guard let event = StoryMechanics.object(normalized),
                        let id = StoryMechanics.string(event["turnId"]), receiptIDs.insert(id).inserted
                    else {
                        issue(
                            "This Special turn receipt is invalid or repeated.",
                            "/scenes/\(index)/" + StorySpecial.event, index + 1)
                        continue
                    }
                } catch { issue(error.localizedDescription, "/scenes/\(index)/" + StorySpecial.event, index + 1) }
            }
            for (choiceIndex, choice) in scene.choices.enumerated() where choice.extensions["specialId"] != nil {
                do {
                    try StorySpecial.validate(
                        .object(["id": choice.extensions["specialId"] ?? .null, "label": .string("Special")]))
                } catch {
                    issue(
                        "A choice Special identity is unsupported.",
                        "/scenes/\(index)/choices/\(choiceIndex)/specialId", index + 1)
                }
            }
        }
        if let history = StoryMechanics.object(document.extensions[StoryEditHistory.key]) {
            let allowed = Set(StoryCharacterEditPolicy.profileFields)
            for (index, raw) in StoryMechanics.array(history["events"]).enumerated() {
                let event = StoryMechanics.object(raw) ?? [:]
                let effects = StoryMechanics.object(event["effects"]) ?? [:]
                for profile in StoryMechanics.array(StoryMechanics.object(effects["profiles"])?["edits"]).compactMap(
                    StoryMechanics.object)
                {
                    if StoryMechanics.string(profile["sourceName"])?.isEmpty != false
                        || !(Set((StoryMechanics.object(profile["set"]) ?? [:]).keys).union(
                            StoryMechanics.array(profile["clear"]).compactMap(StoryMechanics.string))).isSubset(
                                of: allowed)
                    {
                        issue(
                            "An edit profile contains unsupported fields.",
                            "/" + StoryEditHistory.key + "/events/\(index)/effects/profiles")
                    }
                }
            }
        }
        return issues
    }
    static func historicalKitChanges(_ document:StoryDocument) throws -> [(Int,JSONValue)] {
        guard let history=document.extensions[StoryEditHistory.key] else {return []}
        let result=try StoryContractRuntime.call("(function(){const H=StoryBlocksEditHistory;let setup=input.baseline.setup,previous=JSON.stringify(setup.facts.kit||null);const changes=[{afterScene:0,kit:setup.facts.kit||null}];input.events.forEach(event=>{setup=H.applyPatch(setup,event.patch);const next=JSON.stringify(setup.facts.kit||null);if(next!==previous){changes.push({afterScene:event.afterScene,kit:setup.facts.kit||null});previous=next;}});return changes;})()",input:history)
        return StoryMechanics.array(result).compactMap {raw in guard let row=StoryMechanics.object(raw),let count=StoryMechanics.number(row["afterScene"]),let kit=row["kit"] else {return nil};return (Int(count),kit)}
    }
    static func historicalSetups(_ document: StoryDocument) throws -> [StoryDocument] {
        guard let history = document.extensions[StoryEditHistory.key] else { return [] }
        let result = try StoryContractRuntime.call(
            "[input.baseline.setup,...input.events.map(event=>StoryBlocksEditHistory.project(input,event.afterScene,event.sequence).setup)]",
            input: history)
        return try StoryMechanics.array(result).map { setup in
            var copy = try StoryEditHistory.applyingSetup(setup, to: document)
            copy.scenes = []
            copy.draft = true
            copy.extensions.removeValue(forKey: StoryEditHistory.key)
            copy.extensions.removeValue(forKey: StoryEditHistory.capabilitiesKey)
            copy.extensions.removeValue(forKey: "transferPolicy")
            return copy
        }
    }
}
