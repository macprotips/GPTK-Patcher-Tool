import XCTest
@testable import GPTKPatcher

/// Duplicating, patching in place, patching again, and undoing a patch.
extension StabilityTests {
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

    func testPatchWithNeitherComponentIsRejected() throws {
        let (app, _) = try fixture()
        XCTAssertThrowsError(try PatchJob(request: request(app, nil), log: { _ in }).run())
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Patched.app").path))
    }

    func testAPatchThatSkipsTheToolkitKeepsWhatTheAppAlreadyCarries() throws {
        let (app, kit) = try fixture()
        let first = try PatchJob(request: request(app, kit), log: { _ in }).run()
        let receipt = first.appendingPathComponent(PatchedAppRegistry.receiptPath)
        var legacy = try XCTUnwrap(PatchReceipt.read(receipt))
        legacy.moltenVKBuild = "legacy"
        try legacy.write(to: receipt)
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", first.path])

        // DXMT only, on an app that already has a patched toolkit and a MoltenVK build.
        let result = try PatchJob(request: request(CrossOverBundle(url: first), nil, mode: .inPlace,
                                                   dxmt: try dxmtBuild("0.80")), log: { _ in }).run()
        try assertSigned(result)
        // Lists everything the app carries. The fixture's MoltenVK has no version to show.
        XCTAssertEqual(result.lastPathComponent, "Patched.app", "patching in place never renames")
        let receiptURL = result.appendingPathComponent(PatchedAppRegistry.receiptPath)
        let updated = try XCTUnwrap(PatchReceipt.read(receiptURL))
        XCTAssertEqual(updated.componentSummary, "GPTK 4.0b2, DXMT 0.80, MoltenVK")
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

    func testAnAppPatchedInDownloadsMovesToApplicationsUnderItsOwnName() throws {
        let (app, kit) = try fixture()
        var req = request(app, kit, mode: .inPlace)
        req.downloadsFolder = root
        let result = try PatchJob(request: req, log: { _ in }).run()

        XCTAssertEqual(result.lastPathComponent, "CrossOver.app", "the name it had is the name it keeps")
        XCTAssertEqual(result.deletingLastPathComponent().standardizedFileURL,
                       root.appendingPathComponent("Applications").standardizedFileURL)
        let patched = try CrossOverBundle(url: result)
        XCTAssertEqual(patched.installedD3DMetalVersion, "4.0b2")
        XCTAssertTrue(patched.hasPatchBackup)
        let recorded = try XCTUnwrap(PatchedAppRegistry.read(result))
        XCTAssertEqual(recorded.gptkVersion, "4.0b2")
        XCTAssertFalse(recorded.patchReplaced)
        try assertSigned(result)
    }

    /// Bottles and NotProton find a CrossOver by its path.
    func testAnAppPatchedOutsideDownloadsOrForNotProtonStaysWhereItIs() throws {
        let (app, kit) = try fixture()
        var req = request(app, kit, mode: .inPlace)
        XCTAssertEqual(try PatchJob(request: req, log: { _ in }).run().standardizedFileURL, app.url.standardizedFileURL)
        req.downloadsFolder = root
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
        // The version it came with, not the one the first patch put in.
        XCTAssertEqual(json["stockD3DMetalVersion"] as? String, "3.0")
    }

    func testRepatchWithTheSameExtrasLeavesThemUntouched() throws {
        let (app, kit) = try fixture()
        let dxmt = try dxmtBuild("0.80")
        let first = try PatchJob(request: request(app, kit, dxmt: dxmt), log: { _ in }).run()

        // Only the toolkit changes.
        let newer = Toolkit(version: "4.1", lib: try payloadLib("4.1"), importedAt: Date(),
                            minimumOS: "14.0", sourceName: "newer.dmg")
        var lines: [String] = []
        let result = try PatchJob(request: request(CrossOverBundle(url: first), newer, mode: .inPlace,
                                                   dxmt: dxmt), log: { lines.append($0) }).run()
        try assertSigned(result)
        XCTAssertEqual(D3DMetalInfo.read(inLib: try CrossOverBundle(url: result).gptkDirectory()).version, "4.1")
        XCTAssertTrue(lines.contains { $0.contains("DXMT 0.80 is already installed") }, lines.joined(separator: "\n"))
        XCTAssertFalse(fm.fileExists(atPath: dxmtDir(result).deletingLastPathComponent()
            .appendingPathComponent(".dxmt.new").path))
        XCTAssertEqual(try Data(contentsOf: dxmtDir(result).appendingPathComponent("x86_64-windows/d3d11.dll")),
                       Data("build-0.80".utf8))
        for slot in mvkSlots(result) {
            XCTAssertFalse(fm.fileExists(atPath: slot.appendingPathExtension("stock").path))
        }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(
            with: try Data(contentsOf: result.appendingPathComponent(PatchedAppRegistry.receiptPath))) as? [String: Any])
        XCTAssertEqual(json["dxmtVersion"] as? String, "0.80")
        XCTAssertNil(json["moltenVKBuild"])
        XCTAssertNil(json["moltenVKSlots"])
    }

    func testRepatchWithADifferentDXMTStillSwapsIt() throws {
        let (app, kit) = try fixture()
        let first = try PatchJob(request: request(app, kit, dxmt: try dxmtBuild("0.80")), log: { _ in }).run()
        let result = try PatchJob(request: request(CrossOverBundle(url: first), kit, mode: .inPlace,
                                                   dxmt: try dxmtBuild("0.81")), log: { _ in }).run()
        XCTAssertEqual(try Data(contentsOf: dxmtDir(result).appendingPathComponent("x86_64-windows/d3d11.dll")),
                       Data("build-0.81".utf8))
        // The stock is still CrossOver's own, not the 0.80 build.
        let stock = dxmtDir(result).deletingLastPathComponent().appendingPathComponent("dxmt.stock")
        XCTAssertEqual(try Data(contentsOf: stock.appendingPathComponent("x86_64-windows/d3d11.dll")), Data("stock-x86".utf8))
    }

