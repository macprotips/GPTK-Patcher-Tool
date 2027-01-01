import Foundation

extension BottleEnv {
    /// A bottle with Wine processes still alive: its wineserver, or programs left from a session.
    struct RunningBottle: Sendable {
        let prefix: URL
        let servers: Set<Identity>
        let clients: Set<Identity>
        var serverPID: Int32? { servers.first?.pid }
        /// The CrossOver that started the session (its SharedSupport/CrossOver folder), if known.
        let cxRoot: String?
        var clientPIDs: [Int32] { clients.map(\.pid).sorted() }

        /// That CrossOver has been moved or renamed, so programs hang talking to this session.
        var isStale: Bool { cxRoot.map { !FileManager.default.fileExists(atPath: $0) } ?? false }
    }

    struct AppProcess: Hashable, Sendable {
        let pid: Int32
        let name: String
        let seconds: Int
        var identity: Identity?
    }

    /// A PID can be reused and a process can replace its executable while we're waiting.
    struct Identity: Hashable, Sendable {
        let pid: Int32
        let executable: String
        private let started: UInt64

        init?(_ pid: Int32) {
            guard pid > 1, pid != getpid() else { return nil }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
                  info.pbi_uid == geteuid(), info.pbi_ruid == getuid(), info.pbi_status != SZOMB else { return nil }
            var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
            self.pid = pid
            executable = String(cString: path)
            started = info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
        }

        var current: Bool { Identity(pid) == self }

        func signal(_ number: Int32) {
            if current { kill(pid, number) }
        }
    }

    static func runningBottle(for bottle: Bottle) throws -> RunningBottle? {
        try scan([bottle.conf.deletingLastPathComponent()]).first
    }

    static func runningBottles(startedFrom app: URL) throws -> [RunningBottle] {
        let bundle = try CrossOverBundle(url: app)
        let prefixes = try discover(app: bundle).map { $0.conf.deletingLastPathComponent() }
        return try scan(prefixes, owner: canonicalPath(bundle.sharedSupport))
    }

    /// CrossOver groups launchers by program. Steam/Steam (test).app can belong to the test bottle.
    private static func isLauncher(_ path: String, home: URL) -> Bool {
        path.hasSuffix(".app/Contents/MacOS/Menu Helper")
            && path.hasPrefix(canonicalPath(home.appendingPathComponent("Applications/CrossOver")) + "/")
    }

