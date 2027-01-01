import XCTest
@testable import GPTKPatcher

extension StabilityTests {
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
        // Upstream 2.x: x64 and x32, its own dxgi, and nothing marked for Wine.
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

        // A 1.x fork one folder deeper, with a dxgi.dll and a ddraw.dll to leave out.
        let sarek = try DXVKLibrary.importArchive(try release("dxvk-sarek-1.14.1", [
            "build/x64/d3d11.dll": dll(version1), "build/x64/dxgi.dll": dll("dxgi"),
            "build/x32/d3d11.dll": dll(version1), "build/x32/ddraw.dll": dll("ddraw"),
        ]), directory: dxvkLibrary()) { _ in }
        XCTAssertTrue(sarek.runsOnMoltenVK)
        XCTAssertEqual(sarek.displayName, "DXVK-Sarek 1.14.1")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: sarek.path.appendingPathComponent("x86_64-windows").path), ["d3d11.dll"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: sarek.path.appendingPathComponent("i386-windows").path), ["d3d11.dll"])

        // Already marked, like Gcenx's -builtin archives.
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
        // Upstream KosmicKrisp lacks fillModeNonSolid, which upstream DXVK 2.x needs.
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
    func testMoltenVKDoesNotBlockStockOrCustomDXVK1() throws {
        let (app, _) = try fixture()
        try addStockDXVK(to: app)
        let dll = dxvkDir(app.url).appendingPathComponent("x86_64-windows/d3d11.dll")
        try Data(("cxaddon-1.10.3-1-25-g737aacd\0" + version1).utf8).write(to: dll)
        let engine = PatchEngine(bottles: [])
        engine.crossOver = try CrossOverBundle(url: app.url)
        XCTAssertFalse(engine.isReady)
        for (name, version) in [("dxvk-v1.10.3-async", "1.10.3"), ("dxvk-sarek-1.14.1", "1.14.1")] {
            engine.selectDXVK(DXVKBuild(name: name, version: version, runsOnMoltenVK: true, path: root, importedAt: Date()))
            XCTAssertTrue(engine.isReady, name)
        }
    }

    func testDXVKMenuIdentifiesGcenxAndKeepsOtherImportsAvailable() throws {
        let library = dxvkLibrary()
        func imported(_ name: String, _ marker: String) throws -> DXVKBuild {
            try DXVKLibrary.importArchive(try release(name, ["x64/d3d11.dll": dll(marker)]),
                                          directory: library) { _ in }
        }
        let gcenx = try imported("dxvk-v3.2", "Vulkan 1.3 DXVK-Sikarugir")
        let upstream = try imported("dxvk-3.2", "Vulkan 1.3")
        let sarek = try imported("dxvk-sarek-1.14.1", version1)
        let builds = [sarek, upstream, gcenx].sorted(by: DXVKBuild.menuOrder)
        XCTAssertEqual(builds.map(\.menuTitle), ["DXVK 3.2 (Gcenx)", "DXVK-Sarek 1.14.1", "DXVK 3.2"])
        XCTAssertEqual(gcenx.displayName, "DXVK 3.2")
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

        // Also refused when the upstream DXVK is already in the CrossOver.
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

    /// DXVK 2.x would be left without a driver, unless a 1.x build goes in too.
    @MainActor
    func testRemovalIsRefusedWhileDXVK2NeedsKosmicKrisp() throws {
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
        let engine = PatchEngine(bottles: [])
        engine.setCrossOver(patched.url)
        engine.chooseKosmicKrispRemoval()
        XCTAssertTrue(engine.removingKosmicKrisp)
        XCTAssertFalse(engine.isReady)
        XCTAssertNotNil(engine.graphicsBlocker)
        XCTAssertEqual(PatchReceipt.read(patched.sharedSupport.appendingPathComponent(PatchedAppRegistry.receiptName))?.kosmicKrispRunsDXVK2, true)

        XCTAssertThrowsError(try PatchJob(request: request(patched, nil, mode: .inPlace, removeKosmicKrisp: true),
                                          log: { _ in }).run())
        XCTAssertTrue(patched.hasKosmicKrisp, "nothing was changed")

        let dxvk1 = try DXVKLibrary.importArchive(try release("dxvk-v1.10.3-async", ["x64/d3d11.dll": dll(version1 + " DXVK-Sikarugir")]),
                                                  directory: dxvkLibrary()) { _ in }
        var both = request(patched, nil, mode: .inPlace, removeKosmicKrisp: true)
        both.dxvk = dxvk1
        engine.selectDXVK(dxvk1)
        XCTAssertTrue(engine.isReady)
        let back = try CrossOverBundle(url: try PatchJob(request: both, log: { _ in }).run())
        XCTAssertFalse(back.hasKosmicKrisp)
        XCTAssertFalse(back.hasDXVK2)
        engine.setCrossOver(back.url)
        XCTAssertFalse(engine.removingKosmicKrisp)
    }

    /// CrossOver and custom builds can report the same version.
    @MainActor func testOnlyTheBuildThatWasPutInCountsAsInstalled() throws {
        let (app, _) = try fixture()
        try addStockDXVK(to: app)
        func dxvk(_ name: String) -> DXVKBuild { DXVKBuild(name: name, version: "1.10.3", runsOnMoltenVK: true, path: root, importedAt: Date()) }
        let engine = PatchEngine(bottles: [])
        engine.setCrossOver(app.url)
        engine.selectedDXVK = dxvk("dxvk-v1.10.3-async")
        XCTAssertFalse(engine.dxvkIsInstalled, "nothing was patched yet")

        let (build, support) = try kosmicKrisp()
        var job = request(app, nil)
        job.kosmicKrisp = build
        job.kosmicKrispSupport = support
        let patched = try PatchJob(request: job, log: { _ in }).run()
        engine.setCrossOver(patched)
        engine.selectKosmicKrisp(build)
        XCTAssertTrue(engine.vulkanIsInstalled)
        engine.chooseKosmicKrispRemoval()
        XCTAssertTrue(engine.removingKosmicKrisp)
        XCTAssertNil(engine.selectedKosmicKrisp)
        engine.clearVulkan()
        XCTAssertFalse(engine.removingKosmicKrisp)

        let receipt = patched.appendingPathComponent(PatchedAppRegistry.receiptPath)
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receipt)) as? [String: Any])
        record["dxvkBuild"] = "dxvk-v1.10.3-async"
        try JSONSerialization.data(withJSONObject: record).write(to: receipt)
        engine.setCrossOver(patched)
        XCTAssertTrue(engine.dxvkIsInstalled)
        engine.selectedDXVK = dxvk("dxvk-macOS-v1.10.3")
        XCTAssertFalse(engine.dxvkIsInstalled)
    }
}
