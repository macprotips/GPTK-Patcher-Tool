import XCTest
import SwiftUI
@testable import GPTKPatcher

/// The window and the choices made in it.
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

        engine.unpackError = nil
        engine.destination = nil
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.45))
        XCTAssertEqual(window.contentLayoutRect.height, view.fittingSize.height - view.safeAreaInsets.top, accuracy: 1)
        XCTAssertLessThan(window.frame.height, visible.height)
    }

    @MainActor
    func testGraphicsListFitsFourRowsAndKeepsLongWarningsReadable() throws {
        let (app, kit) = try fixture()
        let engine = PatchEngine(bottles: [])
        engine.setCrossOver(app.url)
        engine.toolkits = [kit]
        engine.dxmtBuilds = [try dxmtBuild("0.80")]
        let dxvk = DXVKBuild(name: "dxvk-gplasync-2.6.1", version: "2.6.1", runsOnMoltenVK: false,
                             path: root, importedAt: Date())
        engine.dxvkBuilds = [dxvk]
        func size() -> CGSize {
            NSHostingView(rootView: ComponentList(engine: engine).frame(width: 648)).fittingSize
        }
        let idle = size()
        XCTAssertEqual(idle.height, 4 * 52 + 3, accuracy: 1, "Four rows with three dividers")
        engine.selectedDXVK = dxvk
        engine.selectedMoltenVK = MoltenVKBuild(name: String(repeating: "custom", count: 8), version: "1.4.3",
                                               path: root, architectures: ["arm64"], importedAt: Date())
        XCTAssertNotNil(engine.dxvkIssue)
        let warning = size()
        XCTAssertGreaterThan(warning.height, idle.height)
        XCTAssertLessThan(warning.height, 310)
        engine.toolkitStatus = .failed(String(repeating: "Could not read this toolkit. ", count: 6))
        XCTAssertGreaterThan(size().height, warning.height)
    }

    @MainActor
    func testGraphicsMenusStayPutWhenVersionNotesAppear() throws {
        let (app, kit) = try fixture()
        try Data("\0v0.80\0".utf8).write(to: dxmtDir(app.url).appendingPathComponent("x86_64-windows/d3d11.dll"))
        _ = try write("\0v1.10.3\0", "CrossOver.app/Contents/SharedSupport/CrossOver/lib/dxvk/x86_64-windows/d3d11.dll")
        try Data("1.4.3\n".utf8).write(to: mvkSlots(app.url)[0])
        let engine = PatchEngine(bottles: [])
        engine.crossOver = app
        engine.toolkits = [kit]
        let dxmt = try dxmtBuild("0.80")
        engine.dxmtBuilds = [dxmt]
        engine.dxvkBuilds = [DXVKBuild(name: "dxvk-v1.10.3", version: "1.10.3", runsOnMoltenVK: true,
                                       path: root, importedAt: Date())]
        func height() -> CGFloat {
            NSHostingView(rootView: ComponentList(engine: engine).frame(width: 648)).fittingSize.height
        }
        let idle = height()
        engine.selectDXMT(dxmt)
        XCTAssertEqual(height(), idle, accuracy: 1)
        engine.selectToolkit(kit)
        XCTAssertEqual(height(), idle, accuracy: 1)
        engine.selectMoltenVK(MoltenVKBuild(name: "Detroit", version: "1.4.2", path: root,
                                             architectures: ["x86_64"], importedAt: Date()))
        XCTAssertEqual(height(), idle, accuracy: 1, "The Vulkan version and game name should fit on one line")
    }

    @MainActor
    func testOnlyBlockingGraphicsConflictsAppearUnderTheList() throws {
        let (app, _) = try fixture()
        let engine = PatchEngine(bottles: [])
        engine.crossOver = app
        let driver = KosmicKrispBuild(name: "KosmicKrisp", path: root, architectures: ["x86_64"], importedAt: Date(), runsDXVK2: false)
        let dxvk = DXVKBuild(name: "dxvk-v3.2", version: "3.2", runsOnMoltenVK: false, path: root, importedAt: Date())
        engine.selectMoltenVK(try moltenVKBuild(named: "Detroit", binary: "/usr/bin/true"))
        engine.dxvkBuilds = [dxvk]
        engine.kosmicKrispBuilds = [driver]
        func height() -> CGFloat {
            NSHostingView(rootView: ComponentList(engine: engine).frame(width: 648)).fittingSize.height
        }
        let compatible = height()
        XCTAssertTrue(engine.isReady)
        XCTAssertNil(engine.graphicsBlocker)
        XCTAssertNotNil(engine.nextStep)
        engine.selectDXVK(dxvk)
        XCTAssertFalse(engine.isReady)
        let conflict = try XCTUnwrap(engine.graphicsBlocker)
        XCTAssertTrue(conflict.contains("DXVK 3.2 needs KosmicKrisp"))
        XCTAssertFalse(conflict.contains("DXMT"))
        let blocked = height()
        XCTAssertGreaterThan(blocked, compatible)
        engine.dxvkStatus = .failed("Couldn't read the archive.")
        XCTAssertGreaterThan(height(), blocked, "An import error must not hide the patch blocker")
        engine.dismissDXVKError()
        XCTAssertEqual(height(), blocked)
        engine.clearDXVK()
        XCTAssertTrue(engine.isReady)
        XCTAssertEqual(height(), compatible)

        engine.selectDXVK(dxvk)
        engine.kosmicKrispBuilds = []
        if KosmicKrispLibrary.isSupported {
            XCTAssertTrue(try XCTUnwrap(engine.graphicsBlocker).contains("Add"))
        }
        engine.selectKosmicKrisp(driver)
        XCTAssertTrue(try XCTUnwrap(engine.graphicsBlocker).contains("Gcenx"))
        var supported = dxvk
        supported.bySikarugir = true
        engine.selectDXVK(supported)
        XCTAssertTrue(engine.isReady)
        XCTAssertNil(engine.graphicsBlocker)
    }

    @MainActor
    func testPreviewDoesNotRecommendDXMT080For32BitGames() throws {
        let (app, _) = try fixture()
        let info = app.url.appendingPathComponent("Contents/Info.plist")
        try plist(["CFBundleIdentifier": "com.codeweavers.CrossOver", "CFBundleName": "CrossOver Preview"], at: info)
        let engine = PatchEngine(bottles: [])
        engine.crossOver = try CrossOverBundle(url: app.url)
        engine.selectMoltenVK(try moltenVKBuild())
        engine.selectDXMT(try dxmtBuild("0.80"))
        XCTAssertNil(engine.graphicsBlocker)
        XCTAssertTrue(try XCTUnwrap(engine.nextStep).contains("0.81"))
        engine.selectDXMT(try dxmtBuild("0.81"))
        XCTAssertFalse(try XCTUnwrap(engine.nextStep).contains("0.81"))
    }

    @MainActor
    func testPatchedVersionsStartCollapsedAndRememberExpansion() throws {
        let suite = "GPTKPatcher-window-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let engine = PatchEngine(bottles: [])
        engine.destination = .crossOver
        func height() -> CGFloat {
            NSHostingView(rootView: ContentView(engine: engine, loadsData: false)
                .defaultAppStorage(defaults)).fittingSize.height
        }
        let empty = height()
        engine.patchedApps = (0..<6).map {
            PatchedApp(url: root.appendingPathComponent("Patched \($0).app"), name: "CrossOver",
                       gptkVersion: "4.0b4", patchedAt: nil)
        }
        let collapsed = height()
        XCTAssertGreaterThan(collapsed, empty)
        XCTAssertLessThan(collapsed - empty, 70)
        defaults.set(true, forKey: "patchedVersionsExpanded")
        // Three rows, the gap below the heading and the expanded list's extra bottom inset.
        XCTAssertEqual(height() - collapsed, 3 * 53 + 8 + 12, accuracy: 1)
        defaults.set(false, forKey: "patchedVersionsExpanded")
        XCTAssertEqual(height(), collapsed, accuracy: 1)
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
        // The finish screen lists what the receipt says.
        let patched = app.url
        try Data("""
            {"tool": "GPTKPatcher test", "date": "2026-01-01T00:00:00Z", "sourceCrossOver": "/x",
             "sourceCrossOverVersion": "26.2", "gptkD3DMetalVersion": "4.0b2", "dxmtVersion": "0.80",
             "moltenVKBuild": "standard", "environment": {}}
            """.utf8).write(to: patched.appendingPathComponent(PatchedAppRegistry.receiptPath))
        engine.patchedApps.insert(try XCTUnwrap(PatchedAppRegistry.read(patched)), at: 0)
        let states: [(String, Phase)] = [("no-layers", .idle), ("permission", .idle), ("ready", .idle),
            ("with-builds", .idle), ("override", .idle), ("signing", .running(.signing)),
            ("error", .failed(failure)), ("success", .done(patched)), ("first-launch", .idle)]
        for (name, phase) in states {
            engine.phase = phase
            engine.needsAppManagement = name == "permission"
            if name == "no-layers" { engine.selectedToolkit = nil }
            if name == "ready" { engine.selectedToolkit = kit }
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
                // Has to fit a 13-inch Mac at 1440x900, which leaves about 847 points.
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

    @MainActor func testAddingMoltenVKReplacesAChosenKosmicKrisp() async throws {
        let engine = PatchEngine()
        engine.selectedKosmicKrisp = try kosmicKrisp().0
        // Goes in the real library for a moment, so the name can't be one that is in use.
        let name = "test-" + UUID().uuidString
        let dylib = root.appendingPathComponent("\(name)/libMoltenVK.dylib")
        try fm.createDirectory(at: dylib.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: dylib)
        try markAsMoltenVK(dylib)
        engine.importMoltenVK(from: dylib)
        while engine.isImporting { try await Task.sleep(for: .milliseconds(20)) }
        let added = try XCTUnwrap(engine.selectedMoltenVK)
        try MoltenVKLibrary.remove(added)
        XCTAssertEqual(added.name, name)
        XCTAssertNil(engine.selectedKosmicKrisp)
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
