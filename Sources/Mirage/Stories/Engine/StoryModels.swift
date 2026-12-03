// ============================================================
// File Purpose: Lossless story documents and typed reversible canonical continuity.
// Primary Components: StoryDocument, StoryScene, StoryCanonLedger
// Inputs/Outputs: Versioned JSON documents and validated canon deltas.
// ============================================================
import Foundation

struct StoryDocument: Codable, Equatable, Identifiable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var id: String
    var title: String
    var tone: String
    var facts: StoryFacts
    var authorVars: [String: StoryAuthorVariable]
    var authorCast: [StoryCastMember]
    var opening: String
    var seed: String
    var draft: Bool
    var createdAt: Double
    var updatedAt: Double
    var scenes: [StoryScene]
    var extensions: [String: JSONValue]

    init(
        schemaVersion: Int = Self.currentSchemaVersion,
        id: String = UUID().uuidString,
        title: String,
        tone: String = "",
        facts: StoryFacts,
        authorVars: [String: StoryAuthorVariable] = [:],
        authorCast: [StoryCastMember] = [],
        opening: String,
        seed: String = "",
        draft: Bool = true,
        createdAt: Double = Date().timeIntervalSince1970 * 1_000,
        updatedAt: Double = Date().timeIntervalSince1970 * 1_000,
        scenes: [StoryScene] = [],
        extensions: [String: JSONValue] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.title = title
        self.tone = tone
        self.facts = facts
        self.authorVars = authorVars
        self.authorCast = authorCast
        self.opening = opening
        self.seed = seed
        self.draft = draft
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.scenes = scenes
        self.extensions = extensions
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.storyJSONValues()
        schemaVersion = try values.required("schemaVersion", as: Int.self, decoder: decoder)
        guard schemaVersion <= Self.currentSchemaVersion else {
            throw StoryDocumentError.unsupportedSchemaVersion(schemaVersion)
        }
        id = try values.required("id", as: String.self, decoder: decoder)
        title = try values.required("title", as: String.self, decoder: decoder)
        tone = try values.optional("tone", as: String.self, decoder: decoder) ?? ""
        facts = try values.required("facts", as: StoryFacts.self, decoder: decoder)
        authorVars = try values.required("authorVars", as: [String: StoryAuthorVariable].self, decoder: decoder)
        authorCast = try values.required("authorCast", as: [StoryCastMember].self, decoder: decoder)
        opening = try values.required("opening", as: String.self, decoder: decoder)
        seed = try values.optional("seed", as: String.self, decoder: decoder) ?? ""
        draft = try values.required("draft", as: Bool.self, decoder: decoder)
        createdAt = try values.required("createdAt", as: Double.self, decoder: decoder)
        updatedAt = try values.required("updatedAt", as: Double.self, decoder: decoder)
        scenes = try values.required("scenes", as: [StoryScene].self, decoder: decoder)
        extensions = values.excluding(Self.knownKeys)
    }

    func encode(to encoder: Encoder) throws {
        try encoder.encodeStoryValues(extensions.merging([
            "schemaVersion": .number(Double(schemaVersion)),
            "id": .string(id), "title": .string(title), "tone": .string(tone),
            "facts": try .encoding(facts), "authorVars": try .encoding(authorVars),
            "authorCast": try .encoding(authorCast), "opening": .string(opening),
            "seed": .string(seed), "draft": .bool(draft),
            "createdAt": .number(createdAt), "updatedAt": .number(updatedAt),
            "scenes": try .encoding(scenes),
        ]) { _, canonical in canonical })
    }

    private static let knownKeys: Set<String> = [
        "schemaVersion", "id", "title", "tone", "facts", "authorVars", "authorCast",
        "opening", "seed", "draft", "createdAt", "updatedAt", "scenes",
    ]
}

struct StoryFacts: Codable, Equatable, Sendable {
    var title: String
    var protagonist: String
    var protagonistGender: String
    var protagonistLook: String
    var companion: String
    var item: String
    var goal: String
    var tone: String
    var artStyle: String
    var theme: String
    var endingMode: String
    var special: JSONValue?
    var intimateVoice: String
    var explicitness: String
    var targetScenes: Int
    var arcPlan: [JSONValue]
    var plotPoints: [JSONValue]
    var achievements: [JSONValue]
    var extensions: [String: JSONValue]

