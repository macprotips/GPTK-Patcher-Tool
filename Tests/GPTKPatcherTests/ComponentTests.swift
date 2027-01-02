import XCTest
@testable import GPTKPatcher

/// DXMT and preservation of existing Vulkan drivers.
extension StabilityTests {
    func testPatchesLeaveLegacyMoltenVKFilesAndDefaultsAlone() throws {
        let (app, kit) = try fixture()
        let slots = mvkSlots(app.url)
        for slot in slots {
            try Data("previous driver".utf8).write(to: slot)
            try Data("original backup".utf8).write(to: slot.appendingPathExtension("stock"))
        }
        let key = "MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS"
        try CXConfig.set(key, to: "1", in: app.globalConfig)
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", app.url.path])
        let (build, support) = try kosmicKrisp()
        var job = request(app, kit)
        job.kosmicKrisp = build
        job.kosmicKrispSupport = support
        job.kosmicKrispEverywhere = true
        let duplicate = try CrossOverBundle(url: PatchJob(request: job, log: { _ in }).run())
        let back = try PatchJob(request: request(duplicate, nil, mode: .inPlace, removeKosmicKrisp: true),
                                log: { _ in }).run()
        for url in [app.url, back] {
            try assertSigned(url)
            XCTAssertEqual(CXConfig.value(of: key, in: try CrossOverBundle(url: url).globalConfig), "1")
            for slot in mvkSlots(url) {
                XCTAssertEqual(try Data(contentsOf: slot), Data("previous driver".utf8))
                XCTAssertEqual(try Data(contentsOf: slot.appendingPathExtension("stock")), Data("original backup".utf8))
            }
        }
    }

