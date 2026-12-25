import Foundation

/// A DXVK build stored in the app's library, laid out the way CrossOver keeps `lib/dxvk`.
struct DXVKBuild: Identifiable, Hashable, Sendable {
    /// The archive's name, which is what tells forks apart.
    let name: String
    let version: String?
    /// DXVK 1.x. Later versions need Vulkan 1.3, which only KosmicKrisp has.
    let runsOnMoltenVK: Bool
    let path: URL
    let importedAt: Date
    /// Made for KosmicKrisp, without upstream's need for fillModeNonSolid.
    var bySikarugir = false

    var id: String { name }

    var needsFillModeNonSolid: Bool {
        !bySikarugir && (!runsOnMoltenVK || DXVKLibrary.isCrossOver1103(path.appendingPathComponent("x86_64-windows/d3d11.dll")))
    }

    var displayName: String { DXVKLibrary.displayName(for: name) }

    var detail: String {
        runsOnMoltenVK ? "Runs on MoltenVK" : "Needs KosmicKrisp"
    }
}

/// Imported DXVK builds, by archive name. Releases call their folders `x64` and `x32`, which are
/// stored as `x86_64-windows` and `i386-windows`, the names CrossOver uses.
enum DXVKLibrary {
    static let directory = BuildLibrary.directory("DXVK")

    static let manifestName = "dxvk.json"

    /// The fork and version, read from the archive's name: "dxvk-sarek-1.14.1" is DXVK-Sarek 1.14.1.
    static func displayName(for name: String) -> String {
        let lower = name.lowercased()
        let family = lower.contains("sarek") ? "DXVK-Sarek"
            : lower.contains("gplasync") ? "DXVK-gplasync"
            : lower.contains("macos") ? "DXVK-macOS"
            : "DXVK"
        return BuildLibrary.version(in: name).map { "\(family) \($0)" } ?? family
    }

    /// The DLLs CrossOver loads from DXVK. Extras a fork ships, such as ddraw.dll, are left out,
    /// since every game set to DXVK would get them.
    static let libraries = ["d3d8.dll", "d3d9.dll", "d3d10.dll", "d3d10_1.dll", "d3d10core.dll", "d3d11.dll", "dxgi.dll"]

    private struct Manifest: Codable {
        var name: String
        var version: String?
        var runsOnMoltenVK: Bool
        var importedAt: Date
        var sourceName: String?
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
                  bySikarugir: isSikarugir(path.appendingPathComponent("x86_64-windows/d3d11.dll")))
    }

    /// Adds a release archive, ready to be copied into `lib/dxvk`.
    static func importArchive(_ archive: URL, directory: URL = Self.directory, token: CancellationToken? = nil,
                              log: (String) -> Void) throws -> DXVKBuild {
        try BuildLibrary.withImportFolders(in: directory) { unpacked, staging in
            try BuildLibrary.unpack(archive, into: unpacked, token: token, log: log)
            let fm = FileManager.default
            let folders = architectureFolders(under: unpacked)
            guard let x64 = folders["x86_64-windows"] else {
                throw PatchError.io("That archive doesn't contain a DXVK build. Expected an x64 folder with d3d11.dll inside, like the dxvk-x.y.z.tar.gz from a DXVK release.")
            }
            let runsOnMoltenVK = isVersion1(x64.appendingPathComponent("d3d11.dll"))
            // DXVK 1.x draws through Wine's own dxgi, and breaks D3D10 and D3D11 games with another.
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
            try BuildLibrary.clean(staging, token: token)

            let name = BuildLibrary.stem(of: archive.lastPathComponent)
            let manifest = Manifest(name: name, version: BuildLibrary.version(in: name), runsOnMoltenVK: runsOnMoltenVK,
                                    importedAt: Date(), sourceName: archive.lastPathComponent)
            try JSONFile.write(manifest, to: staging.appendingPathComponent(manifestName))
            let build = build(at: try BuildLibrary.store(staging, as: name, in: directory), manifest)
            log("Added \(build.displayName) to the library. \(build.detail).")
            return build
        }
    }

    static func remove(_ build: DXVKBuild) throws { try BuildLibrary.remove(build.path, from: directory) }

    /// The folders holding d3d11.dll, by the name CrossOver gives each. With more than one build in
    /// an archive, takes the shallowest 64-bit one and the 32-bit one beside it.
    static func architectureFolders(under root: URL) -> [String: URL] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles]) else { return [:] }
        var x64: [URL] = [], x32: [URL] = []
        for case let url as URL in walker where url.lastPathComponent.lowercased() == "d3d11.dll" {
            let folder = url.deletingLastPathComponent()
            switch folder.lastPathComponent.lowercased() {
            case "x64", "x86_64-windows": x64.append(folder)
            case "x32", "i386-windows": x32.append(folder)
            default: break
            }
        }
        guard let main = x64.min(by: { $0.pathComponents.count < $1.pathComponents.count }) else { return [:] }
        var found = ["x86_64-windows": main]
        if let pair = x32.first(where: { $0.deletingLastPathComponent() == main.deletingLastPathComponent() }) {
            found["i386-windows"] = pair
        }
        return found
    }

    // MARK: Telling builds apart, by text in their d3d11.dll

    /// DXVK 1.x asks for a Vulkan 1.1 instance and 2.x for 1.3, whatever a fork calls itself.
    static func isVersion1(_ d3d11: URL) -> Bool { contains("Failed to create Vulkan 1.1 instance", d3d11) }
    /// Gcenx's builds for KosmicKrisp.
    static func isSikarugir(_ d3d11: URL) -> Bool { contains("DXVK-Sikarugir", d3d11) }
    /// CrossOver 26's own DXVK, a 1.x build that still needs fillModeNonSolid.
    static func isCrossOver1103(_ d3d11: URL) -> Bool { contains("cxaddon-1.10.3-", d3d11) }

    private static func contains(_ text: String, _ file: URL) -> Bool {
        (try? Data(contentsOf: file, options: .mappedIfSafe))?.range(of: Data(text.utf8)) != nil
    }

    static func needsFillModeNonSolid(_ d3d11: URL) -> Bool {
        FileManager.default.fileExists(atPath: d3d11.path) && !isSikarugir(d3d11)
            && (!isVersion1(d3d11) || isCrossOver1103(d3d11))
    }

    static let builtinMark = Data("Wine builtin DLL".utf8)

    /// Adds the mark Wine needs to load a DLL from CrossOver's folders, in the unused DOS stub where
    /// winebuild puts it. Without it Wine silently uses its own. False when it was already there.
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
