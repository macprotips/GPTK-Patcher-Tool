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
    }

    static func runningBottle(for bottle: Bottle) -> RunningBottle? {
        let prefix = bottle.conf.deletingLastPathComponent().standardizedFileURL
        let server = servers().first { $0.prefix == prefix }
        let clients = clientPIDs(inPrefix: prefix) + launcherPIDs(forBottleNamed: bottle.name)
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

    /// The processes running from this app, or nil when that can't be told. Wine programs count by
    /// their open files, since they outlive their wineserver and don't show the app in their path.
    static func processesUsingApp(_ app: URL) -> [AppProcess]? {
        guard let processes = listProcesses() else { return nil }
        // As ps and lsof print it, with /private kept.
        let root = ((try? app.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath) ?? app.resolvingSymlinksInPath().path) + "/"
        var found = processes.filter { $0.path.hasPrefix(root) }
        let candidates = processes.filter { !$0.path.hasPrefix(root) && isWine($0) }
        if !candidates.isEmpty {
            guard let files = openFiles(of: candidates.map(\.pid)) else { return nil }
            found += candidates.filter { files[$0.pid]?.contains { $0.hasPrefix(root) } == true }
        }
        return Set(found.map { AppProcess(pid: $0.pid, name: fileName($0.path), seconds: $0.seconds) })
            .sorted { $0.name < $1.name }
    }

    // MARK: Quitting

    /// Ends everything in the bottle. The server stops its programs as CrossOver's own Quit does,
    /// and whatever survives is ended directly. Process ids are looked up afresh.
    static func quit(_ running: RunningBottle) {
        if let server = servers().first(where: { $0.prefix == running.prefix }) {
            let environment = ["WINEPREFIX": running.prefix.path]
            if FileManager.default.isExecutableFile(atPath: server.binary) {
                _ = try? Shell.run(server.binary, ["-k15"], environment: environment)
                if !waitForExit(server.pid, seconds: 8) {
                    _ = try? Shell.run(server.binary, ["-k"], environment: environment)
                    _ = waitForExit(server.pid, seconds: 4)
                }
            }
            if isAlive(server.pid) { kill(server.pid, SIGKILL); _ = waitForExit(server.pid, seconds: 2) }
        }
        end(clientPIDs(inPrefix: running.prefix) + launcherPIDs(forBottleNamed: running.prefix.lastPathComponent))
    }

    /// Asks each process to stop, and ends any still there a few seconds later.
    static func end(_ pids: [Int32]) {
        pids.forEach { kill($0, SIGTERM) }
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline, pids.contains(where: isAlive) { Thread.sleep(forTimeInterval: 0.25) }
        let left = pids.filter(isAlive)
        left.forEach { kill($0, SIGKILL) }
        _ = left.allSatisfy { waitForExit($0, seconds: 2) }
    }

    static func isAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }

    private static func waitForExit(_ pid: Int32, seconds: Double) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if !isAlive(pid) { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return !isAlive(pid)
    }

    // MARK: Listing processes

    private struct ListedProcess {
        let pid: Int32
        let seconds: Int
        let path: String
    }

    /// Every process but this one, or nil when `ps` failed.
    private static func listProcesses() -> [ListedProcess]? {
        guard let list = try? Shell.run("/bin/ps", ["-axo", "pid=,etime=,comm="], timeout: 20) else { return nil }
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
                                          timeout: 90) else { return nil }
        // A "p<pid>" line, then an "n<path>" line for each file that process holds.
        var files: [Int32: [Substring]] = [:]
        var current: Int32?
        for line in output.stdout.split(separator: "\n") {
            if line.hasPrefix("p") { current = Int32(line.dropFirst()) }
            else if line.hasPrefix("n"), let pid = current { files[pid, default: []].append(line.dropFirst()) }
        }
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

    /// Wine runs every Windows program in its own loader, whatever name the program shows.
    private static func isWine(_ process: ListedProcess) -> Bool {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        // Unknown once the CrossOver it ran from has been deleted.
        guard proc_pidpath(process.pid, &path, UInt32(path.count)) > 0 else { return process.path.lowercased().hasSuffix(".exe") }
        return fileName(String(cString: path)).lowercased().hasPrefix("wine")
    }

    private struct Server {
        let pid: Int32
        let binary: String
        let prefix: URL
        let cxRoot: String?
    }

    private static func servers() -> [Server] {
        (listProcesses() ?? []).filter { isServer($0.path) }.compactMap { process in
            guard let output = try? Shell.run("/bin/ps", ["-E", "-p", String(process.pid), "-o", "command="]).stdout else { return nil }
            func variable(_ name: String) -> String? {
                output.range(of: name + #"=(.+?)(?= [A-Za-z_][A-Za-z0-9_]*=|$)"#, options: .regularExpression).map {
                    output[$0].dropFirst(name.count + 1).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            guard let prefix = variable("WINEPREFIX") else { return nil }
            return Server(pid: process.pid, binary: process.path,
                          prefix: URL(fileURLWithPath: prefix).standardizedFileURL, cxRoot: variable("CX_ROOT"))
        }
    }

    /// A bottle's Windows programs and Wine helpers, told by the files they hold open in the bottle
    /// or in its wineserver's folder.
    private static func clientPIDs(inPrefix prefix: URL) -> [Int32] {
        let candidates = (listProcesses() ?? []).filter { isWine($0) && !isServer($0.path) }.map(\.pid)
        guard !candidates.isEmpty, let files = openFiles(of: candidates) else { return [] }
        let roots = [prefix.path] + (BottleConfigLock.id(of: prefix).map { ["/private/tmp/.wine-\(getuid())/server-" + $0] } ?? [])
        return files.filter { _, paths in
            paths.contains { path in roots.contains { path == $0 || path.hasPrefix($0 + "/") } }
        }.keys.sorted()
    }

    /// CrossOver's launcher apps for a bottle, in ~/Applications/CrossOver/<bottle>/, which keep
    /// running while their program does.
    private static func launcherPIDs(forBottleNamed name: String) -> [Int32] {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/CrossOver/\(name)/").path
        return (listProcesses() ?? []).filter { $0.path.hasPrefix(folder + "/") }.map(\.pid)
    }
}
