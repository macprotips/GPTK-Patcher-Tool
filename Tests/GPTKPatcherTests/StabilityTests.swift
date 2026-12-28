import XCTest
@testable import GPTKPatcher

/// The test case and the fixtures its tests share. The tests are in the files named after each subject.
final class StabilityTests: XCTestCase {
    var root: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        // A remembered NotProton choice would put every new engine on that screen.
        UserDefaults.standard.removeObject(forKey: "destination")
        root = fm.temporaryDirectory.appendingPathComponent("GPTKPatcher-tests-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    func write(_ text: String, _ path: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func plist(_ values: [String: Any], at url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: url)
    }

    func shim(_ tag: String, arm: Bool = false) -> Data {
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

    func payload(at lib: URL, version: String) throws {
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

    func fixture() throws -> (CrossOverBundle, Toolkit) {
        let app = root.appendingPathComponent("CrossOver.app")
        try plist(["CFBundleIdentifier": "com.codeweavers.CrossOver", "CFBundleName": "CrossOver",
                   "CFBundleExecutable": "Stub", "CFBundlePackageType": "APPL",
                   "CFBundleShortVersionString": "26.2", "CFBundleVersion": "26.2"],
                  at: app.appendingPathComponent("Contents/Info.plist"))
        try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: app.appendingPathComponent("Contents/MacOS/Stub"))
        try payload(at: app.appendingPathComponent("Contents/SharedSupport/CrossOver/lib64/apple_gptk"), version: "3.0")
        // NotProton tells builds apart by this file.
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

    /// A stored DXMT build for Intel only, as upstream ships it.
    func dxmtBuild(_ version: String) throws -> DXMTBuild {
        let path = root.appendingPathComponent("dxmt-\(version)")
        _ = try write("build-\(version)", "dxmt-\(version)/x86_64-windows/d3d11.dll")
        return DXMTBuild(version: version, path: path)
    }

    func payloadLib(_ version: String) throws -> URL {
        let lib = root.appendingPathComponent("toolkit-\(version)")
        try payload(at: lib, version: version)
        return lib
    }

    func dxmtDir(_ app: URL) -> URL {
        app.appendingPathComponent("Contents/SharedSupport/CrossOver/lib/dxmt")
    }

    /// Makes a stand-in library pass for MoltenVK, which an import checks by its name inside.
    func markAsMoltenVK(_ url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("MoltenVK".utf8))
    }

    /// A stored MoltenVK build with a given name and contents.
    func moltenVKBuild(named name: String, binary: String) throws -> MoltenVKBuild {
        let source = root.appendingPathComponent("\(name)/libMoltenVK.dylib")
        try fm.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileSafety.exists(source) { try fm.removeItem(at: source) }
        try fm.copyItem(at: URL(fileURLWithPath: binary), to: source)
        try markAsMoltenVK(source)
        return try MoltenVKLibrary.importBuild(source, directory: root.appendingPathComponent("mvk-library")) { _ in }
    }

    /// A stored MoltenVK build made from a real library, for all architectures or one.
    func moltenVKBuild(arch: String? = nil) throws -> MoltenVKBuild {
        let source = root.appendingPathComponent("mvk-source/libMoltenVK.dylib")
        try fm.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let arch {
            try Shell.check("/usr/bin/lipo", ["/usr/bin/true", "-thin", arch, "-output", source.path])
        } else {
            if FileSafety.exists(source) { try fm.removeItem(at: source) }
            try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: source)
        }
        try markAsMoltenVK(source)
        return try MoltenVKLibrary.importBuild(source, directory: root.appendingPathComponent("mvk-library")) { _ in }
    }

    func mvkSlots(_ app: URL) -> [URL] {
        ["lib64", "lib/x86_64"].map {
            app.appendingPathComponent("Contents/SharedSupport/CrossOver/\($0)/libMoltenVK.dylib")
        }
    }

    func request(_ app: CrossOverBundle, _ kit: Toolkit?, mode: PatchMode = .copy,
                         dxmt: DXMTBuild? = nil, moltenVK: MoltenVKBuild? = nil,
                         bottles: [BottleEnv.Bottle] = [],
                         graphics: GraphicsSettings = GraphicsSettings(fpsCap: 120, metalHUD: true)) -> PatchRequest {
        PatchRequest(crossOver: app, toolkit: kit, dxmt: dxmt, moltenVK: moltenVK,
                     mode: mode,
                     destination: root.appendingPathComponent("Patched.app"),
                     applicationsFolder: root.appendingPathComponent("Applications"), replaceExisting: false,
                     graphics: graphics, bottles: bottles, bottlesToInspect: [])
    }

    func assertSigned(_ url: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let result = try Shell.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", url.path])
        XCTAssertEqual(result.status, 0, result.stderr, file: file, line: line)
    }

    func quarantine(_ url: URL, value: String = "0081;1234;Test;") throws {
        let data = Data(value.utf8)
        let result = data.withUnsafeBytes { setxattr(url.path, "com.apple.quarantine", $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) }
        if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno)!) }
    }

    /// A runner as NotProton leaves it: its own loader, with the original kept beside it.
    func runner(_ name: String, original: String = "loader") throws -> URL {
        let wine = "runners/crossover-\(name)/CrossOver/lib/wine/x86_64-unix/wine"
        _ = try write("notproton's", wine)
        _ = try write(original, wine + ".notproton-orig")
        try fm.createDirectory(at: root.appendingPathComponent("runners/crossover-\(name)/CrossOver/lib64"), withIntermediateDirectories: true)
        return root.appendingPathComponent("runners/crossover-\(name)/CrossOver")
    }

    /// The start of a Windows DLL, then a marker.
    func dll(_ marker: String, builtin: Bool = false) -> Data {
        var data = Data(count: 0x100)
        data[0] = 0x4D; data[1] = 0x5A; data[0x3C] = 0x80
        data.replaceSubrange(0x4E..<0x5E, with: Data("This program can".utf8))
        if builtin { data.replaceSubrange(0x40..<0x50, with: DXVKLibrary.builtinMark) }
        return data + Data(marker.utf8)
    }

    /// A release archive with these files, in a folder named after it.
    func release(_ name: String, _ files: [String: Data]) throws -> URL {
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

    /// A stored KosmicKrisp build, and the folder with the app's loader and switch.
    func kosmicKrisp() throws -> (KosmicKrispBuild, URL) {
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
        // No probe, since a stand-in driver can't start on the GPU.
        let build = try KosmicKrispLibrary.importBuild(source, directory: root.appendingPathComponent("kk-library"),
                                                       support: support) { _ in }
        return (build, support)
    }
}
