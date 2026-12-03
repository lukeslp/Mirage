// ============================================================
// File Purpose: Run the shared StoryBlocks character edit contract without application or provider access.
// Primary Components: StoryCharacterEditPolicy
// Inputs/Outputs: Value-only story records and scoped requests in; planned records or safe failures out.
// ============================================================
import Foundation
import JavaScriptCore

/// The checked-in JavaScript resource is byte-identical to the web planner.
/// A fresh JavaScriptCore context exposes only ordinary JavaScript built-ins;
/// no native objects, timers, storage, network or provider functions are bound.
enum StoryCharacterEditPolicy {
    struct Plan: Equatable, Sendable {
        var document: StoryDocument
        var changed: Bool
        var visual: Bool
        var patch: JSONValue? = nil
    }

    static let profileFields: [String] = bundledCatalogs["profileFields"] ?? []
    static let visualFields: [String] = bundledCatalogs["visualFields"] ?? []
    static let liveFields: [String] = bundledCatalogs["liveFields"] ?? []
    static let isAvailable = !profileFields.isEmpty && !visualFields.isEmpty && !liveFields.isEmpty
    static let editableProfileKeys: [String] = {
        let original = ["role", "look", "age", "gender", "height", "hair", "bodyType", "wearing", "pose", "expression"]
        let excluded: Set<String> = ["ref", "uploadRef", "portraitRef", "refHash", "libraryLabel"]
        let fields = profileFields
        return original.filter(fields.contains)
            + fields.filter { !original.contains($0) && !excluded.contains($0) }
    }()

    static func plan(document: StoryDocument, request: [String: JSONValue], source: String? = nil) throws -> Plan {
        let record = try JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode(document))
        let result = try rawPlan(record: record, request: request, source: source)
        guard result["ok"] == .bool(true), case .object(let planned)? = result["record"] else {
            let code: String
            if case .string(let value)? = result["code"] { code = value } else { code = "unknown" }
            throw StoryMechanicsError.invalid(rejectionMessage(code))
        }
        let output = try JSONDecoder().decode(StoryDocument.self, from: JSONEncoder().encode(planned))
        guard output.id == document.id else { throw unavailable }
        let impact: [String: JSONValue]
        if case .object(let value)? = result["impact"] { impact = value } else { impact = [:] }
        return Plan(
            document: output, changed: impact["changed"] == .bool(true), visual: impact["visual"] == .bool(true),
            patch: result["patch"])
    }

    /// Returns the complete value-only result, including structured policy
    /// refusals, so the native tests compare exact web-generated goldens.
    static func rawPlan(record: [String: JSONValue], request: [String: JSONValue], source: String? = nil) throws -> [String: JSONValue] {
        let context = try makeContext(source: source)
        let function = context.evaluateScript("""
        (function(recordJSON, requestJSON) {
          return JSON.stringify(StoryBlocksCharacterPolicy.plan(JSON.parse(recordJSON), JSON.parse(requestJSON)));
        })
        """)
        // Swift dictionaries have no insertion-order contract. Canonical input
        // encoding makes equal objects equal to the planner's JSON comparisons
        // even when the baseline and candidate were built independently.
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard context.exception == nil,
              let recordText = String(data: try encoder.encode(record), encoding: .utf8),
              let requestText = String(data: try encoder.encode(request), encoding: .utf8),
              let output = function?.call(withArguments: [recordText, requestText]), context.exception == nil,
              output.isString, let text = output.toString(), let bytes = text.data(using: .utf8) else { throw unavailable }
        return try JSONDecoder().decode([String: JSONValue].self, from: bytes)
    }

    static func catalog(_ name: String, source: String? = nil) throws -> [String] {
        guard ["profileFields", "visualFields", "liveFields"].contains(name) else { throw unavailable }
        let context = try makeContext(source: source)
        guard let policy = context.objectForKeyedSubscript("StoryBlocksCharacterPolicy"),
              let value = policy.objectForKeyedSubscript(name), value.isArray,
              let strings = value.toArray() as? [String], context.exception == nil else { throw unavailable }
        return strings
    }

    static func bundledSource() throws -> String {
        guard let source = cachedSource else { throw unavailable }
        return source
    }

    private static let cachedSource: String? = {
        let url = Bundle.module.url(forResource: "cyoa-character-policy", withExtension: "js")
            ?? Bundle.module.url(forResource: "cyoa-character-policy", withExtension: "js", subdirectory: "Resources")
        return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }()

    private static let bundledCatalogs: [String: [String]] = {
        guard let source = cachedSource else { return [:] }
        var result: [String: [String]] = [:]
        for name in ["profileFields", "visualFields", "liveFields"] {
            guard let fields = try? catalog(name, source: source), !fields.isEmpty else { return [:] }
            result[name] = fields
        }
        return result
    }()

    private static func rejectionMessage(_ code: String) -> String {
        switch code {
        case "read_only": "This imported copy is read-only."
        case "identity", "unknown_target": "This character's identity changed. Return to the story and reopen the character."
        case "ambiguous", "duplicate_name": "These character identities are ambiguous. Keep each cast name unique before saving."
        case "anchored": "Names stay anchored to this imported run."
        case "inactive_rename": "Open this playthrough before renaming its cast."
        case "scope": "This field belongs to a different edit scope. Reopen the character before saving."
        case "field": "This character edit contains an unsupported field or value."
        case "no_scene": "A current-scene edit requires a recorded scene."
        case "candidate", "incomplete": "The complete playthrough is required before saving setup changes."
        default: "The character edit was refused. Reopen the character and check its scope and identity."
        }
    }

    private static func makeContext(source: String?) throws -> JSContext {
        guard let context = JSContext() else { throw unavailable }
        // JavaScriptCore supplies a configurable console object on newer
        // macOS versions. Remove its logging capability before loading even
        // trusted policy code; older versions simply receive the same absent
        // binding. The planner never requires a console.
        context.evaluateScript("Object.defineProperty(globalThis, 'console', { value: undefined, writable: false, configurable: false });")
        guard context.exception == nil, context.objectForKeyedSubscript("console")?.isUndefined == true else { throw unavailable }
        // Do not install a native exception callback: no user record or request
        // ever crosses back into a logger or application object.
        context.evaluateScript(try StoryContractRuntime.bundledSource("cyoa-special"))
        guard context.exception == nil else { throw unavailable }
        context.evaluateScript(try source ?? bundledSource())
        guard context.exception == nil, let policy = context.objectForKeyedSubscript("StoryBlocksCharacterPolicy"),
              !policy.isUndefined, policy.objectForKeyedSubscript("version")?.toInt32() == 1 else { throw unavailable }
        return context
    }

    private static var unavailable: StoryMechanicsError {
        .invalid("The shared character edit policy is unavailable. Reopen the app before saving changes.")
    }
}