    init(
        title: String, protagonist: String, goal: String, tone: String,
        protagonistGender: String = "", protagonistLook: String = "", companion: String = "",
        item: String = "", artStyle: String = "", theme: String = "", endingMode: String = "",
        special: JSONValue? = nil, intimateVoice: String = "", explicitness: String = "",
        targetScenes: Int = 0, arcPlan: [JSONValue] = [], plotPoints: [JSONValue] = [],
        achievements: [JSONValue] = [], extensions: [String: JSONValue] = [:]
    ) {
        self.title = title; self.protagonist = protagonist; self.goal = goal; self.tone = tone
        self.protagonistGender = protagonistGender; self.protagonistLook = protagonistLook
        self.companion = companion; self.item = item; self.artStyle = artStyle; self.theme = theme
        self.endingMode = endingMode; self.special = special; self.intimateVoice = intimateVoice
        self.explicitness = explicitness; self.targetScenes = targetScenes; self.arcPlan = arcPlan
        self.plotPoints = plotPoints; self.achievements = achievements; self.extensions = extensions
    }

    init(from decoder: Decoder) throws {
        let v = try decoder.storyJSONValues()
        title = try v.required("title", as: String.self, decoder: decoder)
        protagonist = try v.required("protagonist", as: String.self, decoder: decoder)
        goal = try v.required("goal", as: String.self, decoder: decoder)
        tone = try v.required("tone", as: String.self, decoder: decoder)
        protagonistGender = try v.optional("protagonistGender", as: String.self, decoder: decoder) ?? ""
        protagonistLook = try v.optional("protagonistLook", as: String.self, decoder: decoder) ?? ""
        companion = try v.optional("companion", as: String.self, decoder: decoder) ?? ""
        item = try v.optional("item", as: String.self, decoder: decoder) ?? ""
        artStyle = try v.optional("artStyle", as: String.self, decoder: decoder) ?? ""
        theme = try v.optional("theme", as: String.self, decoder: decoder) ?? ""
        endingMode = try v.optional("endingMode", as: String.self, decoder: decoder) ?? ""
        special = v["special"].flatMap { $0 == .null ? nil : $0 }
        intimateVoice = try v.optional("intimateVoice", as: String.self, decoder: decoder) ?? ""
        explicitness = try v.optional("explicitness", as: String.self, decoder: decoder) ?? ""
        targetScenes = try v.required("targetScenes", as: Int.self, decoder: decoder)
        arcPlan = try v.optional("arcPlan", as: [JSONValue].self, decoder: decoder) ?? []
        plotPoints = try v.required("plotPoints", as: [JSONValue].self, decoder: decoder)
        achievements = try v.required("achievements", as: [JSONValue].self, decoder: decoder)
        extensions = v.excluding(Self.knownKeys)
    }

    func encode(to encoder: Encoder) throws {
        try encoder.encodeStoryValues(extensions.merging([
            "title": .string(title), "protagonist": .string(protagonist),
            "protagonistGender": .string(protagonistGender), "protagonistLook": .string(protagonistLook),
            "companion": .string(companion), "item": .string(item), "goal": .string(goal),
            "tone": .string(tone), "artStyle": .string(artStyle), "theme": .string(theme),
            "endingMode": .string(endingMode), "special": special ?? .null,
            "intimateVoice": .string(intimateVoice), "explicitness": .string(explicitness),
            "targetScenes": .number(Double(targetScenes)), "arcPlan": .array(arcPlan),
            "plotPoints": .array(plotPoints), "achievements": .array(achievements),
        ]) { _, canonical in canonical })
    }

    private static let knownKeys: Set<String> = ["title", "protagonist", "protagonistGender", "protagonistLook", "companion", "item", "goal", "tone", "artStyle", "theme", "endingMode", "special", "intimateVoice", "explicitness", "targetScenes", "arcPlan", "plotPoints", "achievements"]
}

