import Foundation

/// Reads Valve's text format, and changes launch options without touching the rest of the file.
enum VDF {
    private static let appsPath = ["userlocalconfigstore", "software", "valve", "steam", "apps"]

    private enum Token { case string(String, Range<String.Index>), open(String.Index), close(String.Index) }

    private static func tokens(_ string: String) -> [Token] {
        // By code point: a quote and an accent after it would otherwise read as one character.
        let text = string.unicodeScalars
        var result: [Token] = []
        var i = text.startIndex
        while i < text.endIndex {
            switch text[i] {
            case "{": result.append(.open(i)); i = text.index(after: i)
            case "}": result.append(.close(i)); i = text.index(after: i)
            case "\"":
                let start = text.index(after: i)
                var j = start
                while j < text.endIndex, text[j] != "\"" {
                    j = text.index(j, offsetBy: text[j] == "\\" ? 2 : 1, limitedBy: text.endIndex) ?? text.endIndex
                }
                result.append(.string(String(text[start..<j]), start..<j))
                i = j < text.endIndex ? text.index(after: j) : j
            default: i = text.index(after: i)
            }
        }
        return result
    }

    private static func unescaped(_ raw: String) -> String {
        var out = "", escaped = false
        for character in raw {
            if escaped {
                out.append(character == "n" ? "\n" : character == "t" ? "\t" : character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                out.append(character)
            }
        }
        return out
    }

    private static func escaped(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\t", with: "\\t")
    }

    /// Every value stored under `key`, at any depth.
    static func values(of key: String, in text: String) -> [String] {
        var found: [String] = []
        var pending: String?
        for token in tokens(text) {
            switch token {
            case .string(let value, _):
                if let name = pending {
                    if name.caseInsensitiveCompare(key) == .orderedSame { found.append(unescaped(value)) }
                    pending = nil
                } else { pending = value }
            case .open, .close: pending = nil
            }
        }
        return found
    }

    /// Where each game's launch options are, and where new ones would go.
    private struct Layout {
        var values: [String: Range<String.Index>] = [:]
        var appEnds: [String: String.Index] = [:]
        var appsEnd: String.Index?
        var braces = 0
    }

    private static func layout(of text: String) -> Layout {
        var layout = Layout()
        var path: [String] = []
        var pending: String?
        /// The game whose section this is.
        var app: String? { path.count == appsPath.count + 1 && path.starts(with: appsPath) ? path.last : nil }
        for token in tokens(text) {
            switch token {
            case .string(let value, let range):
                if let name = pending {
                    if let app, name.lowercased() == "launchoptions" { layout.values[app] = range }
                    pending = nil
                } else { pending = value }
            case .open:
                layout.braces += 1
                path.append((pending ?? "").lowercased())
                pending = nil
            case .close(let index):
                layout.braces += 1
                if let app { layout.appEnds[app] = index }
                if path == appsPath { layout.appsEnd = index }
                _ = path.popLast()
                pending = nil
            }
        }
        return layout
    }

    /// Every game's launch options, by app id.
    static func launchOptions(in text: String) -> [String: String] {
        layout(of: text).values.mapValues { unescaped(String(text.unicodeScalars[$0])) }
    }

    static func launchOptions(for app: String, in text: String) -> String? { launchOptions(in: text)[app] }

    /// The file with one game's launch options replaced.
    static func settingLaunchOptions(_ options: String, for app: String, in text: String) -> String? {
        editingLaunchOptions([(app, { _ in options })], in: text)
    }

    /// The file with games' launch options changed, each from what it has now. Nil when the file has
    /// no apps section, or when the result doesn't read back correctly. The file is read once
    /// however many games change, since it is large.
    static func editingLaunchOptions(_ edits: [Steam.Edit], in text: String) -> String? {
        let layout = layout(of: text)
        let scalars = text.unicodeScalars
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        var wanted: [String: String] = [:]
        for (app, edit) in edits {
            wanted[app] = edit(wanted[app] ?? layout.values[app].map { unescaped(String(scalars[$0])) } ?? "")
        }
        // Lines above a closing brace, with the file's own indent and line endings.
        func lines(above brace: String.Index, _ make: (_ indent: String) -> String) -> (Range<String.Index>, String) {
            var start = brace
            while start > scalars.startIndex, " \t".unicodeScalars.contains(scalars[scalars.index(before: start)]) {
                start = scalars.index(before: start)
            }
            let ownLine = start == scalars.startIndex || "\r\n".unicodeScalars.contains(scalars[scalars.index(before: start)])
            return (start..<start, (ownLine ? "" : newline) + make(String(scalars[start..<brace]) + "\t"))
        }
        var changes: [(range: Range<String.Index>, text: String)] = []
        var added = 0
        for (app, options) in wanted.sorted(by: { $0.key < $1.key }) {
            let value = escaped(options)
            if let range = layout.values[app] {
                changes.append((range, value))
            } else if let end = layout.appEnds[app] {
                changes.append(lines(above: end) { "\($0)\"LaunchOptions\"\t\t\"\(value)\"\(newline)" })
            } else if let end = layout.appsEnd {
                changes.append(lines(above: end) { "\($0)\"\(app)\"\(newline)\($0){\(newline)\($0)\t\"LaunchOptions\"\t\t\"\(value)\"\(newline)\($0)}\(newline)" })
                added += 1
            } else {
                return nil
            }
        }
        var result = ""
        var position = text.startIndex
        for change in changes.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            result += text[position..<change.range.lowerBound] + change.text
            position = change.range.upperBound
        }
        result += text[position...]
        let after = Self.layout(of: result)
        guard after.braces - layout.braces == 2 * added,
              wanted.allSatisfy({ app, options in after.values[app].map { unescaped(String(result.unicodeScalars[$0])) } == options })
        else { return nil }
        return result
    }
}
