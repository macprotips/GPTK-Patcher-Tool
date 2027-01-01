import XCTest
@testable import GPTKPatcher

extension StabilityTests {
    /// A stored build packed as a release archive.
    private func archive(of build: DXMTBuild) throws -> URL {
        let out = root.appendingPathComponent("\(build.version).tar.gz")
        try Shell.check("/usr/bin/tar", ["-czf", out.path, "-C", build.path.deletingLastPathComponent().path,
                                         build.path.lastPathComponent])
        return out
    }

    @MainActor
    func testChoosingUnchangedSurvivesARefreshAndRemovingABuildDoesNotPickAnother() async throws {
        let (_, kit) = try fixture()
        let engine = PatchEngine(bottles: [])
        engine.toolkits = [kit]
        engine.selectToolkit(kit)
        XCTAssertNotNil(engine.selectedToolkit)

        engine.clearToolkit()
        engine.refreshToolkits()
        XCTAssertNil(engine.selectedToolkit, "a refresh must not undo Unchanged")
        XCTAssertFalse(engine.hasSomethingToInstall)

        // Removing the chosen build must not choose another.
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

    @MainActor func testPermissionNoticeBlocksInputsUntilAccessIsRechecked() throws {
        let (app, kit) = try fixture()
        let engine = PatchEngine(bottles: [])
        engine.destination = .crossOver
        engine.setCrossOver(app.url)
        engine.selectedToolkit = kit
        engine.needsAppManagement = true
        for phase in [Phase.idle, .cancelled] {
            engine.phase = phase
            XCTAssertTrue(engine.permissionBlocksForm)
            XCTAssertFalse(engine.isReady)
            XCTAssertEqual(engine.receive([app.url]), 0)
            XCTAssertFalse(engine.route(app.url))
            XCTAssertEqual(engine.phase, phase)
        }
        engine.phase = .idle
        engine.refreshAppManagement()
        XCTAssertFalse(engine.permissionBlocksForm)
        XCTAssertTrue(engine.route(app.url))
    }

    @MainActor func testOnlyAnInPlacePatchPointsAtAppManagement() {
        let denied = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteNoPermission.rawValue)
        let target = URL(fileURLWithPath: "/Volumes/Games/CrossOver copy.app")
        XCTAssertTrue(PatchEngine.failure(for: denied, destination: target, inPlace: true).needsPermission)
        let copy = PatchEngine.failure(for: denied, destination: target, inPlace: false)
        XCTAssertFalse(copy.needsPermission)
        XCTAssertFalse(copy.message.contains("App Management"))
    }

    @MainActor
    func testTheWindowReportsUnusableFilesAndIgnoresPastedText() throws {
        let engine = PatchEngine(bottles: [])
        engine.destination = .crossOver
        let notes = root.appendingPathComponent("notes.txt")
        try Data("x".utf8).write(to: notes)
        XCTAssertEqual(engine.receive([notes]), 0)
        XCTAssertEqual(engine.unpackError, "notes.txt isn't something this app can use.")
        engine.unpackError = nil
        XCTAssertEqual(engine.receive([]), 0)
        XCTAssertNil(engine.unpackError, "pasting text says nothing")
    }

    func testDroppedFilesGoToTheTileTheyBelongTo() throws {
        XCTAssertEqual(PatchEngine.kind(of: try release("dxmt-v0.80-builtin", ["x86_64-windows/winemetal.dll": dll("m"),
                                                                                "x86_64-windows/d3d11.dll": dll("d")])), .dxmt)
        XCTAssertEqual(PatchEngine.kind(of: try release("dxvk-3.1.1", ["x64/d3d11.dll": dll("d")])), .dxvk)
        XCTAssertEqual(PatchEngine.kind(of: try release("kk-x64", ["files/libvulkan_kosmickrisp.dylib": Data()])), .kosmicKrisp)
        let archive = try release("MoltenVK-Detroit", ["libMoltenVK.dylib": Data()])
        XCTAssertNil(PatchEngine.kind(of: archive))
        XCTAssertTrue(try XCTUnwrap(PatchEngine.refusal(of: archive)).contains("MoltenVK"))
        XCTAssertNil(PatchEngine.kind(of: URL(fileURLWithPath: "/tmp/libMoltenVK.dylib")))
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

    /// A CrossOver and Finder's resource forks in it are skipped.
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

        // A .zip can also be the build itself.
        let zip = root.appendingPathComponent("dxvk.zip")
        try Shell.check("/usr/bin/ditto", ["-c", "-k", root.appendingPathComponent("releases/dxvk-3.1.1").path, zip.path])
        XCTAssertEqual(PatchEngine.kind(of: zip), .dxvk)
    }

