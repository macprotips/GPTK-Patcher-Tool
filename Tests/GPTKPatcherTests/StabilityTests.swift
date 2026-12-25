import XCTest
import SwiftUI
@testable import GPTKPatcher

extension StabilityTests {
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

    func testWrongArchitectureAndTruncatedGraphicsShimsAreRejected() throws {
        let (app, kit) = try fixture()
        let stock = try app.gptkDirectory()
        let dll = kit.lib.appendingPathComponent("wine/aarch64-windows/d3d11.dll")
        try fm.createDirectory(at: dll.deletingLastPathComponent(), withIntermediateDirectories: true)
        try shim("intel").write(to: dll)
        XCTAssertTrue(try XCTUnwrap(D3DMetalSafety.replacementIssue(kit.lib, replacing: stock)).contains("aarch64-windows/d3d11.dll"))
        try shim("ARM", arm: true).write(to: dll)
        try shim("helper").write(to: dll.deletingLastPathComponent().appendingPathComponent("libcrossarchitecture.dll"))
        XCTAssertNil(D3DMetalSafety.replacementIssue(kit.lib, replacing: stock))
        let intel = kit.lib.appendingPathComponent("wine/x86_64-windows/dxgi.dll")
        for data in [shim("ARM", arm: true), Data([0x4d, 0x5a]), Data(repeating: 0xff, count: 128)] {
            try data.write(to: intel)
            XCTAssertTrue(try XCTUnwrap(D3DMetalSafety.replacementIssue(kit.lib, replacing: stock)).contains("dxgi.dll"))
        }
    }

    func testOriginalBackupStillRequiresARMShimsAfterBadPreviousPatch() throws {
        let (app, kit) = try fixture()
        let current = try app.gptkDirectory()
        let saved = current.deletingLastPathComponent().appendingPathComponent("apple_gptk.stock")
        try fm.copyItem(at: current, to: saved)
        let file = saved.appendingPathComponent("wine/aarch64-windows/d3d11.dll")
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try shim("stock", arm: true).write(to: file)
        XCTAssertTrue(try XCTUnwrap(D3DMetalSafety.replacementIssue(kit.lib, replacing: current)).contains("aarch64-windows/d3d11.dll"))
    }


