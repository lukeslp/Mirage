// ============================================================
// File Purpose: Deterministic Stories mechanics, gates, compatibility and prefix projection.
// Primary Components: StoryMechanics, StoryMechanicsState, StoryCompatibilityReport
// Inputs/Outputs: Canonical documents and recorded deltas in; pure read models and gate reasons out.
// ============================================================
import Foundation

struct StoryCompatibilityIssue: Equatable, Sendable {
    var code: String
    var path: String
    var scene: Int? = nil
    var message: String
    var location: String { scene.map { "Scene \($0)" } ?? "Setup" }
}
struct StoryCompatibilityReport: Equatable, Sendable {
    var reasons: [String]
    var issues: [StoryCompatibilityIssue] = []
    var sourceReadOnly = false
    var historicalBaselineLimited = false
    var canContinue: Bool { reasons.isEmpty }
    var firstBlocker: StoryCompatibilityIssue? { issues.first }
    var receipt: String {
        if canContinue { return "Can continue in this version. Reading and export remain available." + (historicalBaselineLimited ? " This legacy transformation has no original setup; earlier branches and Undo remain unavailable." : "") }
        if sourceReadOnly { return "The source remains read-only. Reading and export remain available." }
        return firstBlocker.map {
            "Reading and export remain available. First blocker: \($0.location), \($0.path). \($0.message)"
        } ?? reasons.joined(separator: " ")
    }
}

struct StoryInventoryItem: Equatable, Sendable {
    var item: String
    var desc: String
}

struct StoryBibleEntry: Identifiable, Equatable, Sendable {
    var id: String
    var kind: String
    var text: String
    var status: String
    var subjects: [String]
    var sourceScene: Int
    var updatedScene: Int
    var legacy: Bool = false
}

struct StoryMechanicsAxis: Equatable, Sendable {
    var signed: Bool
    var defaultValue: Double
    var fairmath: Bool
    var label: String
    var narratorHint: String = ""
    var low: Double { signed ? -100 : 0 }
}

struct StoryMechanicsState: Equatable, Sendable {
    var vars: [String: StoryAuthorVariable] = [:]
    var relationships: [String: Double] = [:]
    var relationshipOrder: [String] = []
    var meters: [String: [String: Double]] = [:]
    var meterLabels: [String: [String: String]] = [:]
    var playerRelationships: [String: [String: Double]] = [:]
    var guardScopes: [String: [String: Double]] = [:]
    var characters: [String: [String: JSONValue]] = [:]
    var invalidatedPortraits: Set<String> = []
    var clearedIdentityFields: [String: Set<String>] = [:]
    var you: [String: JSONValue] = [:]
    var inventory: [StoryInventoryItem] = []
    var locationName = ""
    var timeOfDay = ""
    var setting = ""
    var places: [String: String] = [:]
    var placeOrder: [String] = []
    var special: JSONValue?
    var nativeCanon = StoryCanonLedger()
    var bible: [StoryBibleEntry] = []
    var encounterLog: [String: Int] = [:]
    var encounterHistory: JSONValue = .object([:])
    var plotLifecycle: [JSONValue]?
    var pendingLuck = ""
    var period = ""
    var pendingAmbient = ""
    var triggers: [String: JSONValue] = [:]
    var triggerOrder: [String] = []
    var threads: [JSONValue] = []
    var pendingEventDirection = ""
    var sceneCount = 0
    var axes: [String: StoryMechanicsAxis] = [:]
    var protagonistName = ""
    var characterAliases: [String: String] = [:]
    var authoredFacts: StoryFacts?
    var authoredVariableNames: Set<String> = []
    var historyRevision: String?
    var specialStatus: StorySpecialStatus?

    func meterValue(character: String, axis: String) -> Double? {
        let name = StoryMechanics.meterName(character, state: self)
        if let value = meters[name]?[axis] { return value }
        return ["guard", "mood", "trust"].contains(axis) ? nil : axes[axis]?.defaultValue
    }
}

enum StoryMechanicsError: LocalizedError, Equatable {
    case invalid(String)
    case historicalBaselineUnavailable
    var errorDescription: String? {
        switch self {
        case .invalid(let reason): reason
        case .historicalBaselineUnavailable: "This older story does not record enough information to reconstruct that earlier branch. Copy its current frontier instead."
        }
    }
}

enum StoryMechanics {
    static let characterEditsKey = "storyblocks.characterEdits.v1"
    static let profile = StoryAutomation.profile
    static let generatedDeltaFields: Set<String> = [
        "relationshipChanges", "meterChanges", "playerRelationshipChanges", "guardChanges",
        "inventoryChanges", "specialChanges", "canonChanges", "canonicalChanges", "triggerChanges", "threadChanges", "characters", "you",
        "locationName", "setting", "timeOfDay", "mechanicsVersion",
        "continuitySummary", "storylineSummary", "plotPointsHit", "choiceContractFulfillment", StoryCanonLedger.deltaKey,
    ]
    private static let unsupportedSceneFields: Set<String> = [
        "achievementChanges",
        "endingChanges", "riskChanges", "intimacyChanges", "weatherChanges",
    ]
    private static let sceneMetadata: Set<String> = [
        "luck", "plotPointsResolved", "choiceContractFulfillment", "imageAlt", "shot", "cameraFocus", "imageModel", "imageProvider", "imageSeed", "imageStatus",
        "imageSkipped", "imageError", "deltas", "encounter", "period", "day", "appearance",
        "protagonistWearing", "protagonistPose", "protagonistExpression", "requestModel", "requestEffort",
        "model", "effort", "imagePolicy", "art", "video", "audio", "timestamp", "createdAt",
        "artDirection", "imageCameraLock", "aspectRatio", "chosenSequence", "choiceContractAudit", "generation", "imageAt", "imagePreflightReframed",
        "localInference.canonUndo.v1", "localInference.turnUndo.v1", characterEditsKey, "choiceRefreshHistory", "fired",
        StorySpecial.event,
    ]
    private static let rootMetadata: Set<String> = [
        "localInferenceStoryline", "localInferenceIllustrates", StoryCanonLedger.key,
        "transferPolicy", "transferProvenance", "branchedFrom", "provenance", "sourceStoryID", "materializedFrom", "portraitAssets",
        "sceneCharacterEncoding", "standalone", "libraryLabel", "localInference.characterIDs.v1",
        "localInference.provenance.v1", "storyblocks.provenance.v1", "localInference.replayAnchor.v1",
        "baseSpecial", "kitControls", "_presetPremise", "_played", "_draft", "_storyId",
        "sourceId", "ended", "featured", "featuredType", "seedPins", "catalogPremise", StoryEditHistory.key,
        StoryEditHistory.capabilitiesKey,
    ]
    private static let protagonistProfileFields: Set<String> = [
        "Age", "Gender", "Look", "Height", "Hair", "Breasts", "BodyType", "PortraitBg", "PortraitAngle",
        "Personality", "Agenda", "Boundary", "Role", "SpecialLabel", "SpecialDesc", "Wearing", "Pose",
        "Expression", "Ref", "UploadRef", "LiveRef", "PortraitRef", "RefHash", "LibraryLabel",
    ]
    private static let factsMetadata: Set<String> = Set([
        "id", "premise", "opening", "genre", "title", "protagonist", "protagonistGender", "protagonistLook", "companion", "item", "goal", "tone",
        "artStyle", "cameraLock", "theme", "uiTheme", "endingMode", "special", "intimateVoice", "explicitness",
        "playMode", "encounters", "vars", "cast", "targetScenes", "arcPlan", "plotPoints", "achievements",
        "endings", "inventory", "kit", "startingRelationships",
    ]).union(protagonistProfileFields.map { "protagonist" + $0 })
    private static let identityFields: Set<String> = [
        "name", "gender", "age", "look", "height", "hair", "breasts", "bodyType", "portraitBg",
        "portraitAngle", "personality", "agenda", "boundary", "role", "specialLabel", "specialDesc",
        "ref", "uploadRef", "portraitRef", "refHash", "id", "characterId", "libraryLabel", "localInference.characterID",
    ]
    static let editableProfileFields = Set(StoryCharacterEditPolicy.profileFields)
    private static let unknownAware: Set<String> = ["guard", "mood", "trust"]

