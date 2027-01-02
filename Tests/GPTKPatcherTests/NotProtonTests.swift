import XCTest
@testable import GPTKPatcher

/// NotProton, its copies of CrossOver, and Steam launch options.
extension StabilityTests {
    /// A stand-in CrossOver with what NotProton looks at: the name, Info.plist and the Wine loader.
    private func makeNotProtonCandidate(_ name: String, loader: String, in root: URL) throws -> URL {
        let app = root.appendingPathComponent("\(name).app")
        let unix = app.appendingPathComponent("Contents/SharedSupport/CrossOver/lib/wine/x86_64-unix")
        try FileManager.default.createDirectory(at: unix, withIntermediateDirectories: true)
        try Data(loader.utf8).write(to: unix.appendingPathComponent("wine"))
        try plist(["CFBundleIdentifier": "com.codeweavers.CrossOver"], at: app.appendingPathComponent("Contents/Info.plist"))
        return app.resolvingSymlinksInPath()
    }

    /// The Wine files can outlive the app they were in.
    func testAHalfDeletedCrossOverIsNotTakenForNotProtons() throws {
        let runners = root.appendingPathComponent("runners")
        _ = try write("build-26.3", "runners/crossover-26.3.0.39832/CrossOver/lib/wine/x86_64-unix/wine")
        let broken = try makeNotProtonCandidate("CrossOver (GPTK 4.0b2)", loader: "build-26.3", in: root)
        XCTAssertEqual(NotProton.linkedApps(in: [root], manual: [broken], runners: runners), [broken])
        try fm.removeItem(at: broken.appendingPathComponent("Contents/Info.plist"))
        XCTAssertEqual(NotProton.linkedApps(in: [root], manual: [broken], runners: runners), [])
    }