    /// Steam helpers can outlive Wine and lack WINEPREFIX. Match their open bottle files.
    static func scan(_ prefixes: [URL], owner: String? = nil,
                     home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> [RunningBottle] {
        guard !prefixes.isEmpty else { return [] }
        let failure = PatchError.io("Couldn't check which programs are running in CrossOver. Try again.")
        guard let processes = listProcesses() else { throw failure }
        let roots = prefixes.map(bottleRoots)
        var candidates: [(id: Identity, prefix: String?, owner: String?)] = []
        var inspect: [Int32] = []
        for process in processes {
            guard let id = Identity(process.pid) else { continue }
            let path = id.executable
            let loader = temporaryLoaderRoot(path)
            guard isWineExecutable(path) || loader != nil || isLauncher(path, home: home) else { continue }
            let env = wineEnvironment(id.pid)
            let prefix = env["WINEPREFIX"].map { canonicalPath(URL(fileURLWithPath: $0)) }
            if let prefix, !roots.contains(where: { $0[0] == prefix }) { continue }
            let cx = loader ?? crossOverRoot(path) ?? env["CX_ROOT"].map { canonicalPath(URL(fileURLWithPath: $0)) }
            if prefix == nil || cx == nil { inspect.append(id.pid) }
            candidates.append((id, prefix, cx))
        }
        guard let files = inspect.isEmpty ? [:] : openFiles(of: inspect) else { throw failure }
        var matched = [Int: [(id: Identity, owner: String?)]]()
        for candidate in candidates {
            let paths = files[candidate.id.pid] ?? []
            let index: Int?
            if let prefix = candidate.prefix {
                index = roots.firstIndex { $0[0] == prefix }
            } else {
                let matches = roots.indices.filter { i in
                    paths.contains { path in roots[i].contains { path == $0 || path.hasPrefix($0 + "/") } }
                }
                guard matches.count <= 1 else { throw failure }
                index = matches.first
            }
            guard let index else { continue }
            let cx = candidate.owner ?? paths.first(where: { $0.hasSuffix("/ntdll.so") }).flatMap { crossOverRoot(String($0)) }
            matched[index, default: []].append((candidate.id, cx))
        }
        return prefixes.indices.compactMap { i in
            guard let group = matched[i] else { return nil }
            let serverOwner = group.first { isServer($0.id.executable) }?.owner
            let targets = group.filter { owner == nil || ($0.owner ?? serverOwner) == owner }
            guard !targets.isEmpty else { return nil }
            let ids = Set(targets.map(\.id))
            let servers = ids.filter { isServer($0.executable) }
            return RunningBottle(prefix: prefixes[i], servers: servers, clients: ids.subtracting(servers),
                                 cxRoot: owner ?? serverOwner ?? targets.compactMap(\.owner).first)
        }
    }

    /// Remember verified bottles during Quit All in case a helper starts after its server exits.
    struct Session {
        fileprivate var prefixes = Set<String>()
    }

    static func processesUsingApp(_ app: URL) -> [AppProcess]? {
        var session = Session()
        return processesUsingApp(app, session: &session)
    }

    /// Only match Windows programs by their real loader and the CrossOver copy running them.
    static func processesUsingApp(_ app: URL, session: inout Session) -> [AppProcess]? {
        guard let processes = listProcesses() else { return nil }
        let root = canonicalPath(app) + "/"
        let cxRoot = root + "Contents/SharedSupport/CrossOver"
        var found: [AppProcess] = []
        var candidates: [(entry: AppProcess, prefix: String?)] = []
        for process in processes {
            let identity = Identity(process.pid)
            var entry = AppProcess(pid: process.pid, name: fileName(process.path), seconds: process.seconds, identity: identity)
            guard let path = identity?.executable else {
                // An inaccessible process can block a patch, but can't be signalled.
                if process.path.hasPrefix(root) { found.append(entry) }
                else if process.path.lowercased().hasSuffix(".exe") || isWineExecutable(process.path) {
                    candidates.append((entry, nil))
                }
                continue
            }
            let bundled = path.hasPrefix(root)
            let launcher = isLauncher(path, home: FileManager.default.homeDirectoryForCurrentUser)
            let temporary = temporaryLoaderRoot(path)
            guard isWineExecutable(path) || temporary != nil || launcher else {
                if bundled {
                    if !path.hasPrefix(root + "Contents/MacOS/") { entry.identity = nil }
                    found.append(entry)
                }
                continue
            }
            if !bundled && path.contains(".app/Contents/SharedSupport/CrossOver/") { continue }
            let env = wineEnvironment(process.pid)
            let prefix = env["WINEPREFIX"].map { canonicalPath(URL(fileURLWithPath: $0)) }
            let owner = env["CX_ROOT"].map { canonicalPath(URL(fileURLWithPath: $0)) }
            if !bundled {
                if let owner, owner != cxRoot { continue }
                if let temporary, temporary != cxRoot { continue }
            }
            if bundled || owner == cxRoot || temporary == cxRoot {
                found.append(entry)
                if isServer(path), let prefix, FileManager.default.fileExists(atPath: prefix + "/cxbottle.conf") {
                    session.prefixes.insert(prefix)
                }
            } else {
                candidates.append((entry, prefix))
            }
        }
        var unresolved: [(entry: AppProcess, prefix: String?)] = []
        for (entry, prefix) in candidates {
            if let prefix, session.prefixes.contains(prefix) { found.append(entry) }
            else { unresolved.append((entry, prefix)) }
        }
        if !unresolved.isEmpty {
            let roots = session.prefixes.flatMap { bottleRoots(URL(fileURLWithPath: $0)).map { $0 + "/" } }
            guard let files = openFiles(of: unresolved.map(\.entry.pid)) else { return nil }
            for (entry, prefix) in unresolved {
                if files[entry.pid]?.contains(where: { file in
                    file.hasPrefix(root) || (prefix == nil && roots.contains { file.hasPrefix($0) })
                }) == true {
                    found.append(entry)
                }
            }
        }
        return found.sorted { $0.name < $1.name }
    }

    private static func canonicalPath(_ url: URL) -> String {
        let resolved = url.resolvingSymlinksInPath()
        return (try? resolved.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath) ?? resolved.path
    }

    // MARK: Quitting

    /// Keep the confirmed bottles in scope while Steam exits and starts replacement helpers.
    static func quit(_ bottles: [RunningBottle], owner: String? = nil,
                     home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let prefixes = bottles.map(\.prefix)
        try quitSessions {
            try scan(prefixes, owner: owner, home: home)
        }
    }

    /// An incomplete scan never counts as quiet. Recheck identity before each signal.
    static func quitSessions(scan: () throws -> [RunningBottle]) throws {
        var quiet = false
        var attempts = 0
        var retries = 2
        var pending = Set<Identity>()
        while true {
            let running: [RunningBottle]
            do {
                running = try scan()
            } catch {
                guard retries > 0 else { throw error }
                retries -= 1
                quiet = false
                Thread.sleep(forTimeInterval: 0.3)
                continue
            }
            pending = pending.filter(\.current)
            if running.isEmpty && pending.isEmpty {
                if quiet { return }
                quiet = true
            } else {
                guard attempts < 4 else {
                    throw PatchError.stillRunning("Some programs are still running in CrossOver. Try quitting them again.")
                }
                attempts += 1
                quiet = false
                let targets = Set(running.flatMap { $0.servers.union($0.clients) })
                pending.formUnion(targets)
                if !targets.isEmpty { end(targets) }
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    static func end(_ targets: Set<Identity>) {
        targets.forEach { $0.signal(SIGTERM) }
        waitForExit(targets, seconds: 2)
        targets.forEach { $0.signal(SIGKILL) }
        waitForExit(targets, seconds: 1)
    }

    private static func waitForExit(_ targets: Set<Identity>, seconds: Double) {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < deadline, targets.contains(where: \.current) {
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    // MARK: Listing processes

    private struct ListedProcess {
        let pid: Int32
        let seconds: Int
        let path: String
    }

    /// Every process but this one, or nil when `ps` failed.
    private static func listProcesses() -> [ListedProcess]? {
        guard let list = try? Shell.check("/bin/ps", ["-axww", "-o", "pid=,etime=,comm="], timeout: 5),
              !list.stdout.isEmpty else { return nil }
        return list.stdout.split(separator: "\n").compactMap { line in
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 2)
            guard parts.count == 3, let pid = Int32(parts[0]), pid != getpid() else { return nil }
            return ListedProcess(pid: pid, seconds: elapsedSeconds(String(parts[1])),
                                 path: parts[2].trimmingCharacters(in: .whitespaces))
        }
    }

    /// Use -nP to avoid blocking on network lookups during a process scan.
    private static func openFiles(of pids: [Int32]) -> [Int32: [Substring]]? {
        guard let output = try? Shell.run("/usr/sbin/lsof", ["-nP", "-Fpn", "-p", pids.map(String.init).joined(separator: ",")],
                                          timeout: 10) else { return nil }
        // A "p<pid>" line, then an "n<path>" line for each file that process holds.
        var files: [Int32: [Substring]] = [:]
        var current: Int32?
        for line in output.stdout.split(separator: "\n") {
            if line.hasPrefix("p") { current = Int32(line.dropFirst()) }
            else if line.hasPrefix("n"), let pid = current { files[pid, default: []].append(line.dropFirst()) }
        }
        guard pids.allSatisfy({ files[$0] != nil || Identity($0) == nil }) else { return nil }
        return files
    }

    static func elapsedSeconds(_ text: String) -> Int {
        let dayParts = text.split(separator: "-")
        let days = dayParts.count == 2 ? Int(dayParts[0]) ?? 0 : 0
        let clock = (dayParts.last ?? "").split(separator: ":").compactMap { Int($0) }
        return days * 86_400 + clock.reduce(0) { $0 * 60 + $1 }
    }

    private static func fileName(_ path: String) -> String {
        String(path.split(whereSeparator: { "\\/".contains($0) }).last ?? Substring(path))
    }

    // MARK: Wine processes

    /// CrossOver Preview has one server per bottle type: wineserver-x86 and wineserver-arm64.
    static func isServer(_ path: String) -> Bool {
        let name = path.split(separator: "/").last ?? ""
        return name == "wineserver" || name.hasPrefix("wineserver-")
    }

    /// Windows Steam and its helpers can change their displayed names.
    private static func isWineExecutable(_ path: String) -> Bool {
        let name = fileName(path).lowercased()
        guard name.hasPrefix("wine") else { return false }
        return name.range(of: #"^wine(32|32on64|64|loader(32|64)?|server)?(-(preloader|x86|x86_64|arm64|aarch64))?$"#,
                          options: .regularExpression) != nil
    }

    /// Wine can give the executable the Windows program's name in a temporary loader folder.
    private static func temporaryLoaderRoot(_ path: String) -> String? {
        guard path.contains("/winetemp-"), path.lowercased().hasSuffix(".exe") || isWineExecutable(path) else { return nil }
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
        let link = folder.appendingPathComponent("ntdll.so")
        guard folder.lastPathComponent.hasPrefix("winetemp-"),
              (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil else { return nil }
        return crossOverRoot(canonicalPath(link))
    }

    private static func crossOverRoot(_ library: String) -> String? {
        guard let range = library.range(of: ".app/Contents/SharedSupport/CrossOver/") else { return nil }
        return String(library[..<range.upperBound].dropLast())
    }

    /// Read only Wine's path variables. Skip argv so text in a command isn't treated as a setting.
    private static func wineEnvironment(_ pid: Int32) -> [String: String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [:] }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return [:] }
        let argc = bytes.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        guard argc > 0, let end = bytes[4..<size].firstIndex(of: 0) else { return [:] }
        var fields = bytes[end..<size].drop(while: { $0 == 0 })
        for _ in 0..<argc {
            guard let next = fields.firstIndex(of: 0) else { return [:] }
            fields = fields[(next + 1)...]
        }
        var result: [String: String] = [:]
        for field in fields.split(separator: 0) {
            for key in ["CX_ROOT", "WINEPREFIX"] where field.starts(with: (key + "=/").utf8) {
                result[key] = String(decoding: field.dropFirst(key.count + 1), as: UTF8.self)
            }
        }
        return result
    }

    private static func bottleRoots(_ prefix: URL) -> [String] {
        [canonicalPath(prefix)] + (BottleConfigLock.id(of: prefix).map { ["/private/tmp/.wine-\(getuid())/server-" + $0] } ?? [])
    }
}