    func testCannotRemoveKosmicKrispFromUnpatchedApp() throws {
        let (app, _) = try fixture()
        let job = request(app, nil, mode: .inPlace, removeKosmicKrisp: true)
        XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }).run()) {
            XCTAssertTrue($0.localizedDescription.contains("installed by this app"))
        }
        try assertSigned(app.url)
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

    func testUnreadableReceiptCannotBeOverwritten() throws {
        let (app, kit) = try fixture()
        let damaged = Data("{".utf8)
        try damaged.write(to: app.receiptURL)
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", app.url.path])
        XCTAssertThrowsError(try PatchJob(request: request(app, kit, mode: .inPlace), log: { _ in }).run()) {
            XCTAssertTrue($0.localizedDescription.contains("record is unreadable"))
        }
        XCTAssertEqual(try Data(contentsOf: app.receiptURL), damaged)
        try assertSigned(app.url)
    }

    func testRepatchRejectsMissingOriginalBackups() throws {
        let (app, kit) = try fixture()
        let job = request(app, kit, mode: .inPlace, dxmt: try dxmtBuild("0.80"))
        _ = try PatchJob(request: job, log: { _ in }).run()
        let previous = try XCTUnwrap(PatchReceipt.read(app.receiptURL))
        for layer in [try app.gptkDirectory(), dxmtDir(app.url)] {
            let stock = layer.appendingPathExtension("stock")
            let saved = root.appendingPathComponent(stock.lastPathComponent)
            try fm.moveItem(at: stock, to: saved)
            XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }).checkComponents(for: app, previous: previous))
            try fm.moveItem(at: saved, to: stock)
        }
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

    func testTheReceiptRecordsAVersionAPersonWouldRecognise() throws {
        let (app, kit) = try fixture()
        let result = try PatchJob(request: request(app, kit), log: { _ in }).run()
        let json = try XCTUnwrap(JSONSerialization.jsonObject(
            with: try Data(contentsOf: result.appendingPathComponent(PatchedAppRegistry.receiptPath))) as? [String: Any])
        // Only a Preview is recorded by its build number.
        XCTAssertEqual(json["sourceCrossOverVersion"] as? String, "26.2")
    }

    func testLegacyReceiptIncludesOnlyKnownGameTags() {
        let known = PatchReceipt.components(gptk: nil, dxmt: nil, moltenVKBuild: "MoltenVK-standard-v1.4.3",
                                            moltenVKVersion: "1.4.3")
        XCTAssertEqual(known, "MoltenVK 1.4.3, DOOM + Wolf")
        XCTAssertFalse(known.contains("/"))
        let custom = PatchReceipt.components(gptk: "4.0b2", dxmt: "0.80", moltenVKBuild: "my-own-build",
                                             moltenVKVersion: "1.4.3")
        XCTAssertEqual(custom, "GPTK 4.0b2, DXMT 0.80, MoltenVK 1.4.3")
    }

    func testLegacyMoltenVKReceiptNamesStillShowTheirGames() throws {
        let standard = MoltenVKLibrary.known(for: "MoltenVK-standard-v1.4.2")
        XCTAssertEqual(standard?.games, "Doom (2016) · Wolfenstein II")
        XCTAssertEqual(MoltenVKLibrary.known(for: "detroit")?.games, "Detroit: Become Human")
        XCTAssertEqual(MoltenVKLibrary.known(for: "MoltenVK-doometernal-main")?.games, "Doom Eternal")
        XCTAssertNil(MoltenVKLibrary.known(for: "libMoltenVK-experimental"))

        XCTAssertEqual(PatchReceipt.components(gptk: "4.0b2", dxmt: nil, moltenVKBuild: "custom", moltenVKVersion: "1.4.3"),
                       "GPTK 4.0b2, MoltenVK 1.4.3")
        for version in [nil, ""] {
            XCTAssertEqual(PatchReceipt.components(gptk: nil, dxmt: nil, moltenVKBuild: "custom", moltenVKVersion: version),
                           "MoltenVK")
        }
        XCTAssertEqual(PatchReceipt.components(gptk: nil, dxmt: nil), "patched")
    }

    @MainActor
    func testMissingDXMTStopsAMixedPatchBeforeCopying() throws {
        let (app, kit) = try fixture()
        try fm.removeItem(at: dxmtDir(app.url))
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", app.url.path])
        let job = request(app, kit, dxmt: try dxmtBuild("0.80"))
        let engine = PatchEngine(bottles: [])
        engine.crossOver = app
        engine.selectedToolkit = kit
        engine.selectedDXMT = job.dxmt
        XCTAssertFalse(engine.isReady)
        XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }).run()) {
            XCTAssertEqual($0.localizedDescription, engine.graphicsBlocker)
        }
        XCTAssertFalse(FileSafety.exists(job.destination))
        engine.clearDXMT()
        XCTAssertTrue(engine.isReady)
    }

    func testAChangedBuildWithTheSameVersionIsInstalledAgain() throws {
        let (app, kit) = try fixture()
        let build = try dxmtBuild("0.80")
        let patched = try PatchJob(request: request(app, kit, dxmt: build), log: { _ in }).run()
        _ = try write("BUILD-0.80", "dxmt-0.80/x86_64-windows/d3d11.dll")
        _ = try PatchJob(request: request(try CrossOverBundle(url: patched), nil, mode: .inPlace, dxmt: build), log: { _ in }).run()
        XCTAssertEqual(try Data(contentsOf: dxmtDir(patched).appendingPathComponent("x86_64-windows/d3d11.dll")), Data("BUILD-0.80".utf8))
    }

    func testADXMTReleaseWithAFileBesideItsFolderIsAdded() throws {
        _ = try write("dll", "release/v0.80/x86_64-windows/d3d11.dll")
        _ = try write("notes", "release/README.md")
        let archive = root.appendingPathComponent("dxmt.tar.gz")
        try Shell.check("/usr/bin/tar", ["-czf", archive.path, "-C", root.appendingPathComponent("release").path, "v0.80", "README.md"])
        XCTAssertEqual(try DXMTLibrary.importArchive(archive, directory: root.appendingPathComponent("dxmt-library")) { _ in }.version, "0.80")
    }

    func testMissingLayerCannotProduceAnEmptyPatch() throws {
        let (app, _) = try fixture()
        try fm.removeItem(at: dxmtDir(app.url))
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", app.url.path])
        let job = request(app, nil, mode: .inPlace, dxmt: try dxmtBuild("0.80"))
        XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }).run())
        XCTAssertFalse(FileSafety.exists(app.receiptURL))
        try assertSigned(app.url)
    }
}
