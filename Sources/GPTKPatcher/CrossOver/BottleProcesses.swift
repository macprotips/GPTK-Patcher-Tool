import Foundation

/// Finding what is running in a bottle or from a CrossOver, and quitting it.
extension BottleEnv {
    /// A bottle with Wine processes still alive: its wineserver, or programs left from a session.
    struct RunningBottle: Sendable {
        let prefix: URL
        let serverPID: Int32?
        /// The CrossOver that started the session (its SharedSupport/CrossOver folder), if known.
        let cxRoot: String?
        let clientPIDs: [Int32]

        /// That CrossOver has been moved or renamed, so programs hang talking to this session.
        var isStale: Bool { cxRoot.map { !FileManager.default.fileExists(atPath: $0) } ?? false }
    }

    struct AppProcess: Hashable, Sendable {
        let pid: Int32
        /// The program's file name: `services.exe`, not its whole Windows path.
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

    static func runningBottle(for bottle: Bottle) -> RunningBottle? {
        let prefix = bottle.conf.deletingLastPathComponent().standardizedFileURL
        let server = servers().first { $0.prefix == prefix }
        let clients = Self.clients(inPrefix: prefix).map(\.pid).sorted()
        guard server != nil || !clients.isEmpty else { return nil }
        return RunningBottle(prefix: prefix, serverPID: server?.pid, cxRoot: server?.cxRoot, clientPIDs: clients)
    }

    /// The bottles started from the given CrossOver app.
    static func runningBottles(startedFrom app: URL) -> [RunningBottle] {
        let root = app.appendingPathComponent("Contents/SharedSupport/CrossOver").standardizedFileURL.path
        let bottles = (try? discover(app: CrossOverBundle(url: app))) ?? []
        return bottles.compactMap(runningBottle(for:)).filter { bottle in
            bottle.cxRoot.map { URL(fileURLWithPath: $0).standardizedFileURL.path == root } ?? false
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
        let launchers = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/CrossOver").path + "/"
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
            let launcher = path.hasPrefix(launchers) && path.contains(".app/Contents/MacOS/")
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
            } else if !launcher || prefix != nil {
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

    /// Ends everything in the bottle. The server stops its programs as CrossOver's own Quit does,
    /// and whatever survives is ended directly. Process ids are looked up afresh.
    static func quit(_ running: RunningBottle) {
        let before = clients(inPrefix: running.prefix)
        if let server = servers().first(where: { $0.prefix == running.prefix }) {
            let environment = ["WINEPREFIX": running.prefix.path]
            if FileManager.default.isExecutableFile(atPath: server.binary) {
                _ = try? Shell.run(server.binary, ["-k15"], environment: environment, timeout: 3)
                waitForExit([server.identity], seconds: 3)
                if server.identity.current {
                    _ = try? Shell.run(server.binary, ["-k"], environment: environment, timeout: 3)
                    waitForExit([server.identity], seconds: 1)
                }
            }
            server.identity.signal(SIGKILL)
            waitForExit([server.identity], seconds: 1)
        }
        end(before.union(clients(inPrefix: running.prefix)))
    }

    /// Asks each process to stop, and ends any still there a few seconds later.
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

    /// The files each process holds open, or nil when `lsof` failed. -nP skips looking up a name
    /// for every network connection, which can take minutes.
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

    /// `ps` elapsed time, `[[dd-]hh:]mm:ss`, in seconds.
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
        let library = canonicalPath(link)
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

    private struct Server {
        let identity: Identity
        var pid: Int32 { identity.pid }
        var binary: String { identity.executable }
        let prefix: URL
        let cxRoot: String?
    }

    private static func servers() -> [Server] {
        (listProcesses() ?? []).compactMap { process in
            guard let id = Identity(process.pid), isServer(id.executable), isWineExecutable(id.executable) else { return nil }
            let env = wineEnvironment(process.pid)
            guard let prefix = env["WINEPREFIX"] else { return nil }
            return Server(identity: id,
                          prefix: URL(fileURLWithPath: prefix).standardizedFileURL, cxRoot: env["CX_ROOT"])
        }
    }

    /// A bottle's Windows programs and Wine helpers, told by the files they hold open in the bottle
    /// or in its wineserver's folder.
    private static func clients(inPrefix prefix: URL) -> Set<Identity> {
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/CrossOver/\(prefix.lastPathComponent)").path + "/"
        let roots = bottleRoots(prefix)
        var found = Set<Identity>()
        var candidates: [Identity] = []
        for process in listProcesses() ?? [] {
            guard let id = Identity(process.pid) else { continue }
            let path = id.executable
            let launcher = path.hasPrefix(folder) && path.contains(".app/Contents/MacOS/")
            guard launcher || temporaryLoaderRoot(path) != nil || (isWineExecutable(path) && !isServer(path)) else { continue }
            if let bottle = wineEnvironment(id.pid)["WINEPREFIX"] {
                if canonicalPath(URL(fileURLWithPath: bottle)) == roots[0] { found.insert(id) }
            } else if launcher {
                found.insert(id)
            } else {
                candidates.append(id)
            }
        }
        guard !candidates.isEmpty, let files = openFiles(of: candidates.map(\.pid)) else { return found }
        for id in candidates where files[id.pid]?.contains(where: { path in
            roots.contains { path == $0 || path.hasPrefix($0 + "/") }
        }) == true { found.insert(id) }
        return found
    }

    private static func bottleRoots(_ prefix: URL) -> [String] {
        [canonicalPath(prefix)] + (BottleConfigLock.id(of: prefix).map { ["/private/tmp/.wine-\(getuid())/server-" + $0] } ?? [])
    }

}
