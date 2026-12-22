import Foundation

/// Reads and edits the `[EnvironmentVariables]` section of CrossOver `.conf` files.
/// The same format is used by a bottle's `cxbottle.conf` and by the app-wide
/// `Contents/SharedSupport/CrossOver/etc/CrossOver.conf`; CrossOver's launcher applies
/// the app-wide file first and the bottle file on top of it.
enum CXConfig {
    static let section = "[EnvironmentVariables]"

    /// CrossOver's parser is case-insensitive and lets a later line override an earlier one.
    static func value(of key: String, in conf: URL) -> String? {
        guard let text = try? String(contentsOf: conf, encoding: .utf8) else { return nil }
        return value(of: key, inText: text)
    }

    static func value(of key: String, inText text: String, sectionName: String = section) -> String? {
        rawValue(of: key, inText: text, sectionName: sectionName).flatMap { $0 == undefined ? nil : $0 }
    }

    /// CrossOver's marker for a value deleted on purpose, which an inherited default does not refill.
    static let undefined = "<undef>"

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

    /// Edits all requested keys with one atomic write. Repeated sections are legal in CrossOver;
    /// remove shadowed assignments in every section so a later one cannot silently win.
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

/// Wine keeps a folder per loader in the temporary folder, named after the loader file's inode,
/// size and date, holding a link to ntdll.so by the app's full path. Renaming or moving CrossOver
/// keeps the inode, so Wine reuses the folder, finds the link broken and cannot start anything.
enum WineTemp {
    /// Removes those folders whose ntdll.so link no longer leads anywhere; Wine makes a new one
    /// at the next launch. Returns how many went.
    @discardableResult
    static func removeBroken(in directory: URL = FileManager.default.temporaryDirectory) -> Int {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        var removed = 0
        for name in names where name.hasPrefix("winetemp-") {
            let folder = directory.appendingPathComponent(name)
            let link = folder.appendingPathComponent("ntdll.so")
            // Only a link that exists itself and leads nowhere: anything else is left as it is.
            guard (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil,
                  !fm.fileExists(atPath: link.path) else { continue }
            if (try? fm.removeItem(at: folder)) != nil { removed += 1 }
        }
        return removed
    }
}

enum BottleEnv {
    struct Bottle: Identifiable, Hashable, Sendable {
        let name: String
        let conf: URL
        var managed = false
        var id: String { conf.path }
    }

