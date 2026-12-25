import Foundation

/// Reads and edits the `[EnvironmentVariables]` section of CrossOver's app-wide `CrossOver.conf` and
/// a bottle's `cxbottle.conf`. A bottle's values override the app-wide ones.
enum CXConfig {
    static let section = "[EnvironmentVariables]"

    /// CrossOver's marker for a value deleted on purpose, which an inherited default does not refill.
    static let undefined = "<undef>"

    /// The value in effect. Keys ignore case and the last line wins, as in CrossOver's own parser.
    static func value(of key: String, in conf: URL) -> String? {
        rawValue(of: key, in: conf).flatMap { $0 == undefined ? nil : $0 }
    }

    static func value(of key: String, inText text: String, sectionName: String = section) -> String? {
        rawValue(of: key, inText: text, sectionName: sectionName).flatMap { $0 == undefined ? nil : $0 }
    }

    /// The last assignment as written, `<undef>` included.
    static func rawValue(of key: String, in conf: URL) -> String? {
        guard let text = try? String(contentsOf: conf, encoding: .utf8) else { return nil }
        return rawValue(of: key, inText: text)
    }

    static func rawValue(of key: String, inText text: String, sectionName: String = section) -> String? {
        var inSection = false
        var found: String?
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") { inSection = isSectionHeader(trimmed, sectionName: sectionName); continue }
            guard inSection, let (k, v) = parseAssignment(trimmed), k.caseInsensitiveCompare(key) == .orderedSame else { continue }
            found = v
        }
        return found
    }

    private static func isSectionHeader(_ line: String, sectionName: String = section) -> Bool {
        guard let end = line.firstIndex(of: "]") else { return false }
        let suffix = line[line.index(after: end)...].trimmingCharacters(in: .whitespaces)
        return String(line[...end]).caseInsensitiveCompare(sectionName) == .orderedSame
            && (suffix.isEmpty || suffix.hasPrefix(";") || suffix.hasPrefix("#"))
    }

    @discardableResult
    static func set(_ key: String, to value: String?, in conf: URL) throws -> Bool {
        try apply([(key, value)], to: conf).contains(key)
    }

    /// Edits all the keys in one atomic write and returns the ones that changed. A file can repeat
    /// a section, so a key is changed in every one of them.
    @discardableResult
    static func apply(_ assignments: [(String, String?)], to conf: URL) throws -> [String] {
        let original = try String(contentsOf: conf, encoding: .utf8)
        let newline = original.contains("\r\n") ? "\r\n" : "\n"
        var text = original.replacingOccurrences(of: "\r\n", with: "\n")
        var changed: [String] = []
        for (key, value) in assignments {
            guard key.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil,
                  value?.rangeOfCharacter(from: CharacterSet(charactersIn: "\"\\").union(.controlCharacters)) == nil else {
                throw PatchError.io("Cannot write the setting \(key) to \(conf.lastPathComponent): the name or value contains characters CrossOver's config format cannot hold.")
            }
            var lines = text.components(separatedBy: "\n")
            var headers: [Int] = []
            var matches: [Int] = []
            var inSection = false
            for (index, line) in lines.enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("[") {
                    inSection = isSectionHeader(trimmed)
                    if inSection { headers.append(index) }
                } else if inSection, parseAssignment(trimmed)?.0.caseInsensitiveCompare(key) == .orderedSame {
                    matches.append(index)
                }
            }
            if let value {
                let assignment = "\"\(key)\" = \"\(value)\""
                if let last = matches.last {
                    lines[last] = assignment
                    for index in matches.dropLast().reversed() { lines.remove(at: index) }
                } else if let header = headers.last {
                    let end = ((header + 1)..<lines.count).first { lines[$0].trimmingCharacters(in: .whitespaces).hasPrefix("[") } ?? lines.count
                    lines.insert(assignment, at: end)
                } else {
                    if lines.last?.isEmpty == false { lines.append("") }
                    lines += [section, assignment, ""]
                }
            } else {
                for index in matches.reversed() { lines.remove(at: index) }
            }
            let updated = lines.joined(separator: "\n")
            if updated != text { changed.append(key); text = updated }
        }
        guard !changed.isEmpty else { return [] }
        try backupOnce(conf)
        try text.replacingOccurrences(of: "\n", with: newline).write(to: conf, atomically: true, encoding: .utf8)
        return changed
    }

    private static func backupOnce(_ conf: URL) throws {
        let backup = conf.appendingPathExtension("gptkpatcher.bak")
        if !FileManager.default.fileExists(atPath: backup.path) {
            try FileManager.default.copyItem(at: conf, to: backup)
        }
    }

    /// `"Key" = "Value"`, optionally followed by a `; comment`.
    private static func parseAssignment(_ line: String) -> (String, String)? {
        guard !line.hasPrefix(";"), !line.hasPrefix("#"), let eq = line.range(of: "=") else { return nil }
        let key = line[..<eq.lowerBound].trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        var rest = line[eq.upperBound...].trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("\""), let close = rest.dropFirst().firstIndex(of: "\"") {
            rest = String(rest[rest.index(after: rest.startIndex)..<close])
        } else if let comment = rest.firstIndex(of: ";") {
            rest = rest[..<comment].trimmingCharacters(in: .whitespaces)
        }
        return key.isEmpty ? nil : (key, rest)
    }
}