struct StoryValidationIssue: Codable, Equatable, Sendable {
    var code: String
    var path: String
    var message: String
}

struct StoryDocumentValidator: Sendable {
    func validate(_ document: StoryDocument) -> [StoryValidationIssue] {
        var issues: [StoryValidationIssue] = []
        func require(_ condition: Bool, _ code: String, _ path: String, _ message: String) {
            if !condition { issues.append(.init(code: code, path: path, message: message)) }
        }
        require(document.schemaVersion == StoryDocument.currentSchemaVersion, "unsupported_schema", "/schemaVersion", "Unsupported story schema version.")
        require(!document.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && document.id.count <= 160, "invalid_id", "/id", "Story ID must contain 1–160 characters.")
        require(!document.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "missing_title", "/title", "Story title is required.")
        require(document.createdAt >= 0, "invalid_created_at", "/createdAt", "Created time cannot be negative.")
        require(document.updatedAt >= 0, "invalid_updated_at", "/updatedAt", "Updated time cannot be negative.")
        if !document.draft {
            require(!document.facts.protagonist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "missing_protagonist", "/facts/protagonist", "A protagonist is required.")
            require(!document.facts.goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "missing_goal", "/facts/goal", "A story goal is required.")
        }
        for (index, scene) in document.scenes.enumerated() {
            require(!scene.narration.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "missing_narration", "/scenes/\(index)/narration", "Every scene needs narration.")
            for (choiceIndex, choice) in scene.choices.enumerated() {
                require(!choice.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "missing_choice_text", "/scenes/\(index)/choices/\(choiceIndex)/text", "Every choice needs text.")
            }
        }
        return issues
    }
}

enum StoryDocumentCodec {
    /// Historical import threshold; stored scene/canon history has no aggregate cap.
    static let maximumDocumentBytes = 2 * 1_024 * 1_024

    static func decode(_ data: Data) throws -> StoryDocument {

        let document = try JSONDecoder().decode(StoryDocument.self, from: data)
        let issues = StoryDocumentValidator().validate(document)
        guard issues.isEmpty else { throw StoryDocumentError.invalid(issues) }
        return document
    }

    static func encode(_ document: StoryDocument) throws -> Data {
        let issues = StoryDocumentValidator().validate(document)
        guard issues.isEmpty else { throw StoryDocumentError.invalid(issues) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(document)

        return data
    }
}

struct StoryAuthorVariable: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case flag, stat }
    var type: Kind
    var value: JSONValue
    var desc: String
    var extensions: [String: JSONValue] = [:]

    init(type: Kind, value: JSONValue, desc: String, extensions: [String: JSONValue] = [:]) {
        self.type = type; self.value = value; self.desc = desc; self.extensions = extensions
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.storyJSONValues()
        type = try values.required("type", as: Kind.self, decoder: decoder)
        value = try values.required("value", as: JSONValue.self, decoder: decoder)
        desc = try values.optional("desc", as: String.self, decoder: decoder) ?? ""
        // Read the old native wrapper too, while the canonical wire remains flat.
        let legacy = try values.optional("extensions", as: [String: JSONValue].self, decoder: decoder) ?? [:]
        extensions = legacy.merging(values.excluding(["type", "value", "desc", "extensions"])) { _, new in new }
    }

    func encode(to encoder: Encoder) throws {
        try encoder.encodeStoryValues(extensions.merging([
            "type": .string(type.rawValue), "value": value, "desc": .string(desc)
        ]) { _, canonical in canonical })
    }
}

struct StoryCastMember: Codable, Equatable, Sendable {
    var name: String
    var age: JSONValue?
    var axes: [String: JSONValue]
    var extensions: [String: JSONValue]

    init(name: String, age: JSONValue? = nil, axes: [String: JSONValue] = [:], extensions: [String: JSONValue] = [:]) {
        self.name = name; self.age = age; self.axes = axes; self.extensions = extensions
    }

