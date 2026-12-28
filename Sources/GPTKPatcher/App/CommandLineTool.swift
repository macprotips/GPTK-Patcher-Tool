import Foundation

/// `GPTKPatcher --cli …` runs a patch without the window. `--help` prints the usage.
enum CommandLineTool {
    private static let usage = """
        usage: GPTKPatcher --cli <CrossOver.app> <toolkit.dmg | version | none> [destination.app]
                   [--in-place] [--notproton] [--replace] [--allow-downgrade] [--dxmt ARCHIVE|VERSION]
                   [--moltenvk FILE|NAME] [--dxvk ARCHIVE|NAME] [--kosmickrisp FILE|NAME]
                   [--fps N] [--hud] [--no-copy-env] [--bottle NAME]...
               GPTKPatcher --cli --repair <patched.app>
               GPTKPatcher --cli --quit-bottle <name> | --bottle-status <name>

        Pass none as the toolkit to leave it alone and update only DXMT, DXVK or the Vulkan driver.
        --allow-downgrade approves a compatible older GPTK for this command, including linked
        runners when using --notproton. All compatibility and override checks still apply.
        --kosmickrisp makes every game in the patched CrossOver use KosmicKrisp; --moltenvk
        takes it out again. --notproton patches the CrossOver NotProton uses in place, as the
        window does: games turn KosmicKrisp on one by one, and NotProton's copy is updated.

        """

    /// Exit code for a command that was typed wrong.
    private static let badUsage: Int32 = 64

    static func runAndExit() -> Never {
        // Keeps the log in order with errors when the output is redirected.
        setvbuf(stdout, nil, _IOLBF, 0)
        let args = CommandLine.arguments.dropFirst().filter { $0 != "--cli" }
        if args.contains("--help") || args.contains("-h") { print(usage, terminator: ""); exit(0) }
        if args.contains("--repair") {
            guard args.count == 2, args[0] == "--repair", !args[1].hasPrefix("-") else {
                fail("Use --repair with exactly one patched app path.", status: badUsage)
            }
            repair(URL(fileURLWithPath: args[1]))
        }
        for flag in ["--quit-bottle", "--bottle-status"] where args.contains(flag) {
            guard args.count == 2, args[0] == flag, !args[1].hasPrefix("-") else {
                fail("Use \(flag) with exactly one bottle name and no patch options.", status: badUsage)
            }
            quitBottle(named: args[1], dryRun: flag == "--bottle-status")
        }
        patch(Options(args))
    }

    private static func fail(_ message: String, status: Int32 = 1) -> Never {
        FileHandle.standardError.write(Data("error: \(message)\n".utf8))
        exit(status)
    }

    // MARK: Other commands

    private static func repair(_ app: URL) -> Never {
        do {
            let token = CancellationToken()
            let signals = SignalCancellation(token: token)
            defer { signals.stop() }
            try AppSigning.repair(CrossOverBundle(url: app), token: token, log: { print($0) })
            print("Launch repair complete. Open the app from its current location.")
            exit(0)
        } catch { fail(error.localizedDescription, status: error is CancellationError ? 130 : 1) }
    }

    private static func quitBottle(named name: String, dryRun: Bool) -> Never {
        do {
            let matches = try BottleEnv.editableBottles().filter { $0.name == name }
            guard matches.count <= 1 else { fail("multiple bottles named \(name)") }
            guard let bottle = matches.first else { fail("no bottle named \(name)") }
            guard let running = BottleEnv.runningBottle(for: bottle) else { print("Nothing from the \(name) bottle is running."); exit(0) }
            print("\(dryRun ? "Running in" : "Ending") \(name): server \(running.serverPID.map(String.init) ?? "none"), \(running.clientPIDs.count) program(s)\(running.isStale ? ", stale session" : ""), pids \(running.clientPIDs.map(String.init).joined(separator: " "))")
            if dryRun { exit(0) }
            BottleEnv.quit(running)
            if let left = BottleEnv.runningBottle(for: bottle) { print("Still running: \(left.clientPIDs.count) program(s)"); exit(2) }
            print("Done. Nothing from the \(name) bottle is running.")
            exit(0)
        } catch { fail(error.localizedDescription) }
    }

    // MARK: Patching

    private struct Options {
        var positional: [String] = []
        var inPlace = false, notProton = false, replace = false, allowDowngrade = false
        var hud = false, storeInCopy = true
        var fps: Int?
        var bottles: [String] = []
        var dxmt, moltenVK, dxvk, kosmicKrisp: String?

