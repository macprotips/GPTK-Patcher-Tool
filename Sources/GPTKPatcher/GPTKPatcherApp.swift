import SwiftUI

/// Receives files dropped on the app icon or opened with the app and routes them to the window,
/// and keeps a quit from cutting a patch off half-way.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            for url in urls { PatchEngine.shared.route(url) }
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Quitting mid-patch would leave CrossOver half-modified. Cancel the job, which puts things
    /// back, and quit once that has finished.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let engine = PatchEngine.shared
        guard engine.isBusy || OperationLock.isHeld else { return .terminateNow }
        engine.cancel()
        Task { @MainActor in
            while engine.isBusy || OperationLock.isHeld { try? await Task.sleep(for: .milliseconds(100)) }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct GPTKPatcherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        if CommandLine.arguments.contains("--cli") {
            HeadlessRunner.runAndExit()
        }
        // Shows a window and takes focus even when launched as a bare executable.
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        // A single window. Files opened via the Dock or Finder are routed into it.
        Window("GPTK Patcher Tool", id: "main") {
            ContentView()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

/// `GPTKPatcher --cli …` runs the same job without the window, for scripting and testing.
/// `--help` prints the full usage.
enum HeadlessRunner {
    private static func quitBottleAndExit(named name: String, dryRun: Bool) -> Never {
        let matches: [BottleEnv.Bottle]
        do { matches = try BottleEnv.editableBottles().filter { $0.name == name } }
        catch { FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8)); exit(1) }
        guard matches.count <= 1 else {
            FileHandle.standardError.write(Data("error: multiple bottles named \(name)\n".utf8)); exit(1)
        }
        guard let bottle = matches.first else {
            FileHandle.standardError.write(Data("error: no bottle named \(name)\n".utf8)); exit(1)
        }
        guard let running = BottleEnv.runningBottle(for: bottle) else { print("Nothing from the \(name) bottle is running."); exit(0) }
        print("\(dryRun ? "Running in" : "Ending") \(name): server \(running.serverPID.map(String.init) ?? "none"), \(running.clientPIDs.count) program(s)\(running.isStale ? ", stale session" : ""), pids \(running.clientPIDs.map(String.init).joined(separator: " "))")
        if dryRun { exit(0) }
        do { try BottleEnv.quit(running) } catch { FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8)); exit(1) }
        if let left = BottleEnv.runningBottle(for: bottle) { print("Still running: \(left.clientPIDs.count) program(s)"); exit(2) }
        print("Done. Nothing from the \(name) bottle is running.")
        exit(0)
    }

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

    private static func fail(_ message: String, status: Int32 = 1) -> Never {
        FileHandle.standardError.write(Data("error: \(message)\n".utf8))
        exit(status)
    }

    static func runAndExit() -> Never {
        // Line buffering, so a redirected or piped run keeps the log in step with the errors
        // written to stderr instead of printing them out of order at the end.
        setvbuf(stdout, nil, _IOLBF, 0)
        var args = Array(CommandLine.arguments.dropFirst())
        args.removeAll { $0 == "--cli" }
        if args.contains("--help") || args.contains("-h") { print(usage, terminator: ""); exit(0) }
        if args.contains("--repair") {
            guard args.count == 2, args[0] == "--repair", !args[1].hasPrefix("-") else {
                fail("Use --repair with exactly one patched app path.", status: 64)
            }
            do {
                let token = CancellationToken()
                let signals = SignalCancellation(token: token)
                defer { signals.stop() }
                try AppSigning.repair(CrossOverBundle(url: URL(fileURLWithPath: args[1])), token: token, log: { print($0) })
                print("Launch repair complete. Open the app from its current location.")
                exit(0)
            } catch { fail(error.localizedDescription, status: error is CancellationError ? 130 : 1) }
        }
        for flag in ["--quit-bottle", "--bottle-status"] where args.contains(flag) {
            guard args.count == 2, args[0] == flag, !args[1].hasPrefix("-") else {
                fail("Use \(flag) with exactly one bottle name and no patch options.", status: 64)
            }
            quitBottleAndExit(named: args[1], dryRun: flag == "--bottle-status")
        }
        var allowDowngrade = false
        var replace = false
        var inPlace = false
        var notProton = false
        var hud = false
        var fps: Int? = nil
        var storeInCopy = true
        var bottleNames: [String] = []
        var dxmtArg: String?
        var mvkArg: String?
        var dxvkArg: String?
        var kkArg: String?
        var positional: [String] = []
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--allow-downgrade": allowDowngrade = true
            case "--replace": replace = true
            case "--in-place": inPlace = true
            case "--notproton": notProton = true; inPlace = true
            case "--hud": hud = true
            case "--no-copy-env": storeInCopy = false
            case "--fps":
                i += 1
                guard i < args.count, let value = Int(args[i]), value > 0 else { fail("--fps needs a whole number of frames per second", status: 64) }
                fps = value
            case "--dxmt":
                i += 1
                guard i < args.count else { fail("--dxmt needs a .tar.gz archive or an imported version", status: 64) }
                dxmtArg = args[i]
            case "--moltenvk":
                i += 1
                guard i < args.count else { fail("--moltenvk needs a .dylib, an archive, or an imported build name", status: 64) }
                mvkArg = args[i]
            case "--dxvk":
                i += 1
                guard i < args.count else { fail("--dxvk needs a release archive or an imported build name", status: 64) }
                dxvkArg = args[i]
            case "--kosmickrisp":
                i += 1
                guard i < args.count else { fail("--kosmickrisp needs a build, its archive, or an imported build name", status: 64) }
                kkArg = args[i]
            case "--bottle":
                i += 1
                guard i < args.count else { fail("--bottle needs a bottle name", status: 64) }
                bottleNames.append(args[i])
            case let flag where flag.hasPrefix("-"): fail("unknown option \(flag)\n\(usage)", status: 64)
            default: positional.append(args[i])
            }
            i += 1
        }
        guard positional.count == (inPlace ? 2 : 3) else {
            FileHandle.standardError.write(Data(usage.utf8))
            exit(64)
        }
        if !inPlace, !positional[2].lowercased().hasSuffix(".app") { fail("the destination must end in .app", status: 64) }
        if mvkArg != nil, kkArg != nil { fail("pass --moltenvk or --kosmickrisp, not both", status: 64) }
        do {
            let token = CancellationToken()
            let signals = SignalCancellation(token: token)
            defer { signals.stop() }
            let crossOver = try CrossOverBundle(url: URL(fileURLWithPath: positional[0]))
            try crossOver.requireFirstLaunchApproval()
            if notProton, !NotProton.linkedApps().contains(where: { $0.path == crossOver.url.resolvingSymlinksInPath().path }) {
                throw PatchError.io("NotProton has not been set up with \(crossOver.url.lastPathComponent).")
            }
            if !inPlace { try PatchJob.validateDestination(URL(fileURLWithPath: positional[2]), source: crossOver.url) }
            if inPlace {
                let name = crossOver.url.lastPathComponent
                let open = NSRunningApplication.runningApplications(withBundleIdentifier: crossOver.identifier).contains {
                    guard let url = $0.bundleURL else { return false }
                    return url.standardizedFileURL == crossOver.url.standardizedFileURL
                        || (url.path.contains("/AppTranslocation/") && url.lastPathComponent == name)
                }
                if open { fail("\(name) is running. Quit it before patching it in place.") }
            }
            let toolkitArg = positional[1]
            var toolkit: Toolkit?
            if toolkitArg.lowercased() == "none" {
                if allowDowngrade, !notProton { fail("--allow-downgrade requires an explicit toolkit.", status: 64) }
                guard dxmtArg != nil || mvkArg != nil || dxvkArg != nil || kkArg != nil else {
                    fail("with a toolkit of 'none' you must pass --dxmt, --dxvk, --moltenvk or --kosmickrisp", status: 64)
                }
            } else if toolkitArg.lowercased().hasSuffix(".dmg") {
                toolkit = try ToolkitLibrary.importImage(URL(fileURLWithPath: toolkitArg), token: token) { print($0) }
            } else if let stored = ToolkitLibrary.list().first(where: { $0.version == toolkitArg || $0.displayName == toolkitArg }) {
                toolkit = stored
            } else {
                let known = ToolkitLibrary.list().map(\.version).joined(separator: ", ")
                throw PatchError.io("No toolkit named \(toolkitArg) in the library\(known.isEmpty ? "" : " (have: \(known))"). Pass a .dmg to import one.")
            }
            let bottles = bottleNames.isEmpty ? [] : try BottleEnv.editableBottles(app: crossOver).filter { bottleNames.contains($0.name) }
            guard Set(bottles.map(\.name)).count == bottles.count else {
                throw PatchError.io("Multiple bottle directories contain the requested name. Choose the bottle by path in the app.")
            }
            let missing = Set(bottleNames).subtracting(bottles.map(\.name))
            if !missing.isEmpty { throw PatchError.io("Unknown bottle(s): \(missing.sorted().joined(separator: ", "))") }
            let applications = FileManager.default.isWritableFile(atPath: "/Applications")
                ? URL(fileURLWithPath: "/Applications", isDirectory: true)
                : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
            var dxmt: DXMTBuild?
            if let dxmtArg {
                if DXMTLibrary.looksLikeArchive(URL(fileURLWithPath: dxmtArg)) {
                    dxmt = try DXMTLibrary.importArchive(URL(fileURLWithPath: dxmtArg), token: token) { print($0) }
                } else if FileManager.default.fileExists(atPath: dxmtArg) {
                    throw PatchError.io("\(dxmtArg) isn't a DXMT release archive. Pass the .tar.gz from the DXMT releases page.")
                } else if let stored = DXMTLibrary.list().first(where: { $0.version == dxmtArg || $0.displayName == dxmtArg }) {
                    dxmt = stored
                } else {
                    let known = DXMTLibrary.list().map(\.version).joined(separator: ", ")
                    throw PatchError.io("No DXMT build named \(dxmtArg) in the library\(known.isEmpty ? "" : " (have: \(known))"). Pass a .tar.gz to import one.")
                }
            }
            var moltenVK: MoltenVKBuild?
            if let mvkArg {
                if MoltenVKLibrary.looksLikeBuild(URL(fileURLWithPath: mvkArg)) {
                    moltenVK = try MoltenVKLibrary.importBuild(URL(fileURLWithPath: mvkArg), token: token) { print($0) }
                } else if FileManager.default.fileExists(atPath: mvkArg) {
                    throw PatchError.io("\(mvkArg) isn't a MoltenVK build. Pass a libMoltenVK.dylib or the archive it came in.")
                } else if let stored = MoltenVKLibrary.all().first(where: { $0.name == mvkArg }) {
                    moltenVK = stored
                } else {
                    let known = MoltenVKLibrary.all().map(\.name).joined(separator: ", ")
                    throw PatchError.io("No MoltenVK build named \(mvkArg) in the library\(known.isEmpty ? "" : " (have: \(known))").")
                }
            }
            var dxvk: DXVKBuild?
            if let dxvkArg {
                if FileManager.default.fileExists(atPath: dxvkArg) {
                    guard PatchEngine.kind(of: URL(fileURLWithPath: dxvkArg)) == .dxvk else {
                        throw PatchError.io("\(dxvkArg) isn't a DXVK release archive.")
                    }
                    dxvk = try DXVKLibrary.importArchive(URL(fileURLWithPath: dxvkArg), token: token) { print($0) }
                } else if let stored = DXVKLibrary.list().first(where: { $0.name == dxvkArg || $0.displayName == dxvkArg }) {
                    dxvk = stored
                } else {
                    let known = DXVKLibrary.list().map(\.name).joined(separator: ", ")
                    throw PatchError.io("No DXVK build named \(dxvkArg) in the library\(known.isEmpty ? "" : " (have: \(known))").")
                }
            }
            var kosmicKrisp: KosmicKrispBuild?
            if let kkArg {
                guard KosmicKrispLibrary.isSupported else { throw PatchError.io("KosmicKrisp needs macOS 26 or later.") }
                if FileManager.default.fileExists(atPath: kkArg) {
                    guard PatchEngine.kind(of: URL(fileURLWithPath: kkArg)) == .kosmicKrisp else {
                        throw PatchError.io("\(kkArg) isn't a KosmicKrisp build.")
                    }
                    kosmicKrisp = try KosmicKrispLibrary.importBuild(URL(fileURLWithPath: kkArg), token: token) { print($0) }
                } else if let stored = KosmicKrispLibrary.list().first(where: { $0.name == kkArg }) {
                    kosmicKrisp = stored
                } else {
                    let known = KosmicKrispLibrary.list().map(\.name).joined(separator: ", ")
                    throw PatchError.io("No KosmicKrisp build named \(kkArg) in the library\(known.isEmpty ? "" : " (have: \(known))").")
                }
            }
            var request = PatchRequest(
                crossOver: crossOver, toolkit: toolkit, dxmt: dxmt, moltenVK: moltenVK,
                dxvk: dxvk, kosmicKrisp: kosmicKrisp, kosmicKrispEverywhere: !notProton,
                mode: inPlace ? .inPlace : .copy, moveToApplications: !notProton,
                destination: URL(fileURLWithPath: inPlace ? positional[0] : positional[2]),
                applicationsFolder: applications,
                replaceExisting: replace,
                graphics: GraphicsSettings(fpsCap: fps, metalHUD: hud, storeInCopy: storeInCopy),
                bottles: bottles, forNotProton: notProton)
            if allowDowngrade, let toolkit {
                request.approvedDowngrade = D3DMetalSafety.Downgrade(toolkit.lib, replacing: try crossOver.gptkDirectory())
                if notProton { request.approvedRunners = NotProton.downgrades(toolkit.lib, for: crossOver) }
            } else if allowDowngrade, notProton {
                // No toolkit: NotProton's copy gets the app's own GPTK, which is what is approved.
                request.approvedRunners = NotProton.downgrades(try crossOver.gptkDirectory(), for: crossOver)
            }
            let result = try PatchJob(request: request, log: { print($0) }, token: token).run()
            PatchedAppRegistry.remember(result)
            if notProton {
                let lock = try OperationLock()
                defer { lock.unlock() }
                if try NotProton.update(from: result, approved: request.approvedRunners) { print("Updated NotProton's copy.") }
            }
            print(result.path)
            exit(0)
        } catch {
            if error is CancellationError { FileHandle.standardError.write(Data("Cancelled. Nothing was changed.\n".utf8)); exit(130) }
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