    @MainActor func testMoltenVKDropCannotChangeKosmicKrispSelection() throws {
        let engine = PatchEngine(bottles: [])
        let driver = try kosmicKrisp().0
        engine.selectKosmicKrisp(driver)
        let file = root.appendingPathComponent("libMoltenVK.dylib")
        try Data("MoltenVK".utf8).write(to: file)
        XCTAssertTrue(engine.route(file))
        XCTAssertTrue(try XCTUnwrap(engine.unpackError).contains("MoltenVK"))
        XCTAssertFalse(engine.isImporting)
        XCTAssertEqual(engine.selectedKosmicKrisp, driver)
    }

    func testAddingADXMTReleaseAgainReplacesTheStoredOne() throws {
        let library = root.appendingPathComponent("dxmt-library")
        for text in ["first", "second"] {
            let build = try DXMTLibrary.importArchive(release("dxmt-v0.80-\(text)", ["x86_64-windows/d3d11.dll": Data(text.utf8)]),
                                                      directory: library) { _ in }
            XCTAssertEqual(try String(contentsOf: build.path.appendingPathComponent("x86_64-windows/d3d11.dll"), encoding: .utf8), text)
        }
        XCTAssertEqual(DXMTLibrary.list(directory: library).count, 1)
    }

    @MainActor func testABuildThatCannotBeRemovedSaysSoOnItsRow() throws {
        let engine = PatchEngine(bottles: [])
        let kit = Toolkit(version: "9.9", lib: root, importedAt: Date(), minimumOS: nil, sourceName: nil)
        engine.selectedToolkit = kit
        engine.removeToolkit(kit)
        guard case .failed(let text) = engine.toolkitStatus else { return XCTFail("nothing was said") }
        XCTAssertTrue(text.hasPrefix("Couldn't remove"), text)
        XCTAssertEqual(engine.phase, .idle)
        engine.dismissToolkitError()
        XCTAssertEqual(engine.toolkitStatus, .ok("9.9"))
    }

    func testLongNamesLoseTheirMiddle() {
        XCTAssertEqual("DXMT 0.80".shortened(), "DXMT 0.80")
        XCTAssertEqual("abcdefghij".shortened(to: 6), "abc…ij")
    }

    @MainActor func testChoosingAnotherToolkitClearsAFailedImport() async throws {
        let (app, kit) = try fixture()
        let engine = PatchEngine(bottles: [])
        engine.setCrossOver(app.url)
        engine.importToolkit(from: try write("not an image", "broken.dmg"))
        while engine.isImporting { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(engine.isReady)
        engine.selectToolkit(kit)
        XCTAssertNil(engine.importingImage)
        XCTAssertTrue(engine.isReady)
    }

    @MainActor func testAFileDroppedOnAResultScreenStartsANewPatch() {
        let engine = PatchEngine(bottles: [])
        engine.destination = .crossOver
        engine.phase = .failed(Failure(title: "Couldn't patch CrossOver", message: "disk full"))
        engine.unpackError = "old"
        engine.receive([])
        XCTAssertEqual(engine.phase, .idle)
        XCTAssertNil(engine.unpackError)
        engine.isQuittingCrossOver = true
        XCTAssertEqual(engine.receive([URL(fileURLWithPath: "/tmp/libMoltenVK.dylib")]), 0, "nothing is taken while CrossOver is being quit")
    }

    @MainActor func testADamagedArchiveIsNotBlamedOnFreeSpace() throws {
        let archive = try write("not an archive", "broken.tar.gz")
        XCTAssertThrowsError(try DXMTLibrary.importArchive(archive, directory: root.appendingPathComponent("dxmt-library")) { _ in }) {
            XCTAssertEqual(PatchEngine.reason(for: $0), "This archive couldn't be unpacked. It may be damaged, so download it again.")
        }
    }
}
