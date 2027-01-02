import Foundation

struct DXVKBuild: Identifiable, Hashable, Sendable {
    /// Forks can share a version number, so the archive name identifies the build.
    let name: String
    let version: String?
    /// DXVK 2.x and later require KosmicKrisp.
    let runsOnMoltenVK: Bool
    let path: URL
    let importedAt: Date
    /// Sikarugir builds do not require fillModeNonSolid.
    var bySikarugir = false
    /// Older imports did not retain ARM64X files.
    var arm64Files: [String]?

    var id: String { name }

    var displayName: String { DXVKLibrary.displayName(for: name) }

    var menuTitle: String { bySikarugir ? "\(displayName) (Gcenx)" : displayName }

    /// Keep import order within each group. The CLI and saved patch names stay unchanged.
    static func menuOrder(_ lhs: Self, _ rhs: Self) -> Bool {
        lhs.bySikarugir && !rhs.bySikarugir
    }
}

/// Inspect each DLL independently. Archive names and the absence of a 1.x marker are inconclusive.
struct DXVKRequirements {
    let needsVulkan13: Bool
    let needsFillModeNonSolid: Bool

    init(_ dll: URL) {
        let bytes = try? Data(contentsOf: dll, options: .mappedIfSafe)
        func has(_ marker: String) -> Bool { bytes?.range(of: Data(marker.utf8)) != nil }

        let stock = has("cxaddon-1.10.3-")
        let modern = has("Failed to create Vulkan 1.3 instance")
            || (has("Device does not support Vulkan ") && (has("\0v2.") || has("\0v3.")))
        needsVulkan13 = modern && !stock && !has("Failed to create Vulkan 1.1 instance")
        needsFillModeNonSolid = (stock || needsVulkan13) && !has("DXVK-Sikarugir")
    }
}

/// Map DXVK release folders to CrossOver’s Windows library directories.
enum DXVKLibrary {
    static let directory = BuildLibrary.directory("DXVK")

    static let manifestName = "dxvk.json"
    static let armFolder = "aarch64-windows"

    static func displayName(for name: String) -> String {
        let lower = name.lowercased()
        let family = lower.contains("sarek") ? "DXVK-Sarek"
            : lower.contains("gplasync") ? "DXVK-gplasync"
            : lower.contains("macos") ? "DXVK-macOS"
            : "DXVK"
        return BuildLibrary.version(in: name).map { "\(family) \($0)" } ?? family
    }

    /// Extra DLLs such as ddraw.dll would affect every DXVK game.
    static let libraries = ["d3d8.dll", "d3d9.dll", "d3d10.dll", "d3d10_1.dll", "d3d10core.dll", "d3d11.dll", "dxgi.dll"]

    private struct Manifest: Codable {
        var name: String
        var version: String?
        var runsOnMoltenVK: Bool
        var importedAt: Date
        var sourceName: String?
        var arm64Files: [String]?
    }

