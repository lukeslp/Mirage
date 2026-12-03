// ============================================================
// File Purpose: Load exact shared web contracts in an isolated value-only JavaScriptCore context.
// Primary Components: StoryContractRuntime
// Inputs/Outputs: JSON values and trusted contract expressions; no native callbacks, I/O or providers.
// ============================================================
import Foundation
import JavaScriptCore

enum StoryContractRuntime {
    static let resources = ["cyoa-special", "cyoa-character-policy", "cyoa-social-state", "cyoa-edit-history", "cyoa-mechanics", "story-automation"]
    private static let sources: [String: String] = {
        var result: [String: String] = [:]
        for name in resources {
            let url = Bundle.module.url(forResource: name, withExtension: "js")
                ?? Bundle.module.url(forResource: name, withExtension: "js", subdirectory: "Resources")
            guard let url, let source = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
            result[name] = source
        }
        return result
    }()
    static func bundledSource(_ name: String) throws -> String {
        guard let source = sources[name] else { throw unavailable }; return source
    }
    static func makeContext() throws -> JSContext {
        guard let context = JSContext(), sources.count == resources.count else { throw unavailable }
        context.evaluateScript("Object.defineProperty(globalThis,'console',{value:undefined,writable:false,configurable:false});")
        for name in resources {
            context.evaluateScript(sources[name])
            guard context.exception == nil else { throw unavailable }
        }
        // Every live random value belongs to the host. Replay and previews cannot roll.
        context.evaluateScript("Math.random=function(){throw Error('An explicit random value is required.');};")
        guard context.exception == nil else { throw unavailable }
        return context
    }
    static func call(_ expression: String, input: JSONValue) throws -> JSONValue {
        let context = try makeContext()
        return try call(expression, input: input, context: context)
    }
    static func call(_ expression: String, input: JSONValue, context: JSContext) throws -> JSONValue {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let function = context.evaluateScript("(function(text){const input=JSON.parse(text);return JSON.stringify(\(expression));})")
        guard context.exception == nil, let text = String(data: try encoder.encode(input), encoding: .utf8),
              let output = function?.call(withArguments: [text]), context.exception == nil,
              output.isString, let bytes = output.toString()?.data(using: .utf8) else { throw unavailable }
        return try JSONDecoder().decode(JSONValue.self, from: bytes)
    }
    static func json<T: Encodable>(_ value: T) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
    }
    static func decode<T: Decodable>(_ value: JSONValue, as type: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(value))
    }
    static var unavailable: StoryMechanicsError {
        .invalid("The shared story contracts are unavailable or this record is unsupported. Reopen the app or export the story for a newer version.")
    }
}