    static func compatibility(of document: StoryDocument, assessHistory: Bool = true) -> StoryCompatibilityReport {
        var reasons: [String] = [], issues: [StoryCompatibilityIssue] = []
        func issue(_ message: String, path: String = "", scene: Int? = nil, code: String = "unsupported") {
            if !reasons.contains(message) {
                reasons.append(message); issues.append(.init(code: code, path: path, scene: scene, message: message))
            }
        }
        StoryContractCapabilities.issues(document).forEach {
            issue($0.message, path: $0.path, scene: $0.scene, code: $0.code)
        }
        if assessHistory, document.extensions[StoryEditHistory.key] != nil {
            do {
                for (index, setup) in try StoryContractCapabilities.historicalSetups(document).enumerated() {
                    let report = compatibility(of: setup, assessHistory: false)
                    for problem in report.issues {
                        issue(
                            problem.message,
                            path: "/" + StoryEditHistory.key
                                + (index == 0 ? "/baseline/setup" : "/events/\(index-1)/patch") + problem.path,
                            code: problem.code)
                    }
                }
            } catch { issue(error.localizedDescription, path: "/" + StoryEditHistory.key) }
        }

        if document.schemaVersion != 1 { issue("This story schema is not supported for continuation.") }
        let names = document.authorCast.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        if Set(names).count != names.count { issue("Some characters share an ambiguous name. Their recorded mechanics cannot be assigned safely.") }
        for key in document.extensions.keys.sorted() where !rootMetadata.union(factsMetadata).contains(key) {
            issue("The story contains an unrecognized extension: \(key).", path: "/" + key)
        }
        for key in document.facts.extensions.keys.sorted() where !factsMetadata.contains(key) {
            issue("The story contains an unrecognized setup extension: \(key).", path: "/facts/" + key)
        }
        if let policy = object(document.extensions["transferPolicy"]), boolean(policy["readOnly"]) {
            let supplied = array(policy["reasons"]).compactMap(string)
            supplied.forEach { issue($0, path: "/transferPolicy/reasons", code: "source") }
            if supplied.isEmpty { issue("This imported copy is read-only.") }
        }
        if let standalone = object(document.extensions["standalone"]), standalone["generation"] == .bool(false) {
            issue("This edition is a recorded playthrough. Create a supported sandbox copy to continue.")
        }
        if StoryTransferPolicy.isSourceRestricted(document),
            object(document.extensions["transferPolicy"])?["readOnly"] != .bool(true),
            object(document.extensions["standalone"])?["generation"] != .bool(false)
        {
            issue(
                "This source is restricted to reading and export.", path: "/transferPolicy/sourceReadOnly",
                code: "source")
        }
        if let kit = object(document.facts.extensions["kit"]) {
            if kit["version"] != nil && number(kit["version"]) != 1 { issue("This story uses an unsupported meter-kit version.") }
            if array(kit["meters"]).count > 6 { issue("This story declares more than six custom meters.") }
            for raw in array(kit["meters"]) {
                guard let meter = object(raw), let key = string(meter["key"]), key != "bond",
                      key.range(of: #"^[a-z][a-z0-9_]{1,23}$"#, options: .regularExpression) != nil,
                      ["unit", "signed"].contains(string(meter["scale"]) ?? "unit"),
                      meter["default"] == nil || number(meter["default"]) != nil else { issue("A custom meter definition is malformed."); continue }
            }
            for field in ["controls", "targets", "actions"] where !array(kit[field]).isEmpty { issue("Story kit \(field) are not supported for continuation.") }
        }
        StoryAutomationCompatibility.reasons(document).forEach { issue($0, path: "/facts") }
        let axes = axisRegistry(document)
        let historicalKits=(try? StoryContractCapabilities.historicalKitChanges(document)) ?? []
        for (index, scene) in document.scenes.enumerated() {
            var sceneAxes=axes
            if let kit=historicalKits.last(where:{$0.0 <= index})?.1 {var snapshot=document;snapshot.facts.extensions["kit"] = kit == .null ? nil:kit;sceneAxes=axisRegistry(snapshot)}
            if let version = scene.extensions["mechanicsVersion"], ![1, 2].contains(number(version) ?? -1) {
                issue("Scene \(index + 1) has an unsupported mechanics version.")
            }
            for key in scene.extensions.keys.sorted() {
                let plotNoticeOnly = key == "fired" && { if case .array(let rows) = scene.extensions[key] { return rows.allSatisfy { object($0)?["plot"] == .bool(true) } }; return false }()
                if unsupportedSceneFields.contains(key) && meaningful(scene.extensions[key]) && !plotNoticeOnly {
                    issue(
                        "Scene \(index + 1) uses unsupported \(key).", path: "/scenes/\(index)/" + key, scene: index + 1
                    )
                }
                else if !generatedDeltaFields.contains(key) && !sceneMetadata.contains(key) && !unsupportedSceneFields.contains(key) {
                    issue(
                        "Scene \(index + 1) contains an unrecognized extension: \(key).",
                        path: "/scenes/\(index)/" + key, scene: index + 1)
                }
            }
            for (choiceIndex, choice) in scene.choices.enumerated() {
                do { try StoryChoiceContracts.validate(choice, axes: Set(sceneAxes.keys)) }
                catch { issue("Scene \(index + 1): \(error.localizedDescription)", path: "/scenes/\(index)/choices/\(choiceIndex)/contract", scene: index + 1) }
                if let reason = invalidGate(choice.requires, axes: sceneAxes) {
                    issue(
                        "Scene \(index + 1): \(reason)", path: "/scenes/\(index)/choices/\(choiceIndex)/requires",
                        scene: index + 1)
                }
            }
            do { try validateEffects(scene, axes: sceneAxes, generated: false) }
            catch {
                let detail = error.localizedDescription
                let field = ["canonicalChanges", "triggerChanges", "threadChanges", "fired", "choiceContractFulfillment"].first { detail.contains($0) }
                issue("Scene \(index + 1): \(detail)", path: "/scenes/\(index)" + (field.map { "/" + $0 } ?? ""), scene: index + 1)
            }
        }
        do { _ = try StoryCanonLedger.read(document) } catch { issue("The native continuity ledger is not supported or is invalid.") }
        return StoryCompatibilityReport(
            reasons: reasons, issues: issues, sourceReadOnly: StoryTransferPolicy.isSourceRestricted(document),historicalBaselineLimited:document.extensions[StoryEditHistory.key] == nil && document.scenes.contains{!array($0.extensions["canonicalChanges"]).isEmpty})
    }

    static func project(document: StoryDocument, throughSceneCount: Int? = nil) throws -> StoryMechanicsState {
        let count = throughSceneCount ?? document.scenes.count
        guard count >= 0, count <= document.scenes.count else { throw StoryMechanicsError.invalid("The requested scene is outside this story.") }
        let prefix = try branchDocument(document, throughSceneCount: count)
        var effective = try StoryEditHistory.initial(prefix)
        var state = try seed(effective)
        state.authoredFacts = effective.facts
        if let baseline = object(object(prefix.extensions[StoryEditHistory.key])?["baseline"]) { state.historyRevision = string(baseline["id"]) }
        let automation = try StoryAutomationSession()
        try applyHistoryBoundary(prefix, afterScene: 0, effective: &effective, state: &state)
        for (index, scene) in prefix.scenes.enumerated() {
            apply(scene, number: index + 1, to: &state)
            var recorded = scene
            try automation.settle(&recorded, document: effective, state: &state, replay: true)
            try applyHistoryBoundary(prefix, afterScene: index + 1, effective: &effective, state: &state)
        }
        state.specialStatus = try StorySpecial.status(prefix, configured: state.special)
        state.nativeCanon = try StoryCanonLedger.read(prefix)
        return state
    }

    /// This does not create IDs, write media, select a story, or start any generation.
    static func branchDocument(_ document: StoryDocument, throughSceneCount count: Int) throws -> StoryDocument {
        guard count >= 0, count <= document.scenes.count else { throw StoryMechanicsError.invalid("The branch scene is outside this story.") }
        var copy = document
        if count < document.scenes.count {
            if document.extensions[StoryEditHistory.key] == nil && document.scenes.contains(where: { meaningful($0.extensions["canonicalChanges"]) }) {
                throw StoryMechanicsError.historicalBaselineUnavailable
            }
            if document.extensions[StoryEditHistory.key] == nil {
            let keptNames = Set(document.scenes.prefix(count).flatMap { array($0.extensions["characters"]).compactMap(object).compactMap { string($0["name"])?.lowercased() } })
            let laterNames = Set(document.scenes.dropFirst(count).flatMap { array($0.extensions["characters"]).compactMap(object).compactMap { string($0["name"])?.lowercased() } })
            copy.authorCast.removeAll { laterNames.contains($0.name.lowercased()) && !keptNames.contains($0.name.lowercased()) }
            var firstSeen: Set<String> = []
            for scene in document.scenes.prefix(count) {
                for row in array(scene.extensions["characters"]).compactMap(object) {
                    guard let raw = string(row["name"]), firstSeen.insert(raw.lowercased()).inserted,
                          let index = copy.authorCast.firstIndex(where: { equalName($0.name, raw) }) else { continue }
                    let identityChanged = ["look", "gender", "age"].contains { field in
                        let existing = field == "age" ? copy.authorCast[index].age : copy.authorCast[index].extensions[field]
                        return row[field] != nil && row[field] != existing
                    }
                    if identityChanged {
                        for field in ["ref", "uploadRef", "refHash"] { copy.authorCast[index].extensions[field] = .string("") }
                    }
                    for field in identityFields.subtracting(["name"]) {
                        if let value = row[field], value != .null, value != .string("") {
                            if field == "age" { copy.authorCast[index].age = value }
                            else { copy.authorCast[index].extensions[field] = value }
                        }
                    }
                }
            }
            }
            while copy.scenes.count > count {
                let removed = copy.scenes.removeLast()
                if try !StoryTurnUndo.restore(from: removed, in: &copy) {
                    if removed.extensions[StoryCanonLedger.undoKey] != nil { StoryCanonLedger.undo(removed, in: &copy) }
                    else if removed.extensions[StoryCanonLedger.deltaKey] != nil || copy.extensions[StoryCanonLedger.key] != nil {
                        throw StoryMechanicsError.historicalBaselineUnavailable
                    }
                }
            }
        }
        copy = try StoryEditHistory.trim(copy, through: count, preserveFrontierMedia: count == document.scenes.count)
        if !copy.scenes.isEmpty { copy.scenes[copy.scenes.count - 1].chosen = nil }
        copy.draft = copy.scenes.isEmpty
        return copy
    }

    static func lockReason(for choice: StoryChoice, state: StoryMechanicsState) -> String? {
        if let id = string(choice.extensions["specialId"]), let status = state.specialStatus,
            !status.available || status.abilityId != id
        {
            return status.reason.isEmpty ? "This Special is unavailable." : status.reason
        }
        guard let raw = choice.requires, raw != .null else { return nil }
        let fallback = string(choice.extensions["lockedReason"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        func locked(_ reason: String = "Not available yet") -> String { (fallback?.isEmpty == false ? fallback : nil) ?? reason }
        guard invalidGate(raw, axes: state.axes) == nil, let gate = object(raw) else { return locked("This choice uses unsupported requirements") }
        if let item = string(gate["item"]) {
            return state.inventory.contains { equalName($0.item, item) } ? nil : locked("You need \(item.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        if let location = string(gate["location"]) { return matchesPlace(state.locationName, location) ? nil : locked("Not the right place") }
        if let time = string(gate["time"]) { return matchesPlace(state.timeOfDay, time) ? nil : locked("Not the right time") }
        let current: JSONValue?
        if let meter = object(gate["meter"]), let name = string(meter["character"]), let axis = string(meter["axis"]) {
            current = state.meterValue(character: name, axis: axis).map(JSONValue.number)
        } else if let name = string(gate["rel"]) {
            current = state.relationships[matchingName(resolveAlias(name, state: state), in: state.relationships)].map(JSONValue.number)
        } else if let name = string(gate["var"]) { current = state.vars[name]?.value }
        else { return locked() }
        guard let current else { return locked() }
        return compare(current, op: string(gate["op"]) ?? "==", target: gate["value"] ?? .null) ? nil : locked()
    }

    /// Model output cannot forge user-authored overrides, ownership, or remote media.
    static func validateGeneratedScene(_ scene: StoryScene, document: StoryDocument? = nil) throws -> StoryScene {
        var result = scene
        result.image = nil
        result.requestId = nil
        result.chosen = nil
        for key in Array(result.extensions.keys) where key.hasPrefix("localInference.turnUndo") || key.hasPrefix("localInference.canonUndo") || key == characterEditsKey || key == "transferPolicy" || key == "provenance" {
            result.extensions.removeValue(forKey: key)
        }
        for field in ["relationshipChanges", "meterChanges", "playerRelationshipChanges", "guardChanges"] {
            if case .array(let entries)? = result.extensions[field] {
                result.extensions[field] = .array(entries.map { value in
                    guard case .object(var row) = value else { return value }
                    row.removeValue(forKey: "cheat"); row.removeValue(forKey: "userAuthored")
                    return .object(row)
                })
            }
        }
        if let version = result.extensions["mechanicsVersion"], number(version) != 2 { throw StoryMechanicsError.invalid("New scenes require mechanics version 2.") }
        result.extensions["mechanicsVersion"] = .number(2)
        for key in Array(result.extensions.keys) where unsupportedSceneFields.contains(key) {
            if meaningful(result.extensions[key]) { throw StoryMechanicsError.invalid("The generated scene contains unsupported \(key).") }
            result.extensions.removeValue(forKey: key)
        }
        for key in result.extensions.keys where !generatedDeltaFields.contains(key) && !["shot", "cameraFocus", "appearance", "protagonistWearing", "protagonistPose", "protagonistExpression"].contains(key) {
            throw StoryMechanicsError.invalid("The generated scene contains an unsupported state field: \(key).")
        }
        if let raw = result.extensions["plotPointsHit"] {
            let known = Set((document?.facts.plotPoints ?? []).compactMap(object).compactMap { string($0["id"]) })
            guard case .array(let ids) = raw, ids.count <= 32, ids.allSatisfy({ string($0).map(known.contains) ?? false }) else { throw StoryMechanicsError.invalid("The narrator reported an unknown plot point.") }
        }
        if let changes = result.extensions["canonChanges"] {
            guard case .array(let rows) = changes, rows.count <= 12 else { throw StoryMechanicsError.invalid("Bible changes need at most 12 entries.") }
            let knownIDs = try document.map { Set(try project(document: $0).bible.map(\.id)) }
            for raw in rows {
                guard let row = object(raw) else { throw StoryMechanicsError.invalid("A bible change is not an object.") }
                if let rawID = row["id"] {
                    guard let id = string(rawID), id.range(of: #"^canon-\d+-(?:\d+|legacy)$"#, options: .regularExpression) != nil,
                          knownIDs.map({ $0.contains(id) }) ?? true else { throw StoryMechanicsError.invalid("A bible update references an unknown entry. New entries must omit id.") }
                } else {
                    guard ["rule", "promise", "event", "fact", "transformation"].contains(string(row["kind"]) ?? ""),
                          nonempty(string(row["text"])) != nil else { throw StoryMechanicsError.invalid("A new bible entry needs a supported kind and text.") }
                }
                if let status = row["status"], !["active", "resolved", "superseded"].contains(string(status) ?? "") { throw StoryMechanicsError.invalid("A bible status is unsupported.") }
            }
        }
        try validateEffects(result, axes: document.map(axisRegistry) ?? builtInAxes, generated: true)
        return result
    }

    /// A bounded prompt projection; saved mechanics/history is never trimmed.
    static func promptProjection(_ state: StoryMechanicsState, maximumBytes: Int = 12 * 1024, relevance: String = "") -> String {
        let profileFields = identityFields.subtracting(["ref", "uploadRef", "portraitRef", "refHash", "characterId", "localInference.characterID", "libraryLabel"]).union(["wearing", "pose", "expression", "present", "inFrame"])
        return StoryNarratorProjection.build(state, profileFields: profileFields, maximumBytes: maximumBytes, relevance: relevance)
    }

    static func string(_ value: JSONValue?) -> String? { if case .string(let v) = value { return v }; return nil }
    static func number(_ value: JSONValue?) -> Double? { if case .number(let v) = value, v.isFinite { return v }; return nil }
    static func object(_ value: JSONValue?) -> [String: JSONValue]? { if case .object(let v) = value { return v }; return nil }
    static func array(_ value: JSONValue?) -> [JSONValue] { if case .array(let v) = value { return v }; return [] }
    static func boolean(_ value: JSONValue?) -> Bool { jsTruthy(value) }

    private static let builtInAxes: [String: StoryMechanicsAxis] = {
        var result: [String: StoryMechanicsAxis] = [:]
        for (key, signed, initial, fairmath) in [
            ("attraction", true, 0.0, true), ("anger", false, 0, true), ("resolve", false, 60, false),
            ("arousal", false, 0, true), ("guard", false, 0, false), ("mood", true, 0, false),
            ("trust", true, 0, false), ("energy", false, 0, true), ("shields", false, 0, true),
        ] { result[key] = .init(signed: signed, defaultValue: initial, fairmath: fairmath, label: key.capitalized) }
        return result
    }()

    private static func axisRegistry(_ document: StoryDocument) -> [String: StoryMechanicsAxis] {
        var axes = builtInAxes
        if let kit = object(document.facts.extensions["kit"]) {
            for raw in array(kit["meters"]).prefix(6) {
                guard let row = object(raw), let key = string(row["key"]), safeKey(key, limit: 24), key != "bond" else { continue }
                let signed = string(row["scale"]) == "signed"
                axes[key] = .init(signed: signed, defaultValue: clamp(number(row["default"]) ?? 0, low: signed ? -100 : 0, high: 100), fairmath: true, label: string(row["label"]) ?? key, narratorHint: string(row["narratorHint"]) ?? "")
            }
        }
        return axes
    }

    private static func seed(_ document: StoryDocument) throws -> StoryMechanicsState {
        var state = StoryMechanicsState(); state.axes = axisRegistry(document); state.protagonistName = document.facts.protagonist
        state.authoredVariableNames = Set(document.authorVars.keys)
        state.vars = document.authorVars.mapValues { variable in
            var copy = variable; copy.value = coerced(variable.value, type: variable.type); return copy
        }
        for member in document.authorCast {
            let name = member.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard safeKey(name, limit: 120) else { continue }
            var fields = member.extensions; fields["name"] = .string(name); fields["present"] = .bool(false)
            if let age = member.age { fields["age"] = age }
            let hasVisualSignal = ["look", "hair", "height", "bodyType", "gender", "breasts"].contains {
                jsTruthy(fields[$0]) && !castText(fields[$0]).isEmpty
            }
            let look = nonempty(castText(fields["look"])) ?? synthesizedCastLook(fields)
            if hasVisualSignal && !look.isEmpty { fields["look"] = .string(look) }
            // Keep every authored row available to the native Cast readout, but
            // mirror web seedCast: age, refs and role alone do not seed social
            // state. Their first recorded effect uses the source's fallback.
            state.characters[name] = fields
            guard hasVisualSignal && !look.isEmpty else { continue }
            if state.relationships[name] == nil { state.relationshipOrder.append(name) }
            state.relationships[name] = clamp(jsNumber(fields["relationship"]) ?? 0, low: -100, high: 100)
            var values: [String: Double] = [:]
            for (axis, value) in member.axes {
                let n = unknownAware.contains(axis) ? number(value) : jsNumber(value)
                if let descriptor = state.axes[axis], let n { values[axis] = clamp(n, low: descriptor.low, high: 100) }
            }
            if !values.isEmpty { state.meters[name] = values }
        }
        for raw in array(document.facts.extensions["inventory"]) {
            if let name = string(raw) { appendInventory(name, desc: "", to: &state) }
            else if let row = object(raw), let name = string(row["item"]) ?? string(row["name"]) { appendInventory(name, desc: string(row["desc"]) ?? "", to: &state) }
        }
        if !document.facts.item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { appendInventory(document.facts.item, desc: "what you carried into this", to: &state) }
        state.inventory = Array(state.inventory.prefix(20)); state.special = document.facts.special
        state.you["look"] = .string(document.facts.protagonistLook)
        state.you["gender"] = .string(document.facts.protagonistGender)
        for field in editableProfileFields {
            let key = "protagonist" + field.prefix(1).uppercased() + field.dropFirst()
            if let value = document.facts.extensions[key] { state.you[field] = value }
        }
        for field in ["wearing", "pose", "expression"] where state.you[field] == nil { state.you[field] = .string("") }
        for row in try StoryEditHistory.startingRelationships(document.facts).compactMap(object) {
            guard let name = string(row["character"]) else { continue }
            applyStartingDirection(row["towardPlayer"], name: name, reverse: false, state: &state)
            applyStartingDirection(row["fromPlayer"], name: name, reverse: true, state: &state)
        }
        return state
    }

    static func resolveAlias(_ raw: String, state: StoryMechanicsState) -> String {
        var current = raw.trimmingCharacters(in: .whitespacesAndNewlines), seen: Set<String> = []
        while !seen.contains(current.lowercased()) {
            seen.insert(current.lowercased())
            guard let key = state.characterAliases.keys.first(where: { equalName($0,current) }), let next = state.characterAliases[key] else { break }
            current = next
        }
        return current
    }
    private static func applyStartingDirection(_ raw: JSONValue?, name: String, reverse: Bool, state: inout StoryMechanicsState) {
        for (axis,value) in object(raw) ?? [:] {
            let target = meterName(name,state:state)
            if reverse {
                applyDirected([.object(["character":.string(target),"axis":.string(axis),"op":.string(value == .null ? "clear":"set"),"value":value])],scopes:false,to:&state)
            } else if axis == "bond" {
                let key = matchingName(target,in:state.relationships)
                if value == .null {
                    state.relationships.removeValue(forKey: key);
                    state.relationshipOrder.removeAll { equalName($0, key) }
                } else if let n = number(value) {
                    if state.relationships[key] == nil { state.relationshipOrder.append(key) };
                    state.relationships[key] = clamp(n, low: -100, high: 100)
                }
            } else if value == .null { state.meters[target]?.removeValue(forKey:axis);state.meterLabels[target]?.removeValue(forKey:axis) }
            else if let n = number(value), let descriptor = state.axes[axis] { state.meters[target,default:[:]][axis] = clamp(n,low:descriptor.low,high:100) }
        }
    }
    private static func renameHistoryCharacter(_ from: String, to: String, state: inout StoryMechanicsState) throws {
        let old = resolveAlias(from,state:state)
        func move<T>(_ bag: inout [String:T]) throws {
            guard let key = bag.keys.first(where:{equalName($0,old)}), key != to else { return }
            guard !bag.keys.contains(where:{equalName($0,to) && $0 != key}) else { throw StoryMechanicsError.invalid("An edit rename conflicts with the live cast.") }
            bag[to] = bag.removeValue(forKey:key)
        }
        try move(&state.characters);try move(&state.relationships);try move(&state.meters);try move(&state.meterLabels)
        try move(&state.playerRelationships);try move(&state.guardScopes);try move(&state.clearedIdentityFields)
        let prior = state
        for key in state.characterAliases.keys where equalName(resolveAlias(key,state:prior),old) { state.characterAliases[key] = to }
        for key in state.characterAliases.keys where equalName(key,to) { state.characterAliases.removeValue(forKey:key) }
        if from != to { state.characterAliases[from] = to }
        state.relationshipOrder = state.relationshipOrder.map { equalName($0,old) ? to : $0 }
        if state.invalidatedPortraits.remove(old) != nil { state.invalidatedPortraits.insert(to) }
        if state.characters[to]?["name"] != nil { state.characters[to]?["name"] = .string(to) }
    }
    private static func applyHistoryBoundary(_ document: StoryDocument, afterScene: Int, effective: inout StoryDocument, state: inout StoryMechanicsState) throws {
        for raw in StoryEditHistory.events(document,afterScene:afterScene) {
            guard let event = object(raw), let effects = object(event["effects"]) else { throw StoryContractRuntime.unavailable }
            if let lifecycle = state.plotLifecycle { effective.facts.plotPoints = lifecycle }
            effective.facts = try StoryEditHistory.boundaryFacts(effective.facts,event:raw)
            state.authoredFacts = effective.facts;state.axes = axisRegistry(effective);state.protagonistName = effective.facts.protagonist
            if state.plotLifecycle != nil { state.plotLifecycle = effective.facts.plotPoints }
            for rename in array(effects["renames"]).compactMap(object) {
                if let from=string(rename["from"]),let to=string(rename["to"]) { try renameHistoryCharacter(from,to:to,state:&state) }
            }
            if !array(effects["addedCast"]).isEmpty {
                var additions = effective; additions.authorCast = try StoryContractRuntime.decode(effects["addedCast"] ?? .array([]));additions.authorVars=[:]
                additions.facts.extensions.removeValue(forKey:"startingRelationships")
                let seeded = try seed(additions)
                for (name,member) in seeded.characters where state.characters[name] == nil { state.characters[name]=member;state.relationships[name]=seeded.relationships[name];state.meters[name]=seeded.meters[name] }
            }
            for row in array(effects["relationships"]).compactMap(object) {
                guard let rawName=string(row["character"]) else { continue };let name=meterName(rawName,state:state)
                if let bond=object(row["bond"]) { applyStartingDirection(.object(["bond":string(bond["op"]) == "clear" ? .null : bond["value"] ?? .null]),name:name,reverse:false,state:&state) }
                let axes=object(row["axes"]) ?? [:];var values=object(axes["set"]) ?? [:]
                for axis in array(axes["clear"]).compactMap(string) { values[axis] = .null };applyStartingDirection(.object(values),name:name,reverse:false,state:&state)
                let reverse=object(row["fromPlayer"]) ?? [:];var player=object(reverse["set"]) ?? [:]
                for axis in array(reverse["clear"]).compactMap(string) { player[axis] = .null };applyStartingDirection(.object(player),name:name,reverse:true,state:&state)
                let topics = object(row["guardScopes"]) ?? [:]; var guards: [JSONValue] = []
                for (scope, value) in object(topics["set"]) ?? [:] {
                    guards.append(
                        .object([
                            "character": .string(name), "scope": .string(scope), "op": .string("set"), "value": value,
                        ]))
                }
                for scope in array(topics["clear"]).compactMap(string) {
                    guards.append(
                        .object(["character": .string(name), "scope": .string(scope), "op": .string("clear")]))
                }
                applyDirected(guards, scopes: true, to: &state)
            }
            applyCharacterEdits(effects["profiles"],to:&state)
            let variables=object(effects["variables"]) ?? [:], values=object(variables["values"]) ?? [:]
            for name in array(variables["remove"]).compactMap(string) where state.authoredVariableNames.contains(name) { state.vars.removeValue(forKey:name);state.authoredVariableNames.remove(name) }
            for (name,rawDefinition) in object(variables["definitions"]) ?? [:] {
                var definition:StoryAuthorVariable = try StoryContractRuntime.decode(rawDefinition)
                if let changed=values[name] { definition.value=coerced(changed,type:definition.type) }
                else if let prior=state.vars[name] { definition.value=prior.value }
                state.vars[name]=definition;state.authoredVariableNames.insert(name)
            }
            for row in array(effects["inventoryChanges"]).compactMap(object) {
                guard let item=string(row["item"]) else { continue }
                if string(row["op"]) == "remove" {state.inventory.removeAll{equalName($0.item,item)}}else{appendInventory(item,desc:string(row["desc"]) ?? "",to:&state)}
            }
            if effects["specialChanged"] == .bool(true) { state.special=effective.facts.special }
            state.historyRevision=string(event["id"])
        }
    }

    private static func synthesizedCastLook(_ fields: [String: JSONValue]) -> String {
        if jsTruthy(fields["look"]), let look = nonempty(castText(fields["look"])) { return look }
        var parts: [String] = []
        if jsTruthy(fields["gender"]) { parts.append(castText(fields["gender"])) }
        if let age = fields["age"], age != .null, !castText(age).isEmpty { parts.append(castText(age) + " years old") }
        if jsTruthy(fields["height"]) { parts.append(castText(fields["height"])) }
        if jsTruthy(fields["hair"]) { parts.append(castText(fields["hair"]) + " hair") }
        if jsTruthy(fields["bodyType"]) { parts.append(castText(fields["bodyType"]) + " build") }
        if jsTruthy(fields["breasts"]) { parts.append(castText(fields["breasts"]) + " breasts") }
        return parts.joined(separator: ", ")
    }

    /// Source cast helpers use String(value).trim(), independently of numeric
    /// coercion. In particular an age-only row can synthesize a description
    /// without satisfying the separate visual-signal admission check.
    private static func castText(_ value: JSONValue?) -> String {
        func text(_ value: JSONValue?) -> String {
            switch value {
            case nil, .null: return ""
            case .string(let value): return value
            case .bool(let value): return value ? "true" : "false"
            case .number:
                guard let value, let data = try? JSONEncoder().encode(value) else { return "" }
                return String(decoding: data, as: UTF8.self)
            case .array(let values): return values.map { text($0) }.joined(separator: ",")
            case .object: return "[object Object]"
            }
        }
        return text(value).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func apply(_ scene: StoryScene, number sceneNumber: Int, to state: inout StoryMechanicsState) {
        let ext = scene.extensions
        if let period = string(ext["period"]), ["morning", "afternoon", "evening", "night"].contains(period) { state.period = period }
        else if let time = string(ext["timeOfDay"]) { state.period = StoryAutomationCompatibility.period(time) ?? state.period }
        if let setting = string(ext["setting"]), !setting.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { state.setting = setting.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let raw = string(ext["locationName"]), !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let incoming = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let canonical = canonicalPlace(incoming, current: state.locationName, known: Array(state.places.keys).sorted())
            if let desc = string(ext["setting"]), !desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                state.setting = desc.trimmingCharacters(in: .whitespacesAndNewlines)
                if state.places[canonical] == nil { state.placeOrder.append(canonical) }
                state.places[canonical] = state.setting
            } else if !samePlace(state.locationName, canonical) { state.setting = state.places[canonical] ?? "" }
            state.locationName = canonical
            while state.places.count > 12, !state.placeOrder.isEmpty {
                let oldest = state.placeOrder.removeFirst()
                if oldest != canonical { state.places.removeValue(forKey: oldest) }
            }
        }
        if let time = string(ext["timeOfDay"]), !time.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { state.timeOfDay = time.trimmingCharacters(in: .whitespacesAndNewlines) }
        applyCharacters(array(ext["characters"]), to: &state)
        StoryCanonicalChanges.apply(ext["canonicalChanges"],to:&state)
        let priorYou = state.you; let overlay = object(ext["you"]) ?? [:]
        if overlay["wearing"] == .null { state.you["wearing"] = .string("") }
        else { state.you["wearing"] = .string(nonempty(string(overlay["wearing"])) ?? nonempty(string(ext["protagonistWearing"])) ?? string(priorYou["wearing"]) ?? "") }
        state.you["pose"] = .string(string(overlay["pose"]) ?? string(ext["protagonistPose"]) ?? "")
        state.you["expression"] = .string(string(overlay["expression"]) ?? string(ext["protagonistExpression"]) ?? "")
        for row in array(ext["inventoryChanges"]).compactMap(object) {
            guard let name = string(row["item"]), !name.isEmpty else { continue }
            if string(row["op"]) == "remove" { state.inventory.removeAll { equalName($0.item, name) } }
            else { appendInventory(name, desc: string(row["desc"]) ?? "", to: &state) }
        }
        if state.inventory.count > 20 { state.inventory = Array(state.inventory.suffix(20)) }
        for change in scene.stateChanges {
            guard safeKey(change.name, limit: 160) else { continue }
            if var existing = state.vars[change.name] {
                if change.op == "add", existing.type == .stat { existing.value = .number((jsNumber(existing.value) ?? 0) + (jsNumber(change.value) ?? 0)) }
                else { existing.value = coerced(change.value, type: existing.type) }
                state.vars[change.name] = existing
            } else {
                let type = change.type ?? (number(change.value) != nil ? .stat : .flag)
                state.vars[change.name] = .init(type: type, value: coerced(change.value, type: type), desc: change.name)
            }
        }
        for row in array(ext["specialChanges"]).compactMap(object) {
            if string(row["op"]) == "remove" { state.special = nil }
            else if string(row["op"]) == "set", let label = nonempty(string(row["label"])) {
                var special = object(state.special) ?? [:];
                for (key, value) in row where key != "op" { special[key] = value }; special["label"] = .string(label);
                special["desc"] = row["desc"] ?? .string(""); state.special = .object(special)
            }
        }
        let responsive = (number(ext["mechanicsVersion"]) ?? 1) >= 2
        applyBonds(array(ext["relationshipChanges"]), responsive: responsive, to: &state)
        applyMeters(array(ext["meterChanges"]), responsive: responsive, to: &state)
        applyDirected(array(ext["playerRelationshipChanges"]), scopes: false, to: &state)
        applyDirected(array(ext["guardChanges"]), scopes: true, to: &state)
        applyCharacterEdits(ext[characterEditsKey], to: &state)
        applyBible(scene, sceneNumber: sceneNumber, to: &state)
        if let encounter = object(ext["encounter"]), let id = string(encounter["id"]), !id.isEmpty {
            state.encounterLog[id, default: 0] += 1; state.pendingAmbient = string(encounter["guidance"]) ?? ""
        } else { state.pendingAmbient = "" }
        state.sceneCount = sceneNumber
    }

    private static func applyCharacters(_ values: [JSONValue], to state: inout StoryMechanicsState) {
        var listed: Set<String> = []
        for row in values.compactMap(object) {
            guard let raw = string(row["name"]), safeKey(raw, limit: 120) else { continue }
            let name = matchingName(resolveAlias(raw, state: state), in: state.characters)
            listed.insert(name); var prior = state.characters[name] ?? ["name": .string(name)]
            for field in identityFields.subtracting(["name", "ref", "uploadRef", "refHash"]) {
                if !(state.clearedIdentityFields[name] ?? []).contains(field), prior[field] == nil || prior[field] == .string("") {
                    if let value = row[field], value != .null, value != .string("") { prior[field] = value }
                }
            }
            // A stamped identity may deliberately have no portrait after an edit.
            // Old scene references must not resurrect that invalidated portrait.
            if state.invalidatedPortraits.contains(name) || nonempty(string(prior["refHash"])) != nil {
                prior["ref"] = .string(string(prior["ref"]) ?? "")
                prior["uploadRef"] = .string(string(prior["uploadRef"]) ?? "")
            } else {
                prior["ref"] = .string(nonempty(string(row["ref"])) ?? string(prior["ref"]) ?? "")
                if !(state.clearedIdentityFields[name] ?? []).contains("uploadRef") {
                    prior["uploadRef"] = .string(nonempty(string(prior["uploadRef"])) ?? string(row["uploadRef"]) ?? "")
                }
            }
            prior["wearing"] = .string(nonempty(string(row["wearing"])) ?? string(prior["wearing"]) ?? "")
            prior["pose"] = .string(string(row["pose"]) ?? ""); prior["expression"] = .string(string(row["expression"]) ?? "")
            prior["present"] = .bool(row["present"] != .bool(false)); prior["inFrame"] = .bool(row["inFrame"] != .bool(false))
            state.characters[name] = prior
        }
        for name in state.characters.keys where !listed.contains(name) { state.characters[name]?["present"] = .bool(false) }
    }

    private static func applyBonds(_ values: [JSONValue], responsive: Bool, to state: inout StoryMechanicsState) {
        var grouped: [String: [[String: JSONValue]]] = [:]; var order: [String] = []
        for row in values.compactMap(object) {
            guard let raw = string(row["character"]), safeKey(raw, limit: 120) else { continue }
            let name = matchingName(resolveAlias(raw, state: state), in: state.relationships)
            if grouped[name] == nil { order.append(name); grouped[name] = [] }; grouped[name]?.append(row)
        }
        for name in order {
            if state.relationships[name] == nil { state.relationshipOrder.append(name) }
            let start = state.relationships[name] ?? 30; var current = start; var major = false; var cheat = false
            for row in grouped[name] ?? [] {
                guard let value = jsNumber(row["value"]) else { continue }
                if string(row["op"]) == "add" { current = responsive ? current + value : fairmath(current, delta: value, low: -100, high: 100) }
                else { current = value }
                major = major || boolean(row["major"]); cheat = cheat || boolean(row["cheat"])
            }
            if major && !cheat && abs(current - start) < 12 { major = false }
            let limit = major ? 18.0 : 8.0
            state.relationships[name] = clamp(cheat ? current : start + clamp(current - start, low: -limit, high: limit), low: -100, high: 100)
        }
        // Mirror the web cap without removing present people. Sorted fallback is deterministic.
        if state.relationships.count > 16 {
            for name in state.relationshipOrder where state.relationships.count > 16 && state.characters[name]?["present"] != .bool(true) { state.relationships.removeValue(forKey: name) }
            state.relationshipOrder.removeAll { state.relationships[$0] == nil }
        }
    }

    private static func applyMeters(_ values: [JSONValue], responsive: Bool, to state: inout StoryMechanicsState) {
        var grouped: [String: [[String: JSONValue]]] = [:]; var order: [String] = []
        for row in values.compactMap(object) {
            guard let rawName = string(row["character"]), safeKey(rawName, limit: 120) else { continue }
            guard let axis = effectAxis(row, axes: state.axes) else { continue }
            let name = meterName(rawName, state: state); let group = name + "\0" + axis
            if grouped[group] == nil { grouped[group] = []; order.append(group) }; grouped[group]?.append(row)
        }
        for group in order {
            let components = group.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard components.count == 2, let axis = state.axes[components[1]] else { continue }
            let name = components[0], key = components[1]
            var bag = state.meters[name] ?? [:]; var labels = state.meterLabels[name] ?? [:]
            let start = bag[key] ?? axis.defaultValue, priorEngaged = bag[key] != nil
            var current = start, engaged = priorEngaged, touched = false, cleared = false, cheat = false
            for row in grouped[group] ?? [] {
                let op = string(row["op"])?.lowercased() ?? "set"
                if ["clear", "remove"].contains(op) {
                    bag.removeValue(forKey: key); labels.removeValue(forKey: key); current = axis.defaultValue
                    engaged = false; touched = true; cleared = true; continue
                }
                if unknownAware.contains(key), number(row["value"]) == nil { continue }
                guard let value = jsNumber(row["value"]) else { continue }
                var next: Double
                if op == "add" {
                    if unknownAware.contains(key) && !engaged { continue }
                    next = axis.fairmath && !responsive ? fairmath(current, delta: value, low: axis.low, high: 100) : current + value
                } else {
                    next = value
                    if !boolean(row["cheat"]) && priorEngaged && !cleared {
                        let limit = key == "arousal" ? 40.0 : 28.0; next = current + clamp(next - current, low: -limit, high: limit)
                    }
                }
                if next.isFinite { current = next }; engaged = true; touched = true; cleared = false
                cheat = cheat || boolean(row["cheat"])
                if let label = nonempty(string(row["label"])) { labels[key] = String(label.prefix(40)) }
                else if labels[key] == nil, let rawAxis = string(row["axisRaw"]) ?? string(row["axis"]), rawAxis.lowercased() != key {
                    labels[key] = String(rawAxis.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").capitalized.prefix(40))
                }
            }
            if unknownAware.contains(key) && !touched { continue }
            if !cleared {
                if key == "resolve", !cheat, start >= 50, current < start { current = max(current, start - 20) }
                bag[key] = clamp(current, low: axis.low, high: 100)
            }
            state.meters[name] = bag; state.meterLabels[name] = labels
        }
    }

    private static func applyDirected(_ values: [JSONValue], scopes: Bool, to state: inout StoryMechanicsState) {
        var map = scopes ? state.guardScopes : state.playerRelationships
        for row in values.compactMap(object) {
            guard let rawName = string(row["character"]), safeKey(rawName, limit: 120), let op = string(row["op"]), ["set", "add", "clear"].contains(op) else { continue }
            let name = meterName(rawName, state: state); var bag = map[name] ?? [:]
            guard let rawField = string(row[scopes ? "scope" : "axis"]), safeKey(rawField, limit: scopes ? 60 : 20) else { continue }
            let field = scopes ? matchingName(rawField, in: bag) : rawField.lowercased()
            if !scopes && !["bond", "trust", "attraction"].contains(field) { continue }
            if op == "clear" { bag.removeValue(forKey: field) }
            else if let value = number(row["value"]) {
                if op == "add" && bag[field] == nil { continue }
                if scopes && bag[field] == nil && bag.count >= 16 { continue }
                bag[field] = clamp(op == "add" ? (bag[field] ?? 0) + value : value, low: scopes ? 0 : -100, high: 100)
            }
            if bag.isEmpty { map.removeValue(forKey: name) } else { map[name] = bag }
        }
        if scopes { state.guardScopes = map } else { state.playerRelationships = map }
    }

    private static func applyCharacterEdits(_ value: JSONValue?, to state: inout StoryMechanicsState) {
        guard let envelope = object(value), number(envelope["version"]) == 1 else { return }
        for edit in array(envelope["edits"]).compactMap(object) {
            guard let source = string(edit["sourceName"]) else { continue }
            let name = matchingName(resolveAlias(source, state: state), in: state.characters)
            let player = meterName(source, state: state) == "__you__"
            let effectiveName = player ? "__you__" : name
            guard var fields = player ? state.you : state.characters[name] else { continue }
            let existingID = player ? "__you__" : string(fields["localInference.characterID"]) ?? string(fields["characterId"]) ?? string(fields["id"])
            if let suppliedID = string(edit["characterID"]), let existingID, suppliedID != existingID { continue }
            let writes = object(edit["set"]) ?? [:], clears = array(edit["clear"]).compactMap(string)
            let visualFields = Set(StoryCharacterEditPolicy.visualFields)
            let appearanceChanged = visualFields.contains { key in
                (writes[key] != nil && writes[key] != fields[key]) || (clears.contains(key) && fields[key] != nil)
            }
            var cleared = state.clearedIdentityFields[effectiveName] ?? []
            for (key, value) in writes where editableProfileFields.contains(key) { fields[key] = value; cleared.remove(key) }
            for key in clears where editableProfileFields.contains(key) {
                fields[key] = .string("")
                if !["wearing", "pose", "expression"].contains(key) { cleared.insert(key) }
            }
            if appearanceChanged || clears.contains("ref") {
                state.invalidatedPortraits.insert(effectiveName); fields["ref"] = .string("")
            }
            if !clears.contains("ref"), let replacement = nonempty(string(writes["ref"])) {
                fields["ref"] = .string(replacement); state.invalidatedPortraits.remove(effectiveName)
            }
            state.clearedIdentityFields[effectiveName] = cleared
            if player { state.you = fields } else { state.characters[name] = fields }
        }
    }

    private static func applyBible(_ scene: StoryScene, sceneNumber: Int, to state: inout StoryMechanicsState) {
        guard case .array(let changes)? = scene.extensions["canonChanges"] else {
            if let text = nonempty(string(scene.extensions["continuitySummary"])) {
                state.bible.append(.init(id: "canon-\(sceneNumber)-legacy", kind: "event", text: text, status: "active", subjects: [], sourceScene: sceneNumber, updatedScene: sceneNumber, legacy: true))
            }
            return
        }
        let kinds: Set<String> = ["rule", "promise", "event", "fact", "transformation"], statuses: Set<String> = ["active", "resolved", "superseded"]
        for (offset, raw) in changes.prefix(12).enumerated() {
            guard let row = object(raw) else { continue }
            if let status = string(row["status"]), !statuses.contains(status) { continue }
            let text = String((nonempty(string(row["text"])) ?? "").prefix(600))
            let subjects = Array(array(row["subjects"]).compactMap(string).map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)) }.filter { !$0.isEmpty }.uniqued().prefix(6))
            if let id = nonempty(string(row["id"])) {
                guard id.range(of: #"^canon-\d+-(?:\d+|legacy)$"#, options: .regularExpression) != nil, id.count <= 80,
                      let index = state.bible.firstIndex(where: { $0.id == id }) else { continue }
                if !text.isEmpty { state.bible[index].text = text }
                if let status = string(row["status"]), statuses.contains(status) { state.bible[index].status = status }
                if row["subjects"] != nil { state.bible[index].subjects = subjects }
                state.bible[index].updatedScene = sceneNumber
            } else if let kind = string(row["kind"]), kinds.contains(kind), !text.isEmpty {
                guard !state.bible.contains(where: { $0.kind == kind && $0.text.lowercased() == text.lowercased() }) else { continue }
                let status = string(row["status"]) ?? "active"; guard statuses.contains(status) else { continue }
                state.bible.append(.init(id: "canon-\(sceneNumber)-\(offset + 1)", kind: kind, text: text, status: status, subjects: subjects, sourceScene: sceneNumber, updatedScene: sceneNumber))
            }
        }
    }

    private static func validateEffects(_ scene: StoryScene, axes: [String: StoryMechanicsAxis], generated: Bool) throws {
        if let changes=scene.extensions["canonicalChanges"] {try StoryCanonicalChanges.validate(changes)}
        try StoryRuntimeEffects.validate(scene, axes:Set(axes.keys), generated:generated)
        for change in scene.stateChanges {
            if generated && StoryAutomation.reserved(change.name) { throw StoryMechanicsError.invalid("The narrator cannot write engine-owned achievement or ending flags.") }
            guard safeKey(change.name, limit: 160), ["set", "add"].contains(change.op), finite(change.value) else { throw StoryMechanicsError.invalid("A variable effect is invalid.") }
        }
        for field in ["relationshipChanges", "meterChanges", "playerRelationshipChanges", "guardChanges", "inventoryChanges", "specialChanges", "characters", "canonChanges"] {
            guard let raw = scene.extensions[field] else { continue }
            guard case .array(let values) = raw else { throw StoryMechanicsError.invalid("\(field) must be an array.") }
            for raw in values {
                guard let row = object(raw) else { throw StoryMechanicsError.invalid("A \(field) entry is invalid.") }
                if generated {
                    let allowedKeys: Set<String>
                    switch field {
                    case "relationshipChanges": allowedKeys = ["character", "op", "value", "major"]
                    case "meterChanges": allowedKeys = ["character", "axis", "axisRaw", "op", "value", "label"]
                    case "playerRelationshipChanges": allowedKeys = ["character", "axis", "op", "value"]
                    case "guardChanges": allowedKeys = ["character", "scope", "op", "value"]
                    case "inventoryChanges": allowedKeys = ["item", "op", "desc"]
                    case "specialChanges": allowedKeys = ["op", "label", "desc"]
                    case "canonChanges": allowedKeys = ["kind", "text", "id", "status", "subjects"]
                    default: allowedKeys = identityFields.subtracting(["ref", "uploadRef", "portraitRef", "refHash", "characterId", "localInference.characterID"]).union(["wearing", "pose", "expression", "present", "inFrame"])
                    }
                    guard Set(row.keys).isSubset(of: allowedKeys) else { throw StoryMechanicsError.invalid("A generated \(field) entry contains unsupported fields.") }
                }
                if ["relationshipChanges", "meterChanges", "playerRelationshipChanges", "guardChanges"].contains(field) {
                    guard let name = string(row["character"]), safeKey(name, limit: 120) else { throw StoryMechanicsError.invalid("A social effect has no usable character.") }
                    let op = string(row["op"]) ?? "set"
                    let allowed = field == "relationshipChanges" ? ["set", "add"] : field == "meterChanges" ? ["set", "add", "clear", "remove"] : ["set", "add", "clear"]
                    guard allowed.contains(op) else { throw StoryMechanicsError.invalid("A social effect uses an unsupported operation.") }
                    if !["clear", "remove"].contains(op), number(row["value"]) == nil { throw StoryMechanicsError.invalid("A social effect needs a finite numeric value.") }
                    if field == "meterChanges", effectAxis(row, axes: axes) == nil { throw StoryMechanicsError.invalid("An effect uses an unknown character meter.") }
                    if field == "playerRelationshipChanges" { guard let axis = string(row["axis"]), ["bond", "trust", "attraction"].contains(axis.lowercased()) else { throw StoryMechanicsError.invalid("A reverse relationship axis is unsupported.") } }
                    if field == "guardChanges" { guard let scope = string(row["scope"]), safeKey(scope, limit: 60) else { throw StoryMechanicsError.invalid("A Guard topic is invalid.") } }
                } else if field == "inventoryChanges" {
                    guard let item = string(row["item"]), safeKey(item, limit: 200), ["add", "remove"].contains(string(row["op"]) ?? "add") else { throw StoryMechanicsError.invalid("An inventory effect is invalid.") }
                } else if field == "specialChanges" {
                    guard let op = string(row["op"]), ["set", "remove"].contains(op), op == "remove" || nonempty(string(row["label"])) != nil else { throw StoryMechanicsError.invalid("A signature effect is invalid.") }
                    if op == "set" {
                        var special = row; special.removeValue(forKey: "op");
                        try StorySpecial.validate(.object(special))
                    }
                } else if field == "characters" {
                    guard let name = string(row["name"]), safeKey(name, limit: 120) else { throw StoryMechanicsError.invalid("A scene character is invalid.") }
                    if generated && ["ref", "uploadRef", "liveRef", "portraitRef"].contains(where: { row[$0] != nil }) { throw StoryMechanicsError.invalid("A model cannot assign portrait files.") }
                }
            }
        }
        if let edits = scene.extensions[characterEditsKey] {
            guard let envelope = object(edits), number(envelope["version"]) == 1,
                  case .array(let entries)? = envelope["edits"], entries.count <= 32,
                  entries.allSatisfy({ object($0) != nil }) else { throw StoryMechanicsError.invalid("The character-edit version or edits are unsupported.") }
            for row in entries.compactMap(object) {
                guard let name = string(row["sourceName"]), safeKey(name, limit: 120), string(row["characterID"]) != nil,
                      (object(row["set"]) ?? [:]).keys.allSatisfy({ editableProfileFields.contains($0) }),
                      (object(row["set"]) ?? [:]).values.allSatisfy({ string($0) != nil || number($0) != nil || $0 == .null }),
                      (row["set"] == nil || object(row["set"]) != nil),
                      (row["clear"] == nil || { if case .array = row["clear"] { return true }; return false }()),
                      array(row["clear"]).allSatisfy({ string($0).map(editableProfileFields.contains) ?? false }) else { throw StoryMechanicsError.invalid("A recorded character edit is invalid.") }
            }
        }
        for field in ["locationName", "setting", "timeOfDay", "continuitySummary", "storylineSummary"] {
            if let value = scene.extensions[field], value != .null, string(value) == nil { throw StoryMechanicsError.invalid("The \(field) field must be text.") }
        }
        if let raw = scene.extensions["you"] {
            guard let player = object(raw) else { throw StoryMechanicsError.invalid("The player overlay is invalid.") }
            if generated {
                guard Set(player.keys).isSubset(of: ["wearing", "pose", "expression"]),
                      player.allSatisfy({ key, value in string(value) != nil || (key == "wearing" && value == .null) }) else { throw StoryMechanicsError.invalid("A generated player overlay contains unsupported fields.") }
            }
        }
        for choice in scene.choices {
            if let reason = invalidGate(choice.requires, axes: axes) { throw StoryMechanicsError.invalid(reason) }
            try StoryChoiceContracts.validate(choice, axes: Set(axes.keys))
        }
    }

    private static func invalidGate(_ raw: JSONValue?, axes: [String: StoryMechanicsAxis]) -> String? {
        guard let raw, raw != .null else { return nil }
        guard let gate = object(raw) else { return "A choice requirement is not an object." }
        let selectors = ["var", "rel", "meter", "item", "location", "time"].filter { gate[$0] != nil }
        guard selectors.count == 1, Set(gate.keys).isSubset(of: Set(selectors + ["op", "value"])) else { return "A choice has unsupported or ambiguous requirements." }
        if let op = string(gate["op"]), ![">=", ">", "<=", "<", "==", "is"].contains(op) { return "A choice uses an unsupported comparison." }
        if let meter = object(gate["meter"]) {
            guard Set(meter.keys) == ["character", "axis"], let name = string(meter["character"]), safeKey(name, limit: 120), let axis = string(meter["axis"]), axes[axis] != nil else { return "A choice refers to an unknown character meter." }
        } else if selectors[0] == "meter" { return "A character-meter requirement is malformed." }
        else if let value = string(gate[selectors[0]]), safeKey(value, limit: 200) {} else { return "A choice requirement has an invalid identifier." }
        if ["var", "rel", "meter"].contains(selectors[0]) {
            guard let target = gate["value"] else { return "A comparison has no target value." }
            switch target {
            case .object, .array, .null: return "A comparison target is not a supported scalar."
            case .number(let value) where !value.isFinite: return "A comparison target must be finite."
            default: break
            }
        }
        return nil
    }

    static func meterName(_ raw: String, state: StoryMechanicsState) -> String {
        let name = resolveAlias(raw, state: state)
        if ["__you__", "you", "player", "protagonist", state.protagonistName.lowercased()].contains(name.lowercased()) { return "__you__" }
        let existing = matchingName(name, in: state.meters)
        if state.meters[existing] != nil { return existing }
        return matchingName(name, in: state.relationships)
    }
    private static func matchingName<T>(_ raw: String, in values: [String: T]) -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return values[name] != nil ? name : values.keys.sorted().first(where: { equalName($0, name) }) ?? name
    }
    private static func effectAxis(_ row: [String: JSONValue], axes: [String: StoryMechanicsAxis]) -> String? {
        for raw in [string(row["axis"]), string(row["axisRaw"])].compactMap({ $0 }) {
            let key = canonicalAxis(raw)
            if axes[key] != nil { return key }
        }
        return nil
    }
    private static func canonicalAxis(_ key: String) -> String {
        let aliases = ["control": "arousal", "edge": "arousal", "climax": "arousal", "orgasm": "arousal", "heat": "arousal", "will": "resolve", "strength": "energy", "power": "energy", "stamina": "energy", "shield": "shields", "ward": "shields", "barrier": "shields"]
        return aliases[key.lowercased()] ?? key.lowercased()
    }
    private static func safeKey(_ key: String, limit: Int) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count <= limit && !["__proto__", "constructor", "prototype", "tostring", "valueof", "hasownproperty"].contains(trimmed.lowercased()) && !trimmed.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
    }
    private static func meaningful(_ value: JSONValue?) -> Bool {
        guard let value, value != .null else { return false }
        switch value { case .array(let a): return !a.isEmpty; case .object(let o): return !o.isEmpty; case .string(let s): return !s.isEmpty; case .bool(let b): return b; default: return true }
    }
    private static func finite(_ value: JSONValue) -> Bool {
        switch value { case .number(let n): return n.isFinite; case .array(let a): return a.allSatisfy(finite); case .object(let d): return d.values.allSatisfy(finite); default: return true }
    }
    private static func jsNumber(_ value: JSONValue?) -> Double? {
        switch value {
        case .number(let n): return n.isFinite ? n : nil
        case .bool(let b): return b ? 1 : 0
        case .null: return 0
        case .string(let s): if s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return 0 }; return Double(s).flatMap { $0.isFinite ? $0 : nil }
        default: return nil
        }
    }
    private static func jsTruthy(_ value: JSONValue?) -> Bool {
        switch value { case nil, .null: false; case .bool(let b): b; case .number(let n): n != 0 && n.isFinite; case .string(let s): !s.isEmpty; default: true }
    }
    private static func coerced(_ value: JSONValue, type: StoryAuthorVariable.Kind) -> JSONValue {
        if type == .stat { return .number(jsNumber(value) ?? 0) }
        if let text = string(value) { return .bool(!["", "false", "0", "no", "off"].contains(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())) }
        return .bool(jsTruthy(value))
    }
    private static func compare(_ current: JSONValue, op: String, target: JSONValue) -> Bool {
        if op == "is" { return jsTruthy(current) == jsTruthy(target) }
        if op == "==" && current == target { return true }
        guard let a = jsNumber(current), let b = jsNumber(target) else { return false }
        switch op { case ">=": return a >= b; case ">": return a > b; case "<=": return a <= b; case "<": return a < b; default: return a == b }
    }
    private static func clamp(_ value: Double, low: Double, high: Double) -> Double { min(high, max(low, value)) }
    private static func fairmath(_ current: Double, delta: Double, low: Double, high: Double) -> Double { floor(current + delta * ((delta > 0 ? high - current : current - low) / (high - low)) + 0.5) }
    private static func nonempty(_ value: String?) -> String? { value.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.trimmingCharacters(in: .whitespacesAndNewlines) } }
    private static func equalName(_ a: String, _ b: String) -> Bool { a.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == b.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private static func matchesPlace(_ a: String, _ b: String) -> Bool { let a = a.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), b = b.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(); return !a.isEmpty && !b.isEmpty && (a == b || a.contains(b) || b.contains(a)) }
    private static func canonicalPlace(_ incoming: String, current: String, known: [String]) -> String {
        if samePlace(incoming, current) { return current }
        if let a = placeTokens(current).last, let b = placeTokens(incoming).last, relatedPlaceTokens(a, b) { return current }
        return known.first(where: { samePlace($0, incoming) }) ?? incoming
    }
    private static func normalizedPlace(_ value: String) -> String {
        value.lowercased().replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "^(a|an|the)\\s+", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func samePlace(_ a: String, _ b: String) -> Bool {
        if !normalizedPlace(a).isEmpty && normalizedPlace(a) == normalizedPlace(b) { return true }
        let x = placeTokens(a), y = placeTokens(b)
        guard !x.isEmpty, !y.isEmpty, let headA = x.last, let headB = y.last, relatedPlaceTokens(headA, headB) else { return false }
        let small = x.count <= y.count ? x : y, large = x.count <= y.count ? y : x
        var overlap = Set(x).filter { Set(y).contains($0) }.count
        if overlap == 0 { overlap = x.filter { a in y.contains(where: { relatedPlaceTokens(a, $0) }) }.count }
        let union = Set(x).count + Set(y).count - overlap
        return (union > 0 && Double(overlap) / Double(union) >= 0.5) || (small.allSatisfy { a in large.contains(where: { relatedPlaceTokens(a, $0) }) } && (small.count >= 2 || large.count <= 2))
    }
    private static func placeTokens(_ label: String) -> [String] {
        let folded = normalizedPlace(label)
        let stop: Set<String> = ["her", "his", "their", "your", "our", "my", "old", "new", "this", "that", "some", "any"]
        return folded.split(separator: " ").map(String.init).filter { $0.count >= 3 && !stop.contains($0) }
    }
    private static func relatedPlaceTokens(_ a: String, _ b: String) -> Bool { a == b || (min(a.count, b.count) >= 3 && (a.hasPrefix(b) || b.hasPrefix(a))) }
    private static func appendInventory(_ item: String, desc: String, to state: inout StoryMechanicsState) { let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines); guard !trimmed.isEmpty, !state.inventory.contains(where: { equalName($0.item, trimmed) }) else { return }; state.inventory.append(.init(item: trimmed, desc: desc)) }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] { var seen: Set<Element> = []; return filter { seen.insert($0).inserted } }
}
