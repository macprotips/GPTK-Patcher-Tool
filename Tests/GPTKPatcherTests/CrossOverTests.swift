import XCTest
@testable import GPTKPatcher

/// Recognising a CrossOver, its bottles, and what is running from it.
extension StabilityTests {
    func testCustomSearchPathsIncludeManagedAndDeduplicateAliases() throws {
        let (app, _) = try fixture()
        let config = "[EnvironmentVariables]\nD3DMETAL_FRAMEWORK_PATH=/old\n"
        _ = try write(config, "home/first/alex/test/cxbottle.conf")
        _ = try write(config, "home/second/test/cxbottle.conf")
        _ = try write(config, "home/admin/group/cxbottle.conf")
        let home = root.appendingPathComponent("home")
        let env = ["USER":"alex", "CX_BOTTLE_PATH":"~/first/${USER}:${HOME}/second:~/second:~/admin",
                   "CX_MANAGED_BOTTLE_PATH":"~/admin"]
        let preferred = try BottleEnv.discover(app: app, environment: ["CX_MANAGED_BOTTLE_PATH": "~/unused"],
                                                home: home, preferredDirectory: "~/second")
        XCTAssertEqual(preferred.map(\.name), ["test"])
        let items = try D3DMetalOverrides.scan(app: app, environment: env, home: home)
        XCTAssertEqual(items.count, 3)
        let managed = try XCTUnwrap(items.first { $0.bottle?.managed == true })
        XCTAssertThrowsError(try D3DMetalOverrides.reset(managed, app: app))
        XCTAssertEqual(try BottleEnv.discover(app: app, environment: ["CX_BOTTLE_PATH":"/${UNKNOWN}/path"], home: home).filter { !$0.managed }, [],
                       "a path that can't be resolved has no bottles, and does not stop the scan")
        XCTAssertEqual(try BottleEnv.discover(app: app, environment: ["CX_BOTTLE_PATH":"${SPOT}/second", "SPOT": home.path], home: home).map(\.name),
                       ["test"], "other variables come from the environment")
    }

    @MainActor
    func testExternalCrossOverUpdateRefreshesVersionMetadataAndReadiness() throws {
        let (app, kit) = try fixture()
        let engine = PatchEngine(bottles: [])
        engine.mode = .copy
        engine.setCrossOver(app.url)
        engine.selectToolkit(kit)
        XCTAssertTrue(engine.isReady)
        let info = app.url.appendingPathComponent("Contents/Info.plist")
        var metadata = try XCTUnwrap(NSDictionary(contentsOf: info) as? [String: Any])
        metadata["CFBundleShortVersionString"] = "27.0"
        metadata["CFBundleVersion"] = "27.0.41428"
        try plist(metadata, at: info)
        try plist(["CFBundleShortVersionString": "4.0b4"],
                  at: try app.gptkDirectory().appendingPathComponent("external/D3DMetal.framework/Versions/A/Resources/Info.plist"))
        engine.windowBecameActive()
        XCTAssertEqual(engine.installedD3DMetal, "4.0b4")
        XCTAssertEqual(engine.crossOver?.version, "27.0")
        XCTAssertEqual(engine.crossOver?.build, "27.0.41428")
        XCTAssertTrue(engine.isReady)
        XCTAssertTrue(engine.toolkitIsOlder)
        engine.clearCrossOver()
        XCTAssertNil(engine.installedD3DMetal)
    }

