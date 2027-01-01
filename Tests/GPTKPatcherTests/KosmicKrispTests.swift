import XCTest
@testable import GPTKPatcher

extension StabilityTests {
    /// A stand-in driver for one architecture, with a version as Mesa writes it.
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
                XCTAssertEqual(MachO.architectures(of: folder.appendingPathComponent(KosmicKrispLibrary.driverName)), [arch])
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
        engine.selectedDXVK = DXVKBuild(name: "dxvk-3.2", version: "3.2", runsOnMoltenVK: false, path: root, importedAt: Date())
        XCTAssertNil(engine.graphicsBlocker, "The Intel driver still supports Intel bottles")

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
            XCTAssertEqual(MachO.architectures(of: slot.folder.appendingPathComponent(KosmicKrispLibrary.driverName)), [slot.arch])
            XCTAssertFalse(fm.fileExists(atPath: slot.folder.appendingPathComponent("x86_64").path), "the other half stays out")
        }
        // An Intel-only build takes the ARM64 one out again.
        let intel = try patch(intelOnly, patched)
        XCTAssertTrue(fm.fileExists(atPath: intel.kosmicKrispSlots[0].switchFile.path))
        XCTAssertFalse(fm.fileExists(atPath: intel.kosmicKrispSlots[1].switchFile.path))
        let again = try patch(both, intel)
        let back = try PatchJob(request: request(again, nil, mode: .inPlace, removeKosmicKrisp: true), log: { _ in }).run()
        for slot in try CrossOverBundle(url: back).kosmicKrispSlots {
            XCTAssertFalse(fm.fileExists(atPath: slot.switchFile.path))
            XCTAssertFalse(fm.fileExists(atPath: slot.folder.path))
        }
    }

    func testKosmicKrispInstallAndRemovalLeaveMoltenVKAlone() throws {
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

        let back = try PatchJob(request: request(patched, nil, mode: .inPlace, removeKosmicKrisp: true),
                                log: { _ in }).run()
        try assertSigned(back)
        let restored = try CrossOverBundle(url: back)
        XCTAssertFalse(fm.fileExists(atPath: restored.kosmicKrispSlots[0].switchFile.path))
        XCTAssertFalse(fm.fileExists(atPath: restored.kosmicKrispSlots[0].folder.path))
        XCTAssertNil(CXConfig.value(of: "KOSMICKRISP", in: restored.globalConfig))
        XCTAssertEqual(try Data(contentsOf: mvkSlots(back)[0]), moltenVK)
        XCTAssertFalse(fm.fileExists(atPath: mvkSlots(back)[0].appendingPathExtension("stock").path))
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

    func testCancellationDuringKosmicKrispRemovalRestoresDriverAndSwitch() throws {
        let (app, _) = try fixture()
        let (build, support) = try kosmicKrisp()
        var job = request(app, nil, mode: .inPlace)
        job.kosmicKrisp = build
        job.kosmicKrispSupport = support
        job.kosmicKrispEverywhere = true
        let patched = try CrossOverBundle(url: try PatchJob(request: job, log: { _ in }).run())
        let token = CancellationToken()
        let removal = request(patched, nil, mode: .inPlace, removeKosmicKrisp: true)
        XCTAssertThrowsError(try PatchJob(request: removal, log: { _ in }, onStep: {
            if $0 == .signing { token.cancel() }
        }, token: token).run())
        XCTAssertTrue(token.isCancelled)
        XCTAssertTrue(patched.hasKosmicKrisp)
        XCTAssertEqual(CXConfig.value(of: "KOSMICKRISP", in: patched.globalConfig), "1")
        XCTAssertEqual(PatchReceipt.read(patched.receiptURL)?.kosmicKrispBuild, build.name)
        try assertSigned(patched.url)
    }

    /// KosmicKrisp that was added for NotProton is off until then.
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

    /// Also when the second one has another name.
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
        // Older patch receipts listed replacement MoltenVK files. Leave the runner's own driver intact.
        let receiptURL = result.appendingPathComponent(PatchedAppRegistry.receiptPath)
        var receipt = try XCTUnwrap(PatchReceipt.read(receiptURL))
        receipt.moltenVKBuild = "standard"
        receipt.moltenVKSlots = ["Contents/SharedSupport/CrossOver/lib64/libMoltenVK.dylib"]
        try receipt.write(to: receiptURL)
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", result.path])
        XCTAssertTrue(try NotProton.update(from: result, in: runners, isRunning: { _ in false }))
        let original = copy.appendingPathComponent("lib64/libMoltenVK.dylib")
        XCTAssertEqual(try Data(contentsOf: original), Data("notproton's".utf8))
        XCTAssertEqual(try Data(contentsOf: copy.appendingPathComponent("lib/wine/x86_64-unix/libMoltenVK.dylib")), Data("switch".utf8))
        XCTAssertTrue(fm.fileExists(atPath: copy.appendingPathComponent("lib64/kosmickrisp/kosmickrisp_icd.json").path))

        let back = try PatchJob(request: request(try CrossOverBundle(url: result), nil, mode: .inPlace,
                                                 removeKosmicKrisp: true), log: { _ in }).run()
        XCTAssertTrue(try NotProton.update(from: back, in: runners, isRunning: { _ in false }))
        XCTAssertEqual(try Data(contentsOf: original), Data("notproton's".utf8))
        XCTAssertFalse(fm.fileExists(atPath: copy.appendingPathComponent("lib/wine/x86_64-unix/libMoltenVK.dylib").path))
        XCTAssertFalse(fm.fileExists(atPath: copy.appendingPathComponent("lib64/kosmickrisp").path))
        XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent("lib/wine/x86_64-unix/wine"), encoding: .utf8), "notproton's")
        let leftovers = try fm.subpathsOfDirectory(atPath: copy.path).filter { $0.hasSuffix(".new") || $0.hasSuffix(".old") }
        XCTAssertEqual(leftovers, [])
    }

    func testProbeRejectsAnIncompleteLoader() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("kosmickrisp/probe.c")
        let probe = root.appendingPathComponent("probe")
        let stub = try write("int placeholder(void) { return 0; }", "stub.c")
        let loader = root.appendingPathComponent(KosmicKrispLibrary.loaderName)
        try Shell.check("/usr/bin/xcrun", ["clang", source.path, "-o", probe.path])
        try Shell.check("/usr/bin/xcrun", ["clang", "-dynamiclib", stub.path, "-o", loader.path])

        let result = try Shell.run(probe.path, [root.path])
        XCTAssertEqual(result.status, 1)
        XCTAssertTrue(result.stderr.contains("missing vkGetInstanceProcAddr"), result.stderr)
    }

    /// Builds the real switch and loads it as Wine does, with stand-in drivers that say who they are.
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
        // The number is the driver's answer to vkCreateMetalSurfaceEXT.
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

        // CrossOver Preview has a folder per architecture instead.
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

    /// A patch that was force quit can leave the record without the files.
    func testAKosmicKrispRecordWithoutItsFilesIsCleared() throws {
        let (app, kit) = try fixture()
        let (build, support) = try kosmicKrisp()
        var job = request(app, kit, mode: .inPlace)
        job.kosmicKrisp = build
        job.kosmicKrispSupport = support
        let patched = try CrossOverBundle(url: try PatchJob(request: job, log: { _ in }).run())
        let receipt = patched.url.appendingPathComponent(PatchedAppRegistry.receiptPath)
        XCTAssertNotNil(try XCTUnwrap(PatchReceipt.read(receipt)).kosmicKrispBuild)
        for slot in patched.kosmicKrispSlots { try fm.removeItem(at: slot.switchFile) }
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", patched.url.path])
        _ = try PatchJob(request: request(try CrossOverBundle(url: patched.url), kit, mode: .inPlace), log: { _ in }).run()
        XCTAssertNil(try XCTUnwrap(PatchReceipt.read(receipt)).kosmicKrispBuild)
    }
}
