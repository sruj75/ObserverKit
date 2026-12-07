/// Text and JSON helpers that reproduce screenpipe's stored formats byte for byte.

extension String {
    /// Screenpipe's `truncate` (`platform/macos.rs`): text of at most `maxBytes` UTF-8 bytes is kept
    /// as is; longer text keeps the longest prefix of at most `maxBytes - 3` bytes that ends on a
    /// character (Unicode scalar) boundary, followed by `...`.
    public func truncatedUTF8(maxBytes: Int) -> String {
        guard utf8.count > maxBytes else { return self }
        let budget = Swift.max(maxBytes - 3, 0)
        var end = unicodeScalars.startIndex
        var used = 0
        for index in unicodeScalars.indices {
            used += UTF8.width(unicodeScalars[index])
            if used > budget { break }
            end = unicodeScalars.index(after: index)
        }
        return String(unicodeScalars[..<end]) + "..."
    }
}

/// Writes JSON scalars the way `serde_json` does, so stored JSON matches screenpipe's.
enum ScreenpipeJSON {
    /// A JSON string literal: escapes `"`, `\`, and control characters (short forms where JSON has
    /// them, otherwise `\u00xx` in lowercase hex). Everything else, including `/` and non-ASCII, is literal.
    static func string(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case _ where scalar.value < 0x20:
                let hex = String(scalar.value, radix: 16)
                out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    /// A JSON number for an `f64`: always written as a float (`10.0`, `12.5`). Non-finite values,
    /// which JSON cannot represent, become `null` as in `serde_json::json!`.
    static func number(_ value: Double) -> String {
        value.isFinite ? String(describing: value) : "null"
    }
}
