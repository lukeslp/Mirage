import Foundation

enum StoryNarrationStreamExtractor {
    static func narration(from response: String) -> String {
        guard let keyRange = response.range(of: #""narration""#),
              let colon = response[keyRange.upperBound...].firstIndex(of: ":") else { return "" }

        var cursor = response.index(after: colon)
        while cursor < response.endIndex, response[cursor].isWhitespace {
            cursor = response.index(after: cursor)
        }
        guard cursor < response.endIndex, response[cursor] == "\"" else { return "" }
        cursor = response.index(after: cursor)

        var result = ""
        while cursor < response.endIndex {
            let character = response[cursor]
            if character == "\"" { break }
            guard character == "\\" else {
                result.append(character)
                cursor = response.index(after: cursor)
                continue
            }

            let escapeIndex = response.index(after: cursor)
            guard escapeIndex < response.endIndex else { break }
            switch response[escapeIndex] {
            case "\"", "\\", "/":
                result.append(response[escapeIndex])
                cursor = response.index(after: escapeIndex)
            case "b":
                result.append("\u{8}")
                cursor = response.index(after: escapeIndex)
            case "f":
                result.append("\u{c}")
                cursor = response.index(after: escapeIndex)
            case "n":
                result.append("\n")
                cursor = response.index(after: escapeIndex)
            case "r":
                result.append("\r")
                cursor = response.index(after: escapeIndex)
            case "t":
                result.append("\t")
                cursor = response.index(after: escapeIndex)
            case "u":
                guard let decoded = decodeUnicodeEscape(in: response, startingAt: escapeIndex) else {
                    return result
                }
                result.unicodeScalars.append(decoded.scalar)
                cursor = decoded.nextIndex
            default:
                return result
            }
        }
        return result
    }

    private static func decodeUnicodeEscape(
        in source: String,
        startingAt uIndex: String.Index
    ) -> (scalar: Unicode.Scalar, nextIndex: String.Index)? {
        guard let first = decodeCodeUnit(in: source, startingAt: uIndex) else { return nil }
        if (0xD800...0xDBFF).contains(first.value) {
            var cursor = first.nextIndex
            guard cursor < source.endIndex, source[cursor] == "\\" else { return nil }
            cursor = source.index(after: cursor)
            guard cursor < source.endIndex, source[cursor] == "u",
                  let second = decodeCodeUnit(in: source, startingAt: cursor),
                  (0xDC00...0xDFFF).contains(second.value) else { return nil }
            let value = 0x10000
                + ((first.value - 0xD800) << 10)
                + (second.value - 0xDC00)
            guard let scalar = Unicode.Scalar(value) else { return nil }
            return (scalar, second.nextIndex)
        }
        guard !(0xDC00...0xDFFF).contains(first.value),
              let scalar = Unicode.Scalar(first.value) else { return nil }
        return (scalar, first.nextIndex)
    }

    private static func decodeCodeUnit(
        in source: String,
        startingAt uIndex: String.Index
    ) -> (value: UInt32, nextIndex: String.Index)? {
        var cursor = source.index(after: uIndex)
        var digits = ""
        for _ in 0..<4 {
            guard cursor < source.endIndex else { return nil }
            digits.append(source[cursor])
            cursor = source.index(after: cursor)
        }
        guard let value = UInt32(digits, radix: 16) else { return nil }
        return (value, cursor)
    }
}