    /// Resolve the shared CrossOver and Preview bottle paths without invoking a shell.
    static func discover(app: CrossOverBundle? = nil,
                         environment: [String: String] = ProcessInfo.processInfo.environment,
                         home: URL = FileManager.default.homeDirectoryForCurrentUser,
                         preferredDirectory: String? = nil) throws -> [Bottle] {
        let userFolder = home.appendingPathComponent("Library/Application Support/CrossOver")
        let userConfig = userFolder.appendingPathComponent("CrossOver.conf")
        var results: [Bottle] = []
        var seen = Set<String>()
        var bottlePath = environment["CX_BOTTLE_PATH"]
        var managedPath = environment["CX_MANAGED_BOTTLE_PATH"]
        var configuredPath: String?
        for conf in [app?.globalConfig, userConfig].compactMap({ $0 }) where FileSafety.exists(conf) {
            guard let data = try? Data(contentsOf: conf) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            bottlePath = CXConfig.value(of: "CX_BOTTLE_PATH", inText: text) ?? bottlePath
            managedPath = CXConfig.value(of: "CX_MANAGED_BOTTLE_PATH", inText: text) ?? managedPath
            configuredPath = CXConfig.value(of: "BottlePath", inText: text, sectionName: "[CrossOver]") ?? configuredPath
        }
        // The Mac GUI also stores the bottle location in the shared preferences domain.
        // Never consult live preferences when inspecting a separate home directory.
        let preference = preferredDirectory ?? (home == FileManager.default.homeDirectoryForCurrentUser
            ? CFPreferencesCopyAppValue("BottleDir" as CFString, "com.codeweavers.CrossOver" as CFString) as? String : nil)
        let privateRoot = [bottlePath, configuredPath, preference].compactMap { $0 }.first { !$0.isEmpty }
            ?? userFolder.appendingPathComponent("Bottles").path
        let managedRoot = managedPath.flatMap { $0.isEmpty ? nil : $0 } ?? "/Library/Application Support/CrossOver/Bottles"
        // If the same location is visible in both lists, keep it read-only.
        for (path, restricted) in [(managedRoot, true), (privateRoot, false)] {
            var expanded = path.replacingOccurrences(of: "${HOME}", with: home.path)
                .replacingOccurrences(of: "${USER}", with: environment["USER"] ?? NSUserName())
            if let app { expanded = expanded.replacingOccurrences(of: "${CX_ROOT}", with: app.sharedSupport.path) }
            for component in expanded.split(separator: ":") {
                var root = String(component)
                for (token, value) in [("~", home.path), ("$HOME", home.path), ("$CX_ROOT", app?.sharedSupport.path)] {
                    if let value, root == token || root.hasPrefix(token + "/") { root = value + root.dropFirst(token.count) }
                }
                // Other variables come from the environment, as in CrossOver's own shell expansion.
                for name in environment.keys.sorted(by: { $0.count > $1.count }) {
                    root = root.replacingOccurrences(of: "${\(name)}", with: environment[name]!)
                        .replacingOccurrences(of: "$" + name, with: environment[name]!)
                }
                // A location that still can't be resolved or opened holds no bottles to check.
                guard root.hasPrefix("/"), !root.contains("$") else { continue }
                let folder = URL(fileURLWithPath: root)
                guard FileSafety.exists(folder) else { continue }
                for name in ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).sorted() {
                    let conf = folder.appendingPathComponent(name).appendingPathComponent("cxbottle.conf")
                    guard FileSafety.exists(conf), seen.insert(conf.resolvingSymlinksInPath().path).inserted else { continue }
                    results.append(Bottle(name: name, conf: conf, managed: restricted))
                }
            }
        }
        return results
    }

    static func editableBottles(app: CrossOverBundle? = nil) throws -> [Bottle] {
        try discover(app: app).filter { !$0.managed }
    }

    /// A bottle with Wine processes still alive: its wineserver, and/or programs left over from a
    /// session (they survive the server and keep the environment they were launched with).
    struct RunningBottle: Sendable {
        let prefix: URL
        let serverPID: Int32?
        let wineserver: String?
        /// The CrossOver the session was started from (its SharedSupport/CrossOver folder), if known.
        let cxRoot: String?
        let clientPIDs: [Int32]

        /// True when that CrossOver no longer exists at that path (moved or renamed). Programs from
        /// any CrossOver then hang talking to this session.
        var isStale: Bool { cxRoot.map { !FileManager.default.fileExists(atPath: $0) } ?? false }
    }

    private struct Server { let pid: Int32; let binary: String; let prefix: URL; let cxRoot: String? }

    /// CrossOver Preview has one server per bottle type: wineserver-x86 and wineserver-arm64.
    static func isServer(_ path: String) -> Bool {
        let name = path.split(separator: "/").last ?? ""
        return name == "wineserver" || name.hasPrefix("wineserver-")
    }

