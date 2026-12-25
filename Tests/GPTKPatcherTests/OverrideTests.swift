import XCTest
@testable import GPTKPatcher

/// Settings that load D3DMetal from a path of their own.
extension StabilityTests {
    func testArchitectureSwitchInvalidatesReviewedPathAndWarnsAboutIntelOnly() throws {
        let (app, _) = try fixture()
        try fm.createDirectory(at: app.sharedSupport.appendingPathComponent("lib/wine/aarch64-unix"),
                               withIntermediateDirectories: true)
        let dual = try CrossOverBundle(url: app.url)
        let file = root.appendingPathComponent("Custom D3DMetal")
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: file)
        let conf = try write("[Bottle]\nWineArch=win64\n[EnvironmentVariables]\nD3DMETAL_FRAMEWORK_PATH=\"\(file.path)\"\n",
                             "Both/cxbottle.conf")
        let b = BottleEnv.Bottle(name: "Both", conf: conf)
        func scan() throws -> D3DMetalOverrides.Entry {
            try XCTUnwrap(D3DMetalOverrides.scan(app: dual, bottles: [b], environment: [:]).first)
        }
        let reviewed = try scan()
        XCTAssertTrue(reviewed.canKeep)
        let switched = try String(contentsOf: conf).replacingOccurrences(of: "win64", with: "arm64")
        try switched.write(to: conf, atomically: true, encoding: .utf8)
        XCTAssertTrue(try scan().blocksPatch(keeping: [reviewed]))
        try fm.removeItem(at: file)
        try Shell.check("/usr/bin/lipo", ["/usr/bin/true", "-thin", "x86_64", "-output", file.path])
        let incompatible = try scan()
        XCTAssertEqual(incompatible.wineArch, "arm64")
        XCTAssertTrue(incompatible.compatibilityWarning?.contains("Intel-only") == true)
        XCTAssertFalse(incompatible.canKeep)
        XCTAssertTrue(incompatible.blocksPatch(keeping: [incompatible]))
        try fm.removeItem(at: file)
        XCTAssertFalse(try scan().canKeep)
    }

    @MainActor func testDuplicateCannotResetOriginalDefaults() throws {
        let (app, _) = try fixture()
        try AppSettings.apply([(D3DMetalOverrides.key, "/old")], to: app)
        let engine = PatchEngine(bottles: [])
        engine.mode = .copy
        engine.setCrossOver(app.url)
        let entry = try XCTUnwrap(engine.frameworkOverrides.first)
        XCTAssertTrue(entry.blocksPatch(keeping: [entry]))
        engine.resetFrameworkOverride(entry)
        XCTAssertTrue(engine.frameworkResetMessage?.contains("Duplicate") == true)
        XCTAssertEqual(CXConfig.value(of: D3DMetalOverrides.key, in: app.globalConfig), "/old")
        try assertSigned(app.url)
    }

    @MainActor func testLegacySelectionIsReadOnlyAndKeptPathMustMatchOnRecheck() throws {
        let (app, kit) = try fixture()
        let legacy = try app.gptkDirectory().deletingLastPathComponent().appendingPathComponent("apple_gptk3")
        try fm.createDirectory(at: legacy, withIntermediateDirectories: true)
        let conf = try write("[EnvironmentVariables]\nCX_GRAPHICS_BACKEND_VERSION=3\n", "dual/cxbottle.conf")
        let bottle = BottleEnv.Bottle(name: "dual", conf: conf)
        let engine = PatchEngine(bottles: [bottle])
        engine.mode = .copy
        engine.setCrossOver(app.url)
        engine.selectToolkit(kit)
        let selection = try XCTUnwrap(engine.frameworkOverrides.first)
        XCTAssertTrue(selection.versionSelection)
        XCTAssertTrue(engine.isReady)
        XCTAssertThrowsError(try D3DMetalOverrides.reset(selection, app: app))
        try CXConfig.set(D3DMetalOverrides.key, to: "/intentional", in: conf)
        engine.refreshFrameworkOverrides()
        XCTAssertFalse(engine.isReady)
        let custom = try XCTUnwrap(engine.frameworkOverrides.first { $0.canKeep })
        engine.keptOverrides.insert(custom)
        XCTAssertTrue(engine.isReady)
        var job = request(app, kit)
        job.bottlesToInspect = [bottle]
        job.keptOverrides = engine.keptOverrides
        let before = try Data(contentsOf: conf)
        _ = try PatchJob(request: job, log: { _ in }).run()
        XCTAssertEqual(try Data(contentsOf: conf), before)
        try fm.removeItem(at: job.destination)
        try CXConfig.set(D3DMetalOverrides.key, to: "/unexpected", in: conf)
        engine.refreshFrameworkOverrides()
        XCTAssertFalse(engine.isReady)
        XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }).run())
        XCTAssertFalse(fm.fileExists(atPath: job.destination.path))
    }

    @MainActor func testAKeptPathIsStillKeptWhenAPatchFails() async throws {
        let (app, kit) = try fixture()
        let conf = try write("[EnvironmentVariables]\n\"D3DMETAL_FRAMEWORK_PATH\" = \"/custom/D3DMetal\"\n", "Bottles/Game/cxbottle.conf")
        let engine = PatchEngine(bottles: [BottleEnv.Bottle(name: "Game", conf: conf)])
        engine.destination = .crossOver
        engine.mode = .copy
        engine.useTemporaryOutputFolder(root.appendingPathComponent("out"))
        engine.setCrossOver(app.url)
        engine.selectedToolkit = kit
        engine.keptOverrides = Set(engine.frameworkOverrides)
        XCTAssertTrue(engine.isReady)
        // A changed file makes the patch fail.
        try Data("changed".utf8).write(to: app.url.appendingPathComponent("Contents/Info.plist.extra"))
        engine.patch()
        while engine.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        guard case .failed = engine.phase else { return XCTFail("\(engine.phase)") }
        XCTAssertFalse(engine.keptOverrides.isEmpty)
        XCTAssertFalse(engine.overrideBlocksPatch)
    }

    func testOverrideIntroducedDuringPatchingPreventsFalseSuccessAndRollsBack() throws {
        let (app, kit) = try fixture()
        let conf = try write("[EnvironmentVariables]\n", "late-override/cxbottle.conf")
        for mode in PatchMode.allCases {
            try "[EnvironmentVariables]\n".write(to: conf, atomically: true, encoding: .utf8)
            var req = request(app, kit, mode: mode)
            req.bottlesToInspect = [BottleEnv.Bottle(name: "late", conf: conf)]
            XCTAssertThrowsError(try PatchJob(request: req, log: { _ in }, onStep: { step in
                if step == .finalizing {
                    try! CXConfig.set(D3DMetalOverrides.key, to: "/old/framework", in: conf)
                }
            }).run())
            XCTAssertEqual(app.installedD3DMetalVersion, "3.0")
            XCTAssertEqual(CXConfig.value(of: D3DMetalOverrides.key, in: conf), "/old/framework",
                           "Do not undo another app's unrelated change")
            XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Patched.app").path))
            try assertSigned(app.url)
        }
    }

    func testOverrideScanToleratesUnreadableBottlesAndOddPaths() throws {
        let (app, _) = try fixture()
        let bottles = root.appendingPathComponent("bottles")
        // Not valid UTF-8, but still readable.
        var bytes = Data("[EnvironmentVariables]\n\"D3DMETAL_FRAMEWORK_PATH\" = \"/old/D3DMetal\"\n; \u{FF}".utf8)
        bytes.append(0xFF)
        try fm.createDirectory(at: bottles.appendingPathComponent("Latin1"), withIntermediateDirectories: true)
        try bytes.write(to: bottles.appendingPathComponent("Latin1/cxbottle.conf"))
        try fm.createDirectory(at: bottles.appendingPathComponent("Dangling"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: bottles.appendingPathComponent("Dangling/cxbottle.conf").path, withDestinationPath: "/nonexistent/cxbottle.conf")
        let environment = ["CX_BOTTLE_PATH": "relative/place:$UNSET/x:" + bottles.path]
        let found = try D3DMetalOverrides.scan(app: app, environment: environment, home: root)
        XCTAssertEqual(found.map(\.label), ["Bottle: Latin1"])
    }

    func testNotProtonIgnoresThePatchersOwnLaunchEnvironment() throws {
        let (app, _) = try fixture()
        let found = try D3DMetalOverrides.scan(app: app, bottles: [], forNotProton: true,
                                               environment: [D3DMetalOverrides.key: "/old/D3DMetal"], home: root)
        XCTAssertTrue(found.isEmpty, found.map(\.label).joined(separator: ", "))
    }

    @MainActor
    func testFrameworkOverridesBlockFormAndJobAndResetKeepsCurrentBackup() throws {
        let (app, kit) = try fixture()
        let original = "[Other]\r\n\"D3DMETAL_FRAMEWORK_PATH\" = \"leave\"\r\n[EnvironmentVariables]\r\n\"D3DMETAL_FRAMEWORK_PATH\" = \"/old/beta2\"\r\n[environmentvariables] ; duplicate\r\n\"d3dmetal_framework_path\" = \"\"\r\n\"UNRELATED\" = \"keep\"\r\n"
        let conf = try write(original, "isolated-bottle/cxbottle.conf")
        let bottle = BottleEnv.Bottle(name: "isolated", conf: conf)
        try Data("an older backup".utf8).write(to: conf.appendingPathExtension("gptkpatcher.bak"))
        let engine = PatchEngine(bottles: [bottle])
        engine.mode = .copy
        engine.setCrossOver(app.url)
        engine.selectToolkit(kit)
        XCTAssertEqual(engine.frameworkOverrides.count, 1)
        XCTAssertEqual(engine.frameworkOverrides.first?.value, "")
        XCTAssertFalse(engine.isReady)
        // The patch reads the settings again, whatever the window found.
        for mode in PatchMode.allCases {
            var req = request(app, kit, mode: mode)
            req.bottlesToInspect = [bottle]
            XCTAssertThrowsError(try PatchJob(request: req, log: { _ in }).run())
            XCTAssertFalse(app.hasPatchBackup)
        }
        let entry = try XCTUnwrap(engine.frameworkOverrides.first)
        try CXConfig.set(D3DMetalOverrides.key, to: "/changed/elsewhere", in: conf)
        XCTAssertThrowsError(try D3DMetalOverrides.reset(entry, app: app))
        XCTAssertEqual(CXConfig.value(of: D3DMetalOverrides.key, in: conf), "/changed/elsewhere")
        try original.write(to: conf, atomically: true, encoding: .utf8)
        let snapshot = try XCTUnwrap(D3DMetalOverrides.reset(entry, app: app))
        XCTAssertEqual(try String(contentsOf: snapshot), original)
        XCTAssertNil(CXConfig.value(of: D3DMetalOverrides.key, in: conf))
        XCTAssertEqual(CXConfig.value(of: "UNRELATED", in: conf), "keep")
        XCTAssertTrue(try String(contentsOf: conf).contains("\"D3DMETAL_FRAMEWORK_PATH\" = \"leave\""))
        engine.windowBecameActive()
        XCTAssertTrue(engine.frameworkOverrides.isEmpty)
        XCTAssertTrue(engine.isReady)
        try assertSigned(app.url)
    }

    func testAppWideOverrideResetResignsAndPreservesUnrelatedSettings() throws {
        let (app, _) = try fixture()
        try AppSettings.apply([(D3DMetalOverrides.key, "/old/toolkit")], to: app)
        let before = try Data(contentsOf: app.globalConfig)
        let entries = try D3DMetalOverrides.scan(app: app, bottles: [], environment: [:])
        let snapshot = try XCTUnwrap(D3DMetalOverrides.reset(XCTUnwrap(entries.first), app: app))
        XCTAssertEqual(try Data(contentsOf: snapshot), before)
        XCTAssertNil(CXConfig.value(of: D3DMetalOverrides.key, in: app.globalConfig))
        XCTAssertEqual(CXConfig.value(of: "UNRELATED", in: app.globalConfig), "keep")
        try assertSigned(app.url)
    }

    func testUnquotedOverrideAndUndefMatchCrossOverConfig() throws {
        let (app, _) = try fixture()
        let text = "[EnvironmentVariables]\n;D3DMETAL_FRAMEWORK_PATH=/comment\nD3DMETAL_FRAMEWORK_PATH\t = /old/file\n"
        let conf = try write(text, "custom/cxbottle.conf")
        let bottle = BottleEnv.Bottle(name: "custom", conf: conf)
        let entries = try D3DMetalOverrides.scan(app: app, bottles: [bottle], environment: [:])
        XCTAssertEqual(entries.first?.value, "/old/file")
        try CXConfig.set(D3DMetalOverrides.key, to: nil, in: conf)
        XCTAssertEqual(try String(contentsOf: conf), "[EnvironmentVariables]\n;D3DMETAL_FRAMEWORK_PATH=/comment\n")
        XCTAssertNil(CXConfig.value(of: D3DMetalOverrides.key, inText: text + "D3DMETAL_FRAMEWORK_PATH=<undef>\n"))
    }

    func testOverrideDiscoveryIncludesUserConfigCustomBottlesAndEnvironment() throws {
        let (app, _) = try fixture()
        let home = root.appendingPathComponent("home")
        _ = try write("[CrossOver]\n\"BottlePath\" = \"${HOME}/custom\"\n[EnvironmentVariables]\n\"D3DMETAL_FRAMEWORK_PATH\" = \"/user/old\"\n", "home/Library/Application Support/CrossOver/CrossOver.conf")
        _ = try write("[EnvironmentVariables]\n\"D3DMETAL_FRAMEWORK_PATH\" = \"/bottle/old\"\n", "home/custom/example/cxbottle.conf")
        let entries = try D3DMetalOverrides.scan(app: app, environment: [D3DMetalOverrides.key: "/launch/old"], home: home)
        XCTAssertEqual(Set(entries.map(\.value)), ["/user/old", "/bottle/old", "/launch/old"])
        let missing = BottleEnv.Bottle(name: "missing", conf: root.appendingPathComponent("missing.conf"))
        XCTAssertEqual(try D3DMetalOverrides.scan(app: app, bottles: [missing], environment: [:]).filter { $0.bottle != nil }, [],
                       "a bottle that can't be read is skipped")
    }

    func testNotProtonChecksSteamOverridesAndIgnoresCrossOverBottleConfig() throws {
        let (app, _) = try fixture()
        try AppSettings.apply([(D3DMetalOverrides.key, "/ignored/by/notproton")], to: app)
        let home = root.appendingPathComponent("home")
        let options = "NOTPROTON_ENV_D3DMETAL_FRAMEWORK_PATH='/old/beta3' %command%"
        let vdf = "\"UserLocalConfigStore\" { \"Software\" { \"Valve\" { \"Steam\" { \"apps\" { \"123\" { \"LaunchOptions\" \"\(options)\" } } } } } }"
        _ = try write(vdf, "home/Library/Application Support/Steam/userdata/1/config/localconfig.vdf")
        let entries = try D3DMetalOverrides.scan(app: app, forNotProton: true, environment: [:], home: home)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.steamAppID, "123")
        XCTAssertEqual(entries.first?.value, "/old/beta3")
    }
}