    func testRepatchPreservesStockAndRelocatableReceipt() throws {
        let (app, kit) = try fixture()
        let first = try PatchJob(request: request(app, kit), log: { _ in }).run()
        let result = try PatchJob(request: request(CrossOverBundle(url: first), kit, mode: .inPlace), log: { _ in }).run()
        try assertSigned(result)
        XCTAssertEqual(result.standardizedFileURL, first.standardizedFileURL)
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

    func testUntrackedModificationOfSourceIsRejected() throws {
        let (app, kit) = try fixture()
        try Data("modified".utf8).write(to: app.globalConfig)
        XCTAssertThrowsError(try PatchJob(request: request(app, kit), log: { _ in }).run())
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Patched.app").path))
    }

    func testFailedResealRestoresConfigAndOriginalSignatureFiles() throws {
        let (app, _) = try fixture()
        let beforeConfig = try Data(contentsOf: app.globalConfig)
        let main = try app.executableURL()
        let beforeExecutable = try Data(contentsOf: main)
        let resources = app.url.appendingPathComponent("Contents/_CodeSignature/CodeResources")
        let beforeResources = try Data(contentsOf: resources)
        // Finder metadata makes codesign fail, after the settings were written.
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
        // As a force quit leaves it: the finished GPTK set aside and an unfinished one in its place.
        try fm.moveItem(at: gptk, to: previous)
        try Data("finished".utf8).write(to: previous.appendingPathComponent("marker"))
        try fm.copyItem(at: kit.lib, to: gptk)
        try fm.createDirectory(at: staged, withIntermediateDirectories: false)
        // Even a patch that leaves GPTK alone puts it right.
        let result = try PatchJob(request: request(patched, nil, mode: .inPlace, dxmt: try dxmtBuild("0.80")), log: { _ in }).run()
        let after = try CrossOverBundle(url: result).gptkDirectory()
        XCTAssertEqual(try String(contentsOf: after.appendingPathComponent("marker"), encoding: .utf8), "finished")
        let folder = after.deletingLastPathComponent()
        for name in [previous.lastPathComponent, staged.lastPathComponent] {
            XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent(name).path), name)
        }
        XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent("apple_gptk.stock").path))
        try assertSigned(result)
    }

    func testFilesAForceQuitLeftHalfMadeAreClearedByTheNextPatch() throws {
        let (app, _) = try fixture()
        let first = try PatchJob(request: request(app, nil, mode: .inPlace, dxmt: try dxmtBuild("0.90")), log: { _ in }).run()
        let lib = dxmtDir(first).deletingLastPathComponent()
        let left = [lib.appendingPathComponent(".dxmt.new"), lib.appendingPathComponent(".dxvk.stock.new")]
        for url in left { try fm.createDirectory(at: url, withIntermediateDirectories: false) }
        let slot = try XCTUnwrap(mvkSlots(first).first)
        let halfDriver = slot.deletingLastPathComponent().appendingPathComponent(".libMoltenVK.dylib.new")
        try Data("half".utf8).write(to: halfDriver)
        let result = try PatchJob(request: request(CrossOverBundle(url: first), nil, mode: .inPlace, dxmt: try dxmtBuild("0.91")), log: { _ in }).run()
        for url in left + [halfDriver] { XCTAssertFalse(fm.fileExists(atPath: url.path), url.lastPathComponent) }
        let dll = "x86_64-windows/d3d11.dll"
        XCTAssertEqual(try String(contentsOf: dxmtDir(result).appendingPathComponent(dll), encoding: .utf8), "build-0.91")
        XCTAssertEqual(try String(contentsOf: lib.appendingPathComponent("dxmt.stock/" + dll), encoding: .utf8), "stock-x86")
        try assertSigned(result)
    }

    func testRepairWorksOnACopyPatchedWithoutAToolkit() throws {
        let (app, _) = try fixture()
        XCTAssertThrowsError(try AppSigning.repair(app, log: { _ in }))
        let copy = try PatchJob(request: request(app, nil, dxmt: try dxmtBuild("0.90")), log: { _ in }).run()
        try fm.removeItem(at: copy.appendingPathComponent("Contents/_CodeSignature"))
        try AppSigning.repair(CrossOverBundle(url: copy), log: { _ in })
        try assertSigned(copy)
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

    /// Patches a real CrossOver. Runs only when the paths of a disposable copy and a toolkit are set.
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
        let beforeArch = Set(MachO.architectures(of: beforeLib.appendingPathComponent(D3DMetalSafety.framework)))
        let afterArch = Set(MachO.architectures(of: afterLib.appendingPathComponent(D3DMetalSafety.framework)))
        XCTAssertTrue(beforeArch.isSubset(of: afterArch))
        for sub in ["wine/aarch64-windows", "wine/aarch64-unix"] {
            for name in (try? fm.contentsOfDirectory(atPath: beforeLib.appendingPathComponent(sub).path)) ?? [] {
                XCTAssertTrue(fm.fileExists(atPath: afterLib.appendingPathComponent(sub).appendingPathComponent(name).path), name)
            }
        }
        let repatched = try PatchJob(request: request(patched, kit, mode: .inPlace, graphics: GraphicsSettings()), log: { print($0) }).run()
        try assertSigned(repatched)
        if let output = env["GPTKPATCHER_TEST_OUTPUT"] {
            // Kept when asked for, to try by hand.
            try fm.copyItem(at: repatched, to: URL(fileURLWithPath: output))
        }
    }
}
