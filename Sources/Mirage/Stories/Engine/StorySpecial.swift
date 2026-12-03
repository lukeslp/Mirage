// ============================================================
// File Purpose: Derive Special limits from acknowledged local turn receipts without persisted counters.
// Primary Components: StorySpecial, StorySpecialStatus
// Inputs/Outputs: Canonical saved documents and explicit action identity; no provider or storage calls.
// ============================================================
import Foundation

struct StorySpecialStatus: Decodable, Equatable, Sendable {
    var ok: Bool
    var limited: Bool
    var abilityId: String
    var clock: Int
    var usesSpent: Int
    var remaining: Int?
    var cooldownRemaining: Int
    var pending: Bool
    var available: Bool
    var reason: String
    var nativeReason: String {
        if pending { return "This frontier has no acknowledged receipt. Undo it before continuing." }
        if remaining == 0 { return "No Special uses remain. Open Story Actions → Special settings to refill." }
        return reason
    }
}
enum StorySpecial {
    static let event = "storyblocks.special.v1"
    static func validate(_ value: JSONValue?) throws {
        let result = try StoryContractRuntime.call("StoryBlocksSpecial.validateSpecial(input)", input: value ?? .null)
        guard StoryMechanics.object(result)?["ok"] == .bool(true) else {
            throw StoryMechanicsError.invalid(
                StoryMechanics.string(StoryMechanics.object(result)?["error"])
                    ?? "This Special configuration is unsupported.")
        }
    }
    static func status(_ document: StoryDocument, configured: JSONValue?) throws -> StorySpecialStatus {
        try StoryContractRuntime.decode(
            StoryContractRuntime.call(
                "StoryBlocksSpecial.deriveSpecialState(input.record,input.configured)",
                input: .object(["record": try StoryContractRuntime.json(document), "configured": configured ?? .null])))
    }
    static func receipt(document: StoryDocument, configured: JSONValue?, abilityID: String?, turnID: String) throws
        -> JSONValue?
    {
        let input: JSONValue = .object([
            "record": try StoryContractRuntime.json(document), "configured": configured ?? .null,
        ])
        let state = try status(document, configured: configured)
        guard state.ok, !state.pending else {
            throw StoryMechanicsError.invalid(
                state.pending
                    ? "This imported frontier lacks an acknowledged turn receipt. Undo it before continuing, or export the recorded copy."
                    : state.reason)
        }
        if let abilityID {
            guard state.available, state.abilityId == abilityID else {
                throw StoryMechanicsError.invalid(
                    state.nativeReason.isEmpty
                        ? "This Special changed. Choose its current action again." : state.nativeReason)
            }
        }
        let tracked = try StoryContractRuntime.call(
            "StoryBlocksSpecial.requiresTracking(input.record,input.configured)", input: input)
        guard tracked == .bool(true) else { return nil }
        var value =
            StoryMechanics.object(
                try StoryContractRuntime.call(
                    "StoryBlocksSpecial.createTurnEvent(input.turnId,input.abilityId || undefined)",
                    input: .object(["turnId": .string(turnID), "abilityId": abilityID.map(JSONValue.string) ?? .null])))
            ?? [:]
        // This value stays only in the unexposed candidate until the owning local
        // store atomically acknowledges it together with the scene. Failed saves
        // publish neither a turn clock nor a spent use.
        value["acknowledged"] = .bool(true)
        return .object(value)
    }
}