        init(_ args: [String]) {
            var rest = args[...]
            func value(_ missing: String) -> String {
                guard let next = rest.popFirst() else { fail(missing, status: badUsage) }
                return next
            }
            while let arg = rest.popFirst() {
                switch arg {
                case "--allow-downgrade": allowDowngrade = true
                case "--replace": replace = true
                case "--in-place": inPlace = true
                case "--notproton": notProton = true; inPlace = true
                case "--hud": hud = true
                case "--no-copy-env": storeInCopy = false
                case "--fps":
                    let issue = "--fps needs a whole number of frames per second"
                    guard let cap = Int(value(issue)), cap > 0 else { fail(issue, status: badUsage) }
                    fps = cap
                case "--dxmt": dxmt = value("--dxmt needs a .tar.gz archive or an imported version")
                case "--moltenvk": moltenVK = value("--moltenvk needs a .dylib, an archive, or an imported build name")
                case "--dxvk": dxvk = value("--dxvk needs a release archive or an imported build name")
                case "--kosmickrisp": kosmicKrisp = value("--kosmickrisp needs a build, its archive, or an imported build name")
                case "--bottle": bottles.append(value("--bottle needs a bottle name"))
                case _ where arg.hasPrefix("-"): fail("unknown option \(arg)\n\(usage)", status: badUsage)
                default: positional.append(arg)
                }
            }
            guard positional.count == (inPlace ? 2 : 3) else {
                FileHandle.standardError.write(Data(usage.utf8))
                exit(badUsage)
            }
            if !inPlace, !positional[2].lowercased().hasSuffix(".app") { fail("the destination must end in .app", status: badUsage) }
            if notProton, fps != nil || hud || !bottles.isEmpty {
                fail("--fps, --hud and --bottle change CrossOver's settings, which NotProton doesn't read", status: badUsage)
            }
            if moltenVK != nil, kosmicKrisp != nil { fail("pass --moltenvk or --kosmickrisp, not both", status: badUsage) }
        }
    }

    private static func patch(_ options: Options) -> Never {
        do {
            let token = CancellationToken()
            let signals = SignalCancellation(token: token)
            defer { signals.stop() }
            let request = try request(for: options, token: token)
            let result = try PatchJob(request: request, log: { print($0) }, token: token).run()
            PatchedAppRegistry.remember(result)
            if options.notProton {
                let lock = try OperationLock()
                defer { lock.unlock() }
                if try NotProton.update(from: result, approved: request.approvedRunners) { print("Updated NotProton's copy.") }
                if let games = request.moltenVK?.catalogue?.games { print("\(games) still need their launch options. Add them from the app.") }
            }
            print(result.path)
            exit(0)
        } catch is CancellationError {
            FileHandle.standardError.write(Data("Cancelled. Nothing was changed.\n".utf8))
            exit(130)
        } catch { fail(error.localizedDescription) }
    }

