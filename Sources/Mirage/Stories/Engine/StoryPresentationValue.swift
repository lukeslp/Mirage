import Foundation

enum StoryPresentationValue {
    static func text(_ value: JSONValue?) -> String? {
        switch value {
        case .string(let text): text
        case .number(let number) where number.isFinite: numberText(number)
        case .bool(let flag): flag ? "Yes" : "No"
        default: nil
        }
    }
    static func number(_ value: JSONValue?) -> Double? {
        if case .number(let value) = value, value.isFinite { return value }
        return nil
    }
    static func numberText(_ value: Double) -> String { value.rounded() == value ? String(format: "%.0f", value) : String(value) }
}
