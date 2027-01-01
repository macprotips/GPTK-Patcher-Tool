import XCTest
@testable import GPTKPatcher

/// Graphics settings, app-wide and for one bottle.
extension StabilityTests {
    @MainActor
    func testSettingsPermissionMessageKeepsRecoveryDetailsAvailable() {
        let app = root.appendingPathComponent("CrossOver Preview.app")
        let denied = CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: app.path])
        let issue = SettingsIssue(saving: denied, app: app, bottle: false)
        XCTAssertTrue(issue.needsPermission)
        XCTAssertTrue(issue.message.contains("App Management"))
        XCTAssertFalse(issue.message.contains(app.path))
        XCTAssertNil(issue.recovery)

        let failure = AppSettings.RecoveryError(cause: POSIXError(.EPERM), failures: ["Recovery files are at \(root.path)."], directory: root)
        let recovery = SettingsIssue(saving: failure, app: app, bottle: false)
        XCTAssertTrue(recovery.needsPermission)
        XCTAssertTrue(recovery.message.contains("restored"))
        XCTAssertFalse(recovery.message.contains(root.path))
        XCTAssertTrue(recovery.details.contains(root.path))
        XCTAssertEqual(recovery.recovery, root)

        let bottle = SettingsIssue(saving: denied, app: app, bottle: true)
        XCTAssertFalse(bottle.needsPermission)
        XCTAssertTrue(bottle.message.contains("bottle"))
        XCTAssertFalse(SettingsIssue(saving: CocoaError(.fileWriteOutOfSpace), app: app, bottle: false).needsPermission)
    }

    func testFailedSettingsWriteLeavesExistingConfigAndBackupAlone() throws {
        let (app, _) = try fixture()
        let conf = app.globalConfig
        let backup = conf.appendingPathExtension("gptkpatcher.bak")
        try fm.copyItem(at: conf, to: backup)
        let originals = try [conf, backup].map { try FileHandle(forReadingFrom: $0) }
        defer { originals.forEach { try? $0.close() } }
        XCTAssertThrowsError(try AppSettings.apply([("invalid key", "bad")], to: app))
        for (url, handle) in zip([conf, backup], originals) {
            var info = stat()
            XCTAssertEqual(fstat(handle.fileDescriptor, &info), 0)
            XCTAssertGreaterThan(info.st_nlink, 0, "The original file must stay in place")
            XCTAssertEqual(try handle.readToEnd(), try Data(contentsOf: url))
        }
    }

    @MainActor
    func testFinishScreenSettingsFollowThePatchedCopy() throws {
        let (source, kit) = try fixture()
        let before = try Data(contentsOf: source.globalConfig)
        let result = try PatchJob(request: request(source, kit, graphics: GraphicsSettings()), log: { _ in }).run()
        let engine = PatchEngine(bottles: [])
        engine.destination = .crossOver
        engine.crossOver = source
        engine.patchedApps = [try XCTUnwrap(PatchedAppRegistry.read(result))]
        engine.phase = .done(result)
        let app = try XCTUnwrap(engine.finishedCrossOver)
        let saved = GraphicsOptions.load(from: app.globalConfig)
        var options = saved
        options.fpsEnabled = true
        options.fpsValue = 30
        options.hud = true
        options.metal4 = .on
        try AppSettings.apply(options.changes(from: saved), to: CrossOverBundle(url: app.url))
        XCTAssertEqual(GraphicsOptions.load(from: app.globalConfig), options)
        XCTAssertEqual(try Data(contentsOf: source.globalConfig), before)
        try assertSigned(result)

        engine.destination = .notProton
        XCTAssertNil(engine.finishedCrossOver)
    }

    func testBottleConversionLockProtectsSettingsResetAndRollback() throws {
        let (app, kit) = try fixture()
        let conf = try write("[Bottle]\nWineArch=win64\n[EnvironmentVariables]\nD3DMETAL_FRAMEWORK_PATH=/stale\n",
                             "Switch/cxbottle.conf")
        let b = BottleEnv.Bottle(name: "Switch", conf: conf)
        let entry = try XCTUnwrap(D3DMetalOverrides.scan(app: app, bottles: [b], environment: [:]).first)
        let before = try Data(contentsOf: conf)
        try withExtendedLifetime(BottleConfigLock(config: conf)) {
            XCTAssertThrowsError(try AppSettings.apply([("MTL_HUD_ENABLED", "1")], to: app, bottleConfig: conf))
            XCTAssertThrowsError(try D3DMetalOverrides.reset(entry, app: app))
            XCTAssertThrowsError(try PatchJob(request: request(app, kit, bottles: [b]), log: { _ in }).run()) {
                XCTAssertTrue($0.localizedDescription.contains("busy"))
            }
            XCTAssertEqual(try Data(contentsOf: conf), before)
            XCTAssertFalse(FileSafety.exists(conf.appendingPathExtension("gptkpatcher.bak")))
        }
        try AppSettings.apply([("MTL_HUD_ENABLED", "1")], to: app, bottleConfig: conf)
        XCTAssertEqual(CXConfig.value(of: "MTL_HUD_ENABLED", in: conf), "1")
    }

    func testDefaultPatchPreservesDLSSPreferencesAndNativeAlias() throws {
        let (app, kit) = try fixture()
        try AppSettings.apply([("D3DM_ENABLE_METALFX", "0"), ("DXMT_ENABLE_NVEXT", "0")], to: app)
        let before = try Data(contentsOf: app.globalConfig)
        let oldBackup = try Data(contentsOf: app.globalConfig.appendingPathExtension("gptkpatcher.bak"))
        let alias = "wine/x86_64-windows/nvngx.dll"
        try shim("native").write(to: kit.lib.appendingPathComponent(alias))
        let url = try PatchJob(request: request(app, kit, graphics: GraphicsSettings()), log: { _ in }).run()
        let copy = try CrossOverBundle(url: url)
        XCTAssertEqual(try Data(contentsOf: copy.globalConfig), before)
        XCTAssertEqual(try Data(contentsOf: copy.gptkDirectory().appendingPathComponent(alias)), shim("native"))
        XCTAssertEqual(try Data(contentsOf: copy.globalConfig.appendingPathExtension("gptkpatcher.bak")), oldBackup)
        XCTAssertTrue(GraphicsSettings().assignments.compactMap(\.value).isEmpty)
    }

    /// 1.4.1 and earlier forced DLSS on.
    func testDLSSLinesForcedByEarlierVersionsAreRemoved() throws {
        let (app, kit) = try fixture()
        let conf = app.globalConfig
        try fm.copyItem(at: conf, to: conf.appendingPathExtension("gptkpatcher.bak"))
        try (try String(contentsOf: conf, encoding: .utf8) + "\"D3DM_ENABLE_METALFX\" = \"1\"\n\"DXMT_ENABLE_NVEXT\" = \"1\"\n")
            .write(to: conf, atomically: true, encoding: .utf8)
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", app.url.path])
        let patched = try PatchJob(request: request(app, kit, graphics: GraphicsSettings(fpsCap: nil, metalHUD: false)), log: { _ in }).run()
        let result = patched.appendingPathComponent("Contents/SharedSupport/CrossOver/etc/CrossOver.conf")
        XCTAssertNil(CXConfig.value(of: "D3DM_ENABLE_METALFX", in: result))
        XCTAssertNil(CXConfig.value(of: "DXMT_ENABLE_NVEXT", in: result))
        XCTAssertEqual(CXConfig.value(of: "UNRELATED", in: result), "keep")
        try assertSigned(patched)
    }

    func testDLSSLinesTheOriginalHadAreKept() throws {
        let (app, kit) = try fixture()
        let conf = app.globalConfig
        try (try String(contentsOf: conf, encoding: .utf8) + "\"D3DM_ENABLE_METALFX\" = \"1\"\n").write(to: conf, atomically: true, encoding: .utf8)
        try fm.copyItem(at: conf, to: conf.appendingPathExtension("gptkpatcher.bak"))
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", app.url.path])
        let patched = try PatchJob(request: request(app, kit, graphics: GraphicsSettings(fpsCap: nil, metalHUD: false)), log: { _ in }).run()
        XCTAssertEqual(CXConfig.value(of: "D3DM_ENABLE_METALFX", in: patched.appendingPathComponent("Contents/SharedSupport/CrossOver/etc/CrossOver.conf")), "1")
    }

    func testUndefInABottleIsNotFilledFromAppDefaults() throws {
        let defaults = try write("[EnvironmentVariables]\n\"MTL_HUD_ENABLED\" = \"1\"\n", "undef/CrossOver.conf")
        let cleared = try write("[EnvironmentVariables]\n\"MTL_HUD_ENABLED\" = \"<undef>\"\n", "undef/a/cxbottle.conf")
        let silent = try write("[EnvironmentVariables]\n", "undef/b/cxbottle.conf")
        XCTAssertFalse(GraphicsOptions.load(from: cleared, inheriting: defaults).hud)
        XCTAssertTrue(GraphicsOptions.load(from: silent, inheriting: defaults).hud)
    }

    func testFrameRateCapCoversDXMTAndKeepsItsOtherOptions() throws {
        let (app, kit) = try fixture()
        // An option set by hand, which has to survive.
        let conf = try write("[EnvironmentVariables]\n\"DXMT_CONFIG\" = \"dxgi.forceSDR=True\"\n", "bottle/cxbottle.conf")
        let bottle = BottleEnv.Bottle(name: "Fixture", conf: conf)
        _ = try PatchJob(request: request(app, kit, bottles: [bottle]), log: { _ in }).run()
        XCTAssertEqual(CXConfig.value(of: "D3DM_MAX_FPS", in: conf), "120")
        XCTAssertEqual(CXConfig.value(of: "DXMT_CONFIG", in: conf), "dxgi.forceSDR=True;d3d11.preferredMaxFrameRate=120")

        // Turning it off clears both limiters.
        var options = GraphicsOptions.load(from: conf)
        XCTAssertTrue(options.fpsEnabled)
        XCTAssertEqual(options.fpsValue, 120)
        let saved = options
        options.fpsEnabled = false
        try CXConfig.apply(options.changes(from: saved), to: conf)
        XCTAssertEqual(CXConfig.value(of: "D3DM_MAX_FPS", in: conf), "0")
        XCTAssertEqual(CXConfig.value(of: "DXMT_CONFIG", in: conf), "dxgi.forceSDR=True;d3d11.preferredMaxFrameRate=0")
        XCTAssertFalse(GraphicsOptions.load(from: conf).fpsEnabled)
    }

    func testResetKeepsDXMTOptionsThisAppDidNotSet() throws {
        let app = try write("[EnvironmentVariables]\n\"DXMT_CONFIG\" = \"d3d11.metalSpatialUpscaleFactor=1.5\"\n", "defaults/CrossOver.conf")
        let bottle = try write("[EnvironmentVariables]\n\"DXMT_CONFIG\" = \"dxgi.forceSDR=True;d3d11.preferredMaxFrameRate=60\"\n\"D3DM_MAX_FPS\" = \"60\"\n", "reset/cxbottle.conf")
        let options = GraphicsOptions.load(from: bottle, inheriting: app)
        XCTAssertEqual(options.dxmtOptions, ["dxgi.forceSDR=True"])
        XCTAssertEqual(options.inheritedDXMTOptions, ["d3d11.metalSpatialUpscaleFactor=1.5"])

        try CXConfig.apply(options.reset(), to: bottle)
        XCTAssertNil(CXConfig.value(of: "D3DM_MAX_FPS", in: bottle))
        XCTAssertEqual(CXConfig.value(of: "DXMT_CONFIG", in: bottle), "dxgi.forceSDR=True")
    }

    func testABottleCapCarriesTheAppWideDXMTOptionsAlong() throws {
        let app = try write("[EnvironmentVariables]\n\"DXMT_CONFIG\" = \"d3d11.metalSpatialUpscaleFactor=1.5\"\n", "carry-defaults/CrossOver.conf")
        let bottle = try write("[EnvironmentVariables]\n", "carry/cxbottle.conf")
        var options = GraphicsOptions.load(from: bottle, inheriting: app)
        let saved = options
        options.fpsEnabled = true
        options.fpsValue = 30
        try CXConfig.apply(options.changes(from: saved), to: bottle)
        // The bottle's value replaces the app-wide one, so it has to repeat its options.
        XCTAssertEqual(CXConfig.value(of: "DXMT_CONFIG", in: bottle),
                       "d3d11.metalSpatialUpscaleFactor=1.5;d3d11.preferredMaxFrameRate=30")
    }

    func testDXMTOnlyCapIsReadBackAsTheCap() throws {
        let conf = try write("[EnvironmentVariables]\n\"DXMT_CONFIG\" = \"d3d11.preferredMaxFrameRate = 45\"\n", "dxmt-only/cxbottle.conf")
        let options = GraphicsOptions.load(from: conf)
        XCTAssertTrue(options.fpsEnabled)
        XCTAssertEqual(options.fpsValue, 45)
        XCTAssertEqual(options.dxmtOptions, [])
    }

    func testMissingConfigRollsBackAnInPlacePatch() throws {
        let (app, kit) = try fixture()
        try fm.removeItem(at: app.globalConfig)
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", app.url.path])
        XCTAssertThrowsError(try PatchJob(request: request(app, kit, mode: .inPlace), log: { _ in }).run())
        XCTAssertEqual(app.installedD3DMetalVersion, "3.0")
        try assertSigned(app.url)
    }

    func testRepeatedConfigSectionsCannotShadowAnEditOrRemoval() throws {
        let conf = try write("[EnvironmentVariables]\n\"MTL_HUD_ENABLED\" = \"0\"\n[Other]\n\"Keep\" = \"yes\"\n[environmentvariables] ; comment\n\"mtl_hud_enabled\" = \"0\"\n", "repeat.conf")
        try CXConfig.set("MTL_HUD_ENABLED", to: "1", in: conf)
        XCTAssertEqual(CXConfig.value(of: "MTL_HUD_ENABLED", in: conf), "1")
        try CXConfig.set("MTL_HUD_ENABLED", to: nil, in: conf)
        XCTAssertNil(CXConfig.value(of: "MTL_HUD_ENABLED", in: conf))
        XCTAssertTrue(try String(contentsOf: conf).contains("\"Keep\" = \"yes\""))
    }

    func testConfigPreservesCRLFAndTheFirstBackup() throws {
        let text = "[EnvironmentVariables]\r\n\"MTL_HUD_ENABLED\" = \"0\"\r\n"
        let conf = try write(text, "line-endings.conf")
        try CXConfig.set("MTL_HUD_ENABLED", to: "1", in: conf)
        XCTAssertEqual(try String(contentsOf: conf.appendingPathExtension("gptkpatcher.bak")), text)
        XCTAssertTrue(try String(contentsOf: conf).contains("\r\n"))
        XCTAssertFalse(try CXConfig.set("MTL_HUD_ENABLED", to: "1", in: conf))
    }

    func testInvalidAssignmentDoesNotPartiallyWriteEarlierKeys() throws {
        let conf = try write("[EnvironmentVariables]\n", "invalid.conf")
        let before = try Data(contentsOf: conf)
        XCTAssertThrowsError(try CXConfig.apply([("MTL_HUD_ENABLED", "1"), ("D3DM_MAX_FPS", "60\nBAD")], to: conf))
        XCTAssertEqual(try Data(contentsOf: conf), before)
    }

    func testOffOverridesInheritedOnAndOnlyChangesSelectedSettings() throws {
        let (app, _) = try fixture()
        try CXConfig.apply([("MTL_HUD_ENABLED", "1"), ("D3DM_MAX_FPS", "120")], to: app.globalConfig)
        let bottle = try write("[EnvironmentVariables]\n\"D3DM_MTL4\" = \"1\"\n", "bottle.conf")
        let saved = GraphicsOptions.load(from: bottle, inheriting: app.globalConfig)
        XCTAssertTrue(saved.hud)
        XCTAssertTrue(saved.fpsEnabled)
        var off = saved
        off.hud = false
        off.fpsEnabled = false
        try AppSettings.apply(off.changes(from: saved), to: app, bottleConfig: bottle)
        let actual = GraphicsOptions.load(from: bottle, inheriting: app.globalConfig)
        XCTAssertFalse(actual.hud)
        XCTAssertFalse(actual.fpsEnabled)
        XCTAssertEqual(CXConfig.value(of: "D3DM_MTL4", in: bottle), "1")
    }

    func testAppSettingsResealTheBundleWithoutErasingBottleOverrides() throws {
        let (app, _) = try fixture()
        let bottle = try write("[EnvironmentVariables]\n\"MTL_HUD_ENABLED\" = \"0\"\n", "bottle.conf")
        try AppSettings.apply([("MTL_HUD_ENABLED", "1")], to: app)
        try assertSigned(app.url)
        XCTAssertEqual(CXConfig.value(of: "MTL_HUD_ENABLED", in: bottle), "0")
        XCTAssertEqual(CXConfig.value(of: "UNRELATED", in: app.globalConfig), "keep")
    }

    /// DXMT reads one string, so a bottle with its own cap has to repeat the app-wide options.
    func testABottlesCapKeepsTheAppWideDXMTOptions() throws {
        let app = try write("[EnvironmentVariables]\n\"DXMT_CONFIG\" = \"d3d11.metalSpatialUpscaleFactor=1.5;dxgi.forceSDR=False\"\n", "inherit/CrossOver.conf")
        let bottle = try write("[EnvironmentVariables]\n\"DXMT_CONFIG\" = \"dxgi.forceSDR=True\"\n", "inherit/cxbottle.conf")
        _ = try GraphicsSettings(fpsCap: 60, metalHUD: false).apply(to: bottle, inheriting: app)
        XCTAssertEqual(CXConfig.value(of: "DXMT_CONFIG", in: bottle),
                       "d3d11.metalSpatialUpscaleFactor=1.5;dxgi.forceSDR=True;d3d11.preferredMaxFrameRate=60")
    }

    /// Turning a build on for every game changes them all in one pass over Steam's settings.
    func testManyGamesAreEditedAtOnce() throws {
        var file = "\"UserLocalConfigStore\"\n{\n\t\"Software\"\n\t{\n\t\t\"Valve\"\n\t\t{\n\t\t\t\"Steam\"\n\t\t\t{\n\t\t\t\t\"apps\"\n\t\t\t\t{\n"
        for app in 1...30 {
            file += "\t\t\t\t\t\"\(app)\"\n\t\t\t\t\t{\n\t\t\t\t\t\t\"Playtime\"\t\t\"7\"\n"
                + (app % 2 == 0 ? "\t\t\t\t\t\t\"LaunchOptions\"\t\t\"-old\"\n" : "") + "\t\t\t\t\t}\n"
        }
        file += "\t\t\t\t}\n\t\t\t}\n\t\t}\n\t}\n}\n"
        let config = try write(file, "steam/localconfig.vdf")
        // Games with options, without them, and not in the file yet. One is changed twice.
        var edits: [Steam.Edit] = (11...50).map { app in (String(app), { "FPS=\(app) " + ($0.isEmpty ? "%command%" : $0) }) }
        edits.append(("12", { $0 + " -x" }))
        try Steam.validate(edits, config: config)
        try Steam.editLaunchOptions(edits, config: config, steamIsRunning: false)
        let edited = try String(contentsOf: config, encoding: .utf8)
        var expected = Dictionary(uniqueKeysWithValues: (11...50).map { (String($0), "FPS=\($0) " + ($0 <= 30 && $0 % 2 == 0 ? "-old" : "%command%")) })
        expected["12"] = "FPS=12 -old -x"
        for app in 2...10 where app % 2 == 0 { expected[String(app)] = "-old" }
        XCTAssertEqual(VDF.launchOptions(in: edited), expected)
        XCTAssertEqual(VDF.values(of: "Playtime", in: edited).count, 30, "the rest of the file is kept")
        XCTAssertEqual(try String(contentsOf: config.appendingPathExtension("gptkpatcher.bak"), encoding: .utf8), file)
    }
}