    /// Needs a real CrossOver in GPTKPATCHER_TEST_CROSSOVER.
    func testBottleLockIsTheOneCrossOverTakes() throws {
        guard let path = ProcessInfo.processInfo.environment["GPTKPATCHER_TEST_CROSSOVER"] else {
            throw XCTSkip("Set GPTKPATCHER_TEST_CROSSOVER to a CrossOver.app to check its bottle lock.")
        }
        let cx = URL(fileURLWithPath: path).appendingPathComponent("Contents/SharedSupport/CrossOver")
        let bottle = root.appendingPathComponent("LockBottle")
        _ = try write("[Bottle]\n", "LockBottle/cxbottle.conf")
        let perl = Process()
        perl.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        perl.arguments = ["-I" + cx.appendingPathComponent("lib/perl").path, "-e",
                          "use CXLog; use CXUtils; use CXBottle; $| = 1; my $l = CXBottle::lock_bottle($ARGV[0]); print($l ? \"locked\\n\" : \"failed\\n\"); sleep 30;",
                          bottle.path]
        perl.environment = ProcessInfo.processInfo.environment.merging(["CX_ROOT": cx.path]) { $1 }
        let out = Pipe()
        perl.standardOutput = out
        try perl.run()
        defer { if perl.isRunning { perl.terminate() } }
        let line = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self)
        XCTAssertTrue(line.hasPrefix("locked"), line)
        XCTAssertThrowsError(try BottleConfigLock(config: bottle.appendingPathComponent("cxbottle.conf"))) { error in
            XCTAssertTrue(error.localizedDescription.contains("busy"), error.localizedDescription)
        }
        perl.terminate()
        perl.waitUntilExit()
        XCTAssertNoThrow(try BottleConfigLock(config: bottle.appendingPathComponent("cxbottle.conf")))
    }

    func testFirstLaunchCheckUsesApprovalRatherThanMissingLaunchHistory() throws {
        let (app, _) = try fixture()
        // Without a readable mark, there is no telling whether the app was opened.
        XCTAssertNoThrow(try app.requireFirstLaunchApproval())
        try quarantine(app.url, value: "0083;1234;Safari;")
        XCTAssertThrowsError(try app.requireFirstLaunchApproval()) { error in
            guard case PatchError.firstLaunchRequired = error else { return XCTFail("Unexpected error: \(error)") }
        }
        try quarantine(app.url, value: "01e3;1234;Safari;")
        XCTAssertNoThrow(try app.requireFirstLaunchApproval())
        try quarantine(app.url, value: "invalid-record")
        XCTAssertNoThrow(try app.requireFirstLaunchApproval())
    }

    @MainActor
    func testReaddingCrossOverAfterFirstLaunchClearsTheRejection() throws {
        let (app, kit) = try fixture()
        let engine = PatchEngine(bottles: [])
        engine.selectedToolkit = kit
        engine.setCrossOver(app.url)
        XCTAssertTrue(engine.isReady)

        try quarantine(app.url, value: "0083;1234;Safari;")
        engine.phase = .done(app.url)
        XCTAssertTrue(engine.route(app.url))
        XCTAssertEqual(engine.phase, .idle)
        XCTAssertNil(engine.crossOver)
        XCTAssertFalse(engine.isReady)
        XCTAssertEqual(engine.crossOverStatus, .failed("Open CrossOver once first."))
        XCTAssertTrue(try XCTUnwrap(engine.crossOverInstructions).contains("checks again when you come back"))

        // As macOS marks it once opened.
        try quarantine(app.url, value: "01e3;1234;Safari;")
        XCTAssertTrue(engine.route(app.url))
        XCTAssertTrue(engine.isReady)
        XCTAssertNil(engine.crossOverInstructions)

        try quarantine(app.url, value: "0083;1234;Safari;")
        engine.setCrossOver(app.url)
        engine.clearCrossOver()
        XCTAssertNil(engine.crossOverInstructions)
        XCTAssertEqual(engine.crossOverStatus, .empty)
    }

    func testPatchRechecksFirstLaunchBeforeCreatingOrChangingFiles() throws {
        let (app, kit) = try fixture()
        let job = request(app, kit)
        let before = try Data(contentsOf: app.globalConfig)
        // Changed after it was selected.
        try quarantine(app.url, value: "0083;1234;Safari;")
        XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }).run()) { error in
            guard case PatchError.firstLaunchRequired = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertFalse(fm.fileExists(atPath: job.destination.path))
        XCTAssertEqual(try Data(contentsOf: app.globalConfig), before)
        XCTAssertFalse(fm.fileExists(atPath: try app.gptkDirectory().appendingPathExtension("stock").path))
        try assertSigned(app.url)
    }

    func testACrossOverUpdateThatReplacedThePatchIsNoticed() throws {
        let (app, kit) = try fixture()
        let result = try PatchJob(request: request(app, kit), log: { _ in }).run()
        let patched = try XCTUnwrap(PatchedAppRegistry.read(result))
        XCTAssertEqual(patched.gptkVersion, "4.0b2")
        XCTAssertFalse(patched.patchReplaced, "a patch that is still in place reads as intact")

        // As after a CrossOver update, which brings back its own D3DMetal.
        let info = try CrossOverBundle(url: result).gptkDirectory()
            .appendingPathComponent("external/D3DMetal.framework/Versions/A/Resources/Info.plist")
        try plist(["CFBundleShortVersionString": "3.0", "LSMinimumSystemVersion": "14.0"], at: info)
        let after = try XCTUnwrap(PatchedAppRegistry.read(result))
        XCTAssertEqual(after.gptkVersion, "3.0")
        XCTAssertTrue(after.carries.contains("3.0"))
        XCTAssertEqual(PatchedAppRegistry.components(at: result).first?.detail, "3.0")
        XCTAssertTrue(after.patchReplaced, "the receipt says 4.0b2 and the app has 3.0")
    }

    func testACopyWithNoToolkitRecordedIsNeverCalledReplaced() throws {
        // A patch without a toolkit has none to compare.
        let (app, _) = try fixture()
        let result = try PatchJob(request: request(app, nil, dxmt: try dxmtBuild("0.80")), log: { _ in }).run()
        let patched = try XCTUnwrap(PatchedAppRegistry.read(result))
        XCTAssertFalse(patched.patchReplaced)
    }

    func testTheInstalledDXMTVersionIsReadFromItsTag() throws {
        let (app, _) = try fixture()
        XCTAssertNil(app.installedDXMTVersion, "no tag in it")
        let dll = app.sharedSupport.appendingPathComponent("lib/dxmt/x86_64-windows/d3d11.dll")
        try Data("junk\0v0.72-25-gf35d839\0more".utf8).write(to: dll)
        XCTAssertEqual(app.installedDXMTVersion, "0.72-25-gf35d839")
        try Data("junk\0v0.80\0more".utf8).write(to: dll)
        XCTAssertEqual(app.installedDXMTVersion, "0.80")
        try Data("junk\0v0.80-477-gd7e6a00b\0more".utf8).write(to: dll)
        try fm.copyItem(at: app.sharedSupport.appendingPathComponent("lib/dxmt"), to: app.sharedSupport.appendingPathComponent("lib/dxmt.stock"))
        try Data("junk\0v0.80\0more".utf8).write(to: dll)
        XCTAssertEqual(app.stockDXMTVersion, "0.80-477-gd7e6a00b", "what it came with, not what a patch put in")
        for (version, other, older) in [("0.80", "0.80-477-gd7e6a00b", true), ("0.81", "0.80-477-gd7e6a00b", false),
                                        ("0.80", "0.72-25-gf35d839", false), ("0.80", "0.80", false), ("0.9", "0.72", true)] {
            XCTAssertEqual(DXMTLibrary.isOlder(version, than: other), older, "\(version) and \(other)")
        }
    }

    @MainActor func testABottleStillClosingIsToldApartFromOneLeftBehind() throws {
        let (app, _) = try fixture()
        func process(_ path: String, _ seconds: Int) -> BottleEnv.AppProcess {
            BottleEnv.AppProcess(pid: 1, name: String(path.split(separator: "\\").last!), seconds: seconds)
        }
        func failure(_ running: [BottleEnv.AppProcess]) -> Error? {
            do {
                try app.explainRunning(running)
                return nil
            } catch { return error }
        }
        let closing = failure([process(#"C:\windows\system32\services.exe"#, 5), process(#"C:\windows\system32\plugplay.exe"#, 5)])
        XCTAssertEqual(closing?.localizedDescription,
                       "A CrossOver bottle is still closing in the background. Wait a few seconds, then try again.")
        for server in ["wineserver", "wineserver-x86", "wineserver-arm64"] {
            XCTAssertTrue(BottleEnv.isServer("/A/CrossOver Preview.app/bin/" + server))
            let closing = try XCTUnwrap(failure([process(server, 3)])).localizedDescription
            XCTAssertTrue(closing.contains("still closing"), closing)
        }
        XCTAssertFalse(BottleEnv.isServer("/A/bin/wine"))
        guard case PatchError.leftoverServices = try XCTUnwrap(failure([process("services.exe", 400_000)])) else {
            return XCTFail("services running for days are left behind, not closing")
        }
        XCTAssertTrue(try XCTUnwrap(failure([process("svchost.exe", 5), process(#"C:\Games\DOOMx64vk.exe"#, 5)]))
            .localizedDescription.hasSuffix("Still running: DOOMx64vk.exe."), "a game is named, the services are not")
        for error in [closing, failure([process("services.exe", 400_000)]), failure([process("Steam.exe", 5)])] {
            XCTAssertTrue(PatchEngine.failure(for: try XCTUnwrap(error), destination: app.url).canQuit, "each offers Quit All")
        }
        XCTAssertFalse(PatchEngine.failure(for: PatchError.io("disk full"), destination: app.url).canQuit)
        XCTAssertEqual(BottleEnv.elapsedSeconds("04-17:50:22"), 4 * 86_400 + 17 * 3600 + 50 * 60 + 22)
        XCTAssertEqual(BottleEnv.elapsedSeconds("01:05"), 65)
    }

    func testEndingProcessesAsksThenForces() throws {
        let polite = Process(), stubborn = Process()
        polite.executableURL = URL(fileURLWithPath: "/bin/sleep")
        polite.arguments = ["60"]
        stubborn.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        stubborn.arguments = ["-e", #"$SIG{TERM} = "IGNORE"; sleep 60"#]
        try polite.run()
        try stubborn.run()
        Thread.sleep(forTimeInterval: 0.5) // let them start
        BottleEnv.end([try XCTUnwrap(BottleEnv.Identity(polite.processIdentifier)),
                       try XCTUnwrap(BottleEnv.Identity(stubborn.processIdentifier))])
        polite.waitUntilExit()
        stubborn.waitUntilExit()
        XCTAssertEqual(polite.terminationReason, .uncaughtSignal)
        XCTAssertEqual(polite.terminationStatus, SIGTERM)
        XCTAssertEqual(stubborn.terminationStatus, SIGKILL)
    }

    private func steamLoader() throws -> URL {
        let source = try write(#"""
        #include <signal.h>
        #include <unistd.h>
        static volatile sig_atomic_t closing;
        static void closeSteam(int sig) { closing = 1; }
        int main(int argc, char **argv) {
            alarm(30);
            if (argc == 3) {
                signal(SIGTERM, closeSteam);
                while (!closing) usleep(10000);
                execl(argv[2], argv[2], "steamwebhelper.exe", NULL);
                return 1;
            }
            signal(SIGTERM, SIG_IGN);
            for (;;) pause();
        }
        """#, "steam.c")
        let loader = root.appendingPathComponent("wineloader")
        try Shell.check("/usr/bin/xcrun", ["clang", "-o", loader.path, source.path])
        return loader
    }

    func testPatchRetriesOnlyIncompleteProcessChecks() throws {
        let (app, _) = try fixture()
        let game = BottleEnv.AppProcess(pid: 123, name: "game.exe", seconds: 1, identity: nil)
        var calls = 0
        try app.requireNotRunning { _ in
            calls += 1
            return calls == 1 ? nil : []
        }
        XCTAssertEqual(calls, 2)

        calls = 0
        XCTAssertThrowsError(try app.requireNotRunning { _ in
            calls += 1
            return nil
        }) { XCTAssertTrue($0.localizedDescription.contains("Couldn't check")) }
        XCTAssertEqual(calls, 2)

        for first in [nil, [game]] {
            calls = 0
            XCTAssertThrowsError(try app.requireNotRunning { _ in
                calls += 1
                return calls == 1 ? first : [game]
            }) { XCTAssertTrue($0.localizedDescription.contains("game.exe")) }
            XCTAssertEqual(calls, first == nil ? 2 : 1)
        }
    }

    func testQuitBottleRequiresTwoClearScansAfterAnInterruptedCheck() throws {
        var calls = 0
        try BottleEnv.quitSessions {
            calls += 1
            if calls == 2 { throw PatchError.io("Incomplete scan") }
            return []
        }
        XCTAssertEqual(calls, 4)
    }

    func testQuitBottleStopsOnPersistentScanFailure() {
        var calls = 0
        XCTAssertThrowsError(try BottleEnv.quitSessions {
            calls += 1
            throw PatchError.io("Incomplete scan")
        }) { error in
            XCTAssertEqual(error.localizedDescription, "Incomplete scan")
        }
        XCTAssertEqual(calls, 3)
    }

    func testQuitBottleFindsSteamMenuHelpersByTheirOpenFilesWithoutAServer() throws {
        let (app, _) = try fixture()
        let loader = try steamLoader()
        let home = root.resolvingSymlinksInPath()
        let helper = home.appendingPathComponent("Applications/CrossOver/Steam/Steam (test).app/Contents/MacOS/Menu Helper")
        let macSteam = home.appendingPathComponent("Applications/Steam")
        try fm.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        for file in [helper, macSteam] { try fm.copyItem(at: loader, to: file) }
        let testFile = try write("", "test/drive_c/Steam/cache")
        let otherFile = try write("", "Steam/drive_c/Steam/cache")
        let test = root.appendingPathComponent("test")
        let other = root.appendingPathComponent("Steam")
        let cx = try XCTUnwrap(app.sharedSupport.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
        var children: [Process] = []
        defer { for child in children where child.isRunning { kill(child.processIdentifier, SIGKILL) } }
        func start(_ binary: URL, reading file: URL, owner: String, restart: Bool = false) throws -> Process {
            let child = Process()
            child.executableURL = binary
            child.arguments = ["Steam.exe"] + (restart ? [helper.path] : [])
            child.standardInput = try FileHandle(forReadingFrom: file)
            child.environment = ["CX_ROOT": owner]
            try child.run()
            children.append(child)
            return child
        }
        let first = try start(helper, reading: testFile, owner: cx)
        let second = try start(loader, reading: testFile, owner: cx, restart: true)
        let neighbor = try start(helper, reading: otherFile, owner: cx)
        let unrelated = try start(helper, reading: testFile, owner: root.appendingPathComponent("Other.app").path)
        let native = try start(macSteam, reading: testFile, owner: cx)
        Thread.sleep(forTimeInterval: 0.3)
        let all = try BottleEnv.scan([other, test], owner: cx, home: home)
        XCTAssertEqual(all.map(\.clientPIDs), [[neighbor.processIdentifier], [first.processIdentifier, second.processIdentifier].sorted()])
        let selected = try BottleEnv.scan([test], owner: cx, home: home)
        XCTAssertEqual(selected.count, 1)
        XCTAssertNil(selected.first?.serverPID)
        try BottleEnv.quit(selected, owner: cx, home: home)
        XCTAssertFalse(first.isRunning)
        XCTAssertFalse(second.isRunning)
        XCTAssertTrue(neighbor.isRunning)
        XCTAssertTrue(unrelated.isRunning)
        XCTAssertTrue(native.isRunning)
        XCTAssertTrue(try BottleEnv.scan([test], owner: cx, home: home).isEmpty)
    }

    func testQuitAllClosesBothWindowsSteamSessionsAndRestartedHelper() throws {
        let (app, _) = try fixture()
        let loader = try steamLoader()
        let helper = root.appendingPathComponent("wine64-preloader")
        let server = app.sharedSupport.appendingPathComponent("wineserver-arm64")
        let native = root.appendingPathComponent("Steam")
        let temporary = root.appendingPathComponent("winetemp-1-2-3-0/steamwebhelper.exe")
        let library = try write("", "CrossOver.app/Contents/SharedSupport/CrossOver/lib/wine/x86_64-unix/ntdll.so")
        try fm.createDirectory(at: temporary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: temporary.deletingLastPathComponent().appendingPathComponent("ntdll.so"),
                                  withDestinationURL: library)
        for url in [helper, server, native, temporary] { try fm.copyItem(at: loader, to: url) }
        let prefix = try write("", "Second bottle/cxbottle.conf").deletingLastPathComponent()
        var children: [Process] = []
        defer {
            for child in children where child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }
        func start(_ url: URL, _ env: [String: String], restart: Bool = false, readConfig: Bool = false) throws -> Process {
            let child = Process()
            child.executableURL = url
            child.arguments = ["Steam.exe"] + (restart ? [helper.path] : [])
            child.environment = env
            if readConfig { child.standardInput = try FileHandle(forReadingFrom: app.globalConfig) }
            try child.run()
            children.append(child)
            return child
        }
        let selected = ["CX_ROOT": app.sharedSupport.path]
        let bottle = ["WINEPREFIX": prefix.path]
        let first = try start(loader, selected)
        let second = try start(loader, bottle, restart: true)
        let webHelper = try start(temporary, [:])
        let wineServer = try start(server, bottle)
        let other = try start(loader, ["CX_ROOT": root.appendingPathComponent("Other.app").path], readConfig: true)
        let macSteam = try start(native, selected, readConfig: true)
        Thread.sleep(forTimeInterval: 0.3)
        let targets = [first, second, wineServer, webHelper]
        XCTAssertEqual(Set(try XCTUnwrap(BottleEnv.processesUsingApp(app.url)).map(\.pid)),
                       Set(targets.map(\.processIdentifier)))
        try app.quitEverything()
        for child in targets {
            XCTAssertFalse(child.isRunning)
            if !child.isRunning { XCTAssertEqual(child.terminationStatus, SIGKILL) }
        }
        XCTAssertTrue(other.isRunning)
        XCTAssertTrue(macSteam.isRunning)
    }

    func testOnlyBrokenWineLoaderFoldersAreRemoved() throws {
        let temp = root.appendingPathComponent("T")
        let ntdll = try write("ntdll", "app/ntdll.so")
        for (name, target) in [("winetemp-1-2-3-0", ntdll.path), ("winetemp-4-5-6-0", "/Applications/Gone.app/ntdll.so")] {
            try fm.createDirectory(at: temp.appendingPathComponent(name), withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: temp.appendingPathComponent("\(name)/ntdll.so").path, withDestinationPath: target)
        }
        try fm.createDirectory(at: temp.appendingPathComponent("winetemp-7-8-9-0"), withIntermediateDirectories: true)
        try fm.createDirectory(at: temp.appendingPathComponent("unrelated"), withIntermediateDirectories: true)
        XCTAssertEqual(WineTemp.removeBroken(in: temp), 1)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: temp.path).sorted(), ["unrelated", "winetemp-1-2-3-0", "winetemp-7-8-9-0"])
    }

    /// Quit All ends what this finds, so a Mac program with the app's files open must not count.
    func testOnlyWineProgramsCountAsUsingAnApp() throws {
        // Finder gives apps no locale, which makes ps and lsof garble the accent.
        setenv("LC_ALL", "C", 1)
        defer { unsetenv("LC_ALL") }
        let log = try write("log", "Jeux é/Fake.app/wine.log")
        // Wine's loader, whatever the game is called. macOS won't run a copy of its own programs.
        let wine = root.appendingPathComponent("wineloader")
        let source = try write("#include <unistd.h>\nint main(void) { sleep(60); return 0; }\n", "wineloader.c")
        try Shell.check("/usr/bin/xcrun", ["clang", "-o", wine.path, source.path])
        let game = Process(), reader = Process()
        game.executableURL = wine
        game.standardInput = try FileHandle(forReadingFrom: log)
        reader.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        reader.arguments = ["-f", log.path]
        reader.standardOutput = FileHandle.nullDevice
        try game.run()
        try reader.run()
        defer {
            game.terminate()
            reader.terminate()
        }
        Thread.sleep(forTimeInterval: 0.5) // let them start
        XCTAssertEqual(BottleEnv.processesUsingApp(log.deletingLastPathComponent())?.map(\.pid), [game.processIdentifier])
    }
}