    @MainActor func testTheRowSaysWhichCrossOverIsMissing() throws {
        let runners = root.appendingPathComponent("runners")
        XCTAssertEqual(NotProton.linkedVersions(in: runners), [])
        XCTAssertEqual(PatchEngine.missingCrossOver(versions: []).title, "NotProton isn't set up yet")
        for name in ["crossover-26.3.0.39832", "crossover-27.0.0.41073", "crossover-27.0.0.41073-fex"] {
            try fm.createDirectory(at: runners.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        XCTAssertEqual(NotProton.linkedVersions(in: runners), ["26.3", "27.0"])
        XCTAssertEqual(PatchEngine.missingCrossOver(versions: ["26.3"]).title, "CrossOver 26.3 can't be found")
    }

    /// A runner with a `+` in its name is a copy of another.
    func testOnlyBaseRunnersCountAsLinkedBuilds() throws {
        let fm = FileManager.default
        let runners = fm.temporaryDirectory.appendingPathComponent("runners-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: runners) }
        try fm.createDirectory(at: runners, withIntermediateDirectories: true)

        XCTAssertEqual(NotProton.linkedBuilds(in: runners), [], "nothing is linked yet")

        for name in ["crossover-27.0.0.41073",
                     "crossover-27.0.0.41073-fex",
                     "crossover-27.0.0.41073+GPTK4.0b3@abc123",   // assembled, not a build
                     ".crossover-27.0.0.41073.removing",          // mid-removal
                     "notes.txt"] {                               // not a runner at all
            try fm.createDirectory(at: runners.appendingPathComponent(name), withIntermediateDirectories: true)
        }

        XCTAssertEqual(NotProton.linkedBuilds(in: runners),
                       ["27.0.0.41073", "27.0.0.41073-fex"])
    }

    /// NotProton only uses the first CrossOver of each build.
    func testADuplicateBesideItsOriginalIsNotTheOneNotProtonUses() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("np-apps-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let original = try makeNotProtonCandidate("CrossOver", loader: "build-26.3", in: root)
        let duplicate = try makeNotProtonCandidate("CrossOver (GPTK 4.0b3)", loader: "build-26.3", in: root)
        let preview = try makeNotProtonCandidate("CrossOver Preview", loader: "build-27", in: root)
        // Neither of these is a CrossOver.
        try fm.createDirectory(at: root.appendingPathComponent("Steam.app"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("CrossOver Notes.app"), withIntermediateDirectories: true)

        // Previews first, then by name.
        XCTAssertEqual(NotProton.discovered(in: [root]).map(\.lastPathComponent),
                       ["CrossOver Preview.app", "CrossOver.app", "CrossOver (GPTK 4.0b3).app"])

        // The original's shorter name sorts first (NotProtonNot/NotProton#279).
        let runners = root.appendingPathComponent("runners")
        for (name, original) in [("26.3", "build-26.3"), ("27", "build-27")] {
            let wine = runners.appendingPathComponent("crossover-\(name)/CrossOver/lib/wine/x86_64-unix/wine")
            try fm.createDirectory(at: wine.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(original.utf8).write(to: wine)
        }
        XCTAssertEqual(NotProton.linkedApps(in: [root], runners: runners).map(\.path), [preview.path, original.path])
        XCTAssertFalse(NotProton.linkedApps(in: [root], runners: runners).contains { $0.path == duplicate.path })
        XCTAssertEqual(NotProton.linkedApps(in: [root], runners: root.appendingPathComponent("none")), [], "nothing set up yet")

        // One added by hand comes before all of them.
        let elsewhere = root.appendingPathComponent("elsewhere")
        let byHand = try makeNotProtonCandidate("Games", loader: "build-26.3", in: elsewhere)
        XCTAssertEqual(NotProton.linkedApps(in: [root], manual: [byHand, original], runners: runners).map(\.path), [byHand.path, preview.path])
    }

    /// NotProton's copy gets the app's GPTK even when the patch leaves GPTK alone.
    func testANewerNotProtonToolkitStopsAPatchWithoutAToolkitBeforeAnythingChanges() throws {
        let (app, kit) = try fixture()
        let patched = try CrossOverBundle(url: PatchJob(request: request(app, kit, mode: .inPlace), log: { _ in }).run())
        let copy = try runner(patched.build)
        try payload(at: copy.appendingPathComponent("lib64/apple_gptk"), version: "4.0b4")
        var job = request(patched, nil, mode: .inPlace, dxmt: try dxmtBuild("0.80"))
        job.forNotProton = true
        job.notProtonRunners = root.appendingPathComponent("runners")
        XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }).run()) { error in
            XCTAssertTrue(error.localizedDescription.contains("NotProton's copy was left unchanged"), error.localizedDescription)
        }
        XCTAssertNil(PatchReceipt.read(patched.sharedSupport.appendingPathComponent(PatchedAppRegistry.receiptName))?.dxmtVersion,
                     "the app was not patched")
        job.approvedRunners = NotProton.downgrades(try patched.gptkDirectory(), for: patched, in: job.notProtonRunners)
        XCTAssertNoThrow(try PatchJob(request: job, log: { _ in }).run())
    }

    func testNotProtonMustBeIdleBeforeTheAppIsPatched() throws {
        let (app, _) = try fixture()
        let runners = root.appendingPathComponent("runners")
        _ = try runner(app.build)
        XCTAssertThrowsError(try NotProton.requireReady(for: app, in: runners, isRunning: { _ in true })) { error in
            XCTAssertTrue(error.localizedDescription.contains("still running"), error.localizedDescription)
        }
        let held = open(runners.deletingLastPathComponent().deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY)
        XCTAssertEqual(flock(held, LOCK_EX | LOCK_NB), 0)
        XCTAssertThrowsError(try NotProton.requireReady(for: app, in: runners, isRunning: { _ in false })) { error in
            XCTAssertTrue(error.localizedDescription.contains("changing its files"), error.localizedDescription)
        }
        flock(held, LOCK_UN)
        close(held)
        XCTAssertNoThrow(try NotProton.requireReady(for: app, in: runners, isRunning: { _ in false }))
    }

    func testRunnerSyncRequiresApprovalForANewerNotProtonToolkit() throws {
        let (app, kit) = try fixture()
        let copy = try runner(app.build)
        let newer = copy.appendingPathComponent("lib64/apple_gptk")
        try payload(at: newer, version: "4.0b4")
        let result = try PatchJob(request: request(app, kit, mode: .inPlace), log: { _ in }).run()
        XCTAssertThrowsError(try NotProton.update(from: result, in: root.appendingPathComponent("runners"), isRunning: { _ in false })) { error in
            XCTAssertTrue(error.localizedDescription.contains("downgrade"), error.localizedDescription)
        }
        XCTAssertEqual(D3DMetalInfo.read(inLib: newer).version, "4.0b4")
        XCTAssertFalse(FileSafety.exists(copy.appendingPathComponent(PatchedAppRegistry.receiptName)))
        let linked = try CrossOverBundle(url: result)
        let directory = root.appendingPathComponent("runners")
        let approvals = NotProton.downgrades(try linked.gptkDirectory(), for: linked, in: directory)
        XCTAssertEqual(approvals.count, 1)
        XCTAssertTrue(try NotProton.update(from: result, in: directory, approved: approvals, isRunning: { _ in false }))
        XCTAssertEqual(D3DMetalInfo.read(inLib: newer).version, kit.version)
    }

    func testNotProtonsCopyIsFoundByTheLoaderNotTheVersionNumber() throws {
        let (app, _) = try fixture()
        let runners = root.appendingPathComponent("runners")
        XCTAssertEqual(NotProton.runners(for: app.url, in: runners), [])
        let arm = try runner("26.2-fex", original: "another loader")
        XCTAssertEqual(NotProton.runners(for: app.url, in: runners), [], "same number, different CrossOver")
        let own = try runner("26.2")
        XCTAssertEqual(NotProton.runners(for: app.url, in: runners).map(\.path), [own.path])
        XCTAssertNotEqual(arm.path, own.path)
    }

    func testAPatchReachesNotProtonsCopyAndLeavesItsOwnFilesAlone() throws {
        let (app, kit) = try fixture()
        let copy = try runner(app.build)
        try payload(at: copy.appendingPathComponent("lib64/apple_gptk"), version: "3.0")
        _ = try write("stale", "runners/crossover-\(app.build)/CrossOver/lib64/apple_gptk/old")
        let other = try runner("\(app.build)-fex", original: "another loader")
        let runners = root.appendingPathComponent("runners")

        let result = try PatchJob(request: request(app, kit, mode: .inPlace),
                                  log: { _ in }).run()
        XCTAssertThrowsError(try NotProton.update(from: result, in: runners, isRunning: { _ in true }), "a game is running")
        XCTAssertFalse(fm.fileExists(atPath: copy.appendingPathComponent("gptkpatcher-receipt.json").path), "nothing changed")
        XCTAssertTrue(try NotProton.update(from: result, in: runners, isRunning: { _ in false }))

        XCTAssertEqual(D3DMetalInfo.read(inLib: copy.appendingPathComponent("lib64/apple_gptk")).version, "4.0b2")
        XCTAssertEqual(D3DMetalInfo.read(inLib: copy.appendingPathComponent("lib64/apple_gptk.stock")).version, "3.0")
        XCTAssertFalse(fm.fileExists(atPath: copy.appendingPathComponent("lib64/apple_gptk/old").path))
        XCTAssertTrue(fm.fileExists(atPath: copy.appendingPathComponent("gptkpatcher-receipt.json").path))
        XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent("lib/wine/x86_64-unix/wine"), encoding: .utf8), "notproton's")
        XCTAssertFalse(fm.fileExists(atPath: other.appendingPathComponent("gptkpatcher-receipt.json").path), "another CrossOver's runner is not touched")
        let leftovers = try fm.subpathsOfDirectory(atPath: copy.path).filter { $0.hasSuffix(".new") || $0.hasSuffix(".old") }
        XCTAssertEqual(leftovers, [])
    }

