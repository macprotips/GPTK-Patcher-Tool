import XCTest
@testable import GPTKPatcher

/// Which toolkits fit which CrossOver, and the toolkit library.
extension StabilityTests {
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
        for invalid in ["", "15..1", "15.-1", "15.2.0.1", "15.beta"] {
            let issue = Toolkit.compatibilityIssue(version: "4.0b4", minimumOS: invalid, running: sequoia, appleSilicon: true)
            XCTAssertTrue(issue?.contains("unreadable") == true, invalid)
        }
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

    func testOfficialPreviewRejectsAnOlderToolkitWithoutModifyingTheApp() throws {
        let env = ProcessInfo.processInfo.environment
        guard let source = env["GPTKPATCHER_TEST_CROSSOVER"], let old = env["GPTKPATCHER_TEST_OLD_TOOLKIT"] else {
            throw XCTSkip("Set the official CrossOver and an older toolkit for the real downgrade check.")
        }
        // Never a live installation, even for a patch that should be refused.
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
                    XCTAssertTrue(error.localizedDescription.contains("ARM64"), error.localizedDescription)
                }
            }
            XCTAssertEqual(try CrossOverBundle(url: app.url).installedD3DMetalVersion, beforeVersion)
            XCTAssertEqual(try Data(contentsOf: app.globalConfig), before)
            XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Patched.app").path))
            try assertSigned(app.url)
        }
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
        // An earlier bad patch can leave both the backup and the current toolkit without ARM files.
        try fm.removeItem(at: current.appendingPathComponent(D3DMetalSafety.framework))
        try fm.copyItem(at: file, to: current.appendingPathComponent(D3DMetalSafety.framework))
        XCTAssertTrue(try XCTUnwrap(D3DMetalSafety.replacementIssue(lib, replacing: current, approved: approval)).contains("ARM64 bottles"))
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
            XCTAssertTrue(MachO.architectures(of: library).isEmpty)
        }
    }

    func testToolkitMustPreserveFrameworkAndLoaderArchitectures() throws {
        let (app, kit) = try fixture()
        let binary = kit.lib.appendingPathComponent(D3DMetalSafety.framework)
        try fm.removeItem(at: binary)
        try Shell.check("/usr/bin/lipo", ["/usr/bin/true", "-thin", "x86_64", "-output", binary.path])
        XCTAssertTrue(try XCTUnwrap(D3DMetalSafety.replacementIssue(kit.lib, replacing: app.gptkDirectory())).contains("ARM64 bottles"))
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
    func testTheFormSaysWhenTheChosenToolkitIsOlderThanWhatIsInstalled() throws {
        // The fixture CrossOver ships D3DMetal 3.0; the library offers an older 2.0.
        let (app, kit) = try fixture()
        let older = root.appendingPathComponent("older-toolkit")
        try payload(at: older, version: "2.0")
        let engine = PatchEngine(bottles: [])
        engine.setCrossOver(app.url)
        engine.selectToolkit(Toolkit(version: "2.0", lib: older, importedAt: Date(), minimumOS: "14.0", sourceName: nil))
        XCTAssertTrue(engine.toolkitIsOlder)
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
        XCTAssertFalse(engine.toolkitIsOlder)
        engine.confirmDowngrade(review)
        XCTAssertNil(engine.pendingDowngrade)
        XCTAssertFalse(engine.isRunning)
        guard case .failed = engine.phase else { return XCTFail("Stale confirmation accepted") }
        XCTAssertEqual(app.installedD3DMetalVersion, "3.0")
    }

    func testPartialPayloadRejectedBeforeCreatingDestination() throws {
        let (app, kit) = try fixture()
        try fm.removeItem(at: kit.lib.appendingPathComponent("wine/x86_64-windows/d3d12.dll"))
        let job = request(app, kit)
        XCTAssertThrowsError(try PatchJob(request: job, log: { _ in }).run())
        XCTAssertFalse(fm.fileExists(atPath: job.destination.path))
        try assertSigned(app.url)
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
}