    private static func servers() -> [Server] {
        guard let list = try? Shell.run("/bin/ps", ["-axo", "pid=,comm="]) else { return [] }
        var found: [Server] = []
        for line in list.stdout.split(separator: "\n") {
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            guard parts.count == 2, isServer(String(parts[1])), let pid = Int32(parts[0]) else { continue }
            guard let env = try? Shell.run("/bin/ps", ["-E", "-p", String(pid), "-o", "command="]),
                  let range = env.stdout.range(of: #"WINEPREFIX=(.+?)(?= [A-Za-z_][A-Za-z0-9_]*=|$)"#, options: .regularExpression) else { continue }
            let prefix = env.stdout[range].dropFirst("WINEPREFIX=".count).trimmingCharacters(in: .whitespacesAndNewlines)
            var cxRoot: String?
            if let rootRange = env.stdout.range(of: #"CX_ROOT=(.+?)(?= [A-Za-z_][A-Za-z0-9_]*=|$)"#, options: .regularExpression) {
                cxRoot = env.stdout[rootRange].dropFirst("CX_ROOT=".count).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            found.append(Server(pid: pid, binary: String(parts[1]), prefix: URL(fileURLWithPath: prefix).standardizedFileURL, cxRoot: cxRoot))
        }
        return found
    }

    /// Wine shows a program under its Windows path or a bare name; Mac programs have a full path.
    private static func mayBeWine(_ path: String) -> Bool {
        let command = path.lowercased()
        return !path.hasPrefix("/") || command.hasSuffix(".exe") || command.contains("wine")
    }

    /// Wine client processes (Windows programs and Wine helpers) that belong to a bottle. They
    /// don't expose their environment, but `lsof` shows files they hold in the bottle or in its
    /// wineserver's folder, which stay open after the wineserver has gone.
    private static func clientPIDs(inPrefix prefix: URL) -> [Int32] {
        guard let list = try? Shell.run("/bin/ps", ["-axo", "pid=,comm="]) else { return [] }
        var pids: [Int32] = []
        let me = getpid()
        for line in list.stdout.split(separator: "\n") {
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let pid = Int32(parts[0]), pid != me else { continue }
            let command = String(parts[1])
            if mayBeWine(command), !isServer(command) { pids.append(pid) }
        }
        guard !pids.isEmpty,
              let out = try? Shell.run("/usr/sbin/lsof", ["-Fpn", "-p", pids.map(String.init).joined(separator: ",")]) else { return [] }
        let roots = [prefix.path] + (BottleConfigLock.id(of: prefix).map { ["/private/tmp/.wine-\(getuid())/server-" + $0] } ?? [])
        var matched = Set<Int32>()
        var current: Int32?
        for line in out.stdout.split(separator: "\n") {
            if line.hasPrefix("p") { current = Int32(line.dropFirst()) }
            else if line.hasPrefix("n"), let pid = current {
                let path = line.dropFirst()
                if roots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { matched.insert(pid) }
            }
        }
        return matched.sorted()
    }

    /// CrossOver's launcher apps for a bottle (the "Steam" icon in the Dock, for example) live in
    /// ~/Applications/CrossOver/<bottle>/ and keep running as "Menu Helper" while the program runs.
    private static func launcherPIDs(forBottleNamed name: String) -> [Int32] {
        guard let list = try? Shell.run("/bin/ps", ["-axo", "pid=,comm="]) else { return [] }
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/CrossOver/\(name)/").path
        var pids: [Int32] = []
        for line in list.stdout.split(separator: "\n") {
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let pid = Int32(parts[0]), parts[1].hasPrefix(folder + "/") else { continue }
            pids.append(pid)
        }
        return pids
    }

    static func runningBottle(for bottle: Bottle) -> RunningBottle? {
        let prefix = bottle.conf.deletingLastPathComponent().standardizedFileURL
        let server = servers().first { $0.prefix == prefix }
        let clients = clientPIDs(inPrefix: prefix) + launcherPIDs(forBottleNamed: bottle.name)
        guard server != nil || !clients.isEmpty else { return nil }
        return RunningBottle(prefix: prefix, serverPID: server?.pid, wineserver: server?.binary, cxRoot: server?.cxRoot, clientPIDs: clients)
    }

    /// Bottle sessions started from the given CrossOver app, used by scoped settings controls.
    static func runningBottles(startedFrom app: URL) -> [RunningBottle] {
        let root = app.appendingPathComponent("Contents/SharedSupport/CrossOver").standardizedFileURL.path
        let bottles = (try? discover(app: CrossOverBundle(url: app))) ?? []
        return bottles.compactMap(runningBottle(for:)).filter { $0.cxRoot.map { URL(fileURLWithPath: $0).standardizedFileURL.path == root } ?? false }
    }

    struct AppProcess: Hashable, Sendable {
        let pid: Int32
        /// The program's file name: `services.exe`, not its whole Windows path.
        let name: String
        let seconds: Int
    }

    /// The processes running out of this app: empty when none, nil when `ps` or `lsof` failed and
    /// the answer is unknown. Checks open files as well as executable paths, so orphaned Wine
    /// clients count after their wineserver has exited. Stops nothing.
    static func processesUsingApp(_ app: URL) -> [AppProcess]? {
        guard let list = try? Shell.run("/bin/ps", ["-axo", "pid=,etime=,comm="], timeout: 20) else { return nil }
        let root = app.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        var candidates: [AppProcess] = []
        var found: [AppProcess] = []
        for line in list.stdout.split(separator: "\n") {
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let pid = Int32(parts[0]), pid != getpid() else { continue }
            let path = String(parts[2]).trimmingCharacters(in: .whitespaces)
            let name = String(path.split(whereSeparator: { "\\/".contains($0) }).last ?? Substring(path))
            let process = AppProcess(pid: pid, name: name, seconds: elapsedSeconds(String(parts[1])))
            if path.hasPrefix(root) { found.append(process); continue }
            if mayBeWine(path) { candidates.append(process) }
        }
        guard !candidates.isEmpty else { return found.sorted { $0.name < $1.name } }
        // Generous: lsof walks every open file of every candidate, and a machine running Steam
        // or a browser has thousands.
        guard let files = try? Shell.run("/usr/sbin/lsof", ["-Fpn", "-p", candidates.map { String($0.pid) }.joined(separator: ",")],
                                         timeout: 90) else { return nil }
        // lsof groups its output: a "p<pid>" line, then the files that process holds.
        var current: String?
        for line in files.stdout.split(separator: "\n") {
            if line.hasPrefix("p") { current = String(line.dropFirst()) }
            else if line.hasPrefix("n" + root), let pid = current,
                    let match = candidates.first(where: { String($0.pid) == pid }) {
                found.append(match)
                current = nil
            }
        }
        return Array(Set(found)).sorted { $0.name < $1.name }
    }

    /// `ps` elapsed time, `[[dd-]hh:]mm:ss`, in seconds.
    static func elapsedSeconds(_ text: String) -> Int {
        let dayParts = text.split(separator: "-")
        let days = dayParts.count == 2 ? Int(dayParts[0]) ?? 0 : 0
        let clock = (dayParts.last ?? "").split(separator: ":").compactMap { Int($0) }
        return days * 86_400 + clock.reduce(0) { $0 * 60 + $1 }
    }

    /// Ends everything in the bottle the way CrossOver's own Quit does, then makes sure of it.
    /// The server is asked to stop its clients politely, then hard; whatever survives that (or was
    /// already orphaned) is ended directly, identified by the files it holds inside the bottle.
    /// Process ids are looked up afresh here: the snapshot may be minutes old.
    static func quit(_ running: RunningBottle) throws {
        if let server = servers().first(where: { $0.prefix == running.prefix }) {
            let pid = server.pid
            let env = ["WINEPREFIX": running.prefix.path]
            if FileManager.default.isExecutableFile(atPath: server.binary) {
                _ = try? Shell.run(server.binary, ["-k15"], environment: env)
                if !waitForExit(pid, seconds: 8) {
                    _ = try? Shell.run(server.binary, ["-k"], environment: env)
                    _ = waitForExit(pid, seconds: 4)
                }
            }
            if kill(pid, 0) == 0 { kill(pid, SIGKILL); _ = waitForExit(pid, seconds: 2) }
        }
        end(clientPIDs(inPrefix: running.prefix) + launcherPIDs(forBottleNamed: running.prefix.lastPathComponent))
    }

    /// Asks each process to stop, and ends any still there a few seconds later.
    static func end(_ pids: [Int32]) {
        pids.forEach { kill($0, SIGTERM) }
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline, pids.contains(where: { kill($0, 0) == 0 }) { Thread.sleep(forTimeInterval: 0.25) }
        let left = pids.filter { kill($0, 0) == 0 }
        left.forEach { kill($0, SIGKILL) }
        _ = left.allSatisfy { waitForExit($0, seconds: 2) }
    }

    private static func waitForExit(_ pid: Int32, seconds: Double) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if kill(pid, 0) != 0 { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return kill(pid, 0) != 0
    }
}

/// How a bottle handles Metal 4 in D3DMetal. D3DMetal reads `D3DM_MTL4` once per process with
/// `atoi`: an absent variable means the toolkit's default. Turning it off requires writing "0",
/// not removing the line.
enum Metal4Mode: String, CaseIterable, Identifiable {
    case automatic, on, off
    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return "Default"
        case .on: return "On"
        case .off: return "Off"
        }
    }