    func testDocumentedHostRequirementsOverrideLowerFrameworkMinimum() {
        let sonoma = OperatingSystemVersion(majorVersion: 14, minorVersion: 7, patchVersion: 0)
        let sequoia = OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0)
        for version in ["4.0b3", "4.0b4"] {
            XCTAssertNotNil(Toolkit.compatibilityIssue(version: version, minimumOS: "14.0", running: sonoma, appleSilicon: true))
            XCTAssertNil(Toolkit.compatibilityIssue(version: version, minimumOS: "14.0", running: sequoia, appleSilicon: true))
            XCTAssertNotNil(Toolkit.compatibilityIssue(version: version, minimumOS: "15.1", running: sequoia, appleSilicon: true))
            XCTAssertNotNil(Toolkit.compatibilityIssue(version: version, minimumOS: nil, running: sequoia, appleSilicon: false))
        }
    }

    func testMissingSharedLoaderAndIntelD3D11AreRejected() throws {
        let (app, kit) = try fixture()
        let stock = try app.gptkDirectory()
        let loader = stock.appendingPathComponent("external/libd3dshared.dylib")
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: loader)
        XCTAssertTrue(try XCTUnwrap(D3DMetalSafety.replacementIssue(kit.lib, replacing: stock)).contains("loader"))
        try fm.copyItem(at: loader, to: kit.lib.appendingPathComponent("external/libd3dshared.dylib"))
        XCTAssertNil(D3DMetalSafety.replacementIssue(kit.lib, replacing: stock))
        try Data("shim".utf8).write(to: stock.appendingPathComponent("wine/x86_64-windows/d3d11.dll"))
        XCTAssertTrue(try XCTUnwrap(D3DMetalSafety.replacementIssue(kit.lib, replacing: stock)).contains("d3d11.dll"))
    }

    func testDefaultPatchPreservesDLSSPreferencesAndNativeAlias() throws {
        let (app, kit) = try fixture()
        try AppSettings.apply([("D3DM_ENABLE_METALFX","0"), ("DXMT_ENABLE_NVEXT","0")], to: app)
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

    func testOfficialPreviewRejectsAnOlderToolkitWithoutModifyingTheApp() throws {
        let env = ProcessInfo.processInfo.environment
        guard let source = env["GPTKPATCHER_TEST_CROSSOVER"], let old = env["GPTKPATCHER_TEST_OLD_TOOLKIT"] else {
            throw XCTSkip("Set the official CrossOver and an older toolkit for the real downgrade check.")
        }
        // Never target a live installation, even when testing an expected rejection.
        let disposable = root.appendingPathComponent("Preview under test.app")
        try fm.copyItem(at: URL(fileURLWithPath: source), to: disposable)
        let app = try CrossOverBundle(url: disposable)
        let lib = URL(fileURLWithPath: old)
        let version = try XCTUnwrap(D3DMetalInfo.read(inLib: lib).version)
        let beforeVersion = try XCTUnwrap(app.installedD3DMetalVersion)
        XCTAssertTrue(D3DMetalVersion.isOlder(version, than: beforeVersion))
        let kit = Toolkit(version: version, lib: lib, importedAt: Date(), minimumOS: nil, sourceName: nil)
        let before = try Data(contentsOf: app.globalConfig)
        let approval = try XCTUnwrap(D3DMetalSafety.Downgrade(lib, replacing: app.gptkDirectory()))
        for mode in PatchMode.allCases {
            var job = request(app, kit, mode: mode)
            for allow in [false, true] {
                job.approvedDowngrade = allow ? approval : nil
                XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }).run()) { error in
                    XCTAssertTrue(error.localizedDescription.contains("arm64"), error.localizedDescription)
                }
            }
            XCTAssertEqual(try CrossOverBundle(url: app.url).installedD3DMetalVersion, beforeVersion)
            XCTAssertEqual(try Data(contentsOf: app.globalConfig), before)
            XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Patched.app").path))
            try assertSigned(app.url)
        }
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
        XCTAssertTrue(engine.downgradeNotice?.contains("4.0b4") == true)
        engine.clearCrossOver()
        XCTAssertNil(engine.installedD3DMetal)
    }

    @MainActor
    func testStoredToolkitsAreNeverSelectedImplicitly() throws {
        let library = root.appendingPathComponent("library")
        try payload(at: library.appendingPathComponent("4.0b2"), version: "4.0b2")
        let engine = PatchEngine(bottles: [])
        engine.toolkitDirectory = library
        engine.refreshToolkits()
        XCTAssertEqual(engine.toolkits.count, 1, "the stored toolkit is listed")
        XCTAssertNil(engine.selectedToolkit, "but not chosen")
    }

    /// 1.4.1 forced DLSS on in CrossOver.conf. A later patch takes out only lines the original lacked.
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

    /// CrossOver's <undef> deletes a value; the bottle does not fall back to the app's default.
    func testUndefInABottleIsNotFilledFromAppDefaults() throws {
        let defaults = try write("[EnvironmentVariables]\n\"MTL_HUD_ENABLED\" = \"1\"\n", "undef/CrossOver.conf")
        let cleared = try write("[EnvironmentVariables]\n\"MTL_HUD_ENABLED\" = \"<undef>\"\n", "undef/a/cxbottle.conf")
        let silent = try write("[EnvironmentVariables]\n", "undef/b/cxbottle.conf")
        XCTAssertFalse(GraphicsOptions.load(from: cleared, inheriting: defaults).hud)
        XCTAssertTrue(GraphicsOptions.load(from: silent, inheriting: defaults).hud)
    }

    /// One odd file or path must not block every toolkit patch.
    func testOverrideScanToleratesUnreadableBottlesAndOddPaths() throws {
        let (app, _) = try fixture()
        let bottles = root.appendingPathComponent("bottles")
        // Not valid UTF-8, but the setting is still there to find.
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

    /// The patcher's bottle lock and CrossOver's own exclude each other. Needs a real CrossOver:
    /// GPTKPATCHER_TEST_CROSSOVER=/Applications/CrossOver.app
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

    func testDowngradeIsRejectedBeforeCopyOrInPlaceMutationUsingActualVersion() throws {
        let (app, _) = try fixture()
        let lib = try payloadLib("2.0")
        // A stale manifest must not hide the version in the actual payload.
        let kit = Toolkit(version: "9.0", lib: lib, importedAt: Date(), minimumOS: "14.0", sourceName: nil)
        let before = try Data(contentsOf: app.globalConfig)
        for mode in PatchMode.allCases {
            let req = request(app, kit, mode: mode)
            XCTAssertThrowsError(try PatchJob(request: req, log: { _ in }).run()) { error in
                XCTAssertTrue(error.localizedDescription.contains("downgrade"), error.localizedDescription)
            }
            XCTAssertEqual(app.installedD3DMetalVersion, "3.0")
            XCTAssertEqual(try Data(contentsOf: app.globalConfig), before)
            XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Patched.app").path))
            XCTAssertFalse(app.hasPatchBackup)
            try assertSigned(app.url)
        }
    }

    func testApprovalIsLimitedToOneVersionPairInBothModes() throws {
        let (app, _) = try fixture()
        let older = try payloadLib("2.0")
        let different = try payloadLib("1.0")
        let kit = Toolkit(version: "2.0", lib: older, importedAt: Date(), minimumOS: nil, sourceName: nil)
        let approval = try XCTUnwrap(D3DMetalSafety.Downgrade(older, replacing: app.gptkDirectory()))
        for mode in [PatchMode.copy, .inPlace] {
            var job = request(app, kit, mode: mode)
            job.moveToApplications = false
            job.approvedDowngrade = try XCTUnwrap(D3DMetalSafety.Downgrade(different, replacing: app.gptkDirectory()))
            XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }).run()) { error in
                XCTAssertTrue(error.localizedDescription.contains("changed"), error.localizedDescription)
            }
            XCTAssertEqual(app.installedD3DMetalVersion, "3.0")
            job.approvedDowngrade = approval
            let result = try PatchJob(request: job, log: { _ in }).run()
            XCTAssertEqual(try CrossOverBundle(url: result).installedD3DMetalVersion, "2.0")
            XCTAssertEqual(try CrossOverBundle(url: app.url).installedD3DMetalVersion, mode == .copy ? "3.0" : "2.0")
            try assertSigned(result)
        }
    }

    func testIntelOnlyCrossOverCanReturnToAnOlderIntelToolkit() throws {
        let env = ProcessInfo.processInfo.environment
        guard let source = env["GPTKPATCHER_TEST_INTEL"], let old = env["GPTKPATCHER_TEST_OLD_TOOLKIT"] else {
            throw XCTSkip("Set an Intel-only CrossOver patched with a universal toolkit and an older Intel toolkit.")
        }
        let app = try CrossOverBundle(url: URL(fileURLWithPath: source))
        let lib = URL(fileURLWithPath: old)
        let approval = try XCTUnwrap(D3DMetalSafety.Downgrade(lib, replacing: app.gptkDirectory()))
        let kit = Toolkit(version: approval.candidate, lib: lib, importedAt: Date(), minimumOS: nil, sourceName: nil)
        var job = request(app, kit, mode: .copy, graphics: GraphicsSettings())
        XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }).run()) { error in
            XCTAssertTrue(error.localizedDescription.contains("downgrade"), error.localizedDescription)
        }
        job.approvedDowngrade = approval
        let result = try PatchJob(request: job, log: { _ in }).run()
        XCTAssertEqual(try CrossOverBundle(url: result).installedD3DMetalVersion, approval.candidate)
        XCTAssertEqual(try CrossOverBundle(url: app.url).installedD3DMetalVersion, approval.installed)
        try assertSigned(result)
        if let output = env["GPTKPATCHER_TEST_DOWNGRADE_OUTPUT"] {
            try fm.copyItem(at: result, to: URL(fileURLWithPath: output))
        }
    }

    @MainActor
    func testTwoToolkitRootsRequireReviewBeforePatching() throws {
        let (app, kit) = try fixture()
        try fm.createDirectory(at: app.sharedSupport.appendingPathComponent("lib/apple_gptk"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try app.gptkDirectory())
        let engine = PatchEngine(bottles: [])
        engine.setCrossOver(app.url)
        engine.selectToolkit(kit)
        XCTAssertFalse(engine.isReady)
        guard case .failed(let reason) = engine.crossOverStatus else { return XCTFail("the app is not accepted") }
        XCTAssertTrue(reason.contains("two GPTK folders"), reason)
        XCTAssertThrowsError(try PatchJob(request: request(app, kit), log: { _ in }).run())
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Patched.app").path))
    }

    func testIdenticallyNumberedPreviewsUseWineAndDriverLayoutToDecideDowngrades() throws {
        let (app, _) = try fixture()
        let parent = app.sharedSupport.appendingPathComponent("lib")
        let current = parent.appendingPathComponent("apple_gptk")
        try fm.moveItem(at: app.gptkDirectory(), to: current)
        try fm.removeItem(at: parent.appendingPathComponent("dxmt/aarch64-windows"))
        for folder in ["apple_gptk3", "apple_crossarchitecture"] {
            try fm.createDirectory(at: parent.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let lib = try payloadLib("2.0")
        let file = lib.appendingPathComponent(D3DMetalSafety.framework)
        try fm.removeItem(at: file)
        try Shell.check("/usr/bin/lipo", ["/usr/bin/true", "-thin", "x86_64", "-output", file.path])
        let approval = try XCTUnwrap(D3DMetalSafety.Downgrade(lib, replacing: current))
        XCTAssertNil(D3DMetalSafety.replacementIssue(lib, replacing: current, approved: approval))
        // DXMT 0.81 brings ARM files to an Intel CrossOver, which is still an Intel one.
        try fm.copyItem(at: parent.appendingPathComponent("dxmt"), to: parent.appendingPathComponent("dxmt.stock"))
        try fm.createDirectory(at: parent.appendingPathComponent("dxmt/aarch64-windows"), withIntermediateDirectories: true)
        XCTAssertNil(D3DMetalSafety.replacementIssue(lib, replacing: current, approved: approval))
        try fm.removeItem(at: parent.appendingPathComponent("dxmt.stock"))
        try fm.removeItem(at: parent.appendingPathComponent("dxmt/aarch64-windows"))
        for folder in ["aarch64", "dxmt/aarch64-windows", "wine/aarch64-windows", "wine/aarch64-unix"] {
            let location = parent.appendingPathComponent(folder)
            try fm.createDirectory(at: location, withIntermediateDirectories: true)
            XCTAssertNotNil(D3DMetalSafety.replacementIssue(lib, replacing: current, approved: approval), folder)
            try fm.removeItem(at: location)
        }
        try fm.createDirectory(at: parent.appendingPathComponent("wine/aarch64-unix"), withIntermediateDirectories: true)
        // Both the backup and current toolkit may be missing ARM files after a previous bad patch.
        try fm.removeItem(at: current.appendingPathComponent(D3DMetalSafety.framework))
        try fm.copyItem(at: file, to: current.appendingPathComponent(D3DMetalSafety.framework))
        XCTAssertTrue(try XCTUnwrap(D3DMetalSafety.replacementIssue(lib, replacing: current, approved: approval)).contains("arm64"))
    }

    /// An Intel-only Preview may drop d3d12core only when its original toolkit shows it never had one.
    func testIntelOnlyPreviewKeepsD3D12CoreWithoutEvidence() throws {
        let (app, _) = try fixture()
        let parent = app.sharedSupport.appendingPathComponent("lib")
        let current = parent.appendingPathComponent("apple_gptk")
        try fm.moveItem(at: app.gptkDirectory(), to: current)
        try fm.removeItem(at: parent.appendingPathComponent("dxmt/aarch64-windows"))
        try fm.createDirectory(at: parent.appendingPathComponent("apple_gptk3"), withIntermediateDirectories: true)
        let core = "wine/x86_64-windows/d3d12core.dll"
        try shim("core").write(to: current.appendingPathComponent(core))
        let lib = try payloadLib("4.0b9")
        try? fm.removeItem(at: lib.appendingPathComponent(core))
        let issue = try XCTUnwrap(D3DMetalSafety.compatibilityIssue(lib, replacing: current), "no original toolkit says it is unused")
        XCTAssertTrue(issue.contains("d3d12core"), issue)
        let stock = parent.appendingPathComponent("apple_gptk.stock")
        try fm.copyItem(at: current, to: stock)
        try fm.removeItem(at: stock.appendingPathComponent(core))
        XCTAssertFalse(D3DMetalSafety.compatibilityIssue(lib, replacing: current)?.contains("d3d12core") ?? false,
                       "the original never had it, so this CrossOver does not need it")
    }

    func testWrongUnixShimAnd32BitMachOAreNotAcceptedAs64Bit() throws {
        let (app, kit) = try fixture()
        let library = kit.lib.appendingPathComponent("wine/aarch64-unix/d3d11.so")
        try fm.createDirectory(at: library.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Shell.check("/usr/bin/lipo", ["/usr/bin/true", "-thin", "x86_64", "-output", library.path])
        XCTAssertTrue(try XCTUnwrap(D3DMetalSafety.replacementIssue(kit.lib, replacing: app.gptkDirectory())).contains("arm64"))
        for cpu in [UInt8(7), UInt8(12)] {
            try Data([0xce, 0xfa, 0xed, 0xfe, cpu, 0, 0, 0]).write(to: library)
            XCTAssertTrue(MoltenVKLibrary.architectures(of: library).isEmpty)
        }
    }

    func testToolkitMustPreserveFrameworkAndLoaderArchitectures() throws {
        let (app, kit) = try fixture()
        let binary = kit.lib.appendingPathComponent(D3DMetalSafety.framework)
        try fm.removeItem(at: binary)
        try Shell.check("/usr/bin/lipo", ["/usr/bin/true", "-thin", "x86_64", "-output", binary.path])
        XCTAssertTrue(try XCTUnwrap(D3DMetalSafety.replacementIssue(kit.lib, replacing: app.gptkDirectory())).contains("arm64"))
        XCTAssertThrowsError(try PatchJob(request: request(app, kit), log: { _ in }).run())
        try fm.removeItem(at: binary)
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: binary)
        let loader = kit.lib.appendingPathComponent("external/libd3dshared.dylib")
        try Shell.check("/usr/bin/lipo", ["/usr/bin/true", "-thin", "x86_64", "-output", loader.path])
        XCTAssertTrue(try XCTUnwrap(D3DMetalSafety.replacementIssue(kit.lib, replacing: app.gptkDirectory())).contains("loader"))
        XCTAssertThrowsError(try PatchJob(request: request(app, kit, mode: .inPlace), log: { _ in }).run())
        try assertSigned(app.url)
    }

    func testARMShimsAreRequiredAndAliasesAreCreatedForBothArchitectures() throws {
        let (app, kit) = try fixture()
        let stock = try app.gptkDirectory()
        for (sub, ext) in [("aarch64-windows", "dll"), ("aarch64-unix", "so")] {
            for name in ["d3d12", "dxgi", "nvngx"] {
                let path = stock.appendingPathComponent("wine/\(sub)/\(name).\(ext)")
                try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("ARM shim".utf8).write(to: path)
            }
        }
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", app.url.path])
        XCTAssertThrowsError(try PatchJob(request: request(app, kit), log: { _ in }).run())
        for (sub, ext) in [("aarch64-windows", "dll"), ("aarch64-unix", "so")] {
            for name in ["d3d12", "dxgi", "nvngx-on-metalfx"] {
                let path = kit.lib.appendingPathComponent("wine/\(sub)/\(name).\(ext)")
                try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
                try (ext == "dll" ? shim("new ARM shim", arm: true) : Data(contentsOf: URL(fileURLWithPath: "/usr/bin/true"))).write(to: path)
            }
        }
        let result = try PatchJob(request: request(app, kit), log: { _ in }).run()
        let patched = try CrossOverBundle(url: result).gptkDirectory()
        XCTAssertEqual(try Data(contentsOf: patched.appendingPathComponent("wine/aarch64-windows/nvngx.dll")), shim("new ARM shim", arm: true))
        XCTAssertEqual(try Data(contentsOf: patched.appendingPathComponent("wine/aarch64-unix/nvngx.so")), try Data(contentsOf: URL(fileURLWithPath: "/usr/bin/true")))
        try assertSigned(result)
    }

    func testUnknownFrameworkVersionOrArchitectureIsRejected() throws {
        let (app, kit) = try fixture()
        let info = kit.lib.appendingPathComponent("external/D3DMetal.framework/Versions/A/Resources/Info.plist")
        try plist(["CFBundleShortVersionString": "unknown"], at: info)
        XCTAssertNotNil(try D3DMetalSafety.replacementIssue(kit.lib, replacing: app.gptkDirectory()))
        try plist(["CFBundleShortVersionString": "4.0b4"], at: info)
        try Data("not a binary".utf8).write(to: kit.lib.appendingPathComponent(D3DMetalSafety.framework))
        XCTAssertThrowsError(try PatchJob(request: request(app, kit), log: { _ in }).run())
        try assertSigned(app.url)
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
        // Direct jobs re-read the configuration, independently of the form.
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

final class StabilityTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        // A remembered NotProton choice would put every new engine on that screen.
        UserDefaults.standard.removeObject(forKey: "destination")
        root = fm.temporaryDirectory.appendingPathComponent("GPTKPatcher-tests-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    private func write(_ text: String, _ path: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func plist(_ values: [String: Any], at url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: url)
    }

    private func shim(_ tag: String, arm: Bool = false) -> Data {
        var header = Data(repeating: 0, count: 88)
        header[0] = 0x4d
        header[1] = 0x5a
        header[60] = 64
        header[64] = 0x50
        header[65] = 0x45
        header[68] = 0x64
        header[69] = arm ? 0xaa : 0x86
        return header + Data(tag.utf8)
    }

    private func payload(at lib: URL, version: String) throws {
        for name in GPTKSource.requiredFiles where name != "external/D3DMetal.framework/D3DMetal" {
            let file = lib.appendingPathComponent(name)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if name == D3DMetalSafety.framework {
                try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: file)
            } else {
                try shim("payload-\(version)-\(name)").write(to: file)
            }
        }
        let framework = lib.appendingPathComponent("external/D3DMetal.framework")
        try fm.createSymbolicLink(atPath: framework.appendingPathComponent("Versions/Current").path, withDestinationPath: "A")
        try fm.createSymbolicLink(atPath: framework.appendingPathComponent("D3DMetal").path, withDestinationPath: "Versions/Current/D3DMetal")
        try plist(["CFBundleShortVersionString": version, "LSMinimumSystemVersion": "14.0"],
                  at: framework.appendingPathComponent("Versions/A/Resources/Info.plist"))
        let alias = lib.appendingPathComponent("wine/x86_64-windows/nvngx-on-metalfx.dll")
        try shim("DLSS shim").write(to: alias)
    }

    private func fixture() throws -> (CrossOverBundle, Toolkit) {
        let app = root.appendingPathComponent("CrossOver.app")
        try plist(["CFBundleIdentifier": "com.codeweavers.CrossOver", "CFBundleName": "CrossOver",
                   "CFBundleExecutable": "Stub", "CFBundlePackageType": "APPL",
                   "CFBundleShortVersionString": "26.2", "CFBundleVersion": "26.2"],
                  at: app.appendingPathComponent("Contents/Info.plist"))
        try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: app.appendingPathComponent("Contents/MacOS/Stub"))
        try payload(at: app.appendingPathComponent("Contents/SharedSupport/CrossOver/lib64/apple_gptk"), version: "3.0")
        // The file NotProton fingerprints a CrossOver by.
        _ = try write("loader", "CrossOver.app/Contents/SharedSupport/CrossOver/lib/wine/x86_64-unix/wine")
        _ = try write("[EnvironmentVariables]\n\"UNRELATED\" = \"keep\"\n", "CrossOver.app/Contents/SharedSupport/CrossOver/etc/CrossOver.conf")
        // CrossOver Preview ships aarch64 DXMT that upstream releases leave out.
        _ = try write("stock-x86", "CrossOver.app/Contents/SharedSupport/CrossOver/lib/dxmt/x86_64-windows/d3d11.dll")
        _ = try write("stock-arm", "CrossOver.app/Contents/SharedSupport/CrossOver/lib/dxmt/aarch64-windows/d3d11.dll")
        // CrossOver 26 keeps one MoltenVK in lib64; Preview keeps one per architecture.
        for slot in ["lib64", "lib/x86_64"] {
            let url = app.appendingPathComponent("Contents/SharedSupport/CrossOver/\(slot)/libMoltenVK.dylib")
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: url)
        }
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
        let lib = root.appendingPathComponent("toolkit")
        try payload(at: lib, version: "4.0b2")
        return (try CrossOverBundle(url: app), Toolkit(version: "4.0b2", lib: lib, importedAt: Date(), minimumOS: "14.0", sourceName: "test.dmg"))
    }

    /// A library build holding only the architectures upstream DXMT actually ships.
    private func dxmtBuild(_ version: String) throws -> DXMTBuild {
        let path = root.appendingPathComponent("dxmt-\(version)")
        _ = try write("build-\(version)", "dxmt-\(version)/x86_64-windows/d3d11.dll")
        return DXMTBuild(version: version, path: path, importedAt: Date(), sourceName: "dxmt-v\(version).tar.gz")
    }

    private func payloadLib(_ version: String) throws -> URL {
        let lib = root.appendingPathComponent("toolkit-\(version)")
        try payload(at: lib, version: version)
        return lib
    }

    /// Packs a library build back into the kind of archive people download.
    private func archive(of build: DXMTBuild) throws -> URL {
        let out = root.appendingPathComponent("\(build.version).tar.gz")
        try Shell.check("/usr/bin/tar", ["-czf", out.path, "-C", build.path.deletingLastPathComponent().path,
                                         build.path.lastPathComponent])
        return out
    }

    private func dxmtDir(_ app: URL) -> URL {
        app.appendingPathComponent("Contents/SharedSupport/CrossOver/lib/dxmt")
    }

    /// A second stored build, told apart from the first by name and contents.
    private func moltenVKBuild(named name: String, binary: String) throws -> MoltenVKBuild {
        let source = root.appendingPathComponent("\(name)/libMoltenVK.dylib")
        try fm.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileSafety.exists(source) { try fm.removeItem(at: source) }
        try fm.copyItem(at: URL(fileURLWithPath: binary), to: source)
        return try MoltenVKLibrary.importBuild(source, directory: root.appendingPathComponent("mvk-library")) { _ in }
    }

    /// A stored MoltenVK build made from a real Mach-O, optionally narrowed to one architecture.
    private func moltenVKBuild(arch: String? = nil) throws -> MoltenVKBuild {
        let source = root.appendingPathComponent("mvk-source/libMoltenVK.dylib")
        try fm.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let arch {
            try Shell.check("/usr/bin/lipo", ["/usr/bin/true", "-thin", arch, "-output", source.path])
        } else {
            try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: source)
        }
        return try MoltenVKLibrary.importBuild(source, directory: root.appendingPathComponent("mvk-library")) { _ in }
    }

    private func mvkSlots(_ app: URL) -> [URL] {
        ["lib64", "lib/x86_64"].map {
            app.appendingPathComponent("Contents/SharedSupport/CrossOver/\($0)/libMoltenVK.dylib")
        }
    }

    private func request(_ app: CrossOverBundle, _ kit: Toolkit?, mode: PatchMode = .copy,
                         dxmt: DXMTBuild? = nil, moltenVK: MoltenVKBuild? = nil,
                         bottles: [BottleEnv.Bottle] = [],
                         graphics: GraphicsSettings = GraphicsSettings(fpsCap: 120, metalHUD: true)) -> PatchRequest {
        PatchRequest(crossOver: app, toolkit: kit, dxmt: dxmt, moltenVK: moltenVK,
                     mode: mode,
                     destination: root.appendingPathComponent("Patched.app"),
                     applicationsFolder: root.appendingPathComponent("Applications"), replaceExisting: false,
                     graphics: graphics, bottles: bottles, bottlesToInspect: [])
    }

    private func assertSigned(_ url: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let result = try Shell.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", url.path])
        XCTAssertEqual(result.status, 0, result.stderr, file: file, line: line)
    }

    private func quarantine(_ url: URL, value: String = "0081;1234;Test;") throws {
        let data = Data(value.utf8)
        let result = data.withUnsafeBytes { setxattr(url.path, "com.apple.quarantine", $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) }
        if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno)!) }
    }

    func testDuplicateProducesSignedAppAndLeavesOriginalIntact() throws {
        let (app, kit) = try fixture()
        let original = try Data(contentsOf: app.globalConfig)
        try quarantine(app.url, value: "01e3;1234;Test;")
        let result = try PatchJob(request: request(app, kit), log: { _ in }).run()
        try assertSigned(result)
        try assertSigned(app.url)
        XCTAssertEqual(try Data(contentsOf: app.globalConfig), original)
        let patched = try CrossOverBundle(url: result)
        XCTAssertTrue(patched.hasPatchBackup)
        XCTAssertEqual(D3DMetalInfo.read(inLib: try patched.gptkDirectory()).version, "4.0b2")
        XCTAssertEqual(D3DMetalInfo.read(inLib: try patched.gptkDirectory().appendingPathExtension("stock")).version, "3.0")
        XCTAssertEqual(CXConfig.value(of: "D3DM_MAX_FPS", in: patched.globalConfig), "120")
        XCTAssertEqual(getxattr(result.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW), -1)
        XCTAssertGreaterThan(getxattr(app.url.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW), 0)
        let lib = try patched.gptkDirectory()
        XCTAssertEqual(try Data(contentsOf: lib.appendingPathComponent("wine/x86_64-windows/nvngx.dll")), shim("DLSS shim"))
        let data = try Data(contentsOf: result.appendingPathComponent(PatchedAppRegistry.receiptPath))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let relative = try XCTUnwrap(json["gptkDirectory"] as? String)
        XCTAssertTrue(relative.hasPrefix("Contents/"))
        XCTAssertTrue(fm.fileExists(atPath: result.appendingPathComponent(relative).path))
    }

    func testFirstLaunchCheckUsesApprovalRatherThanMissingLaunchHistory() throws {
        let (app, _) = try fixture()
        // Missing or unreadable history does not prove a local/older copy was never opened.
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
        XCTAssertTrue(try XCTUnwrap(engine.crossOverInstructions).contains("drop it here again"))

        // Simulate macOS recording approval, then re-add the same file through the shared route.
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
        // Approval changes after selection must still be caught by the shared patch job.
        try quarantine(app.url, value: "0083;1234;Safari;")
        XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }).run()) { error in
            guard case PatchError.firstLaunchRequired = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertFalse(fm.fileExists(atPath: job.destination.path))
        XCTAssertEqual(try Data(contentsOf: app.globalConfig), before)
        XCTAssertFalse(fm.fileExists(atPath: try app.gptkDirectory().appendingPathExtension("stock").path))
        try assertSigned(app.url)
    }

    func testChangingMoltenVKBuildsTakesOutTheOldBuildsSettings() throws {
        var (app, _) = try fixture()
        let compression = "MVK_CONFIG_SHADER_COMPRESSION_ALGORITHM", concurrent = "MVK_CONFIG_SHOULD_MAXIMIZE_CONCURRENT_COMPILATION"
        for name in ["detroit", "standard"] {
            let build = try moltenVKBuild(named: name, binary: "/bin/ls")
            app = try CrossOverBundle(url: PatchJob(request: request(app, nil, mode: .inPlace, moltenVK: build), log: { _ in }).run())
            // A value changed by hand stays.
            if name == "detroit" { try AppSettings.apply([(concurrent, "0")], to: app) }
        }
        XCTAssertNil(CXConfig.value(of: compression, in: app.globalConfig))
        XCTAssertEqual(CXConfig.value(of: concurrent, in: app.globalConfig), "0")
        XCTAssertEqual(CXConfig.value(of: "MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS", in: app.globalConfig), "1")
        try assertSigned(app.url)
    }

    func testMoltenVKReplacesEverySlotAndKeepsEachStock() throws {
        let (app, _) = try fixture()
        let build = try moltenVKBuild()
        let result = try PatchJob(request: request(app, nil, moltenVK: build), log: { _ in }).run()
        try assertSigned(result)
        let expected = try Data(contentsOf: build.dylib)
        for slot in mvkSlots(result) {
            XCTAssertEqual(try Data(contentsOf: slot), expected, slot.path)
            XCTAssertTrue(fm.fileExists(atPath: slot.appendingPathExtension("stock").path), slot.path)
        }
        // A build nobody recognises gets every setting, since what it needs is not known.
        let patched = try CrossOverBundle(url: result)
        XCTAssertEqual(CXConfig.value(of: "MVK_CONFIG_SHADER_COMPRESSION_ALGORITHM", in: patched.globalConfig), "3")
        XCTAssertEqual(CXConfig.value(of: "MVK_CONFIG_SHOULD_MAXIMIZE_CONCURRENT_COMPILATION", in: patched.globalConfig), "1")
        // Metal allows 16 sampler slots without argument buffers; these games need more.
        XCTAssertEqual(CXConfig.value(of: "MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS", in: patched.globalConfig), "1")
        // The source app was not touched: no backup was made beside its own slots.
        for slot in mvkSlots(app.url) {
            XCTAssertFalse(fm.fileExists(atPath: slot.appendingPathExtension("stock").path), slot.path)
        }
    }

    func testMoltenVKMustCoverTheWholeOriginalSlot() throws {
        let (app, _) = try fixture()
        let thin = try moltenVKBuild(arch: "x86_64")
        XCTAssertThrowsError(try PatchJob(request: request(app, nil, moltenVK: thin), log: { _ in }).run())
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Patched.app").path))
        try assertSigned(app.url)
    }

    func testMoltenVKBuildForTheWrongArchitectureIsRefused() throws {
        let (app, _) = try fixture()
        // Narrow the app's slots to arm64 so an x86_64-only build cannot serve them.
        for slot in mvkSlots(app.url) {
            try fm.removeItem(at: slot)
            try Shell.check("/usr/bin/lipo", ["/usr/bin/true", "-thin", "arm64e", "-output", slot.path])
        }
        let build = try moltenVKBuild(arch: "x86_64")
        let source = try CrossOverBundle(url: app.url)
        XCTAssertThrowsError(try PatchJob(request: request(source, nil, moltenVK: build), log: { _ in }).run())
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Patched.app").path))
        for slot in mvkSlots(app.url) {
            XCTAssertFalse(fm.fileExists(atPath: slot.appendingPathExtension("stock").path))
        }
    }

    func testCancellationAfterMoltenVKSwapRestoresEverySlot() throws {
        let (app, kit) = try fixture()
        let originals = try mvkSlots(app.url).map { try Data(contentsOf: $0) }
        let token = CancellationToken()
        XCTAssertThrowsError(try PatchJob(request: request(app, kit, mode: .inPlace, moltenVK: try moltenVKBuild()),
                                          log: { _ in },
                                          onStep: { if $0 == .signing { token.cancel() } }, token: token).run())
        for (slot, original) in zip(mvkSlots(app.url), originals) {
            XCTAssertEqual(try Data(contentsOf: slot), original, slot.path)
            XCTAssertFalse(fm.fileExists(atPath: slot.appendingPathExtension("stock").path))
        }
        try assertSigned(app.url)
    }

    func testAFailedSwapKeepsTheMoltenVKBuildThatWasAlreadyThere() throws {
        let (app, kit) = try fixture()
        let first = try moltenVKBuild(named: "doom-build", binary: "/usr/bin/true")
        let patched = try PatchJob(request: request(app, kit, moltenVK: first), log: { _ in }).run()
        let installed = try mvkSlots(patched).map { try Data(contentsOf: $0) }
        let stocks = try mvkSlots(patched).map { try Data(contentsOf: $0.appendingPathExtension("stock")) }

        // Swapping in a different build fails at the last step.
        let second = try moltenVKBuild(named: "detroit-build", binary: "/bin/echo")
        let token = CancellationToken()
        XCTAssertThrowsError(try PatchJob(request: request(CrossOverBundle(url: patched), kit, mode: .inPlace, moltenVK: second),
                                          log: { _ in },
                                          onStep: { if $0 == .signing { token.cancel() } }, token: token).run())
        // The build that was working is back, not the stock library, and the stock is still kept.
        for (index, slot) in mvkSlots(patched).enumerated() {
            XCTAssertEqual(try Data(contentsOf: slot), installed[index], slot.path)
            XCTAssertEqual(try Data(contentsOf: slot.appendingPathExtension("stock")), stocks[index], slot.path)
            XCTAssertFalse(fm.fileExists(atPath: slot.appendingPathExtension("previous").path))
        }
        try assertSigned(patched)
    }

    func testAFailedSwapKeepsTheDXMTBuildThatWasAlreadyThere() throws {
        let (app, kit) = try fixture()
        let patched = try PatchJob(request: request(app, kit, dxmt: try dxmtBuild("0.80")), log: { _ in }).run()
        let dll = dxmtDir(patched).appendingPathComponent("x86_64-windows/d3d11.dll")
        let token = CancellationToken()
        XCTAssertThrowsError(try PatchJob(request: request(CrossOverBundle(url: patched), kit, mode: .inPlace,
                                                           dxmt: try dxmtBuild("0.81")),
                                          log: { _ in },
                                          onStep: { if $0 == .signing { token.cancel() } }, token: token).run())
        XCTAssertEqual(try Data(contentsOf: dll), Data("build-0.80".utf8))
        let stock = dxmtDir(patched).deletingLastPathComponent().appendingPathComponent("dxmt.stock")
        XCTAssertEqual(try Data(contentsOf: stock.appendingPathComponent("x86_64-windows/d3d11.dll")), Data("stock-x86".utf8))
        XCTAssertFalse(fm.fileExists(atPath: dxmtDir(patched).deletingLastPathComponent()
            .appendingPathComponent(".dxmt.previous").path))
        try assertSigned(patched)
    }

    func testDXMTAloneLeavesTheToolkitUntouched() throws {
        let (app, _) = try fixture()
        let result = try PatchJob(request: request(app, nil, dxmt: try dxmtBuild("0.80")), log: { _ in }).run()
        try assertSigned(result)
        let patched = try CrossOverBundle(url: result)
        // The bundled toolkit is left exactly as it was, and no stock copy is made of it.
        XCTAssertEqual(patched.installedD3DMetalVersion, "3.0")
        XCTAssertFalse(fm.fileExists(atPath: try patched.gptkDirectory().appendingPathExtension("stock").path))
        XCTAssertEqual(try Data(contentsOf: dxmtDir(result).appendingPathComponent("x86_64-windows/d3d11.dll")), Data("build-0.80".utf8))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(
            with: try Data(contentsOf: result.appendingPathComponent(PatchedAppRegistry.receiptPath))) as? [String: Any])
        XCTAssertEqual(json["dxmtVersion"] as? String, "0.80")
        XCTAssertNil(json["gptkD3DMetalVersion"])
    }

    func testPatchWithNeitherComponentIsRejected() throws {
        let (app, _) = try fixture()
        XCTAssertThrowsError(try PatchJob(request: request(app, nil), log: { _ in }).run())
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Patched.app").path))
    }

    func testDXMTSwapKeepsStockAndTheArchesTheReleaseOmits() throws {
        let (app, kit) = try fixture()
        let result = try PatchJob(request: request(app, kit, dxmt: try dxmtBuild("0.80")), log: { _ in }).run()
        try assertSigned(result)
        let dxmt = dxmtDir(result)
        // The release's architecture is replaced...
        XCTAssertEqual(try Data(contentsOf: dxmt.appendingPathComponent("x86_64-windows/d3d11.dll")), Data("build-0.80".utf8))
        // ...and the one it does not ship is carried over rather than lost.
        XCTAssertEqual(try Data(contentsOf: dxmt.appendingPathComponent("aarch64-windows/d3d11.dll")), Data("stock-arm".utf8))
        let stock = dxmtDir(result).deletingLastPathComponent().appendingPathComponent("dxmt.stock")
        XCTAssertEqual(try Data(contentsOf: stock.appendingPathComponent("x86_64-windows/d3d11.dll")), Data("stock-x86".utf8))
        XCTAssertFalse(fm.fileExists(atPath: dxmt.appendingPathComponent(DXMTLibrary.manifestName).path))
        // The source app keeps its own DXMT.
        XCTAssertEqual(try Data(contentsOf: dxmtDir(app.url).appendingPathComponent("x86_64-windows/d3d11.dll")), Data("stock-x86".utf8))
    }

    func testCancellationAfterDXMTSwapRestoresTheOriginalDXMT() throws {
        let (app, kit) = try fixture()
        let token = CancellationToken()
        XCTAssertThrowsError(try PatchJob(request: request(app, kit, mode: .inPlace, dxmt: try dxmtBuild("0.80")),
                                          log: { _ in },
                                          onStep: { if $0 == .signing { token.cancel() } }, token: token).run())
        let dxmt = dxmtDir(app.url)
        XCTAssertEqual(try Data(contentsOf: dxmt.appendingPathComponent("x86_64-windows/d3d11.dll")), Data("stock-x86".utf8))
        XCTAssertEqual(try Data(contentsOf: dxmt.appendingPathComponent("aarch64-windows/d3d11.dll")), Data("stock-arm".utf8))
        XCTAssertFalse(fm.fileExists(atPath: dxmt.deletingLastPathComponent().appendingPathComponent("dxmt.stock").path))
        try assertSigned(app.url)
    }

    func testAPatchThatSkipsTheToolkitKeepsWhatTheAppAlreadyCarries() throws {
        let (app, kit) = try fixture()
        let first = try PatchJob(request: request(app, kit, moltenVK: try moltenVKBuild()), log: { _ in }).run()

        // DXMT only, on an app that already has a patched toolkit and a MoltenVK build.
        let result = try PatchJob(request: request(CrossOverBundle(url: first), nil, mode: .inPlace,
                                                   dxmt: try dxmtBuild("0.80")), log: { _ in }).run()
        try assertSigned(result)
        // The name lists everything the app carries, not just what this run installed. The MoltenVK
        // build's own name is deliberately absent: they are named after games, and this app is not
        // for one game. The test fixture's build reports no version, so it is just "MoltenVK".
        XCTAssertEqual(result.lastPathComponent, "Patched.app", "patching in place never renames")
        XCTAssertEqual(PatchJob.nameComponent(for: try XCTUnwrap(PatchReceipt.read(result.appendingPathComponent(PatchedAppRegistry.receiptPath)))),
                       "GPTK 4.0b2, DXMT 0.80, MoltenVK")
        XCTAssertEqual(try CrossOverBundle(url: result).installedD3DMetalVersion, "4.0b2")
        XCTAssertTrue(try CrossOverBundle(url: result).hasPatchBackup, "the app must still be repairable")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(
            with: try Data(contentsOf: result.appendingPathComponent(PatchedAppRegistry.receiptPath))) as? [String: Any])
        XCTAssertEqual(json["gptkD3DMetalVersion"] as? String, "4.0b2")
        XCTAssertEqual(json["stockD3DMetalVersion"] as? String, "3.0")
        XCTAssertNotNil(json["stockBackup"])
        XCTAssertEqual((json["dlssAliases"] as? [String])?.isEmpty, false)
        XCTAssertEqual(json["dxmtVersion"] as? String, "0.80")
        XCTAssertNotNil(json["moltenVKBuild"])
    }

    @MainActor
    func testChoosingUnchangedSurvivesARefreshAndRemovingABuildDoesNotPickAnother() async throws {
        let (_, kit) = try fixture()
        let engine = PatchEngine(bottles: [])
        engine.toolkits = [kit]
        engine.selectToolkit(kit)
        XCTAssertNotNil(engine.selectedToolkit)

        // Leaving the toolkit alone is a decision, not an absence of one.
        engine.clearToolkit()
        engine.refreshToolkits()
        XCTAssertNil(engine.selectedToolkit, "a refresh must not undo Unchanged")
        XCTAssertFalse(engine.hasSomethingToInstall)

        // Removing the chosen DXMT build leaves DXMT unchanged rather than installing another.
        let library = root.appendingPathComponent("dxmt-library")
        let first = try dxmtBuild("0.80"), second = try dxmtBuild("0.81")
        for build in [first, second] {
            _ = try DXMTLibrary.importArchive(try archive(of: build), directory: library) { _ in }
        }
        engine.dxmtBuilds = DXMTLibrary.list(directory: library)
        XCTAssertEqual(engine.dxmtBuilds.count, 2)
        engine.selectDXMT(try XCTUnwrap(engine.dxmtBuilds.first { $0.version == "0.81" }))
        engine.removeDXMT(try XCTUnwrap(engine.dxmtBuilds.first { $0.version == "0.81" }))
        XCTAssertNil(engine.selectedDXMT, "removing the chosen build must not select a different one")
    }

    func testTheBundledBuildIsOfferedAndCannotBeRemoved() throws {
        // A build packaged with the app, as scripts/build-app.sh puts it in Contents/Resources.
        let builtInRoot = root.appendingPathComponent("Resources/MoltenVK", isDirectory: true)
        let standard = builtInRoot.appendingPathComponent("standard", isDirectory: true)
        try fm.createDirectory(at: standard, withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"),
                        to: standard.appendingPathComponent(MoltenVKLibrary.dylibName))

        let empty = root.appendingPathComponent("no-builds-added", isDirectory: true)
        try fm.createDirectory(at: empty, withIntermediateDirectories: true)
        let offered = MoltenVKLibrary.all(directory: empty, builtInRoot: builtInRoot)
        XCTAssertEqual(offered.count, 1, "the packaged build has to be there with nothing added")
        let build = try XCTUnwrap(offered.first)
        XCTAssertTrue(build.isBuiltIn)
        XCTAssertEqual(build.displayName, "Standard build")
        XCTAssertTrue(build.detail.contains("included with this app"))

        // It lives in the app bundle, so removing it must do nothing rather than delete it.
        try MoltenVKLibrary.remove(build)
        XCTAssertTrue(fm.fileExists(atPath: standard.appendingPathComponent(MoltenVKLibrary.dylibName).path))

        // Someone's own build of the same name wins, since they chose it deliberately.
        let added = root.appendingPathComponent("added-library", isDirectory: true)
        let source = root.appendingPathComponent("standard/libMoltenVK.dylib")
        try fm.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: source)
        _ = try MoltenVKLibrary.importBuild(source, directory: added) { _ in }
        let merged = MoltenVKLibrary.all(directory: added, builtInRoot: builtInRoot)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.isBuiltIn, false)
    }

    func testAnInPlacePatchCanKeepItsNameAndPath() throws {
        let (app, kit) = try fixture()
        let result = try PatchJob(request: request(app, kit, mode: .inPlace),
                                  log: { _ in }).run()

        XCTAssertEqual(result.lastPathComponent, "CrossOver.app", "the name it had is the name it keeps")
        // An app outside Applications is still moved there, as it was before: that is about where
        // CrossOver belongs, not about what it is called.
        XCTAssertEqual(result.deletingLastPathComponent().standardizedFileURL,
                       root.appendingPathComponent("Applications").standardizedFileURL)
        // Keeping the name must not cost anything else: the patch, the backup and the receipt are
        // all as they would be with a rename.
        let patched = try CrossOverBundle(url: result)
        XCTAssertEqual(patched.installedD3DMetalVersion, "4.0b2")
        XCTAssertTrue(patched.hasPatchBackup)
        let recorded = try XCTUnwrap(PatchedAppRegistry.read(result))
        XCTAssertEqual(recorded.gptkVersion, "4.0b2")
        XCTAssertFalse(recorded.patchReplaced)
        try assertSigned(result)
    }

    /// NotProton tracks a CrossOver it was given by path, so a patch made for it must leave the
    /// app exactly where it is, even outside Applications.
    func testAPatchForNotProtonLeavesTheAppWhereItIs() throws {
        let (app, kit) = try fixture()
        var req = request(app, kit, mode: .inPlace)
        req.moveToApplications = false
        let result = try PatchJob(request: req, log: { _ in }).run()
        XCTAssertEqual(result.standardizedFileURL, app.url.standardizedFileURL)
        XCTAssertEqual(try CrossOverBundle(url: result).installedD3DMetalVersion, "4.0b2")
        try assertSigned(result)
    }

    func testPatchingAgainInPlaceWithoutRenamingStillFindsItsOwnPatch() throws {
        let (app, kit) = try fixture()
        let first = try PatchJob(request: request(app, kit, mode: .inPlace),
                                 log: { _ in }).run()
        var lines: [String] = []
        let again = try PatchJob(request: request(CrossOverBundle(url: first), kit, mode: .inPlace),
                                 log: { lines.append($0) }).run()
        XCTAssertEqual(again.standardizedFileURL, first.standardizedFileURL,
                       "the second patch leaves it exactly where the first did")
        XCTAssertEqual(try CrossOverBundle(url: again).installedD3DMetalVersion, "4.0b2")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(
            with: try Data(contentsOf: again.appendingPathComponent(PatchedAppRegistry.receiptPath))) as? [String: Any])
        // The stock D3DMetal recorded first time is carried forward rather than being replaced by
        // the 4.0b2 this copy now has, which is what makes it repairable.
        XCTAssertEqual(json["stockD3DMetalVersion"] as? String, "3.0")
    }

    func testACrossOverUpdateThatReplacedThePatchIsNoticed() throws {
        let (app, kit) = try fixture()
        let result = try PatchJob(request: request(app, kit), log: { _ in }).run()
        let patched = try XCTUnwrap(PatchedAppRegistry.read(result))
        XCTAssertEqual(patched.gptkVersion, "4.0b2")
        XCTAssertFalse(patched.patchReplaced, "a patch that is still in place reads as intact")

        // What a CrossOver update does: the bundle's own D3DMetal is back, the receipt is not.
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
        // A DXMT-only or MoltenVK-only patch records no toolkit, so there is nothing to compare
        // and the app must not accuse CrossOver of having eaten it.
        let (app, _) = try fixture()
        let result = try PatchJob(request: request(app, nil, dxmt: try dxmtBuild("0.80")), log: { _ in }).run()
        let patched = try XCTUnwrap(PatchedAppRegistry.read(result))
        XCTAssertFalse(patched.patchReplaced)
    }

    func testAnOlderToolkitIsRecognisedAsADowngrade() {
        XCTAssertTrue(D3DMetalVersion.isOlder("4.0b2", than: "4.0b3"))
        XCTAssertTrue(D3DMetalVersion.isOlder("3.0", than: "4.0b2"))
        XCTAssertTrue(D3DMetalVersion.isOlder("4.0b1", than: "4.0b2"))
        XCTAssertFalse(D3DMetalVersion.isOlder("4.0b3", than: "4.0b2"))
        XCTAssertFalse(D3DMetalVersion.isOlder("4.0b2", than: "4.0b2"), "the same build is not a downgrade")
        XCTAssertFalse(D3DMetalVersion.isOlder("4.1", than: "4.0b3"))
        XCTAssertFalse(D3DMetalVersion.isOlder("4.0", than: "4.0b4"))
        XCTAssertTrue(D3DMetalVersion.isOlder("4.0b4", than: "4.0"))
        XCTAssertEqual(D3DMetalVersion.compare("4.0", to: "4.0.0"), .orderedSame)
        XCTAssertTrue(D3DMetalVersion.isOlder("4.0b9", than: "4.0b10"))
        XCTAssertNil(D3DMetalVersion.compare("unknown", to: "4.0b4"))
    }

    @MainActor
    func testTheFormWarnsWhenTheChosenToolkitIsOlderThanWhatIsInstalled() throws {
        // The fixture CrossOver ships D3DMetal 3.0; the library offers an older 2.0.
        let (app, kit) = try fixture()
        let older = root.appendingPathComponent("older-toolkit")
        try payload(at: older, version: "2.0")
        let engine = PatchEngine(bottles: [])
        engine.setCrossOver(app.url)
        engine.selectToolkit(Toolkit(version: "2.0", lib: older, importedAt: Date(), minimumOS: "14.0", sourceName: nil))
        let notice = try XCTUnwrap(engine.downgradeNotice)
        XCTAssertTrue(notice.contains("2.0") && notice.contains("3.0"), notice)
        XCTAssertTrue(engine.isReady)
        engine.mode = .copy
        engine.patch()
        let review = try XCTUnwrap(engine.pendingDowngrade)
        XCTAssertEqual(review.change?.installed, "3.0")
        XCTAssertEqual(review.change?.candidate, "2.0")
        XCTAssertTrue(review.message.contains("duplicate"))
        XCTAssertFalse(engine.isRunning)
        engine.pendingDowngrade = nil
        XCTAssertEqual(app.installedD3DMetalVersion, "3.0")
        engine.patch()
        XCTAssertEqual(engine.pendingDowngrade, review)
        engine.selectToolkit(kit)
        XCTAssertNil(engine.downgradeNotice)
        engine.confirmDowngrade(review)
        XCTAssertNil(engine.pendingDowngrade)
        XCTAssertFalse(engine.isRunning)
        guard case .failed = engine.phase else { return XCTFail("Stale confirmation accepted") }
        XCTAssertEqual(app.installedD3DMetalVersion, "3.0")
    }

    func testTheReceiptRecordsAVersionAPersonWouldRecognise() throws {
        let (app, kit) = try fixture()
        let result = try PatchJob(request: request(app, kit), log: { _ in }).run()
        let json = try XCTUnwrap(JSONSerialization.jsonObject(
            with: try Data(contentsOf: result.appendingPathComponent(PatchedAppRegistry.receiptPath))) as? [String: Any])
        // The fixture is not a Preview build, so its short version is the one to record.
        XCTAssertEqual(json["sourceCrossOverVersion"] as? String, "26.2")
    }

    func testTheCopyIsNamedAfterTheGamesItWasSetUpFor() throws {
        XCTAssertEqual(PatchJob.components(gptk: nil, dxmt: nil, moltenVK: .some("1.4.3"),
                                           games: PatchJob.games(moltenVKBuild: "MoltenVK-standard-v1.4.3")),
                       "MoltenVK 1.4.3, DOOM + Wolf")
        // A build nobody recognises names no game, and neither does a plain toolkit swap.
        XCTAssertEqual(PatchJob.components(gptk: "4.0b2", dxmt: "0.80", moltenVK: .some("1.4.3"),
                                           games: PatchJob.games(moltenVKBuild: "my-own-build")),
                       "GPTK 4.0b2, DXMT 0.80, MoltenVK 1.4.3")
        // Nothing in a name may be a path separator.
        for tag in PatchJob.games(moltenVKBuild: "MoltenVK-standard-v1.4.3") {
            XCTAssertFalse(PatchJob.components(gptk: nil, dxmt: nil, moltenVK: nil, games: [tag]).contains("/"))
        }
    }

    func testKnownBuildsAreNamedByGameInTheMenuButNotInTheAppName() throws {
        // Published builds are recognised however they were named on the way in.
        let standard = MoltenVKLibrary.known(for: "MoltenVK-standard-v1.4.2")
        XCTAssertEqual(standard?.games, "Doom (2016) · Wolfenstein II")
        XCTAssertEqual(MoltenVKLibrary.known(for: "detroit")?.games, "Detroit: Become Human")
        // "doometernal" contains "doom", so the longer name has to win.
        XCTAssertEqual(MoltenVKLibrary.known(for: "MoltenVK-doometernal-main")?.games, "Doom Eternal")
        // Someone's own file is left as it is, with no game claimed for it.
        XCTAssertNil(MoltenVKLibrary.known(for: "libMoltenVK-experimental"))

        // The app's name carries the version, never the game a build was made for.
        XCTAssertEqual(PatchJob.components(gptk: "4.0b2", dxmt: nil, moltenVK: .some("1.4.3")),
                       "GPTK 4.0b2, MoltenVK 1.4.3")
        XCTAssertEqual(PatchJob.components(gptk: nil, dxmt: nil, moltenVK: .some(nil)), "MoltenVK")
        XCTAssertEqual(PatchJob.components(gptk: nil, dxmt: nil, moltenVK: nil), "patched")
    }

    func testRepatchWithTheSameExtrasLeavesThemUntouched() throws {
        let (app, kit) = try fixture()
        let dxmt = try dxmtBuild("0.80")
        let mvk = try moltenVKBuild()
        let first = try PatchJob(request: request(app, kit, dxmt: dxmt, moltenVK: mvk), log: { _ in }).run()

        // Only the toolkit changes; DXMT and MoltenVK are the builds already in there.
        let newer = Toolkit(version: "4.1", lib: try payloadLib("4.1"), importedAt: Date(),
                            minimumOS: "14.0", sourceName: "newer.dmg")
        var lines: [String] = []
        let result = try PatchJob(request: request(CrossOverBundle(url: first), newer, mode: .inPlace,
                                                   dxmt: dxmt, moltenVK: mvk), log: { lines.append($0) }).run()
        try assertSigned(result)
        XCTAssertEqual(D3DMetalInfo.read(inLib: try CrossOverBundle(url: result).gptkDirectory()).version, "4.1")
        XCTAssertTrue(lines.contains { $0.contains("DXMT 0.80 is already installed") }, lines.joined(separator: "\n"))
        XCTAssertTrue(lines.contains { $0.contains("is already installed") && $0.contains(mvk.name) }, lines.joined(separator: "\n"))
        XCTAssertFalse(fm.fileExists(atPath: dxmtDir(result).deletingLastPathComponent()
            .appendingPathComponent(".dxmt.previous").path))
        // Both are still in place, and the receipt still records them.
        XCTAssertEqual(try Data(contentsOf: dxmtDir(result).appendingPathComponent("x86_64-windows/d3d11.dll")),
                       Data("build-0.80".utf8))
        for slot in mvkSlots(result) {
            XCTAssertTrue(fm.fileExists(atPath: slot.appendingPathExtension("stock").path))
        }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(
            with: try Data(contentsOf: result.appendingPathComponent(PatchedAppRegistry.receiptPath))) as? [String: Any])
        XCTAssertEqual(json["dxmtVersion"] as? String, "0.80")
        XCTAssertEqual(json["moltenVKBuild"] as? String, mvk.name)
        XCTAssertEqual((json["moltenVKSlots"] as? [String])?.count, 2)
    }

    func testRepatchWithADifferentDXMTStillSwapsIt() throws {
        let (app, kit) = try fixture()
        let first = try PatchJob(request: request(app, kit, dxmt: try dxmtBuild("0.80")), log: { _ in }).run()
        let result = try PatchJob(request: request(CrossOverBundle(url: first), kit, mode: .inPlace,
                                                   dxmt: try dxmtBuild("0.81")), log: { _ in }).run()
        XCTAssertEqual(try Data(contentsOf: dxmtDir(result).appendingPathComponent("x86_64-windows/d3d11.dll")),
                       Data("build-0.81".utf8))
        // The stock kept by the first patch is still the CrossOver original, not the 0.80 build.
        let stock = dxmtDir(result).deletingLastPathComponent().appendingPathComponent("dxmt.stock")
        XCTAssertEqual(try Data(contentsOf: stock.appendingPathComponent("x86_64-windows/d3d11.dll")), Data("stock-x86".utf8))
    }

    func testRepatchPreservesStockAndRelocatableReceipt() throws {
        let (app, kit) = try fixture()
        let first = try PatchJob(request: request(app, kit), log: { _ in }).run()
        let result = try PatchJob(request: request(CrossOverBundle(url: first), kit, mode: .inPlace), log: { _ in }).run()
        try assertSigned(result)
        XCTAssertFalse(fm.fileExists(atPath: first.path))
        XCTAssertEqual(D3DMetalInfo.read(inLib: try CrossOverBundle(url: result).gptkDirectory().appendingPathExtension("stock")).version, "3.0")
        XCTAssertFalse(fm.fileExists(atPath: result.appendingPathComponent("Contents/SharedSupport/CrossOver/lib64/.apple_gptk.previous").path))
    }

    func testCancellationAfterToolkitSwapRestoresOriginalSignature() throws {
        let (app, kit) = try fixture()
        let token = CancellationToken()
        XCTAssertThrowsError(try PatchJob(request: request(app, kit, mode: .inPlace), log: { _ in },
            onStep: { if $0 == .finalizing { token.cancel() } }, token: token).run()) { XCTAssertTrue($0 is CancellationError) }
        try assertSigned(app.url)
        XCTAssertEqual(app.installedD3DMetalVersion, "3.0")
        XCTAssertFalse(fm.fileExists(atPath: app.url.appendingPathComponent(PatchedAppRegistry.receiptPath).path))
    }

    func testFrameRateCapCoversDXMTAndKeepsItsOtherOptions() throws {
        let (app, kit) = try fixture()
        // A DXMT option someone set by hand, which must survive a cap change.
        let conf = try write("[EnvironmentVariables]\n\"DXMT_CONFIG\" = \"dxgi.forceSDR=True\"\n", "bottle/cxbottle.conf")
        let bottle = BottleEnv.Bottle(name: "Fixture", conf: conf)
        _ = try PatchJob(request: request(app, kit, bottles: [bottle]), log: { _ in }).run()
        XCTAssertEqual(CXConfig.value(of: "D3DM_MAX_FPS", in: conf), "120")
        XCTAssertEqual(CXConfig.value(of: "DXMT_CONFIG", in: conf), "dxgi.forceSDR=True;d3d11.preferredMaxFrameRate=120")

        // Reading it back offers one cap, and turning it off zeroes both limiters.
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
        // The cap and the other keys this app owns are gone; the hand-set DXMT option stays.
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
        // DXMT reads one string, so the bottle's own value has to carry what it would have inherited.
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

    func testCancellationRestoresExternalBottleEvenWhenDuplicateIsDeleted() throws {
        let (app, kit) = try fixture()
        let conf = try write("[EnvironmentVariables]\n\"D3DM_MAX_FPS\" = \"42\"\n", "bottle/cxbottle.conf")
        let before = try Data(contentsOf: conf)
        let token = CancellationToken()
        let job = request(app, kit, bottles: [BottleEnv.Bottle(name: "Fixture", conf: conf)])
        XCTAssertThrowsError(try PatchJob(request: job, log: { _ in },
            onStep: { if $0 == .signing { token.cancel() } }, token: token).run())
        XCTAssertEqual(try Data(contentsOf: conf), before)
        XCTAssertFalse(fm.fileExists(atPath: conf.appendingPathExtension("gptkpatcher.bak").path))
        XCTAssertFalse(fm.fileExists(atPath: job.destination.path))
        try assertSigned(app.url)
    }

    func testMissingConfigRollsBackAnInPlacePatch() throws {
        let (app, kit) = try fixture()
        try fm.removeItem(at: app.globalConfig)
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", app.url.path])
        XCTAssertThrowsError(try PatchJob(request: request(app, kit, mode: .inPlace), log: { _ in }).run())
        XCTAssertEqual(app.installedD3DMetalVersion, "3.0")
        try assertSigned(app.url)
    }

    func testDestinationsCannotOverlapSourceIncludingSymlinks() throws {
        let source = root.appendingPathComponent("Outer.app/CrossOver.app")
        for destination in [source, source.appendingPathComponent("Nested.app"), source.deletingLastPathComponent()] {
            XCTAssertThrowsError(try PatchJob.validateDestination(destination, source: source))
        }
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        let alias = root.appendingPathComponent("Alias.app")
        try fm.createSymbolicLink(at: alias, withDestinationURL: source)
        XCTAssertThrowsError(try PatchJob.validateDestination(alias, source: source))
        XCTAssertNoThrow(try PatchJob.validateDestination(root.appendingPathComponent("New.app"), source: source))
    }

    func testPartialPayloadRejectedBeforeCreatingDestination() throws {
        let (app, kit) = try fixture()
        try fm.removeItem(at: kit.lib.appendingPathComponent("wine/x86_64-windows/d3d12.dll"))
        let job = request(app, kit)
        XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }).run())
        XCTAssertFalse(fm.fileExists(atPath: job.destination.path))
        try assertSigned(app.url)
    }

    func testUntrackedModificationOfSourceIsRejected() throws {
        let (app, kit) = try fixture()
        try Data("modified".utf8).write(to: app.globalConfig)
        XCTAssertThrowsError(try PatchJob(request: request(app, kit), log: { _ in }).run())
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Patched.app").path))
    }

    func testPayloadAllowsFrameworkLinksButRejectsEscapingLinks() throws {
        let (_, kit) = try fixture()
        try GPTKSource.validateLib(kit.lib)
        let link = kit.lib.appendingPathComponent("external/D3DMetal.framework/D3DMetal")
        try fm.removeItem(at: link)
        let outside = try write("outside", "outside")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertThrowsError(try GPTKSource.validateLib(kit.lib))
    }

    func testUnsafeVersionMetadataCannotBecomeAPath() {
        for version in ["", ".", "..", "../../other", "4/../../other", "4\n"] { XCTAssertFalse(FileSafety.isSafeComponent(version)) }
        XCTAssertTrue(FileSafety.isSafeComponent("4.0b2"))
    }

    func testRemovalCannotUseASiblingLibraryPrefix() throws {
        let external = try write("keep", "Toolkits-other/4.0/file")
        let kit = Toolkit(version: "4.0", lib: external.deletingLastPathComponent(), importedAt: Date(), minimumOS: nil, sourceName: nil)
        XCTAssertThrowsError(try ToolkitLibrary.remove(kit, directory: root.appendingPathComponent("Toolkits")))
        XCTAssertTrue(fm.fileExists(atPath: external.path))
    }

    func testMinimumOSComparisonIncludesMinorAndPatchVersions() {
        let running = OperatingSystemVersion(majorVersion: 26, minorVersion: 2, patchVersion: 0)
        XCTAssertNil(Toolkit.compatibilityIssue(version: "4.0b2", minimumOS: "14.0", running: running))
        XCTAssertNil(Toolkit.compatibilityIssue(version: "4.0b2", minimumOS: "26.2", running: running))
        XCTAssertNotNil(Toolkit.compatibilityIssue(version: "4.0b2", minimumOS: "26.2.1", running: running))
        XCTAssertNotNil(Toolkit.compatibilityIssue(version: "4.0b2", minimumOS: "27.0", running: running))
        XCTAssertNotNil(Toolkit.compatibilityIssue(version: "4.0b2", minimumOS: "26..2", running: running))
    }

    func testVersionAndMinimumOSCanComeFromDifferentPlists() throws {
        let lib = root.appendingPathComponent("lib")
        let resources = lib.appendingPathComponent("external/D3DMetal.framework/Versions/A/Resources")
        try plist(["CFBundleShortVersionString": "4.0b2"], at: resources.appendingPathComponent("Info.plist"))
        try plist(["LSMinimumSystemVersion": "14.0"], at: resources.appendingPathComponent("version.plist"))
        XCTAssertEqual(D3DMetalInfo.read(inLib: lib).minimumOS, "14.0")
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

    func testFileBackupRestoresContentsPermissionsAndAbsentFiles() throws {
        let existing = try write("old", "existing")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: existing.path)
        let new = root.appendingPathComponent("new")
        let backup = try FileBackup()
        try backup.capture(existing)
        try backup.capture(new)
        try Data("new".utf8).write(to: existing)
        try Data().write(to: new)
        XCTAssertTrue(backup.restore().isEmpty)
        XCTAssertEqual(try String(contentsOf: existing), "old")
        XCTAssertTrue(fm.isExecutableFile(atPath: existing.path))
        XCTAssertFalse(fm.fileExists(atPath: new.path))
    }

    func testQuarantineRemovalIsCheckedAndCanBeRolledBack() throws {
        let child = try write("payload", "bundle/file")
        let bundle = child.deletingLastPathComponent()
        try quarantine(bundle)
        try quarantine(child)
        let backup = try FileBackup()
        XCTAssertEqual(try Quarantine.strip(under: bundle, backup: backup), 2)
        XCTAssertTrue(backup.restore().isEmpty)
        XCTAssertGreaterThan(getxattr(bundle.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW), 0)
        XCTAssertThrowsError(try Quarantine.strip(under: root.appendingPathComponent("missing")))
    }

    func testOperationLockRejectsConcurrentMutationAndUnlocks() throws {
        let lock = try OperationLock(directory: root)
        XCTAssertThrowsError(try OperationLock(directory: root))
        lock.unlock()
        XCTAssertNoThrow(try OperationLock(directory: root))
    }

    func testFailedResealRestoresConfigAndOriginalSignatureFiles() throws {
        let (app, _) = try fixture()
        let beforeConfig = try Data(contentsOf: app.globalConfig)
        let main = try app.executableURL()
        let beforeExecutable = try Data(contentsOf: main)
        let resources = app.url.appendingPathComponent("Contents/_CodeSignature/CodeResources")
        let beforeResources = try Data(contentsOf: resources)
        // codesign rejects Finder metadata in a bundle. This forces a real failure after
        // settings were written without injecting a fake command runner into production code.
        let bad = try write("resource", "CrossOver.app/Contents/Resources/bad")
        let finderInfo = Data(repeating: 1, count: 32)
        let status = finderInfo.withUnsafeBytes { setxattr(bad.path, "com.apple.FinderInfo", $0.baseAddress, 32, 0, 0) }
        XCTAssertEqual(status, 0)
        XCTAssertThrowsError(try AppSettings.apply([("MTL_HUD_ENABLED", "1")], to: app))
        XCTAssertEqual(try Data(contentsOf: app.globalConfig), beforeConfig)
        XCTAssertEqual(try Data(contentsOf: main), beforeExecutable)
        XCTAssertEqual(try Data(contentsOf: resources), beforeResources)
        XCTAssertFalse(fm.fileExists(atPath: app.globalConfig.appendingPathExtension("gptkpatcher.bak").path))
    }

    func testAForceQuitPatchIsPutRightByTheNextOne() throws {
        let (app, kit) = try fixture()
        let first = try PatchJob(request: request(app, kit), log: { _ in }).run()
        let patched = try CrossOverBundle(url: first)
        let gptk = try patched.gptkDirectory()
        let previous = gptk.deletingLastPathComponent().appendingPathComponent(".apple_gptk.previous")
        let staged = gptk.deletingLastPathComponent().appendingPathComponent(".apple_gptk.new")
        // Force quit after the swap: the finished GPTK is set aside and an unfinished one is in use.
        try fm.moveItem(at: gptk, to: previous)
        try Data("finished".utf8).write(to: previous.appendingPathComponent("marker"))
        try fm.copyItem(at: kit.lib, to: gptk)
        try fm.createDirectory(at: staged, withIntermediateDirectories: false)
        // Even a patch that leaves GPTK alone puts it right.
        let build = try moltenVKBuild()
        let result = try PatchJob(request: request(patched, nil, mode: .inPlace, moltenVK: build), log: { _ in }).run()
        let after = try CrossOverBundle(url: result).gptkDirectory()
        XCTAssertEqual(try String(contentsOf: after.appendingPathComponent("marker"), encoding: .utf8), "finished")
        let folder = after.deletingLastPathComponent()
        for name in [previous.lastPathComponent, staged.lastPathComponent] {
            XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent(name).path), name)
        }
        XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent("apple_gptk.stock").path))
        try assertSigned(result)
    }

    func testAChildInheritingOutputDoesNotHoldTheCommandOpen() throws {
        let start = Date()
        let result = try Shell.run("/bin/sh", ["-c", "sleep 2 & printf done"], timeout: 5)
        XCTAssertEqual(result.stdout, "done")
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
    }

    @MainActor
    func testTallPageScrollsToFooterAndShrinksAgain() throws {
        let engine = PatchEngine(bottles: [])
        engine.destination = .crossOver
        engine.unpackError = String(repeating: "Could not unpack this file.\n", count: 200)
        let view = NSHostingView(rootView: ContentView(engine: engine, loadsData: false))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 400),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        window.center()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.45))
        window.displayIfNeeded()
        let visible = try XCTUnwrap(window.screen).visibleFrame
        XCTAssertEqual(window.frame.height, visible.height, accuracy: 1)
        XCTAssertEqual(window.frame.minY, visible.minY, accuracy: 1)

        func scrollView(in parent: NSView) -> NSScrollView? {
            if let scroll = parent as? NSScrollView { return scroll }
            return parent.subviews.lazy.compactMap { scrollView(in: $0) }.first
        }
        let scroll = try XCTUnwrap(scrollView(in: view))
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertGreaterThan(document.bounds.height, scroll.contentSize.height)
        document.scroll(NSPoint(x: 0, y: document.bounds.maxY))
        XCTAssertEqual(scroll.documentVisibleRect.maxY, document.bounds.maxY, accuracy: 1)

        engine.destination = nil
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.45))
        XCTAssertEqual(window.contentLayoutRect.height, view.fittingSize.height - view.safeAreaInsets.top, accuracy: 1)
        XCTAssertLessThan(window.frame.height, visible.height)
    }

    @MainActor
    func testWindowStatesRenderAtUsableSizes() async throws {
        let (app, kit) = try fixture()
        let conf = try write("[EnvironmentVariables]\n", "demo/cxbottle.conf")
        let engine = PatchEngine(bottles: [.init(name: "Demo", conf: conf)])
        engine.destination = .crossOver
        engine.setCrossOver(app.url)
        engine.selectedToolkit = kit
        engine.toolkits = [kit]
        engine.useTemporaryOutputFolder(root)
        engine.patchedApps = (0..<12).map {
            PatchedApp(url: root.appendingPathComponent("CrossOver Patched \($0).app"), name: "CrossOver", gptkVersion: "4.0b2", patchedAt: nil)
        }
        let failure = Failure(title: "Couldn't patch CrossOver", message: "Could not remove download metadata from a file in CrossOver. Check that you own the app and can write to it. Recovery files are available in the location shown in Details.")
        // The success state lists what the app carries, so it needs a receipt to read. Writing one
        // is enough; running a whole patch here would only test the patch again.
        let patched = app.url
        try Data("""
            {"tool": "GPTKPatcher test", "date": "2026-01-01T00:00:00Z", "sourceCrossOver": "/x",
             "sourceCrossOverVersion": "26.2", "gptkD3DMetalVersion": "4.0b2", "dxmtVersion": "0.80",
             "moltenVKBuild": "standard", "environment": {}}
            """.utf8).write(to: patched.appendingPathComponent(PatchedAppRegistry.receiptPath))
        let states: [(String, Phase)] = [("ready", .idle), ("with-builds", .idle), ("override", .idle), ("signing", .running(.signing)), ("error", .failed(failure)), ("success", .done(patched)), ("first-launch", .idle)]
        for (name, phase) in states {
            engine.phase = phase
            // The extra rows always show, so this case is ready with both builds chosen.
            if name == "with-builds" {
                engine.selectedDXMT = try dxmtBuild("0.80")
                engine.selectMoltenVK(try moltenVKBuild())
            }
            try CXConfig.set(D3DMetalOverrides.key, to: name == "override" ? "/old/D3DMetal" : nil, in: conf)
            engine.refreshFrameworkOverrides()
            if name == "first-launch" {
                try quarantine(app.url, value: "0083;1234;Safari;")
                engine.setCrossOver(app.url)
            }
            for scheme in [ColorScheme.light, .dark] {
                let view = NSHostingView(rootView: ContentView(engine: engine, loadsData: false).environment(\.colorScheme, scheme))
                view.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
                let size = view.fittingSize
                XCTAssertEqual(size.width, 720)
                // Worst case is everything showing at once: copy mode with a full patched list.
                // The floor is a 13-inch Mac at its default 1440x900, which leaves about 847
                // points of window height under the menu bar and title bar.
XCTAssertLessThan(size.height, 840, "\(name) exceeds a typical laptop display height")
                view.frame = NSRect(origin: .zero, size: size)
                let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
                window.appearance = view.appearance
                window.contentView = view
                view.layoutSubtreeIfNeeded()
                if ProcessInfo.processInfo.environment["GPTKPATCHER_SNAPSHOT_DIR"] != nil {
                    window.orderFront(nil)
                    try await Task.sleep(for: .milliseconds(150))
                }
                window.displayIfNeeded()
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                if let directory = ProcessInfo.processInfo.environment["GPTKPATCHER_SNAPSHOT_DIR"] {
                    let folder = URL(fileURLWithPath: directory)
                    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                    let context = try XCTUnwrap(CGContext(data: nil, width: bitmap.pixelsWide, height: bitmap.pixelsHigh,
                        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                    let bounds = CGRect(x: 0, y: 0, width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
                    context.setFillColor(CGColor(gray: scheme == .light ? 0.93 : 0.16, alpha: 1))
                    context.fill(bounds)
                    context.draw(try XCTUnwrap(bitmap.cgImage), in: bounds)
                    let finalBitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
                    try XCTUnwrap(finalBitmap.representation(using: .png, properties: [:]))
                        .write(to: folder.appendingPathComponent("\(name)-\(scheme == .light ? "light" : "dark").png"))
                }
                window.orderOut(nil)
                window.contentView = nil
            }
        }
    }

    func testProcessTimeoutStopsTheChild() throws {
        let start = Date()
        XCTAssertThrowsError(try Shell.run("/bin/sleep", ["20"], timeout: 0.1))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testProcessCancellationPropagates() throws {
        let token = CancellationToken()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { token.cancel() }
        XCTAssertThrowsError(try Shell.check("/bin/sleep", ["20"], token: token)) { XCTAssertTrue($0 is CancellationError) }
    }

    @MainActor
    func testBusyEngineRejectsInputsAndAnotherPatch() async throws {
        let (app, kit) = try fixture()
        let engine = PatchEngine(bottles: [])
        engine.setCrossOver(app.url)
        engine.selectedToolkit = kit
        XCTAssertTrue(engine.isReady)
        engine.phase = .running(.installing)
        XCTAssertFalse(engine.isReady)
        XCTAssertFalse(engine.route(root.appendingPathComponent("other.app")))
        engine.importToolkit(from: root.appendingPathComponent("ignored.dmg"))
        XCTAssertFalse(engine.isImporting)
        engine.patch()
        XCTAssertEqual(engine.phase, .running(.installing))
    }

    func testImportUsesAnIsolatedLibraryAndUnmountsItsImage() throws {
        let (_, kit) = try fixture()
        let image = root.appendingPathComponent("toolkit.dmg")
        try Shell.check("/usr/bin/hdiutil", ["create", "-srcfolder", kit.lib.path, "-volname", "GPTKPatcherTest", "-format", "UDZO", image.path])
        let imported = try ToolkitLibrary.importImage(image, directory: root.appendingPathComponent("Library"), log: { _ in })
        XCTAssertEqual(imported.version, "4.0b2")
        try GPTKSource.validateLib(imported.lib)
        XCTAssertEqual(ToolkitLibrary.list(directory: root.appendingPathComponent("Library")).count, 1)
        let mounts = try Shell.check("/usr/bin/hdiutil", ["info", "-plist"])
        XCTAssertFalse(mounts.stdout.contains(image.path))
    }

    func testRepairFixesAnOlderPatchWithoutChangingItsToolkitOrSettings() throws {
        let (app, kit) = try fixture()
        let result = try PatchJob(request: request(app, kit), log: { _ in }).run()
        let patched = try CrossOverBundle(url: result)
        try CXConfig.set("MTL_HUD_ENABLED", to: "0", in: patched.globalConfig)
        let invalid = try Shell.run("/usr/bin/codesign", ["--verify", "--strict", result.path])
        XCTAssertNotEqual(invalid.status, 0)
        let before = try Data(contentsOf: patched.globalConfig)
        try AppSigning.repair(patched, log: { _ in })
        try assertSigned(result)
        XCTAssertEqual(try Data(contentsOf: patched.globalConfig), before)
        XCTAssertEqual(patched.installedD3DMetalVersion, kit.version)
        XCTAssertThrowsError(try AppSigning.repair(app, log: { _ in }))
    }

    /// Opt-in integration check: the paths point to disposable stock downloads and a read-only
    /// toolkit. No app is launched, no bottle is used, and no result is added to the user's registry.
    func testOfficialCrossOverBundle() throws {
        let env = ProcessInfo.processInfo.environment
        guard let source = env["GPTKPATCHER_TEST_CROSSOVER"], let library = env["GPTKPATCHER_TEST_TOOLKIT"] else {
            throw XCTSkip("Set GPTKPATCHER_TEST_CROSSOVER and GPTKPATCHER_TEST_TOOLKIT for the official-bundle check.")
        }
        let app = try CrossOverBundle(url: URL(fileURLWithPath: source))
        let lib = URL(fileURLWithPath: library)
        let info = D3DMetalInfo.read(inLib: lib)
        let kit = Toolkit(version: try XCTUnwrap(info.version), lib: lib, importedAt: Date(), minimumOS: info.minimumOS, sourceName: nil)
        let before = try Data(contentsOf: app.globalConfig)
        let job = request(app, kit, graphics: GraphicsSettings())
        let result = try PatchJob(request: job, log: { print($0) }).run()
        // Only the DLSS lines an earlier version of this app forced on may have gone.
        func withoutForcedDLSS(_ text: String) -> [String] {
            text.components(separatedBy: .newlines).filter { line in !AppSettings.legacyDLSSKeys.contains { line.contains("\"\($0)\"") } }
        }
        let resultConf = try CrossOverBundle(url: result).globalConfig
        XCTAssertEqual(withoutForcedDLSS(try String(contentsOf: resultConf, encoding: .utf8)),
                       withoutForcedDLSS(String(decoding: before, as: UTF8.self)))
        let original = app.globalConfig.appendingPathExtension("gptkpatcher.bak")
        for key in AppSettings.legacyDLSSKeys where FileSafety.exists(original) && CXConfig.rawValue(of: key, in: original) == nil {
            XCTAssertNil(CXConfig.value(of: key, in: resultConf), key)
        }
        try assertSigned(result)
        try assertSigned(app.url)
        XCTAssertEqual(try Data(contentsOf: app.globalConfig), before)
        try AppSettings.apply([("MTL_HUD_ENABLED", "0")], to: CrossOverBundle(url: result))
        try assertSigned(result)
        let patched = try CrossOverBundle(url: result)
        XCTAssertEqual(patched.version, app.version)
        let beforeLib = try app.gptkDirectory(), afterLib = try patched.gptkDirectory()
        let beforeArch = Set(MoltenVKLibrary.architectures(of: beforeLib.appendingPathComponent(D3DMetalSafety.framework)))
        let afterArch = Set(MoltenVKLibrary.architectures(of: afterLib.appendingPathComponent(D3DMetalSafety.framework)))
        XCTAssertTrue(beforeArch.isSubset(of: afterArch))
        for sub in ["wine/aarch64-windows", "wine/aarch64-unix"] {
            for name in (try? fm.contentsOfDirectory(atPath: beforeLib.appendingPathComponent(sub).path)) ?? [] {
                XCTAssertTrue(fm.fileExists(atPath: afterLib.appendingPathComponent(sub).appendingPathComponent(name).path), name)
            }
        }
        let repatched = try PatchJob(request: request(patched, kit, mode: .inPlace, graphics: GraphicsSettings()), log: { print($0) }).run()
        try assertSigned(repatched)
        if let output = env["GPTKPATCHER_TEST_OUTPUT"] {
            // Retain an explicitly requested integration artifact for manual launch checks.
            try fm.copyItem(at: repatched, to: URL(fileURLWithPath: output))
        }
    }
}

extension StabilityTests {
    /// NotProton is recognised by its support folder, which is what decides whether the window
    /// says anything about it. A Mac without NotProton must never see that notice.
    func testNotProtonIsRecognisedByItsSupportFolder() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("notproton-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("Library/Application Support/notproton")

        XCTAssertFalse(NotProton.hasSupportFolder(at: support), "nothing is installed yet")

        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        XCTAssertTrue(NotProton.hasSupportFolder(at: support), "the support folder is the signal")

        // A file of that name is not an installation, so a stray download cannot trigger it.
        try FileManager.default.removeItem(at: support)
        XCTAssertTrue(FileManager.default.createFile(atPath: support.path, contents: Data()))
        XCTAssertFalse(NotProton.hasSupportFolder(at: support), "a file is not an installation")
    }
}

extension StabilityTests {
    /// The window says different things depending on whether NotProton has a CrossOver linked,
    /// so the build list has to be read correctly. A runner carrying a `+` was assembled from
    /// variants over a base and is not a build of its own.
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
}

extension StabilityTests {
    /// A stand-in CrossOver holding only what NotProton looks at: the name, and the Wine loader
    /// it fingerprints to tell builds apart.
    private func makeNotProtonCandidate(_ name: String, loader: String, in root: URL) throws -> URL {
        let app = root.appendingPathComponent("\(name).app")
        let unix = app.appendingPathComponent("Contents/SharedSupport/CrossOver/lib/wine/x86_64-unix")
        try FileManager.default.createDirectory(at: unix, withIntermediateDirectories: true)
        try Data(loader.utf8).write(to: unix.appendingPathComponent("wine"))
        return app.resolvingSymlinksInPath()
    }

    /// NotProton lists one CrossOver per build and the first in its order wins, so a renamed
    /// duplicate beside its original is never the one it copies from. Patching the duplicate
    /// would change nothing, which is what the window has to catch before the patch.
    func testADuplicateBesideItsOriginalIsNotTheOneNotProtonUses() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("np-apps-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let original = try makeNotProtonCandidate("CrossOver", loader: "build-26.3", in: root)
        let duplicate = try makeNotProtonCandidate("CrossOver (GPTK 4.0b3)", loader: "build-26.3", in: root)
        let preview = try makeNotProtonCandidate("CrossOver Preview", loader: "build-27", in: root)
        // Not CrossOver by name, and not CrossOver inside: neither is a candidate.
        try fm.createDirectory(at: root.appendingPathComponent("Steam.app"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("CrossOver Notes.app"), withIntermediateDirectories: true)

        // Preview builds first, then by name: the order its Status pane lists them in.
        XCTAssertEqual(NotProton.discovered(in: [root]).map(\.lastPathComponent),
                       ["CrossOver Preview.app", "CrossOver.app", "CrossOver (GPTK 4.0b3).app"])

        // Same build: the original's shorter name sorts first, so it is the one NotProton
        // copies from, and the only one of the pair offered for patching (NotProtonNot/NotProton#279).
        let runners = root.appendingPathComponent("runners")
        for (name, original) in [("26.3", "build-26.3"), ("27", "build-27")] {
            let wine = runners.appendingPathComponent("crossover-\(name)/CrossOver/lib/wine/x86_64-unix/wine")
            try fm.createDirectory(at: wine.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(original.utf8).write(to: wine)
        }
        XCTAssertEqual(NotProton.linkedApps(in: [root], runners: runners).map(\.path), [preview.path, original.path])
        XCTAssertFalse(NotProton.linkedApps(in: [root], runners: runners).contains { $0.path == duplicate.path })
        XCTAssertEqual(NotProton.linkedApps(in: [root], runners: root.appendingPathComponent("none")), [], "nothing set up yet")

        // One added to NotProton by hand comes first, whatever it is called and wherever it is.
        let elsewhere = root.appendingPathComponent("elsewhere")
        let byHand = try makeNotProtonCandidate("Games", loader: "build-26.3", in: elsewhere)
        XCTAssertEqual(NotProton.linkedApps(in: [root], manual: [byHand, original], runners: runners).map(\.path), [byHand.path, preview.path])
    }

    /// A runner as NotProton leaves it: its own loader, with the original kept beside it.
    private func runner(_ name: String, original: String = "loader") throws -> URL {
        let wine = "runners/crossover-\(name)/CrossOver/lib/wine/x86_64-unix/wine"
        _ = try write("notproton's", wine)
        _ = try write(original, wine + ".notproton-orig")
        try fm.createDirectory(at: root.appendingPathComponent("runners/crossover-\(name)/CrossOver/lib64"), withIntermediateDirectories: true)
        return root.appendingPathComponent("runners/crossover-\(name)/CrossOver")
    }

    /// Patching other layers under NotProton still gives its copy the app's GPTK, so a newer GPTK
    /// there is caught before the app changes, and approving it on the command line lets it through.
    func testANewerNotProtonToolkitStopsAPatchWithoutAToolkitBeforeAnythingChanges() throws {
        let (app, kit) = try fixture()
        let patched = try CrossOverBundle(url: PatchJob(request: request(app, kit, mode: .inPlace), log: { _ in }).run())
        let copy = try runner(patched.build)
        try payload(at: copy.appendingPathComponent("lib64/apple_gptk"), version: "4.0b4")
        var job = request(patched, nil, mode: .inPlace, dxmt: try dxmtBuild("0.80"))
        job.forNotProton = true
        job.notProtonRunners = root.appendingPathComponent("runners")
        XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }).run()) { error in
            XCTAssertTrue(error.localizedDescription.contains("NotProton’s copy was left unchanged"), error.localizedDescription)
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

    /// NotProton clones a runner for games that use a plugin and only builds the clone again when
    /// its own files change, so one left behind would keep the old patch.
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
        defer { game.terminate(); game.waitUntilExit() }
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

    /// Metal 4 sits beside the cap in the variables, and Default takes it out again.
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
        let standard = try XCTUnwrap(MoltenVKLibrary.known(for: "MoltenVK-standard-v1.4.3")).settings
        let vulkan = LaunchOptions.settingUpMoltenVK(in: "D3DM_MAX_FPS=60 %command%", settings: standard, argument: "+r_renderapi 1")
        XCTAssertEqual(vulkan, "NOTPROTON_ENV_MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS=1 D3DM_MAX_FPS=60 %command% +r_renderapi 1",
                       "Doom and Wolfenstein need argument buffers only")
        XCTAssertEqual(LaunchOptions.settingUpMoltenVK(in: vulkan, settings: standard, argument: "+r_renderapi 1"), vulkan, "twice changes nothing")
        let detroit = try XCTUnwrap(MoltenVKLibrary.known(for: "MoltenVK-Detroit")).settings
        XCTAssertEqual(LaunchOptions.moltenVKVariables(detroit).map(\.name),
                       ["NOTPROTON_ENV_MVK_CONFIG_SHADER_COMPRESSION_ALGORITHM", "NOTPROTON_ENV_MVK_CONFIG_SHOULD_MAXIMIZE_CONCURRENT_COMPILATION",
                        "NOTPROTON_ENV_MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS"], "Detroit keeps its shader cache settings")
        XCTAssertEqual(LaunchOptions.adding("+r_renderapi 1", to: ""), "+r_renderapi 1")
        XCTAssertEqual(LaunchOptions.adding("+r_renderapi 1", to: "D3DM_MAX_FPS=60 %command%"), "D3DM_MAX_FPS=60 %command% +r_renderapi 1")
        XCTAssertEqual(LaunchOptions.adding("+r_renderapi 1", to: "+r_renderAPI 1 -x"), "+r_renderAPI 1 -x", "already there")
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

    @MainActor func testABottleStillClosingIsToldApartFromOneLeftBehind() throws {
        let (app, _) = try fixture()
        func process(_ path: String, _ seconds: Int) -> BottleEnv.AppProcess {
            BottleEnv.AppProcess(pid: 1, name: String(path.split(separator: "\\").last!), seconds: seconds)
        }
        func failure(_ running: [BottleEnv.AppProcess]) -> Error? {
            do { try app.explainRunning(running); return nil } catch { return error }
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

    /// Quitting asks first and ends a process that ignores the request.
    func testEndingProcessesAsksThenForces() throws {
        let polite = Process(), stubborn = Process()
        polite.executableURL = URL(fileURLWithPath: "/bin/sleep"); polite.arguments = ["60"]
        stubborn.executableURL = URL(fileURLWithPath: "/usr/bin/perl"); stubborn.arguments = ["-e", #"$SIG{TERM} = "IGNORE"; sleep 60"#]
        try polite.run(); try stubborn.run()
        Thread.sleep(forTimeInterval: 0.5) // let them start
        BottleEnv.end([polite.processIdentifier, stubborn.processIdentifier])
        polite.waitUntilExit(); stubborn.waitUntilExit()
        XCTAssertEqual(polite.terminationReason, .uncaughtSignal)
        XCTAssertEqual(polite.terminationStatus, SIGTERM)
        XCTAssertEqual(stubborn.terminationStatus, SIGKILL)
    }

    /// A CrossOver without the DXMT folder skips DXMT, so nothing should claim it went in.
    func testASkippedDXMTIsNotRecordedAsInstalled() throws {
        let (app, kit) = try fixture()
        try fm.removeItem(at: app.sharedSupport.appendingPathComponent("lib/dxmt"))
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", app.url.path])
        let result = try PatchJob(request: request(app, kit, dxmt: dxmtBuild("0.80")), log: { _ in }).run()
        let receipt = try XCTUnwrap(PatchReceipt.read(result.appendingPathComponent(PatchedAppRegistry.receiptPath)))
        XCTAssertNil(receipt.dxmtVersion)
        XCTAssertFalse(result.lastPathComponent.contains("DXMT"), result.lastPathComponent)
    }

    @MainActor func testMoltenVKSetupIsReadWhateverOrderTheOptionsAreIn() throws {
        defer { UserDefaults.standard.removeObject(forKey: "destination") }
        let engine = PatchEngine(bottles: [])
        let build = try XCTUnwrap(MoltenVKLibrary.known(for: "standard"))
        let doom = Steam.Game(id: "379720", name: "DOOM")
        engine.steamGames = [doom]
        let setUp = LaunchOptions.settingUpMoltenVK(in: "", settings: build.settings, argument: "+r_renderapi 1")
        engine.steamLaunchOptions = [doom.id: FrameCap.apply(30, to: setUp)]
        XCTAssertTrue(engine.moltenVKIsSetUp(game: doom, for: build), "a cap added afterwards goes in front")
        engine.steamLaunchOptions = [doom.id: "%command% +r_renderapi 1"]
        XCTAssertFalse(engine.moltenVKIsSetUp(game: doom, for: build))
    }

    @MainActor func testOnlyAnInPlacePatchPointsAtAppManagement() {
        let denied = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteNoPermission.rawValue)
        let target = URL(fileURLWithPath: "/Volumes/Games/CrossOver copy.app")
        XCTAssertTrue(PatchEngine.failure(for: denied, destination: target, inPlace: true).needsPermission)
        let copy = PatchEngine.failure(for: denied, destination: target, inPlace: false)
        XCTAssertFalse(copy.needsPermission)
        XCTAssertFalse(copy.message.contains("App Management"))
    }
}

// MARK: - DXVK and KosmicKrisp

extension StabilityTests {
    /// The start of a Windows DLL: the MZ header pointing past a DOS stub, then a marker.
    private func dll(_ marker: String, builtin: Bool = false) -> Data {
        var data = Data(count: 0x100)
        data[0] = 0x4D; data[1] = 0x5A; data[0x3C] = 0x80
        data.replaceSubrange(0x4E..<0x5E, with: Data("This program can".utf8))
        if builtin { data.replaceSubrange(0x40..<0x50, with: DXVKLibrary.builtinMark) }
        return data + Data(marker.utf8)
    }

    /// A release archive laid out as `files` says, under a top folder named after it.
    private func release(_ name: String, _ files: [String: Data]) throws -> URL {
        let folder = root.appendingPathComponent("releases/\(name)")
        for (path, data) in files {
            let url = folder.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let out = root.appendingPathComponent("\(name).tar.gz")
        try Shell.check("/usr/bin/tar", ["-czf", out.path, "-C", folder.deletingLastPathComponent().path, name])
        return out
    }

    private var version1: String { "DxvkInstance::createInstance: Failed to create Vulkan 1.1 instance" }

    private func dxvkLibrary() -> URL { root.appendingPathComponent("dxvk-library") }

    private func addStockDXVK(to app: CrossOverBundle) throws {
        for arch in ["x86_64-windows", "i386-windows"] {
            for file in ["d3d9.dll", "d3d10.dll", "d3d10_1.dll", "d3d10core.dll", "d3d11.dll"] {
                _ = try write("stock-\(arch)-\(file)", "CrossOver.app/Contents/SharedSupport/CrossOver/lib/dxvk/\(arch)/\(file)")
            }
        }
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", app.url.path])
    }

    private func dxvkDir(_ app: URL) -> URL { app.appendingPathComponent("Contents/SharedSupport/CrossOver/lib/dxvk") }

    func testDXVKReleasesAreStoredTheWayCrossOverLoadsThem() throws {
        // Upstream 2.x and later: x64 and x32, its own dxgi, nothing marked for Wine.
        let upstream = try DXVKLibrary.importArchive(try release("dxvk-3.1.1", [
            "x64/d3d11.dll": dll("Vulkan 1.3"), "x64/dxgi.dll": dll("dxgi"), "x64/d3d9.dll": dll("d3d9"),
            "x32/d3d11.dll": dll("Vulkan 1.3"), "x32/dxgi.dll": dll("dxgi"),
        ]), directory: dxvkLibrary()) { _ in }
        XCTAssertFalse(upstream.runsOnMoltenVK)
        XCTAssertEqual(upstream.displayName, "DXVK 3.1.1")
        for file in ["x86_64-windows/d3d11.dll", "x86_64-windows/dxgi.dll", "x86_64-windows/d3d9.dll", "i386-windows/dxgi.dll"] {
            let data = try Data(contentsOf: upstream.path.appendingPathComponent(file))
            XCTAssertEqual(data[0x40..<0x50], DXVKLibrary.builtinMark, "\(file) is marked so Wine loads it")
            XCTAssertEqual(data.prefix(0x40), dll("").prefix(0x40), "\(file): the header itself is untouched")
        }

        // A 1.x fork nested one folder deeper, with a dxgi.dll and a ddraw.dll that stay out.
        let sarek = try DXVKLibrary.importArchive(try release("dxvk-sarek-1.14.1", [
            "build/x64/d3d11.dll": dll(version1), "build/x64/dxgi.dll": dll("dxgi"),
            "build/x32/d3d11.dll": dll(version1), "build/x32/ddraw.dll": dll("ddraw"),
        ]), directory: dxvkLibrary()) { _ in }
        XCTAssertTrue(sarek.runsOnMoltenVK)
        XCTAssertEqual(sarek.displayName, "DXVK-Sarek 1.14.1")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: sarek.path.appendingPathComponent("x86_64-windows").path), ["d3d11.dll"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: sarek.path.appendingPathComponent("i386-windows").path), ["d3d11.dll"])

        // Already marked, as Gcenx's -builtin archives are: left exactly as it came.
        let marked = dll(version1, builtin: true)
        let gcenx = try DXVKLibrary.importArchive(try release("dxvk-macOS-async-v1.10.3-20230507-repack-builtin", [
            "x86_64-windows/d3d11.dll": marked,
        ]), directory: dxvkLibrary()) { _ in }
        XCTAssertEqual(gcenx.displayName, "DXVK-macOS 1.10.3")
        XCTAssertEqual(try Data(contentsOf: gcenx.path.appendingPathComponent("x86_64-windows/d3d11.dll")), marked)
        XCTAssertEqual(Set(DXVKLibrary.list(directory: dxvkLibrary()).map(\.name)),
                       ["dxvk-3.1.1", "dxvk-sarek-1.14.1", "dxvk-macOS-async-v1.10.3-20230507-repack-builtin"])

        XCTAssertThrowsError(try DXVKLibrary.importArchive(try release("not-dxvk", ["readme.txt": Data()]),
                                                           directory: dxvkLibrary()) { _ in })
    }

    func testADXVK1BuildKeepsTheStockFilesItLeavesOut() throws {
        let (app, _) = try fixture()
        try addStockDXVK(to: app)
        let build = try DXVKLibrary.importArchive(try release("dxvk-macOS-async-v1.10.3-20230507-repack-builtin", [
            "x86_64-windows/d3d11.dll": dll(version1, builtin: true), "x86_64-windows/d3d10core.dll": dll("core", builtin: true),
        ]), directory: dxvkLibrary()) { _ in }
        var job = request(app, nil)
        job.dxvk = build
        let result = try PatchJob(request: job, log: { _ in }).run()
        try assertSigned(result)
        let dir = dxvkDir(result)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("x86_64-windows/d3d11.dll")), dll(version1, builtin: true))
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("x86_64-windows/d3d9.dll"), encoding: .utf8),
                       "stock-x86_64-windows-d3d9.dll", "Gcenx leaves d3d9 out; CrossOver's stays")
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("i386-windows/d3d11.dll"), encoding: .utf8),
                       "stock-i386-windows-d3d11.dll", "an architecture the build lacks is kept whole")
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("x86_64-windows/dxgi.dll").path))
        XCTAssertEqual(try String(contentsOf: dir.deletingLastPathComponent().appendingPathComponent("dxvk.stock/x86_64-windows/d3d11.dll"),
                                  encoding: .utf8), "stock-x86_64-windows-d3d11.dll")
        let receipt = try XCTUnwrap(PatchReceipt.read(result.appendingPathComponent(PatchedAppRegistry.receiptPath)))
        XCTAssertEqual(receipt.dxvkBuild, build.name)
        XCTAssertEqual(try CrossOverBundle(url: result).installedDXVKVersion, nil, "a fake DLL carries no tag")
    }

    /// A KosmicKrisp build as the library keeps it, and the loader and switch the app ships.
    private func kosmicKrisp() throws -> (KosmicKrispBuild, URL) {
        let source = root.appendingPathComponent("kk-source")
        try fm.createDirectory(at: source.appendingPathComponent("lib"), withIntermediateDirectories: true)
        let driver = source.appendingPathComponent(KosmicKrispLibrary.driverName)
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: driver)
        try Data("compiler".utf8).write(to: source.appendingPathComponent("lib/libSPIRV-Tools.dylib"))
        try Data("their loader".utf8).write(to: source.appendingPathComponent(KosmicKrispLibrary.loaderName))
        let support = root.appendingPathComponent("kk-support")
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try Data("our loader".utf8).write(to: support.appendingPathComponent(KosmicKrispLibrary.loaderName))
        try Data("switch".utf8).write(to: support.appendingPathComponent(MoltenVKLibrary.dylibName))
        // No probe in the support folder: a stand-in driver cannot be started on the GPU.
        let build = try KosmicKrispLibrary.importBuild(source, directory: root.appendingPathComponent("kk-library"),
                                                       support: support) { _ in }
        return (build, support)
    }

    func testADXVK2BuildNeedsKosmicKrispAndLeavesTheOld1xFilesOut() throws {
        let (app, _) = try fixture()
        try addStockDXVK(to: app)
        let build = try DXVKLibrary.importArchive(try release("dxvk-3.1.1", [
            "x64/d3d11.dll": dll("Vulkan 1.3"), "x64/dxgi.dll": dll("dxgi"),
        ]), directory: dxvkLibrary()) { _ in }
        var job = request(app, nil)
        job.dxvk = build
        XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }).run(), "MoltenVK cannot run it")
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Patched.app").path))

        var (kk, support) = try kosmicKrisp()
        job.kosmicKrispSupport = support
        // Upstream KosmicKrisp has no fillModeNonSolid, and DXVK 2.x will not start without it.
        kk.runsDXVK2 = false
        job.kosmicKrisp = kk
        XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }).run())
        kk.runsDXVK2 = true
        job.kosmicKrisp = kk
        let result = try PatchJob(request: job, log: { _ in }).run()
        let dir = dxvkDir(result).appendingPathComponent("x86_64-windows")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).sorted(), ["d3d11.dll", "dxgi.dll"],
                       "CrossOver's 1.x d3d10.dll would not work with it; Wine's own does")
    }

    func testStockDXVK1103NeedsFillModeEvenThoughItRunsOnMoltenVK() throws {
        let (app, _) = try fixture()
        try addStockDXVK(to: app)
        let dll = dxvkDir(app.url).appendingPathComponent("x86_64-windows/d3d11.dll")
        try Data("cxaddon-1.10.3-1-25-g737aacd\0Failed to create Vulkan 1.1 instance".utf8).write(to: dll)
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", app.url.path])
        XCTAssertFalse(app.hasDXVK2)
        XCTAssertTrue(app.dxvkNeedsFillModeNonSolid)
        var (kk, support) = try kosmicKrisp()
        kk.runsDXVK2 = false
        var job = request(app, nil, mode: .inPlace)
        job.kosmicKrisp = kk
        job.kosmicKrispSupport = support
        XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }).run()) { error in
            XCTAssertTrue(error.localizedDescription.contains("doesn't work with"), error.localizedDescription)
        }
        XCTAssertFalse(app.hasKosmicKrisp)
        try assertSigned(app.url)
    }

    @MainActor
    func testASwappedVulkanDriverSaysWhatItBreaksWithoutBlockingThePatch() throws {
        let (app, _) = try fixture()
        try addStockDXVK(to: app)
        let dll = dxvkDir(app.url).appendingPathComponent("x86_64-windows/d3d11.dll")
        let engine = PatchEngine(bottles: [])
        engine.selectedMoltenVK = MoltenVKLibrary.list().first
        try XCTSkipIf(engine.selectedMoltenVK == nil, "no MoltenVK build in the library")
        for (marker, needsDXVK) in [("cxaddon-1.10.3-1-25-g737aacd\0", true), ("", false)] {
            try Data((marker + "Failed to create Vulkan 1.1 instance").utf8).write(to: dll)
            engine.crossOver = try CrossOverBundle(url: app.url)
            let note = try XCTUnwrap(engine.vulkanNote)
            XCTAssertTrue(note.contains("DXMT"), note)
            XCTAssertEqual(note.contains("DXVK"), needsDXVK, note)
            XCTAssertNil(engine.vulkanIssue)
        }
        for (name, version, needsSarek) in [("dxvk-v1.10.3-async", "1.10.3", true), ("dxvk-sarek-1.14.1", "1.14.1", false)] {
            engine.selectedDXVK = DXVKBuild(name: name, version: version, runsOnMoltenVK: true, path: root, importedAt: Date())
            XCTAssertEqual(engine.vulkanNote?.contains("DXVK-Sarek"), needsSarek, name)
        }
        engine.selectedDXVK = nil
        engine.selectedMoltenVK = nil
        XCTAssertNil(engine.vulkanNote)
    }

    @MainActor
    func testTheWindowSaysWhatIsLeftToDoAndWhatItCannotUse() throws {
        let (app, _) = try fixture()
        let engine = PatchEngine(bottles: [])
        engine.destination = .crossOver
        engine.crossOver = try CrossOverBundle(url: app.url)
        XCTAssertNil(engine.nextStep)
        engine.selectedDXVK = DXVKBuild(name: "dxvk-sarek-1.14.1", version: "1.14.1", runsOnMoltenVK: true, path: root, importedAt: Date())
        XCTAssertTrue(try XCTUnwrap(engine.nextStep).hasPrefix("To use DXVK, choose it in the bottle's Graphics settings"))

        let engineARM = PatchEngine(bottles: [])
        engineARM.selectedMoltenVK = try moltenVKBuild()
        engineARM.crossOver = try CrossOverBundle(url: app.url)
        XCTAssertFalse(try XCTUnwrap(engineARM.vulkanNote).contains("ARM64"))
        try fm.createDirectory(at: app.sharedSupport.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)
        engineARM.crossOver = try CrossOverBundle(url: app.url)
        XCTAssertTrue(try XCTUnwrap(engineARM.nextStep).contains("ARM64"))

        let notes = root.appendingPathComponent("notes.txt")
        try Data("x".utf8).write(to: notes)
        XCTAssertEqual(engine.receive([notes]), 0)
        XCTAssertEqual(engine.unpackError, "notes.txt isn't something this app can use.")
        engine.unpackError = nil
        XCTAssertEqual(engine.receive([]), 0)
        XCTAssertNil(engine.unpackError, "pasting text says nothing")
    }

    /// A stand-in driver for one processor type, stamped as Mesa stamps its builds.
    private func half(_ arch: String, git: String = "738cc953de") throws -> URL {
        let folder = root.appendingPathComponent("kosmickrisp-\(arch)-\(git)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let code = folder.appendingPathComponent("driver.c")
        try "const char *stamp = \"Mesa 27.0.0-devel (git-\(git))\";".write(to: code, atomically: true, encoding: .utf8)
        try Shell.check("/usr/bin/xcrun", ["clang", "-dynamiclib", "-arch", arch, code.path, "-o",
                                           folder.appendingPathComponent(KosmicKrispLibrary.driverName).path])
        return folder
    }

    func testTheTwoHalvesOfAKosmicKrispReleaseBecomeOneBuild() throws {
        for (n, order) in [["x86_64", "arm64"], ["arm64", "x86_64"]].enumerated() {
            let library = root.appendingPathComponent("halves-\(n)")
            func add(_ folder: URL) throws -> KosmicKrispBuild { try KosmicKrispLibrary.importBuild(folder, directory: library, support: nil) { _ in } }
            XCTAssertEqual(try add(half(order[0])).architectures, [order[0]])
            let joined = try add(half(order[1]))
            XCTAssertEqual(joined.architectures, ["x86_64", "arm64"])
            XCTAssertEqual(KosmicKrispLibrary.list(directory: library).count, 1)
            for arch in order {
                let folder = try XCTUnwrap(joined.folder(for: arch))
                XCTAssertEqual(MoltenVKLibrary.architectures(of: folder.appendingPathComponent(KosmicKrispLibrary.driverName)), [arch])
                XCTAssertEqual(try add(half(arch)), KosmicKrispLibrary.list(directory: library)[0], "added again, it is already there")
            }
            XCTAssertEqual(KosmicKrispLibrary.list(directory: library).count, 1)
            XCTAssertEqual(try add(half("arm64", git: "4f071f891d")).architectures, ["arm64"], "another release stays apart")
            XCTAssertEqual(KosmicKrispLibrary.list(directory: library).count, 2)
        }
    }

    @MainActor
    func testKosmicKrispReachesBothKindsOfPreviewBottle() throws {
        let (app, _) = try fixture()
        let cx = app.sharedSupport
        try fm.removeItem(at: cx.appendingPathComponent("lib64/libMoltenVK.dylib"))
        try fm.createDirectory(at: cx.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cx.appendingPathComponent("lib/aarch64"), withIntermediateDirectories: true)
        try fm.copyItem(at: cx.appendingPathComponent("lib/x86_64/libMoltenVK.dylib"), to: cx.appendingPathComponent("lib/aarch64/libMoltenVK.dylib"))
        try Shell.check("/usr/bin/codesign", ["-f", "-s", "-", app.url.path])
        let (_, support) = try kosmicKrisp()
        let library = root.appendingPathComponent("preview-library")
        let armOnly = try KosmicKrispLibrary.importBuild(half("arm64"), directory: library, support: nil) { _ in }
        let intelOnly = try KosmicKrispLibrary.importBuild(half("x86_64", git: "4f071f891d"), directory: library, support: nil) { _ in }

        let engine = PatchEngine(bottles: [])
        engine.crossOver = try CrossOverBundle(url: app.url)
        engine.selectedKosmicKrisp = armOnly
        XCTAssertEqual(engine.vulkanIssue, "This KosmicKrisp build is for ARM64 bottles only. Add its x86_64 build too.")
        engine.selectedKosmicKrisp = intelOnly
        XCTAssertNil(engine.vulkanIssue)
        XCTAssertTrue(try XCTUnwrap(engine.vulkanNote).contains("ARM64 bottles stay on MoltenVK"))
        engine.selectedDXVK = DXVKBuild(name: "dxvk-3.2", version: "3.2", runsOnMoltenVK: false, path: root, importedAt: Date())
        XCTAssertTrue(try XCTUnwrap(engine.vulkanNote).contains("ARM64 bottles can't use this DXVK"))

        func patch(_ build: KosmicKrispBuild, _ app: CrossOverBundle) throws -> CrossOverBundle {
            var job = request(app, nil, mode: .inPlace)
            job.kosmicKrisp = build
            job.kosmicKrispSupport = support
            job.kosmicKrispEverywhere = true
            let result = try PatchJob(request: job, log: { _ in }).run()
            try assertSigned(result)
            return try CrossOverBundle(url: result)
        }
        XCTAssertThrowsError(try patch(armOnly, app))
        let both = try KosmicKrispLibrary.importBuild(half("x86_64"), directory: library, support: nil) { _ in }
        let patched = try patch(both, app)
        XCTAssertTrue(patched.hasKosmicKrisp)
        XCTAssertEqual(patched.kosmicKrispSlots.map(\.arch), ["x86_64", "arm64"])
        for slot in patched.kosmicKrispSlots {
            XCTAssertTrue(fm.fileExists(atPath: slot.switchFile.path))
            XCTAssertEqual(MoltenVKLibrary.architectures(of: slot.folder.appendingPathComponent(KosmicKrispLibrary.driverName)), [slot.arch])
            XCTAssertFalse(fm.fileExists(atPath: slot.folder.appendingPathComponent("x86_64").path), "the other half stays out")
        }
        // An Intel-only build takes the ARM64 one out again, so those bottles go back to MoltenVK.
        let intel = try patch(intelOnly, patched)
        XCTAssertTrue(fm.fileExists(atPath: intel.kosmicKrispSlots[0].switchFile.path))
        XCTAssertFalse(fm.fileExists(atPath: intel.kosmicKrispSlots[1].switchFile.path))
        let again = try patch(both, intel)
        let back = try PatchJob(request: request(again, nil, mode: .inPlace, moltenVK: try moltenVKBuild()), log: { _ in }).run()
        for slot in try CrossOverBundle(url: back).kosmicKrispSlots {
            XCTAssertFalse(fm.fileExists(atPath: slot.switchFile.path))
            XCTAssertFalse(fm.fileExists(atPath: slot.folder.path))
        }
    }

    func testSikarugirDXVKRunsOnAKosmicKrispWithoutFillModeNonSolid() throws {
        let (app, _) = try fixture()
        try addStockDXVK(to: app)
        var (kk, support) = try kosmicKrisp()
        kk.runsDXVK2 = false
        let build = try DXVKLibrary.importArchive(try release("dxvk-v3.2", [
            "x64/d3d11.dll": dll("Vulkan 1.3 DXVK-Sikarugir"), "x64/dxgi.dll": dll("dxgi"),
        ]), directory: dxvkLibrary()) { _ in }
        XCTAssertTrue(build.bySikarugir)
        XCTAssertFalse(build.needsFillModeNonSolid)
        var job = request(app, nil)
        job.dxvk = build
        job.kosmicKrisp = kk
        job.kosmicKrispSupport = support
        try fm.removeItem(at: try PatchJob(request: job, log: { _ in }).run())

        // Upstream DXVK already in the CrossOver blocks a switch to that driver.
        let upstream = try DXVKLibrary.importArchive(try release("dxvk-3.2", [
            "x64/d3d11.dll": dll("Vulkan 1.3"), "x64/dxgi.dll": dll("dxgi"),
        ]), directory: dxvkLibrary()) { _ in }
        XCTAssertTrue(upstream.needsFillModeNonSolid)
        kk.runsDXVK2 = true
        job.dxvk = upstream
        job.kosmicKrisp = kk
        let patched = try CrossOverBundle(url: try PatchJob(request: job, log: { _ in }).run())
        XCTAssertTrue(patched.dxvkNeedsFillModeNonSolid)
        kk.runsDXVK2 = false
        var swap = request(patched, nil, mode: .inPlace)
        swap.kosmicKrisp = kk
        swap.kosmicKrispSupport = support
        XCTAssertThrowsError(try PatchJob(request: swap, log: { _ in }).run()) {
            XCTAssertTrue($0.localizedDescription.contains("doesn't work with"), $0.localizedDescription)
        }
    }

    func testKosmicKrispGoesInBesideMoltenVKAndChoosingMoltenVKTakesItOut() throws {
        let (app, _) = try fixture()
        let moltenVK = try Data(contentsOf: mvkSlots(app.url)[0])
        let (build, support) = try kosmicKrisp()
        var job = request(app, nil, mode: .inPlace)
        job.kosmicKrisp = build
        job.kosmicKrispSupport = support
        job.kosmicKrispEverywhere = true
        let result = try PatchJob(request: job, log: { _ in }).run()
        try assertSigned(result)
        let patched = try CrossOverBundle(url: result)
        XCTAssertTrue(patched.hasKosmicKrisp)
        XCTAssertEqual(try Data(contentsOf: patched.kosmicKrispSlots[0].switchFile), Data("switch".utf8))
        let folder = patched.kosmicKrispSlots[0].folder
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(KosmicKrispLibrary.loaderName)), Data("our loader".utf8))
        XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent("lib/libSPIRV-Tools.dylib").path), "the driver's own libraries come along")
        XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent(KosmicKrispLibrary.manifestName).path))
        let icd = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(KosmicKrispLibrary.icdName))) as? [String: Any])
        let entry = try XCTUnwrap(icd["ICD"] as? [String: Any])
        XCTAssertEqual(entry["library_path"] as? String, "./libvulkan_kosmickrisp.dylib")
        XCTAssertEqual(entry["api_version"] as? String, "1.4.0")
        XCTAssertEqual(try Data(contentsOf: mvkSlots(result)[0]), moltenVK, "MoltenVK itself is not touched")
        XCTAssertEqual(CXConfig.value(of: "KOSMICKRISP", in: patched.globalConfig), "1")
        XCTAssertEqual(PatchReceipt.read(result.appendingPathComponent(PatchedAppRegistry.receiptPath))?.kosmicKrispBuild, build.name)

        let back = try PatchJob(request: request(patched, nil, mode: .inPlace, moltenVK: try moltenVKBuild()),
                                log: { _ in }).run()
        try assertSigned(back)
        let restored = try CrossOverBundle(url: back)
        XCTAssertFalse(fm.fileExists(atPath: restored.kosmicKrispSlots[0].switchFile.path))
        XCTAssertFalse(fm.fileExists(atPath: restored.kosmicKrispSlots[0].folder.path))
        XCTAssertNil(CXConfig.value(of: "KOSMICKRISP", in: restored.globalConfig))
        XCTAssertNil(PatchReceipt.read(back.appendingPathComponent(PatchedAppRegistry.receiptPath))?.kosmicKrispBuild)
    }

    func testACancelledKosmicKrispPatchLeavesNothingBehind() throws {
        let (app, _) = try fixture()
        let (build, support) = try kosmicKrisp()
        var job = request(app, nil, mode: .inPlace)
        job.kosmicKrisp = build
        job.kosmicKrispSupport = support
        job.kosmicKrispEverywhere = true
        let token = CancellationToken()
        XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }, onStep: { if $0 == .signing { token.cancel() } }, token: token).run())
        XCTAssertFalse(fm.fileExists(atPath: app.kosmicKrispSlots[0].switchFile.path))
        XCTAssertFalse(fm.fileExists(atPath: app.kosmicKrispSlots[0].folder.path))
        XCTAssertNil(CXConfig.value(of: "KOSMICKRISP", in: app.globalConfig))
        try assertSigned(app.url)
    }

    /// A DXVK 2.x with KosmicKrisp in place: swapping KosmicKrisp for MoltenVK would leave every
    /// DXVK game with no driver, so it is refused unless a 1.x build goes in with it.
    func testMoltenVKIsRefusedWhileDXVK2NeedsKosmicKrisp() throws {
        let (app, _) = try fixture()
        try addStockDXVK(to: app)
        var (kk, support) = try kosmicKrisp()
        kk.runsDXVK2 = true
        let dxvk2 = try DXVKLibrary.importArchive(try release("dxvk-3.1.1", ["x64/d3d11.dll": dll("Vulkan 1.3")]),
                                                  directory: dxvkLibrary()) { _ in }
        var job = request(app, nil, mode: .inPlace)
        job.dxvk = dxvk2
        job.kosmicKrisp = kk
        job.kosmicKrispSupport = support
        job.kosmicKrispEverywhere = true
        let patched = try CrossOverBundle(url: try PatchJob(request: job, log: { _ in }).run())
        XCTAssertTrue(patched.hasDXVK2)
        XCTAssertEqual(PatchReceipt.read(patched.sharedSupport.appendingPathComponent(PatchedAppRegistry.receiptName))?.kosmicKrispRunsDXVK2, true)

        let mvk = try moltenVKBuild()
        XCTAssertThrowsError(try PatchJob(request: request(patched, nil, mode: .inPlace, moltenVK: mvk),
                                          log: { _ in }).run())
        XCTAssertTrue(patched.hasKosmicKrisp, "nothing was changed")

        let dxvk1 = try DXVKLibrary.importArchive(try release("dxvk-sarek-1.14.1", ["x64/d3d11.dll": dll(version1)]),
                                                  directory: dxvkLibrary()) { _ in }
        var both = request(patched, nil, mode: .inPlace, moltenVK: mvk)
        both.dxvk = dxvk1
        let back = try CrossOverBundle(url: try PatchJob(request: both, log: { _ in }).run())
        XCTAssertFalse(back.hasKosmicKrisp)
        XCTAssertFalse(back.hasDXVK2)
    }

    /// Given KosmicKrisp for NotProton, then patched for itself: every game there uses it, as the
    /// Vulkan row says.
    func testACrossOverPatchedForItselfTurnsOnTheKosmicKrispItHas() throws {
        let (app, kit) = try fixture()
        let (kk, support) = try kosmicKrisp()
        var job = request(app, nil, mode: .inPlace)
        job.kosmicKrisp = kk
        job.kosmicKrispSupport = support
        let forNotProton = try CrossOverBundle(url: try PatchJob(request: job, log: { _ in }).run())
        XCTAssertNil(CXConfig.value(of: "KOSMICKRISP", in: forNotProton.globalConfig))
        var toolkitOnly = request(forNotProton, kit, mode: .inPlace)
        toolkitOnly.kosmicKrispEverywhere = true
        let forItself = try CrossOverBundle(url: try PatchJob(request: toolkitOnly, log: { _ in }).run())
        XCTAssertEqual(CXConfig.value(of: "KOSMICKRISP", in: forItself.globalConfig), "1")
    }

    /// A driver picked on its own brings only what it loads, not the rest of its folder.
    func testABareKosmicKrispDriverBringsOnlyItsOwnFiles() throws {
        let downloads = root.appendingPathComponent("Downloads")
        try fm.createDirectory(at: downloads.appendingPathComponent("lib"), withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: downloads.appendingPathComponent(KosmicKrispLibrary.driverName))
        try Data("compiler".utf8).write(to: downloads.appendingPathComponent("lib/libSPIRV-Tools.dylib"))
        try Data("photo".utf8).write(to: downloads.appendingPathComponent("holiday.jpg"))
        try Data("<driconf/>".utf8).write(to: downloads.appendingPathComponent("00-kk-defaults.conf"))
        try fm.createDirectory(at: downloads.appendingPathComponent("Some Game"), withIntermediateDirectories: true)
        let build = try KosmicKrispLibrary.importBuild(downloads.appendingPathComponent(KosmicKrispLibrary.driverName),
                                                       directory: root.appendingPathComponent("kk-library"), support: nil) { _ in }
        let stored = Set(try fm.contentsOfDirectory(atPath: build.path.path))
        XCTAssertEqual(stored, [KosmicKrispLibrary.driverName, "lib", "00-kk-defaults.conf", KosmicKrispLibrary.manifestName])
    }

    /// A CrossOver moved after it ran leaves Wine's loader folder linking to the old path. Only
    /// such broken folders are removed; working ones and anything else stay.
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

    /// A build that names no version takes the driver's, and the same driver added again under
    /// another name replaces the first copy instead of sitting beside it.
    func testTheSameKosmicKrispAddedTwiceIsKeptOnce() throws {
        let library = root.appendingPathComponent("kk-library")
        var driver = try Data(contentsOf: URL(fileURLWithPath: "/usr/bin/true"))
        driver.append(Data("\0SPIRV (git-123)\0Mesa 27.0.0-devel (git-738cc953de)\0".utf8))
        for name in ["kosmickrisp-x86_64", "kosmickrisp-x86_64-20261128_1"] {
            let folder = root.appendingPathComponent("Downloads/\(name)")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try driver.write(to: folder.appendingPathComponent(KosmicKrispLibrary.driverName))
            _ = try KosmicKrispLibrary.importBuild(folder, directory: library, support: nil) { _ in }
        }
        let builds = KosmicKrispLibrary.list(directory: library)
        XCTAssertEqual(builds.map(\.name), ["kosmickrisp-x86_64-20261128_1-27.0.0-devel"])
        XCTAssertEqual(builds.first?.menuTitle, "KosmicKrisp 27.0.0-devel")
    }

    func testAFileThatIsNoDriverIsRefused() throws {
        let fake = root.appendingPathComponent(KosmicKrispLibrary.driverName)
        try Data("not a library".utf8).write(to: fake)
        XCTAssertThrowsError(try KosmicKrispLibrary.importBuild(fake, directory: root.appendingPathComponent("kk"), support: nil) { _ in }) {
            XCTAssertTrue($0.localizedDescription.contains("not a macOS library"), $0.localizedDescription)
        }
    }

    func testNotProtonsCopyGetsKosmicKrispAndLosesItWithTheApp() throws {
        let (app, _) = try fixture()
        let copy = try runner(app.build)
        _ = try write("notproton's", "runners/crossover-\(app.build)/CrossOver/lib64/libMoltenVK.dylib")
        let runners = root.appendingPathComponent("runners")
        let (build, support) = try kosmicKrisp()
        var job = request(app, nil, mode: .inPlace)
        job.kosmicKrisp = build
        job.kosmicKrispSupport = support
        let result = try PatchJob(request: job, log: { _ in }).run()
        XCTAssertNil(CXConfig.value(of: "KOSMICKRISP", in: try CrossOverBundle(url: result).globalConfig),
                     "under NotProton each game turns it on")
        XCTAssertTrue(try NotProton.update(from: result, in: runners, isRunning: { _ in false }))
        XCTAssertEqual(try Data(contentsOf: copy.appendingPathComponent("lib/wine/x86_64-unix/libMoltenVK.dylib")), Data("switch".utf8))
        XCTAssertTrue(fm.fileExists(atPath: copy.appendingPathComponent("lib64/kosmickrisp/kosmickrisp_icd.json").path))

        let back = try PatchJob(request: request(try CrossOverBundle(url: result), nil, mode: .inPlace,
                                                 moltenVK: try moltenVKBuild()), log: { _ in }).run()
        XCTAssertTrue(try NotProton.update(from: back, in: runners, isRunning: { _ in false }))
        XCTAssertFalse(fm.fileExists(atPath: copy.appendingPathComponent("lib/wine/x86_64-unix/libMoltenVK.dylib").path))
        XCTAssertFalse(fm.fileExists(atPath: copy.appendingPathComponent("lib64/kosmickrisp").path))
        XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent("lib/wine/x86_64-unix/wine"), encoding: .utf8), "notproton's")
        let leftovers = try fm.subpathsOfDirectory(atPath: copy.path).filter { $0.hasSuffix(".new") || $0.hasSuffix(".old") }
        XCTAssertEqual(leftovers, [])
    }

    func testDroppedFilesGoToTheTileTheyBelongTo() throws {
        XCTAssertEqual(PatchEngine.kind(of: try release("dxmt-v0.80-builtin", ["x86_64-windows/winemetal.dll": dll("m"),
                                                                                "x86_64-windows/d3d11.dll": dll("d")])), .dxmt)
        XCTAssertEqual(PatchEngine.kind(of: try release("dxvk-3.1.1", ["x64/d3d11.dll": dll("d")])), .dxvk)
        XCTAssertEqual(PatchEngine.kind(of: try release("kk-x64", ["files/libvulkan_kosmickrisp.dylib": Data()])), .kosmicKrisp)
        XCTAssertEqual(PatchEngine.kind(of: try release("MoltenVK-Detroit", ["libMoltenVK.dylib": Data()])), .moltenVK)
        XCTAssertEqual(PatchEngine.kind(of: URL(fileURLWithPath: "/tmp/libMoltenVK.dylib")), .moltenVK)
        XCTAssertNil(PatchEngine.kind(of: try release("photos", ["a.jpg": Data()])))
        XCTAssertNil(PatchEngine.refusal(of: try release("photos", ["a.jpg": Data()])))
        // Both hold files that look like a component build.
        let crossOver = "CrossOver.app/Contents/SharedSupport/CrossOver/lib64/"
        for (name, files, says) in [
            ("crossover-27", [crossOver + "libMoltenVK.dylib": Data(), crossOver + "apple_gptk/external/D3DMetal.framework/D3DMetal": Data()], "Applications"),
            ("GPTK", ["GPTK/external/D3DMetal.framework/D3DMetal": Data(), "GPTK/wine/x86_64-windows/d3d11.dll": dll("d")], ".dmg")
        ] {
            let archive = try release(name, files)
            XCTAssertNil(PatchEngine.kind(of: archive), name)
            XCTAssertTrue(try XCTUnwrap(PatchEngine.refusal(of: archive)).contains(says), name)
        }
        let cut = root.appendingPathComponent("cut.tar.gz")
        try Data("not an archive".utf8).write(to: cut)
        XCTAssertTrue(try XCTUnwrap(PatchEngine.refusal(of: cut)).contains("Download it again"))
        XCTAssertEqual(LaunchOptions.setting(PatchEngine.kosmicKrispOption, to: "1", in: ""), "NOTPROTON_ENV_KOSMICKRISP=1 %command%")
        XCTAssertEqual(LaunchOptions.setting(PatchEngine.kosmicKrispOption, to: nil, in: "NOTPROTON_ENV_KOSMICKRISP=1 %command% -dx11"),
                       "%command% -dx11")
    }

    /// GitHub often wraps a download in a .zip: what is inside is found and routed, and a
    /// CrossOver or the Finder's resource forks are not.
    func testAWrapperZipYieldsTheFilesInsideIt() throws {
        let dxvk = try release("dxvk-3.1.1", ["x64/d3d11.dll": dll("d")])
        let inside = root.appendingPathComponent("zip-contents")
        try fm.createDirectory(at: inside.appendingPathComponent("__MACOSX"), withIntermediateDirectories: true)
        try fm.createDirectory(at: inside.appendingPathComponent("CrossOver.app/Contents"), withIntermediateDirectories: true)
        try fm.copyItem(at: dxvk, to: inside.appendingPathComponent("dxvk-3.1.1.tar.gz"))
        try Data("image".utf8).write(to: inside.appendingPathComponent("Game_Porting_Toolkit.dmg"))
        try Data("junk".utf8).write(to: inside.appendingPathComponent("__MACOSX/._Game_Porting_Toolkit.dmg"))
        try Data("notes".utf8).write(to: inside.appendingPathComponent("README.txt"))
        let found = PatchEngine.usableFiles(in: inside).map(\.lastPathComponent).sorted()
        XCTAssertEqual(found, ["Game_Porting_Toolkit.dmg", "dxvk-3.1.1.tar.gz"])

        // A .zip that is the build itself is recognised without unpacking.
        let zip = root.appendingPathComponent("dxvk.zip")
        try Shell.check("/usr/bin/ditto", ["-c", "-k", root.appendingPathComponent("releases/dxvk-3.1.1").path, zip.path])
        XCTAssertEqual(PatchEngine.kind(of: zip), .dxvk)
    }

    /// The switch, built for real and loaded the way Wine loads it, with stand-in drivers that
    /// each answer with their own name.
    func testTheSwitchHandsWineTheDriverItWasAskedFor() throws {
        let cx = root.appendingPathComponent("CX")
        let unix = cx.appendingPathComponent("lib/wine/x86_64-unix")
        let kk = cx.appendingPathComponent("lib64/kosmickrisp")
        try fm.createDirectory(at: unix, withIntermediateDirectories: true)
        try fm.createDirectory(at: kk, withIntermediateDirectories: true)
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("kosmickrisp/switch.c")
        try Shell.check("/usr/bin/xcrun", ["clang", "-dynamiclib", source.path, "-o", unix.appendingPathComponent("libMoltenVK.dylib").path])
        let driver = root.appendingPathComponent("driver.c")
        try #"""
            #include <stdlib.h>
            void *vkGetInstanceProcAddr(void *i, const char *n) { return (void *)NAME; }
            void *vkGetDeviceProcAddr(void *d, const char *n) { return (void *)getenv(n ? n : "VK_DRIVER_FILES"); }
            int vkCreateMetalSurfaceEXT(void *i, const void *c, const void *a, void *s) { return sizeof(NAME); }
            """#.write(to: driver, atomically: true, encoding: .utf8)
        for (name, out) in [("MoltenVK", cx.appendingPathComponent("lib64/libMoltenVK.dylib")),
                            ("KosmicKrisp", kk.appendingPathComponent("libvulkan.1.dylib"))] {
            try Shell.check("/usr/bin/xcrun", ["clang", "-dynamiclib", "-DNAME=\"\(name)\"", driver.path, "-o", out.path])
        }
        let probe = root.appendingPathComponent("probe.c")
        try #"""
            #include <dlfcn.h>
            #include <stdio.h>
            int main(int c, char **v) {
                void *h = dlopen(v[1], RTLD_NOW);
                void *(*gipa)(void *, const char *) = dlsym(h, "vkGetInstanceProcAddr");
                void *(*gdpa)(void *, const char *) = dlsym(h, "vkGetDeviceProcAddr");
                int (*surface)(void *, const void *, const void *, void *) = dlsym(h, "vkCreateMetalSurfaceEXT");
                const char *files = gdpa(0, 0), *conf = gdpa(0, "DRIRC_CONFIGDIR");
                printf("%s %s %d %s\n", (const char *)gipa(0, 0), files ? files : "-", surface ? surface(0, 0, 0, 0) : 0, conf ? conf : "-");
            }
            """#.write(to: probe, atomically: true, encoding: .utf8)
        try Shell.check("/usr/bin/xcrun", ["clang", probe.path, "-o", root.appendingPathComponent("probe").path])
        func run(_ env: [String: String]) throws -> String {
            let process = Process()
            process.executableURL = root.appendingPathComponent("probe")
            process.arguments = [unix.appendingPathComponent("libMoltenVK.dylib").path]
            process.environment = env
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // The number is the driver's answer to vkCreateMetalSurfaceEXT, which Wine's Mac driver
        // looks up by name to give games a window to draw in.
        XCTAssertEqual(try run([:]), "MoltenVK - 9 -")
        XCTAssertEqual(try run(["KOSMICKRISP": "1"]), "MoltenVK - 9 -", "not installed yet: MoltenVK, not a broken Vulkan")
        try XCTSkipUnless(KosmicKrispLibrary.isSupported, "KosmicKrisp needs macOS 26")
        try Data("{}".utf8).write(to: kk.appendingPathComponent("kosmickrisp_icd.json"))
        // The switch reports the real path, /private/var where the test made /var.
        let chosen = try run(["KOSMICKRISP": "1"])
        XCTAssertTrue(chosen.hasPrefix("KosmicKrisp /") && chosen.contains("/CX/lib64/kosmickrisp/kosmickrisp_icd.json 12 /")
                      && chosen.hasSuffix("/CX/lib64/kosmickrisp"), chosen)
        XCTAssertEqual(try run(["KOSMICKRISP": "0"]), "MoltenVK - 9 -")
        XCTAssertEqual(try run(["KOSMICKRISP": "1", "VK_DRIVER_FILES": "/chosen.json", "DRIRC_CONFIGDIR": "/mine"]),
                       "KosmicKrisp /chosen.json 12 /mine", "a driver and settings chosen by hand still win")

        // CrossOver Preview keeps them in a folder per processor type instead.
        #if arch(arm64)
        let base = "lib/aarch64"
        #else
        let base = "lib/x86_64"
        #endif
        try fm.moveItem(at: cx.appendingPathComponent("lib64"), to: cx.appendingPathComponent(base))
        XCTAssertEqual(try run([:]), "MoltenVK - 9 -")
        let preview = try run(["KOSMICKRISP": "1"])
        XCTAssertTrue(preview.hasPrefix("KosmicKrisp /") && preview.hasSuffix("/CX/\(base)/kosmickrisp"), preview)
    }
}