    init(from decoder: Decoder) throws {
        let v = try decoder.storyJSONValues()
        name = try v.required("name", as: String.self, decoder: decoder)
        age = v["age"]
        axes = try v.optional("axes", as: [String: JSONValue].self, decoder: decoder) ?? [:]
        extensions = v.excluding(["name", "age", "axes"])
    }

    func encode(to encoder: Encoder) throws {
        var values = extensions.merging(["name": .string(name), "axes": .object(axes)]) { _, canonical in canonical }
        if let age { values["age"] = age }
        try encoder.encodeStoryValues(values)
    }
}

struct StoryChoice: Codable, Equatable, Sendable {
    var text: String
    var requires: JSONValue?
    var extensions: [String: JSONValue]

    init(text: String, requires: JSONValue? = nil, extensions: [String: JSONValue] = [:]) {
        self.text = text; self.requires = requires; self.extensions = extensions
    }

    init(from decoder: Decoder) throws {
        let v = try decoder.storyJSONValues()
        text = try v.required("text", as: String.self, decoder: decoder)
        requires = v["requires"]
        extensions = v.excluding(["text", "requires"])
    }

    func encode(to encoder: Encoder) throws {
        var values = extensions.merging(["text": .string(text)]) { _, canonical in canonical }
        if let requires { values["requires"] = requires }
        try encoder.encodeStoryValues(values)
    }
}

struct StoryStateChange: Codable, Equatable, Sendable {
    var name: String
    var type: StoryAuthorVariable.Kind?
    var op: String
    var value: JSONValue
    var extensions: [String: JSONValue] = [:]

    init(name: String, type: StoryAuthorVariable.Kind? = nil, op: String, value: JSONValue, extensions: [String: JSONValue] = [:]) {
        self.name = name; self.type = type; self.op = op; self.value = value; self.extensions = extensions
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.storyJSONValues()
        name = try values.required("name", as: String.self, decoder: decoder)
        type = try values.optional("type", as: StoryAuthorVariable.Kind.self, decoder: decoder)
        op = try values.optional("op", as: String.self, decoder: decoder) ?? "set"
        value = try values.required("value", as: JSONValue.self, decoder: decoder)
        let legacy = try values.optional("extensions", as: [String: JSONValue].self, decoder: decoder) ?? [:]
        extensions = legacy.merging(values.excluding(["name", "type", "op", "value", "extensions"])) { _, new in new }
    }

    func encode(to encoder: Encoder) throws {
        var values = extensions.merging(["name": .string(name), "op": .string(op), "value": value]) { _, canonical in canonical }
        if let type { values["type"] = .string(type.rawValue) }
        try encoder.encodeStoryValues(values)
    }
}

struct StoryScene: Codable, Equatable, Sendable {
    var narration: String
    var imagePrompt: String
    var image: String?
    var choices: [StoryChoice]
    var isEnding: Bool
    var requestId: String?
    var chosen: String?
    var summary: String?
    var stateChanges: [StoryStateChange]
    var extensions: [String: JSONValue]

    init(narration: String, imagePrompt: String = "", image: String? = nil, choices: [StoryChoice] = [], isEnding: Bool = false, requestId: String? = nil, chosen: String? = nil, summary: String? = nil, stateChanges: [StoryStateChange] = [], extensions: [String: JSONValue] = [:]) {
        self.narration = narration; self.imagePrompt = imagePrompt; self.image = image
        self.choices = choices; self.isEnding = isEnding; self.requestId = requestId
        self.chosen = chosen; self.summary = summary; self.stateChanges = stateChanges
        self.extensions = extensions
    }

    init(from decoder: Decoder) throws {
        let v = try decoder.storyJSONValues()
        narration = try v.required("narration", as: String.self, decoder: decoder)
        imagePrompt = try v.optional("imagePrompt", as: String.self, decoder: decoder) ?? ""
        image = try v.optional("image", as: String.self, decoder: decoder)
        choices = try v.optional("choices", as: [StoryChoice].self, decoder: decoder) ?? []
        isEnding = try v.optional("isEnding", as: Bool.self, decoder: decoder) ?? false
        requestId = try v.optional("requestId", as: String.self, decoder: decoder)
        chosen = try v.optional("chosen", as: String.self, decoder: decoder)
        summary = try v.optional("summary", as: String.self, decoder: decoder)
        stateChanges = try v.optional("stateChanges", as: [StoryStateChange].self, decoder: decoder) ?? []
        extensions = v.excluding(["narration", "imagePrompt", "image", "choices", "isEnding", "requestId", "chosen", "summary", "stateChanges"])
    }