    /// A plugin copy left behind would keep the old patch.
    func testAnUpdateRemovesPluginCopiesOfTheRunner() throws {
        let (app, kit) = try fixture()
        let copy = try runner(app.build)
        let runners = root.appendingPathComponent("runners")
        let result = try PatchJob(request: request(app, kit, mode: .inPlace), log: { _ in }).run()
        XCTAssertTrue(try NotProton.update(from: result, in: runners, isRunning: { _ in false }))

        let plugin = runners.appendingPathComponent("crossover-\(app.build)+plugin@0123456789ab")
        let another = runners.appendingPathComponent("crossover-\(app.build).1+plugin@0123456789ab")
        for folder in [plugin, another] { try fm.copyItem(at: copy.deletingLastPathComponent(), to: folder) }
        XCTAssertFalse(NotProton.isBehind(result, runners: [copy]), "made from the patched runner")
        _ = try write("{}", "runners/\(plugin.lastPathComponent)/CrossOver/gptkpatcher-receipt.json")
        XCTAssertTrue(NotProton.isBehind(result, runners: [copy]), "made before the patch")

        XCTAssertTrue(try NotProton.update(from: result, in: runners, isRunning: { _ in false }))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: runners.path).sorted(),
                       ["crossover-\(app.build)", another.lastPathComponent].sorted(), "another build's is not touched")
        XCTAssertFalse(NotProton.isBehind(result, runners: [copy]))
    }

    func testAGameRunningFromAPluginCopyCountsAsRunning() throws {
        let copy = root.appendingPathComponent("runners/crossover-26.2/CrossOver")
        let tool = root.appendingPathComponent("runners/crossover-26.2+plugin@0123456789ab/CrossOver/sleep")
        try fm.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: tool)
        // macOS kills a copied Apple program unless it is signed again.
        try Shell.check("/usr/bin/codesign", ["-f", "-s", "-", tool.path])
        XCTAssertFalse(NotProton.isRunning(from: copy))
        let game = Process()
        game.executableURL = tool
        game.arguments = ["30"]
        try game.run()
        defer {
            game.terminate()
            game.waitUntilExit()
        }
        XCTAssertTrue(NotProton.isRunning(from: copy))
    }

    func testNotProtonIsBehindUntilItsCopyIsUpdated() throws {
        let (app, kit) = try fixture()
        _ = try runner(app.build)
        let runners = root.appendingPathComponent("runners")
        XCTAssertFalse(NotProton.isBehind(app.url, runners: NotProton.runners(for: app.url, in: runners)), "nothing to carry over yet")
        let result = try PatchJob(request: request(app, kit, mode: .inPlace), log: { _ in }).run()
        XCTAssertTrue(NotProton.isBehind(result, runners: NotProton.runners(for: result, in: runners)))
        XCTAssertTrue(try NotProton.update(from: result, in: runners, isRunning: { _ in false }))
        XCTAssertFalse(NotProton.isBehind(result, runners: NotProton.runners(for: result, in: runners)))
    }

    func testMetal4IsSetBesideTheFrameCap() throws {
        let both = Metal4Option.apply(.off, to: FrameCap.apply(60, to: "+r_renderapi 1"))
        XCTAssertEqual(both, "D3DM_MTL4=0 D3DM_MAX_FPS=60 %command% +r_renderapi 1")
        XCTAssertEqual(Metal4Option.current(in: both), .off)
        XCTAssertEqual(FrameCap.current(in: both), 60)
        XCTAssertEqual(Metal4Option.current(in: Metal4Option.apply(.on, to: both)), .on)
        XCTAssertEqual(Metal4Option.apply(.automatic, to: both), "D3DM_MAX_FPS=60 %command% +r_renderapi 1")
        XCTAssertEqual(Metal4Option.current(in: "%command%"), .automatic)
        XCTAssertEqual(Metal4Option.current(in: "NOTPROTON_ENV_D3DM_MTL4=0 %command%"), .automatic, "only the name NotProton forwards")
    }

    func testAFrameCapIsAddedChangedAndRemoved() throws {
        XCTAssertEqual(FrameCap.apply(60, to: ""), "D3DM_MAX_FPS=60 %command%")
        XCTAssertEqual(FrameCap.apply(60, to: "+r_renderapi 1"), "D3DM_MAX_FPS=60 %command% +r_renderapi 1")
        let kept = #"CX_GRAPHICS_BACKEND=d3dmetal DXMT_CONFIG="d3d11.preferredMaxFrameRate=60" %command%"#
        XCTAssertEqual(FrameCap.current(in: kept), 0, "DXMT's cap is NotProton's to set")
        XCTAssertEqual(FrameCap.apply(30, to: FrameCap.apply(60, to: kept)), "D3DM_MAX_FPS=30 " + kept)
        XCTAssertEqual(FrameCap.apply(0, to: FrameCap.apply(30, to: kept)), kept)
        XCTAssertEqual(FrameCap.apply(0, to: FrameCap.apply(60, to: "")), "")
        XCTAssertEqual(FrameCap.current(in: FrameCap.apply(144, to: "-windowed")), 144)
        XCTAssertEqual(FrameCap.choices(including: 90), [30, 40, 60, 90, 120, 144])
        XCTAssertEqual(FrameCap.apply(60, to: "NOTPROTON_ENV_D3DM_MAX_FPS=30 %command%"),
                       "D3DM_MAX_FPS=60 NOTPROTON_ENV_D3DM_MAX_FPS=30 %command%", "a longer name is another variable")
        let legacy = "NOTPROTON_ENV_MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS=1 %command% +r_renderapi 1"
        XCTAssertEqual(FrameCap.apply(0, to: FrameCap.apply(60, to: legacy)), legacy)
    }

    func testLaunchOptionsAreEditedInPlaceInSteamsSettings() throws {
        let vdf = """
            "UserLocalConfigStore"
            {
            \t"Software"
            \t{
            \t\t"Valve"
            \t\t{
            \t\t\t"Steam"
            \t\t\t{
            \t\t\t\t"apps"
            \t\t\t\t{
            \t\t\t\t\t"10"
            \t\t\t\t\t{
            \t\t\t\t\t\t"LaunchOptions"\t\t"\\"/a b/c\\" -x %command%"
            \t\t\t\t\t}
            \t\t\t\t\t"20"
            \t\t\t\t\t{
            \t\t\t\t\t\t"Playtime"\t\t"7"
            \t\t\t\t\t}
            \t\t\t\t}
            \t\t\t}
            \t\t}
            \t}
            \t"Other"
            \t{
            \t\t"apps"
            \t\t{
            \t\t}
            \t}
            }

            """
        XCTAssertEqual(VDF.launchOptions(for: "10", in: vdf), #""/a b/c" -x %command%"#)
        XCTAssertNil(VDF.launchOptions(for: "20", in: vdf))

        let config = try write(vdf, "userdata/1/config/localconfig.vdf")
        XCTAssertThrowsError(try Steam.editLaunchOptions([("10", { FrameCap.apply(60, to: $0) })], config: config, steamIsRunning: true))
        try Steam.editLaunchOptions(["10", "20", "30"].map { ($0, { FrameCap.apply(60, to: $0) }) }, config: config, steamIsRunning: false)
        let edited = try String(contentsOf: config, encoding: .utf8)
        XCTAssertEqual(VDF.launchOptions(for: "10", in: edited),
                       #"D3DM_MAX_FPS=60 "/a b/c" -x %command%"#)
        XCTAssertEqual(VDF.values(of: "Playtime", in: edited), ["7"], "the rest of the file is kept")
        let games = [Steam.Game(id: "10", name: "A"), Steam.Game(id: "20", name: "B"), Steam.Game(id: "30", name: "C")]
        XCTAssertEqual(Steam.launchOptions(for: games, config: config).mapValues(FrameCap.current(in:)), ["10": 60, "20": 60, "30": 60])
        XCTAssertEqual(edited.filter { $0 == "{" }.count, edited.filter { $0 == "}" }.count)
        XCTAssertEqual(try String(contentsOf: config.appendingPathExtension("gptkpatcher.bak"), encoding: .utf8), vdf)

        try Steam.editLaunchOptions([("20", { FrameCap.apply(0, to: $0) })], config: config, steamIsRunning: false)
        XCTAssertEqual(Steam.launchOptions(for: games, config: config).mapValues(FrameCap.current(in:))["20"], 0)
    }

    func testTheFrameCapIsReadFromTheD3DMetalNotProtonRuns() throws {
        let binary = "apple_gptk/external/D3DMetal.framework/Versions/A/D3DMetal"
        let app = root.appendingPathComponent("CrossOver.app")
        _ = try write("... D3DM_MAX_FPS ... D3DM_MTL4 ...", "CrossOver.app/Contents/SharedSupport/CrossOver/lib64/" + binary)
        _ = try write("loader", "CrossOver.app/Contents/SharedSupport/CrossOver/lib/wine/x86_64-unix/wine")
        let runners = root.appendingPathComponent("runners")
        XCTAssertTrue(NotProton.reads("D3DM_MAX_FPS", app: app, runners: NotProton.runners(for: app, in: runners)), "no copy yet, so the app's own")
        XCTAssertTrue(NotProton.reads(Metal4Option.variable, app: app, runners: NotProton.runners(for: app, in: runners)))
        _ = try runner("26.2")
        _ = try write("old", "runners/crossover-26.2/CrossOver/lib64/" + binary)
        XCTAssertFalse(NotProton.reads("D3DM_MAX_FPS", app: app, runners: NotProton.runners(for: app, in: runners)), "NotProton's copy is what games run")
        XCTAssertFalse(NotProton.reads(Metal4Option.variable, app: app, runners: NotProton.runners(for: app, in: runners)))
    }

    func testAnUpdateWaitsForNotProtonsOwnLock() throws {
        let (app, kit) = try fixture()
        _ = try runner(app.build)
        let runners = root.appendingPathComponent("runners")
        let result = try PatchJob(request: request(app, kit, mode: .inPlace), log: { _ in }).run()

        // NotProton locks the folder its support folder sits in.
        let held = open(root.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY)
        XCTAssertEqual(flock(held, LOCK_EX | LOCK_NB), 0)
        XCTAssertThrowsError(try NotProton.update(from: result, in: runners, isRunning: { _ in false }))
        flock(held, LOCK_UN)
        close(held)
        XCTAssertTrue(try NotProton.update(from: result, in: runners, isRunning: { _ in false }))
    }

    func testLaunchOptionVariablesAreOnlyTouchedBeforeTheCommand() {
        XCTAssertEqual(FrameCap.apply(30, to: #"D3DM_MAX_FPS="60" %command%"#), "D3DM_MAX_FPS=30 %command%")
        XCTAssertEqual(FrameCap.current(in: "D3DM_MAX_FPS='60' %command%"), 60)
        let argument = "%command% -set D3DM_MAX_FPS=60"
        XCTAssertEqual(FrameCap.current(in: argument), 0, "after the command it is the game's own argument")
        XCTAssertEqual(FrameCap.apply(0, to: argument), argument)
        XCTAssertEqual(FrameCap.apply(0, to: "D3DM_MAX_FPS=60 %COMMAND%"), "")
    }

    func testLaunchOptionsAreInsertedWhateverTheFilesLineEndings() throws {
        let unix = "\"UserLocalConfigStore\"\n{\n\t\"Software\"\n\t{\n\t\t\"Valve\"\n\t\t{\n\t\t\t\"Steam\"\n\t\t\t{\n"
            + "\t\t\t\t\"apps\"\n\t\t\t\t{\n\t\t\t\t\t\"20\"\n\t\t\t\t\t{\n\t\t\t\t\t\t\"Playtime\"\t\t\"7\"\n\t\t\t\t\t}\n"
            + "\t\t\t\t}\n\t\t\t}\n\t\t}\n\t}\n}\n"
        let oneLine = #""UserLocalConfigStore" { "Software" { "Valve" { "Steam" { "apps" { "20" { "Playtime" "7" } } } } } }"#
        for file in [unix, unix.replacingOccurrences(of: "\n", with: "\r\n"), oneLine] {
            for app in ["20", "30"] {
                let options = "D3DM_MAX_FPS=60 \"a b\"\t%command%"
                let edited = try XCTUnwrap(VDF.settingLaunchOptions(options, for: app, in: file))
                XCTAssertEqual(VDF.launchOptions(for: app, in: edited), options, "quotes and tabs survive")
                XCTAssertEqual(VDF.values(of: "Playtime", in: edited), ["7"])
                XCTAssertEqual(edited.components(separatedBy: "UserLocalConfigStore").count, 2, "nothing is duplicated")
                XCTAssertEqual(edited.contains("\r\n"), file.contains("\r\n"))
                XCTAssertEqual(VDF.launchOptions(in: edited), [app: options])
            }
        }
        XCTAssertNil(VDF.settingLaunchOptions("x", for: "20", in: "\"Other\" { }"), "no apps section, no write")
    }

    func testAVariableWithEscapedOrPartQuotedSpacesIsOneValue() {
        for (value, path) in [(#"/Users/me/Application\ Support/D3DMetal"#, "/Users/me/Application Support/D3DMetal"),
                              (#""/Users/me/My Kits"/D3DMetal"#, "/Users/me/My Kits/D3DMetal"),
                              (#"'/Users/me/My Kits/D3DMetal'"#, "/Users/me/My Kits/D3DMetal")] {
            let options = "D3DMETAL_FRAMEWORK_PATH=\(value) %command% -x"
            XCTAssertEqual(LaunchOptions.value(of: "D3DMETAL_FRAMEWORK_PATH", in: options), path)
            XCTAssertEqual(LaunchOptions.setting("D3DMETAL_FRAMEWORK_PATH", to: nil, in: options), "%command% -x")
        }
    }

    /// Steam's settings hold friends' names, which can start with a combining mark.
    func testANameStartingWithACombiningMarkDoesNotHideLaunchOptions() throws {
        let file = "\"UserLocalConfigStore\"\n{\n\t\"friends\"\n\t{\n\t\t\"name\"\t\t\"\u{0301}e\u{200D}\"\n\t}\n"
            + "\t\"Software\"\n\t{\n\t\t\"Valve\"\n\t\t{\n\t\t\t\"Steam\"\n\t\t\t{\n\t\t\t\t\"apps\"\n\t\t\t\t{\n"
            + "\t\t\t\t\t\"10\"\n\t\t\t\t\t{\n\t\t\t\t\t\t\"LaunchOptions\"\t\t\"\u{0301}-x\"\n\t\t\t\t\t}\n\t\t\t\t}\n\t\t\t}\n\t\t}\n\t}\n}\n"
        XCTAssertEqual(VDF.launchOptions(in: file), ["10": "\u{0301}-x"])
        let edited = try XCTUnwrap(VDF.settingLaunchOptions("-y", for: "10", in: file))
        XCTAssertEqual(VDF.launchOptions(for: "10", in: edited), "-y")
        XCTAssertEqual(VDF.values(of: "name", in: edited), ["\u{0301}e\u{200D}"])
    }

    func testIncompleteLayerCannotMarkRunnerUpdated() throws {
        let (app, _) = try fixture()
        let copy = try runner(app.build)
        let runners = root.appendingPathComponent("runners")
        let job = request(app, nil, mode: .inPlace, dxmt: try dxmtBuild("0.80"))
        _ = try PatchJob(request: job, log: { _ in }).run()
        try fm.removeItem(at: dxmtDir(app.url))
        XCTAssertThrowsError(try NotProton.update(from: app.url, in: runners, isRunning: { _ in false }))
        XCTAssertFalse(FileSafety.exists(copy.appendingPathComponent(PatchedAppRegistry.receiptName)))
        XCTAssertFalse(FileSafety.exists(copy.appendingPathComponent("lib/dxmt.stock")))
    }

    func testNotProtonPatchRequiresAMatchingRunner() throws {
        let (app, kit) = try fixture()
        _ = try runner(app.build, original: "another loader")
        var job = request(app, kit, mode: .inPlace)
        job.forNotProton = true
        job.notProtonRunners = root.appendingPathComponent("runners")
        XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }).run())
        XCTAssertFalse(FileSafety.exists(app.receiptURL))
        try assertSigned(app.url)
    }

    func testSteamRejectsIncompleteOrAmbiguousSettingsBeforeWriting() throws {
        let file = #""UserLocalConfigStore" { "Software" { "Valve" { "Steam" { "apps" { "20" { "LaunchOptions" "-old" } } } } } }"#
        let config = try write(file, "steam/localconfig.vdf")
        let backup = config.appendingPathExtension("gptkpatcher.bak")
        let edit: [Steam.Edit] = [("20", { _ in "-new" })]
        for invalid in [String(file.dropLast()), file + file] {
            try Data(invalid.utf8).write(to: config)
            XCTAssertThrowsError(try Steam.editLaunchOptions(edit, config: config, steamIsRunning: false))
            XCTAssertEqual(try Data(contentsOf: config), Data(invalid.utf8))
            XCTAssertFalse(FileSafety.exists(backup))
        }
        let original = "// Steam settings { \"comment\"\n" + file
        try Data(original.utf8).write(to: config)
        try Steam.editLaunchOptions(edit, config: config, steamIsRunning: false)
        XCTAssertEqual(try Data(contentsOf: backup), Data(original.utf8))
        XCTAssertEqual(try Data(contentsOf: config), Data(original.replacingOccurrences(of: "-old", with: "-new").utf8))
    }

    func testRunnerKeepsItsOriginalUntilAllCopiesAreReady() throws {
        let (app, _) = try fixture()
        let first = try runner("26.2")
        let second = try runner("26.2-fex")
        let runners = root.appendingPathComponent("runners")
        let build = try dxmtBuild("0.80")
        _ = try PatchJob(request: request(app, nil, mode: .inPlace, dxmt: build), log: { _ in }).run()
        let file = first.appendingPathComponent("lib/dxmt")
        try Data("keep".utf8).write(to: file)
        let old = first.appendingPathComponent("lib/.dxmt.old")
        try Data("recovery".utf8).write(to: old)
        var scans = 0
        XCTAssertThrowsError(try NotProton.update(from: app.url, in: runners) { _ in
            scans += 1
            return scans > 2
        })
        XCTAssertEqual(try Data(contentsOf: file), Data("keep".utf8))
        for copy in [first, second] {
            XCTAssertFalse(FileSafety.exists(copy.appendingPathComponent(PatchedAppRegistry.receiptName)))
        }
        XCTAssertTrue(try NotProton.update(from: app.url, in: runners, isRunning: { _ in false }))
        XCTAssertEqual(try Data(contentsOf: old), Data("recovery".utf8))
        for copy in [first, second] {
            XCTAssertTrue(fm.contentsEqual(atPath: dxmtDir(app.url).path, andPath: copy.appendingPathComponent("lib/dxmt").path))
        }
    }
}
