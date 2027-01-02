import SwiftUI
import XCTest
@testable import GPTKPatcher

extension StabilityTests {
    @MainActor
    func testWhatChangesFollowsOnlySelectedGraphicsLayers() throws {
        let engine = PatchEngine(bottles: [])
        engine.destination = .crossOver
        let popover = WhatChangesPopover(engine: engine)
        func text() -> String { popover.changes.joined(separator: " ") }
        XCTAssertTrue(popover.changes.isEmpty)

        engine.selectedDXMT = try dxmtBuild("0.81")
        XCTAssertTrue(text().contains("DXMT 0.81"))
        for name in ["D3DMetal", "DLSS", "DXVK", "KosmicKrisp", "MoltenVK"] {
            XCTAssertFalse(text().contains(name))
        }
        engine.selectedDXMT = nil
        engine.selectedDXVK = DXVKBuild(name: "dxvk-v3.2", version: "3.2", runsOnMoltenVK: false, path: root, importedAt: Date())
        engine.selectedKosmicKrisp = try kosmicKrisp().0
        XCTAssertTrue(text().contains("DXVK 3.2"))
        XCTAssertTrue(text().contains("alongside MoltenVK"))
        XCTAssertFalse(text().contains("DXMT"))
        XCTAssertFalse(text().contains("D3DMetal"))
        engine.destination = .notProton
        XCTAssertTrue(text().contains("per game in NotProton"))
        XCTAssertFalse(text().contains("DLSS"))
        engine.selectedKosmicKrisp = nil
        engine.selectedDXVK = nil
        engine.removingKosmicKrisp = true
        XCTAssertTrue(text().contains("Removes KosmicKrisp"))
        XCTAssertFalse(text().contains("alongside MoltenVK"))
    }

    @MainActor
    func testWhatChangesShowsDLSSOnlyForAnApplicableToolkit() throws {
        let (_, toolkit) = try fixture()
        let engine = PatchEngine(bottles: [])
        engine.destination = .crossOver
        engine.selectedToolkit = toolkit
        let popover = WhatChangesPopover(engine: engine)
        XCTAssertTrue(popover.changes.contains { $0.contains("D3DMetal") && $0.contains(toolkit.displayName) })
        XCTAssertTrue(popover.changes.contains { $0.contains("DLSS") })
        try fm.removeItem(at: toolkit.lib.appendingPathComponent("wine/x86_64-windows/nvngx-on-metalfx.dll"))
        XCTAssertFalse(popover.changes.contains { $0.contains("DLSS") })
        engine.clearToolkit()
        XCTAssertTrue(popover.changes.isEmpty)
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
        _ = try write("Failed to create Vulkan 1.3 instance", "x86_64-windows/d3d11.dll")
        let dxvk = DXVKBuild(name: "dxvk-gplasync-2.6.1", version: "2.6.1", runsOnMoltenVK: false,
                             path: root, importedAt: Date())
        engine.dxvkBuilds = [dxvk]
        func size() -> CGSize {
            NSHostingView(rootView: ComponentList(engine: engine).frame(width: 648)).fittingSize
        }
        let idle = size()
        XCTAssertEqual(idle.height, 4 * 52 + 3, accuracy: 1, "Four rows with three dividers")
        engine.selectedDXVK = dxvk
        XCTAssertNotNil(engine.graphicsWarning)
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
        let driver = try kosmicKrisp().0
        engine.kosmicKrispBuilds = [driver]
        engine.selectKosmicKrisp(driver)
        XCTAssertEqual(height(), idle, accuracy: 1, "KosmicKrisp should fit on one line")
    }

    @MainActor
    func testGraphicsWarningsLeavePatchEnabled() throws {
        let (app, _) = try fixture()
        let engine = PatchEngine(bottles: [])
        engine.crossOver = app
        let driver = KosmicKrispBuild(name: "KosmicKrisp", path: root, architectures: ["x86_64"], importedAt: Date(), runsDXVK2: false)
        _ = try write("Failed to create Vulkan 1.3 instance", "x86_64-windows/d3d11.dll")
        let dxvk = DXVKBuild(name: "dxvk-v3.2", version: "3.2", runsOnMoltenVK: false, path: root, importedAt: Date())
        engine.selectDXMT(try dxmtBuild("0.80"))
        engine.dxvkBuilds = [dxvk]
        engine.kosmicKrispBuilds = [driver]
        func height() -> CGFloat {
            NSHostingView(rootView: ComponentList(engine: engine).frame(width: 648)).fittingSize.height
        }
        let compatible = height()
        XCTAssertTrue(engine.isReady)
        XCTAssertNil(engine.graphicsWarning)
        engine.selectDXVK(dxvk)
        XCTAssertTrue(engine.isReady)
        let conflict = try XCTUnwrap(engine.graphicsWarning)
        XCTAssertTrue(conflict.contains("may not start without KosmicKrisp"))
        XCTAssertFalse(conflict.contains("DXMT"))
        let warned = height()
        XCTAssertGreaterThan(warned, compatible)
        engine.dxvkStatus = .failed("Couldn't read the archive.")
        XCTAssertGreaterThan(height(), warned, "An import error must not hide the compatibility warning")
        engine.dismissDXVKError()
        XCTAssertEqual(height(), warned)
        engine.clearDXVK()
        XCTAssertTrue(engine.isReady)
        XCTAssertEqual(height(), compatible)

        engine.selectDXVK(dxvk)
        engine.kosmicKrispBuilds = []
        XCTAssertTrue(engine.isReady)
        XCTAssertEqual(engine.graphicsWarning, conflict)
        engine.selectKosmicKrisp(driver)
        XCTAssertTrue(engine.isReady)
        XCTAssertTrue(try XCTUnwrap(engine.graphicsWarning).contains("may not start with this KosmicKrisp build"))
        _ = try write("DXVK-Sikarugir Failed to create Vulkan 1.3 instance", "x86_64-windows/d3d11.dll")
        var supported = dxvk
        supported.bySikarugir = true
        engine.selectDXVK(supported)
        XCTAssertTrue(engine.isReady)
        XCTAssertNil(engine.graphicsWarning)
    }

    @MainActor
    func testCrossOverSuccessKeepsGraphicsAdviceOffTheScreen() throws {
        let (app, _) = try fixture()
        try fm.createDirectory(at: app.sharedSupport.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)
        let engine = PatchEngine(bottles: [])
        engine.destination = .crossOver
        engine.crossOver = try CrossOverBundle(url: app.url)
        engine.phase = .done(app.url)
        func height() -> CGFloat {
            NSHostingView(rootView: ContentView(engine: engine, loadsData: false)).fittingSize.height
        }
        let baseline = height()
        engine.selectDXMT(try dxmtBuild("0.80"))
        engine.selectKosmicKrisp(try kosmicKrisp().0)
        XCTAssertEqual(height(), baseline, accuracy: 1)
        engine.selectDXVK(DXVKBuild(name: "dxvk-v1.10.3", version: "1.10.3", runsOnMoltenVK: true, path: root, importedAt: Date()))
        XCTAssertEqual(height(), baseline, accuracy: 1)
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
                engine.selectKosmicKrisp(try kosmicKrisp().0)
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
}
