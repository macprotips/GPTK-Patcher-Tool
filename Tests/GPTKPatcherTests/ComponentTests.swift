import XCTest
@testable import GPTKPatcher

/// DXMT and MoltenVK.
extension StabilityTests {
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
        // An unknown build gets every setting.
        let patched = try CrossOverBundle(url: result)
        XCTAssertEqual(CXConfig.value(of: "MVK_CONFIG_SHADER_COMPRESSION_ALGORITHM", in: patched.globalConfig), "3")
        XCTAssertEqual(CXConfig.value(of: "MVK_CONFIG_SHOULD_MAXIMIZE_CONCURRENT_COMPILATION", in: patched.globalConfig), "1")
        XCTAssertEqual(CXConfig.value(of: "MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS", in: patched.globalConfig), "1")
        // The source app was not touched.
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
        // An arm64 slot, which an x86_64 build can't fill.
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
        // The earlier build is back, and the stock library is still kept.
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
            .appendingPathComponent(".dxmt.new").path))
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

    func testDXMTSwapKeepsStockAndTheArchesTheReleaseOmits() throws {
        let (app, kit) = try fixture()
        let result = try PatchJob(request: request(app, kit, dxmt: try dxmtBuild("0.80")), log: { _ in }).run()
        try assertSigned(result)
        let dxmt = dxmtDir(result)
        XCTAssertEqual(try Data(contentsOf: dxmt.appendingPathComponent("x86_64-windows/d3d11.dll")), Data("build-0.80".utf8))
        // The architecture the release doesn't have is kept.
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

    func testTheBundledBuildIsOfferedAndCannotBeRemoved() throws {
        // As scripts/build-app.sh packages it.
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
        XCTAssertTrue(build.isBuiltIn)

        // It is part of the app, so it can't be removed.
        try MoltenVKLibrary.remove(build)
        XCTAssertTrue(fm.fileExists(atPath: standard.appendingPathComponent(MoltenVKLibrary.dylibName).path))

        // A build the user added under the same name wins.
        let added = root.appendingPathComponent("added-library", isDirectory: true)
        let source = root.appendingPathComponent("standard/libMoltenVK.dylib")
        try fm.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: source)
        try markAsMoltenVK(source)
        _ = try MoltenVKLibrary.importBuild(source, directory: added) { _ in }
        let merged = MoltenVKLibrary.all(directory: added, builtInRoot: builtInRoot)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.isBuiltIn, false)
    }

    func testTheReceiptRecordsAVersionAPersonWouldRecognise() throws {
        let (app, kit) = try fixture()
        let result = try PatchJob(request: request(app, kit), log: { _ in }).run()
        let json = try XCTUnwrap(JSONSerialization.jsonObject(
            with: try Data(contentsOf: result.appendingPathComponent(PatchedAppRegistry.receiptPath))) as? [String: Any])
        // Only a Preview is recorded by its build number.
        XCTAssertEqual(json["sourceCrossOverVersion"] as? String, "26.2")
    }

    func testTheCopyIsNamedAfterTheGamesItWasSetUpFor() throws {
        XCTAssertEqual(PatchJob.components(gptk: nil, dxmt: nil, moltenVK: .some("1.4.3"),
                                           games: PatchJob.games(moltenVKBuild: "MoltenVK-standard-v1.4.3")),
                       "MoltenVK 1.4.3, DOOM + Wolf")
        // An unknown build names no game.
        XCTAssertEqual(PatchJob.components(gptk: "4.0b2", dxmt: "0.80", moltenVK: .some("1.4.3"),
                                           games: PatchJob.games(moltenVKBuild: "my-own-build")),
                       "GPTK 4.0b2, DXMT 0.80, MoltenVK 1.4.3")
        // It becomes a file name.
        for tag in PatchJob.games(moltenVKBuild: "MoltenVK-standard-v1.4.3") {
            XCTAssertFalse(PatchJob.components(gptk: nil, dxmt: nil, moltenVK: nil, games: [tag]).contains("/"))
        }
    }

    func testKnownBuildsAreNamedByGameInTheMenuButNotInTheAppName() throws {
        let standard = MoltenVKLibrary.known(for: "MoltenVK-standard-v1.4.2")
        XCTAssertEqual(standard?.games, "Doom (2016) · Wolfenstein II")
        XCTAssertEqual(MoltenVKLibrary.known(for: "detroit")?.games, "Detroit: Become Human")
        // "doometernal" contains "doom", so the longer name has to win.
        XCTAssertEqual(MoltenVKLibrary.known(for: "MoltenVK-doometernal-main")?.games, "Doom Eternal")
        // An unknown file keeps its name.
        XCTAssertNil(MoltenVKLibrary.known(for: "libMoltenVK-experimental"))

        XCTAssertEqual(PatchJob.components(gptk: "4.0b2", dxmt: nil, moltenVK: .some("1.4.3")),
                       "GPTK 4.0b2, MoltenVK 1.4.3")
        XCTAssertEqual(PatchJob.components(gptk: nil, dxmt: nil, moltenVK: .some(nil)), "MoltenVK")
        XCTAssertEqual(PatchJob.components(gptk: nil, dxmt: nil, moltenVK: nil), "patched")
    }

    /// A CrossOver without a DXMT folder skips DXMT.
    func testASkippedDXMTIsNotRecordedAsInstalled() throws {
        let (app, kit) = try fixture()
        try fm.removeItem(at: app.sharedSupport.appendingPathComponent("lib/dxmt"))
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", app.url.path])
        let result = try PatchJob(request: request(app, kit, dxmt: dxmtBuild("0.80")), log: { _ in }).run()
        let receipt = try XCTUnwrap(PatchReceipt.read(result.appendingPathComponent(PatchedAppRegistry.receiptPath)))
        XCTAssertNil(receipt.dxmtVersion)
    }

    /// CrossOver Preview has a MoltenVK for each kind of bottle.
    func testAnIntelOnlyMoltenVKPutsTheStockOneBackForARM64Bottles() throws {
        let (app, _) = try fixture()
        let lib = app.sharedSupport.appendingPathComponent("lib")
        let intel = lib.appendingPathComponent("x86_64/libMoltenVK.dylib"), arm = lib.appendingPathComponent("aarch64/libMoltenVK.dylib")
        try fm.removeItem(at: mvkSlots(app.url)[0])
        try fm.removeItem(at: intel)
        try fm.createDirectory(at: arm.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Shell.check("/usr/bin/lipo", ["/usr/bin/true", "-thin", "x86_64", "-output", intel.path])
        try Shell.check("/usr/bin/lipo", ["/usr/bin/true", "-thin", "arm64e", "-output", arm.path])
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", app.url.path])
        let stock = try Data(contentsOf: arm)
        func patch(_ build: MoltenVKBuild) throws {
            _ = try PatchJob(request: request(try CrossOverBundle(url: app.url), nil, mode: .inPlace, moltenVK: build), log: { _ in }).run()
        }
        try patch(try moltenVKBuild())
        XCTAssertNotEqual(try Data(contentsOf: arm), stock)
        let thin = try moltenVKBuild(arch: "x86_64")
        try patch(thin)
        XCTAssertEqual(try Data(contentsOf: arm), stock)
        XCTAssertEqual(try Data(contentsOf: intel), try Data(contentsOf: thin.dylib))
        try assertSigned(app.url)
    }

    /// A release added again under the same version can be a different build of the same size.
    func testAChangedBuildWithTheSameVersionIsInstalledAgain() throws {
        let (app, kit) = try fixture()
        let build = try dxmtBuild("0.80")
        let patched = try PatchJob(request: request(app, kit, dxmt: build), log: { _ in }).run()
        _ = try write("BUILD-0.80", "dxmt-0.80/x86_64-windows/d3d11.dll")
        _ = try PatchJob(request: request(try CrossOverBundle(url: patched), nil, mode: .inPlace, dxmt: build), log: { _ in }).run()
        XCTAssertEqual(try Data(contentsOf: dxmtDir(patched).appendingPathComponent("x86_64-windows/d3d11.dll")), Data("BUILD-0.80".utf8))
    }

    func testOnlyMoltenVKIsAddedAsMoltenVK() throws {
        let library = root.appendingPathComponent("mvk-library")
        let other = root.appendingPathComponent("Downloads/libMoltenVK.dylib")
        try fm.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: other)
        XCTAssertThrowsError(try MoltenVKLibrary.importBuild(other, directory: library) { _ in }) {
            XCTAssertTrue($0.localizedDescription.contains("isn't MoltenVK"), $0.localizedDescription)
        }
        try markAsMoltenVK(other)
        let build = try MoltenVKLibrary.importBuild(other, directory: library) { _ in }
        XCTAssertTrue(build.name.hasPrefix("MoltenVK "), "not named after the Downloads folder: \(build.name)")
    }

    func testADXMTReleaseWithAFileBesideItsFolderIsAdded() throws {
        _ = try write("dll", "release/v0.80/x86_64-windows/d3d11.dll")
        _ = try write("notes", "release/README.md")
        let archive = root.appendingPathComponent("dxmt.tar.gz")
        try Shell.check("/usr/bin/tar", ["-czf", archive.path, "-C", root.appendingPathComponent("release").path, "v0.80", "README.md"])
        XCTAssertEqual(try DXMTLibrary.importArchive(archive, directory: root.appendingPathComponent("dxmt-library")) { _ in }.version, "0.80")
    }
}