    func encode(to encoder: Encoder) throws {
        var values = extensions.merging([
            "narration": .string(narration), "imagePrompt": .string(imagePrompt),
            "choices": try .encoding(choices), "isEnding": .bool(isEnding),
            "stateChanges": try .encoding(stateChanges),
        ]) { _, canonical in canonical }
        if let image { values["image"] = .string(image) }
        if let requestId { values["requestId"] = .string(requestId) }
        if let chosen { values["chosen"] = .string(chosen) }
        if let summary { values["summary"] = .string(summary) }
        try encoder.encodeStoryValues(values)
    }
}

enum StoryDocumentError: LocalizedError, Equatable {
    case unsupportedSchemaVersion(Int)
    case invalid([StoryValidationIssue])
    case storyNotFound(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let version): "Story schema version \(version) is newer than supported version \(StoryDocument.currentSchemaVersion)."
        case .invalid(let issues): issues.map(\.message).joined(separator: " ")
        case .storyNotFound: "The story could not be found."
        }
    }
}

private struct StoryCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

private extension Decoder {
    func storyJSONValues() throws -> [String: JSONValue] {
        let container = try container(keyedBy: StoryCodingKey.self)
        return try Dictionary(uniqueKeysWithValues: container.allKeys.map { key in
            (key.stringValue, try container.decode(JSONValue.self, forKey: key))
        })
    }
}

private extension Encoder {
    func encodeStoryValues(_ values: [String: JSONValue]) throws {
        var container = container(keyedBy: StoryCodingKey.self)
        for (key, value) in values {
            try container.encode(value, forKey: StoryCodingKey(stringValue: key)!)
        }
    }
}

private extension Dictionary where Key == String, Value == JSONValue {
    func excluding(_ keys: Set<String>) -> Self { filter { !keys.contains($0.key) } }

    func required<T: Decodable>(_ key: String, as: T.Type, decoder: Decoder) throws -> T {
        guard let value = self[key] else {
            throw DecodingError.keyNotFound(StoryCodingKey(stringValue: key)!, .init(codingPath: decoder.codingPath, debugDescription: "Missing \(key)"))
        }
        return try value.decode(T.self)
    }

    func optional<T: Decodable>(_ key: String, as: T.Type, decoder: Decoder) throws -> T? {
        guard let value = self[key], value != .null else { return nil }
        return try value.decode(T.self)
    }
}

private extension JSONValue {
    static func encoding<T: Encodable>(_ value: T) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
    }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(self))
    }
}