    /// The value to store, or nil to remove the line.
    var storedValue: String? {
        switch self {
        case .automatic: return nil
        case .on: return "1"
        case .off: return "0"
        }
    }

    static func from(stored: String?) -> Metal4Mode {
        guard let stored else { return .automatic }
        return (Int(stored.trimmingCharacters(in: .whitespaces)) ?? 0) != 0 ? .on : .off
    }

    /// The default is chosen by the installed toolkit, not by this UI.
    static var defaultDescription: String {
        "Default lets the toolkit decide. GPTK 4 beta 4 uses Metal 4 by default on macOS 27 or later."
    }
}

/// The D3DMetal switches this app manages. Each maps to one environment variable.
/// DXMT keeps its own options in one string: `"d3d11.preferredMaxFrameRate=60;dxgi.forceSDR=True"`,
/// read from the DXMT_CONFIG environment variable. Its frame limiter is separate from D3DMetal's.
enum DXMTConfig {
    static let frameRateKey = "d3d11.preferredMaxFrameRate"

    private static func entries(_ value: String?) -> [String] {
        (value ?? "").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func key(_ entry: String) -> String { key(of: entry) }

    private static func key(of entry: String) -> String {
        String(entry.prefix(while: { $0 != "=" })).trimmingCharacters(in: .whitespaces)
    }

    /// Every option except the frame limiter, so anything else set here survives a change.
    static func otherOptions(in value: String?) -> [String] {
        entries(value).filter { key(of: $0).caseInsensitiveCompare(frameRateKey) != .orderedSame }
    }

    static func frameRate(in value: String?) -> Int? {
        entries(value).first { key(of: $0).caseInsensitiveCompare(frameRateKey) == .orderedSame }
            .flatMap { Int($0.drop(while: { $0 != "=" }).dropFirst().trimmingCharacters(in: .whitespaces)) }
    }

    /// 0 is DXMT's own default and means no limit.
    static func string(keeping others: [String], frameRate: Int) -> String {
        (others + ["\(frameRateKey)=\(frameRate)"]).joined(separator: ";")
    }
}

struct GraphicsSettings: Sendable, Equatable {
    var fpsCap: Int? = nil
    var metalHUD = false
    /// What the swapped-in MoltenVK build's games need, set only when one is installed.
    var moltenVK: [String: String] = [:]
    var storeInCopy = true