    static func isValid(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent("x86_64-windows/d3d11.dll").path)
    }

    static func list(directory: URL = Self.directory) -> [DXVKBuild] {
        BuildLibrary.folders(in: directory).filter(isValid).compactMap { path in
            JSONFile.read(from: path.appendingPathComponent(manifestName)).map { build(at: path, $0) }
        }
        .sorted { $0.importedAt > $1.importedAt }
    }

    private static func build(at path: URL, _ manifest: Manifest) -> DXVKBuild {
        DXVKBuild(name: manifest.name, version: manifest.version, runsOnMoltenVK: manifest.runsOnMoltenVK,
                  path: path, importedAt: manifest.importedAt,
                  bySikarugir: isSikarugir(path.appendingPathComponent("x86_64-windows/d3d11.dll")),
                  arm64Files: manifest.arm64Files)
    }

    static func importArchive(_ archive: URL, directory: URL = Self.directory, token: CancellationToken? = nil,
                              log: (String) -> Void) throws -> DXVKBuild {
        try BuildLibrary.withImportFolders(in: directory) { unpacked, staging in
            try BuildLibrary.unpack(archive, into: unpacked, token: token, log: log)
            let fm = FileManager.default
            let folders = try architectureFolders(under: unpacked)
            guard let x64 = folders["x86_64-windows"] else {
                throw PatchError.io("That archive doesn't contain a DXVK build. Expected an x64 folder with d3d11.dll inside, like the dxvk-x.y.z.tar.gz from a DXVK release.")
            }
            let runsOnMoltenVK = isVersion1(x64.appendingPathComponent("d3d11.dll"))
            // DXVK 1.x draws through Wine's own dxgi.
            let wanted = libraries.filter { !runsOnMoltenVK || $0 != "dxgi.dll" }
            for (arch, source) in folders {
                let target = staging.appendingPathComponent(arch, isDirectory: true)
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                for file in wanted where fm.fileExists(atPath: source.appendingPathComponent(file).path) {
                    let dll = target.appendingPathComponent(file)
                    try fm.copyItem(at: source.appendingPathComponent(file), to: dll)
                    if try markAsBuiltin(dll) { log("Marked \(arch)/\(file) as a Wine built-in DLL") }
                }
            }
            let armFiles = armLibraries(in: staging)
            if folders[armFolder] != nil, !validARMFiles(armFiles, in: staging) {
                throw PatchError.io("The ARM64X files are incomplete or have the wrong architecture. Choose a complete DXVK release.")
            }
            try BuildLibrary.clean(staging, token: token)

            let name = BuildLibrary.stem(of: archive.lastPathComponent)
            let manifest = Manifest(name: name, version: BuildLibrary.version(in: name), runsOnMoltenVK: runsOnMoltenVK,
                                    importedAt: Date(), sourceName: archive.lastPathComponent, arm64Files: armFiles)
            try JSONFile.write(manifest, to: staging.appendingPathComponent(manifestName))
            let build = build(at: try BuildLibrary.store(staging, as: name, in: directory), manifest)
            log("Added \(build.displayName) to the library.")
            return build
        }
    }

    static func remove(_ build: DXVKBuild) throws { try BuildLibrary.remove(build.path, from: directory) }

    /// Only combine architectures from the same release directory.
    static func architectureFolders(under root: URL) throws -> [String: URL] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles]) else { return [:] }
        let fm = FileManager.default
        var x64: [URL] = []
        for case let url as URL in walker where ["x64", "x86_64-windows"].contains(url.lastPathComponent.lowercased()) {
            if fm.fileExists(atPath: url.appendingPathComponent("d3d11.dll").path) { x64.append(url) }
        }
        guard let main = x64.min(by: { $0.pathComponents.count < $1.pathComponents.count }) else { return [:] }
        var found = ["x86_64-windows": main]
        let siblings = try fm.contentsOfDirectory(at: main.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        for folder in siblings where fm.isDirectory(folder) {
            switch folder.lastPathComponent.lowercased() {
            case "x32", "i386-windows":
                if fm.fileExists(atPath: folder.appendingPathComponent("d3d11.dll").path) { found["i386-windows"] = folder }
            case "arm64x", armFolder:
                guard found[armFolder] == nil else { throw PatchError.io("The archive contains two ARM64 DXVK folders.") }
                found[armFolder] = folder
            default: break
            }
        }
        return found
    }

    static func armLibraries(in root: URL) -> [String] {
        let folder = root.appendingPathComponent(armFolder)
        return libraries.filter { FileSafety.exists(folder.appendingPathComponent($0)) }
    }

    static func validARMFiles(_ expected: [String], in root: URL) -> Bool {
        let folder = root.appendingPathComponent(armFolder)
        guard expected.contains("d3d11.dll"), armLibraries(in: root) == expected else { return false }
        for name in ["d3d9.dll", "dxgi.dll"] where !expected.contains(name) {
            if FileSafety.exists(root.appendingPathComponent("x86_64-windows/" + name)) { return false }
        }
        return expected.allSatisfy { WindowsDLL.machine(folder.appendingPathComponent($0)) == 0xaa64 }
    }

    // MARK: Build identification

    /// DXVK 1.x asks for a Vulkan 1.1 instance and 2.x for 1.3, whatever a fork calls itself.
    static func isVersion1(_ d3d11: URL) -> Bool { contains("Failed to create Vulkan 1.1 instance", d3d11) }
    static func isSikarugir(_ d3d11: URL) -> Bool { contains("DXVK-Sikarugir", d3d11) }
    private static func contains(_ text: String, _ file: URL) -> Bool {
        (try? Data(contentsOf: file, options: .mappedIfSafe))?.range(of: Data(text.utf8)) != nil
    }

    static let builtinMark = Data("Wine builtin DLL".utf8)

    /// Wine needs its built-in marker in the DOS stub. Returns false if already marked.
    static func markAsBuiltin(_ dll: URL) throws -> Bool {
        var data = try Data(contentsOf: dll)
        let start = data.startIndex
        guard data.count > 0x60, data[start] == 0x4D, data[start + 1] == 0x5A else {
            throw PatchError.io("\(dll.lastPathComponent) is not a Windows DLL.")
        }
        if data[(start + 0x40)..<(start + 0x50)] == builtinMark { return false }
        let header = data[(start + 0x3C)..<(start + 0x40)].reversed().reduce(0) { $0 << 8 | Int($1) }
        guard header >= 0x60 else {
            throw PatchError.io("\(dll.lastPathComponent) has no room for Wine's built-in mark.")
        }
        data.replaceSubrange((start + 0x40)..<(start + 0x60), with: builtinMark + Data(count: 16))
        try data.write(to: dll, options: .atomic)
        return true
    }
}