/// Namespaced extensions keep the Storyblocks schema and unknown imported fields intact.
struct StoryCanonLedger: Codable, Equatable, Sendable {
    static let key = "localInference.canon.v1"
    static let deltaKey = "localInference.canonDelta.v1"
    static let undoKey = "localInference.canonUndo.v1"
    var version = 1
    var revision = 0
    var entities: [String: String] = [:]
    var facts: [String: String] = [:]
    var relationships: [String: Relationship] = [:]
    var cast: [String: CastState] = [:]
    var extensions: [String: JSONValue] = [:]
    init() {}
    init(from decoder: Decoder) throws {
        let v = try decoder.storyJSONValues()
        version = try v.required("version", as: Int.self, decoder: decoder)
        revision = try v.required("revision", as: Int.self, decoder: decoder)
        entities = try v.required("entities", as: [String: String].self, decoder: decoder)
        facts = try v.required("facts", as: [String: String].self, decoder: decoder)
        relationships = try v.required("relationships", as: [String: Relationship].self, decoder: decoder)
        cast = try v.required("cast", as: [String: CastState].self, decoder: decoder)
        extensions = v.excluding(["version", "revision", "entities", "facts", "relationships", "cast"])
    }
    func encode(to encoder: Encoder) throws {
        try encoder.encodeStoryValues(extensions.merging([
            "version": .number(Double(version)), "revision": .number(Double(revision)),
            "entities": try .encoding(entities), "facts": try .encoding(facts),
            "relationships": try .encoding(relationships), "cast": try .encoding(cast)
        ]) { _, canonical in canonical })
    }
    struct Relationship: Codable, Equatable, Sendable {
        var source: String
        var target: String
        var kind: String
        var extensions: [String: JSONValue] = [:]
        init(source: String, target: String, kind: String) {
            self.source = source; self.target = target; self.kind = kind
        }
        init(from decoder: Decoder) throws {
            let v = try decoder.storyJSONValues()
            source = try v.required("source", as: String.self, decoder: decoder)
            target = try v.required("target", as: String.self, decoder: decoder)
            kind = try v.required("kind", as: String.self, decoder: decoder)
            extensions = v.excluding(["source", "target", "kind"])
        }
        func encode(to encoder: Encoder) throws {
            try encoder.encodeStoryValues(extensions.merging([
                "source": .string(source), "target": .string(target), "kind": .string(kind)
            ]) { _, canonical in canonical })
        }
    }
    struct CastState: Codable, Equatable, Sendable {
        var goal: String
        var status: String
        var extensions: [String: JSONValue] = [:]
        init(goal: String, status: String) { self.goal = goal; self.status = status }
        init(from decoder: Decoder) throws {
            let v = try decoder.storyJSONValues()
            goal = try v.required("goal", as: String.self, decoder: decoder)
            status = try v.required("status", as: String.self, decoder: decoder)
            extensions = v.excluding(["goal", "status"])
        }
        func encode(to encoder: Encoder) throws {
            try encoder.encodeStoryValues(extensions.merging([
                "goal": .string(goal), "status": .string(status)
            ]) { _, canonical in canonical })
        }
    }
    struct Operation: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case entity, fact, relationship, cast }
        var kind: Kind
        var id: String
        /// Nil removes the named record; operations are applied in order.
        var value: String?
        var relationship: Relationship?
        var cast: CastState?
    }
    struct Delta: Codable, Equatable, Sendable {
        var version = 1
        var operations: [Operation]
    }
    enum ValidationError: Error { case invalidCanon, invalidDelta, danglingEntity }

    static func read(_ document: StoryDocument) throws -> Self {
        guard let value = document.extensions[key] else { return Self() }
        let ledger = try JSONDecoder().decode(Self.self, from: JSONEncoder().encode(value))
        try ledger.validate()
        return ledger
    }

    func validate() throws {
        guard version == 1, revision >= 0, revision < Int.max else { throw ValidationError.invalidCanon }
        for id in Array(entities.keys) + Array(facts.keys) + Array(relationships.keys) + Array(cast.keys) {
            guard !id.isEmpty, id.utf8.count <= 160 else { throw ValidationError.invalidCanon }
        }
        for relation in relationships.values {
            guard entities[relation.source] != nil, entities[relation.target] != nil,
                  !relation.kind.isEmpty else { throw ValidationError.danglingEntity }
        }
        guard cast.keys.allSatisfy({ entities[$0] != nil }) else { throw ValidationError.danglingEntity }
    }

    func applying(_ delta: Delta) throws -> Self {
        guard delta.version == 1, delta.operations.count <= 16,
              try JSONEncoder().encode(delta).count <= 64 * 1024 else { throw ValidationError.invalidDelta }
        var next = self
        for op in delta.operations {
            guard !op.id.isEmpty, op.id.utf8.count <= 160 else { throw ValidationError.invalidDelta }
            switch op.kind {
            case .entity:
                guard op.relationship == nil, op.cast == nil else { throw ValidationError.invalidDelta }
                next.entities[op.id] = op.value
            case .fact:
                guard op.relationship == nil, op.cast == nil else { throw ValidationError.invalidDelta }
                next.facts[op.id] = op.value
            case .relationship:
                guard op.value == nil, op.cast == nil else { throw ValidationError.invalidDelta }
                next.relationships[op.id] = op.relationship
            case .cast:
                guard op.value == nil, op.relationship == nil else { throw ValidationError.invalidDelta }
                next.cast[op.id] = op.cast
            }
            // Each ordered operation must leave valid references.
            try next.validate()
        }
        next.revision += 1
        return next
    }

    /// Bounded deterministic projection; the stored ledger and scene history remain complete.
    func projection(maximumBytes: Int = 24 * 1024) -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let recordCount = entities.count + facts.count + relationships.count + cast.count
        let noticeReserve = "\n[Canon omitted: \(recordCount) records]".utf8.count
        var rows = ["CANON revision \(revision):"]
        var included = 0
        func append<T: Encodable>(_ label: String, _ records: [String: T]) {
            for id in records.keys.sorted() {
                guard let value = records[id], let data = try? encoder.encode(value),
                      let json = String(data: data, encoding: .utf8) else { continue }
                let row = "\(label) \(id): \(json)"
                if rows.joined(separator: "\n").utf8.count + row.utf8.count + 1 + noticeReserve <= maximumBytes {
                    rows.append(row); included += 1
                }
            }
        }
        append("entity", entities); append("fact", facts); append("relationship", relationships); append("cast", cast)
        if included < recordCount { rows.append("[Canon omitted: \(recordCount - included) records]") }
        let result = rows.joined(separator: "\n")
        return result.utf8.count <= maximumBytes ? result : ""
    }

    static func commit(_ scene: StoryScene, to document: inout StoryDocument) throws -> StoryScene {
        var cleanScene = scene
        cleanScene.extensions.removeValue(forKey: undoKey)
        guard let raw = cleanScene.extensions[deltaKey] else { return cleanScene }
        guard case .object(let envelope) = raw,
              Set(envelope.keys).isSubset(of: ["version", "operations"]),
              case .array(let operations)? = envelope["operations"],
              operations.allSatisfy({ value in
                  guard case .object(let op) = value else { return false }
                  return Set(op.keys).isSubset(of: ["kind", "id", "value", "relationship", "cast"])
              }) else { throw ValidationError.invalidDelta }
        guard try JSONEncoder().encode(raw).count <= 64 * 1024 else { throw ValidationError.invalidDelta }
        let delta = try JSONDecoder().decode(Delta.self, from: JSONEncoder().encode(raw))
        let previous = try read(document)
        let next = try previous.applying(delta)
        var result = cleanScene
        // Preserve absence as well as imported content; Undo never invents a migration.
        result.extensions[undoKey] = document.extensions[key] ?? .null
        document.extensions[key] = try .encoding(next)
        return result
    }

    static func undo(_ scene: StoryScene, in document: inout StoryDocument) {
        guard let previous = scene.extensions[undoKey] else { return }
        if previous == .null { document.extensions.removeValue(forKey: key) }
        else { document.extensions[key] = previous }
    }
}

/// Captures the exact pre-turn state without copying or capping scene history.
struct StoryTurnUndo: Codable, Equatable, Sendable {
    static let key = "localInference.turnUndo.v1"
    var version = 1
    var canon: JSONValue?
    var storyline: JSONValue?
    var chosen: String?
    var draft: Bool
    init(document: StoryDocument) {
        canon = document.extensions[StoryCanonLedger.key]
        storyline = document.extensions["localInferenceStoryline"]
        chosen = document.scenes.last?.chosen
        draft = document.draft
    }
    func attach(to scene: inout StoryScene) throws {
        scene.extensions[Self.key] = try .encoding(self)
    }
    static func restore(from scene: StoryScene, in document: inout StoryDocument) throws -> Bool {
        guard let raw = scene.extensions[key] else { return false }
        let previous = try raw.decode(Self.self)
        guard previous.version == 1 else { throw StoryCanonLedger.ValidationError.invalidCanon }
        document.extensions[StoryCanonLedger.key] = previous.canon
        document.extensions["localInferenceStoryline"] = previous.storyline
        if !document.scenes.isEmpty { document.scenes[document.scenes.count - 1].chosen = previous.chosen }
        document.draft = previous.draft
        return true
    }
}