    // Leave DLSS and backend selection to CrossOver. Only write requested options.
    var assignments: [(key: String, value: String?)] {
        [("D3DM_MAX_FPS", fpsCap.map(String.init)),
         ("MTL_HUD_ENABLED", metalHUD ? "1" : nil)]
            + MoltenVKLibrary.allSettings.keys.sorted().map { ($0, moltenVK[$0]) }
    }

    var summary: String {
        let choices = assignments.compactMap { key, value in value.map { "\(key)=\($0)" } }
        return choices.isEmpty ? "unchanged" : choices.joined(separator: ", ")
    }

    /// Human-readable outcome of `apply`.
    func describe(_ changes: [String]) -> String {
        changes.isEmpty ? "already set" : changes.joined(separator: ", ")
    }

    /// Writes the settings into one config file and reports what changed. Existing values for
    /// switches this request doesn't set (a cap set earlier from the options popover) are kept.
    func apply(to conf: URL) throws -> [String] {
        // Changing MoltenVK builds takes out what the last one's games needed, unless it was edited by hand.
        let stale = moltenVK.isEmpty ? [:] : MoltenVKLibrary.allSettings.filter {
            moltenVK[$0.key] == nil && CXConfig.value(of: $0.key, in: conf) == $0.value
        }
        var list = assignments.filter { $0.value != nil || stale[$0.key] != nil }
        // The cap covers both translation layers; DXMT games ignore D3DMetal's.
        if let fpsCap {
            let others = DXMTConfig.otherOptions(in: CXConfig.value(of: "DXMT_CONFIG", in: conf))
            list.append(("DXMT_CONFIG", DXMTConfig.string(keeping: others, frameRate: fpsCap)))
        }
        return try CXConfig.apply(list, to: conf)
    }
}
