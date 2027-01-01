import Foundation

enum LaunchOptions {
    /// Steam treats text before %command% as the environment prefix.
    private static func variables(in options: String) -> NSRange? {
        options.range(of: "%command%", options: .caseInsensitive)
            .map { NSRange(options.startIndex..<$0.lowerBound, in: options) }
    }

    /// Match a complete variable name and its quoted, escaped or bare value.
    private static func pattern(_ name: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: "(?<![A-Za-z0-9_])" + NSRegularExpression.escapedPattern(for: name)
                                 + #"=((?:"(?:\\.|[^"\\])*"|'[^']*'|\\.|[^\s"'\\])*)[ \t]*"#)
    }

    /// A value without its quotes and escapes.
    private static func unquoted(_ raw: Substring) -> String {
        var out = "", quote: Character?, escaped = false
        for character in raw {
            if escaped {
                out.append(character)
                escaped = false
            } else if character == "\\", quote != "'" {
                escaped = true
            } else if character == quote {
                quote = nil
            } else if quote == nil, character == "\"" || character == "'" {
                quote = character
            } else {
                out.append(character)
            }
        }
        return out
    }

    static func value(of name: String, in options: String) -> String? {
        guard let scope = variables(in: options),
              let match = pattern(name).firstMatch(in: options, range: scope),
              let range = Range(match.range(at: 1), in: options) else { return nil }
        return unquoted(options[range])
    }

    /// Nil removes the variable. Chained shell commands are unsupported.
    static func setting(_ name: String, to value: String?, in options: String) -> String {
        var rest = options
        if let scope = variables(in: options) {
            rest = pattern(name).stringByReplacingMatches(in: options, range: scope, withTemplate: "")
        }
        rest = rest.trimmingCharacters(in: .whitespaces)
        let hasCommand = variables(in: rest) != nil
        guard let value else { return rest.caseInsensitiveCompare("%command%") == .orderedSame ? "" : rest }
        if hasCommand { return "\(name)=\(value) \(rest)" }
        return "\(name)=\(value) %command%" + (rest.isEmpty ? "" : " " + rest)
    }
}

/// D3DMetal's Metal 4 switch as a launch option. NotProton passes D3DM_ variables to the game.
enum Metal4Option {
    static let variable = "D3DM_MTL4"

    static func current(in options: String) -> Metal4Mode {
        Metal4Mode.from(stored: LaunchOptions.value(of: variable, in: options))
    }

    /// The options with the switch set, or removed for Default.
    static func apply(_ mode: Metal4Mode, to options: String) -> String {
        LaunchOptions.setting(variable, to: mode.storedValue, in: options)
    }
}

/// D3DMetal's frame rate cap as a launch option.
enum FrameCap {
    static let variable = "D3DM_MAX_FPS"

    /// The usual rates, plus the one a game already has.
    static func choices(including current: Int) -> [Int] {
        Set([30, 40, 60, 120, 144] + (current > 0 ? [current] : [])).sorted()
    }

    static func current(in options: String) -> Int {
        LaunchOptions.value(of: variable, in: options).flatMap(Int.init) ?? 0
    }

    /// The options with the cap set, or removed for 0.
    static func apply(_ fps: Int, to options: String) -> String {
        LaunchOptions.setting(variable, to: fps > 0 ? String(fps) : nil, in: options)
    }
}