    private static func request(for options: Options, token: CancellationToken) throws -> PatchRequest {
        let crossOver = try CrossOverBundle(url: URL(fileURLWithPath: options.positional[0]))
        try crossOver.requireFirstLaunchApproval()
        if options.notProton, !NotProton.linkedApps().contains(where: { $0.path == crossOver.url.resolvingSymlinksInPath().path }) {
            throw PatchError.io("NotProton has not been set up with \(crossOver.url.lastPathComponent).")
        }
        if options.inPlace {
            if !crossOver.runningInstances().isEmpty {
                fail("\(crossOver.url.lastPathComponent) is running. Quit it before patching it in place.")
            }
        } else {
            try PatchJob.validateDestination(URL(fileURLWithPath: options.positional[2]), source: crossOver.url)
        }
        let toolkit = try toolkit(for: options, token: token)
        let bottles = try bottles(named: options.bottles, in: crossOver)
        let dxmt = try build("DXMT", options.dxmt, stored: DXMTLibrary.list(), names: { [$0.version, $0.displayName] },
                             canImport: DXMTLibrary.looksLikeArchive,
                             wrongFile: "isn't a DXMT release archive. Pass the .tar.gz from the DXMT releases page.",
                             notFoundHint: " Pass a .tar.gz to import one.") {
            try DXMTLibrary.importArchive($0, token: token) { print($0) }
        }
        let moltenVK = try build("MoltenVK", options.moltenVK, stored: MoltenVKLibrary.all(), names: { [$0.name] },
                                 canImport: MoltenVKLibrary.looksLikeBuild,
                                 wrongFile: "isn't a MoltenVK build. Pass a libMoltenVK.dylib or the archive it came in.") {
            try MoltenVKLibrary.importBuild($0, token: token) { print($0) }
        }
        let dxvk = try build("DXVK", options.dxvk, stored: DXVKLibrary.list(), names: { [$0.name, $0.displayName] },
                             canImport: { FileSafety.exists($0) && PatchEngine.kind(of: $0) == .dxvk },
                             wrongFile: "isn't a DXVK release archive.") {
            try DXVKLibrary.importArchive($0, token: token) { print($0) }
        }
        if options.kosmicKrisp != nil, !KosmicKrispLibrary.isSupported { throw PatchError.io("KosmicKrisp needs macOS 26 or later.") }
        let kosmicKrisp = try build("KosmicKrisp", options.kosmicKrisp, stored: KosmicKrispLibrary.list(), names: { [$0.name] },
                                    canImport: { FileSafety.exists($0) && PatchEngine.kind(of: $0) == .kosmicKrisp },
                                    wrongFile: "isn't a KosmicKrisp build.") {
            try KosmicKrispLibrary.importBuild($0, token: token) { print($0) }
        }
        var request = PatchRequest(
            crossOver: crossOver, toolkit: toolkit, dxmt: dxmt, moltenVK: moltenVK,
            dxvk: dxvk, kosmicKrisp: kosmicKrisp, kosmicKrispEverywhere: !options.notProton,
            mode: options.inPlace ? .inPlace : .copy, moveToApplications: !options.notProton,
            destination: URL(fileURLWithPath: options.positional[options.inPlace ? 0 : 2]),
            applicationsFolder: PatchEngine.defaultFolder, replaceExisting: options.replace,
            graphics: GraphicsSettings(fpsCap: options.fps, metalHUD: options.hud, storeInCopy: options.storeInCopy),
            bottles: bottles, forNotProton: options.notProton)
        if options.allowDowngrade {
            if let toolkit { request.approvedDowngrade = D3DMetalSafety.Downgrade(toolkit.lib, replacing: try crossOver.gptkDirectory()) }
            if options.notProton {
                // Without a toolkit, NotProton's copy gets the app's own GPTK.
                request.approvedRunners = NotProton.downgrades(try toolkit?.lib ?? crossOver.gptkDirectory(), for: crossOver)
            }
        }
        return request
    }

    private static func toolkit(for options: Options, token: CancellationToken) throws -> Toolkit? {
        let argument = options.positional[1]
        if argument.lowercased() == "none" {
            if options.allowDowngrade, !options.notProton { fail("--allow-downgrade requires an explicit toolkit.", status: badUsage) }
            guard options.dxmt != nil || options.moltenVK != nil || options.dxvk != nil || options.kosmicKrisp != nil else {
                fail("with a toolkit of 'none' you must pass --dxmt, --dxvk, --moltenvk or --kosmickrisp", status: badUsage)
            }
            return nil
        }
        if argument.lowercased().hasSuffix(".dmg") {
            return try ToolkitLibrary.importImage(URL(fileURLWithPath: argument), token: token) { print($0) }
        }
        let stored = ToolkitLibrary.list()
        if let match = stored.first(where: { $0.version == argument || $0.displayName == argument }) { return match }
        throw PatchError.io("No toolkit named \(argument) in the library\(known(stored.map(\.version))). Pass a .dmg to import one.")
    }

    private static func bottles(named names: [String], in crossOver: CrossOverBundle) throws -> [BottleEnv.Bottle] {
        guard !names.isEmpty else { return [] }
        let bottles = try BottleEnv.editableBottles(app: crossOver).filter { names.contains($0.name) }
        guard Set(bottles.map(\.name)).count == bottles.count else {
            throw PatchError.io("Multiple bottle directories contain the requested name. Choose the bottle by path in the app.")
        }
        let missing = Set(names).subtracting(bottles.map(\.name))
        if !missing.isEmpty { throw PatchError.io("Unknown bottle(s): \(missing.sorted().joined(separator: ", "))") }
        return bottles
    }

    /// The build an option names: a file to import, or one already in the library.
    private static func build<Build>(_ kind: String, _ argument: String?, stored: @autoclosure () -> [Build],
                                     names: (Build) -> [String], canImport: (URL) -> Bool, wrongFile: String,
                                     notFoundHint: String = "", importing: (URL) throws -> Build) throws -> Build? {
        guard let argument else { return nil }
        let file = URL(fileURLWithPath: argument)
        if canImport(file) { return try importing(file) }
        if FileSafety.exists(file) { throw PatchError.io("\(argument) \(wrongFile)") }
        let builds = stored()
        if let match = builds.first(where: { names($0).contains(argument) }) { return match }
        throw PatchError.io("No \(kind) build named \(argument) in the library\(known(builds.map { names($0)[0] })).\(notFoundHint)")
    }

    private static func known(_ names: [String]) -> String {
        names.isEmpty ? "" : " (have: \(names.joined(separator: ", ")))"
    }
}
