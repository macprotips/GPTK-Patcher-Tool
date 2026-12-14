import Foundation

/// A DXVK build stored in the app's library, laid out the way CrossOver keeps `lib/dxvk`.
struct DXVKBuild: Identifiable, Hashable, Sendable {
    /// The archive's name without its extension, which is what tells forks apart.
    let name: String
    let version: String?
    /// Built on DXVK 1.x, which runs on MoltenVK. 2.x and later need Vulkan 1.3, which only
    /// KosmicKrisp provides.
    let runsOnMoltenVK: Bool
    let path: URL
    let importedAt: Date
    /// Built by Sikarugir for KosmicKrisp, which drops upstream's need for fillModeNonSolid.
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

/// Keeps imported builds in ~/Library/Application Support/GPTKPatcher/DXVK/<name>/. Releases
/// ship `x64` and `x32` folders, or `x86_64-windows` and `i386-windows`, sometimes inside
/// another folder; they are stored as the latter, which is what CrossOver loads.
enum DXVKLibrary {
    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/GPTKPatcher/DXVK", isDirectory: true)
    }

    static let manifestName = "dxvk.json"

    /// The fork and version, read from the archive's name: "dxvk-sarek-1.14.1" is DXVK-Sarek 1.14.1.
    static func displayName(for name: String) -> String {
        let lower = name.lowercased()
        let family = lower.contains("sarek") ? "DXVK-Sarek"
            : lower.contains("gplasync") ? "DXVK-gplasync"
            : lower.contains("macos") ? "DXVK-macOS"
            : "DXVK"
        return version(in: name).map { "\(family) \($0)" } ?? family
    }

    static func version(in name: String) -> String? {
        name.range(of: #"\d+\.\d+(\.\d+)?"#, options: .regularExpression).map { String(name[$0]) }
    }

    /// The DLLs CrossOver's DXVK backend can take over. Anything else a fork ships, such as a
    /// ddraw.dll, stays out, since it would apply to every game set to DXVK.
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
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.compactMap { name -> DXVKBuild? in
            guard !name.hasPrefix(".") else { return nil }
            let path = directory.appendingPathComponent(name, isDirectory: true)
            guard isValid(path), let manifest = readManifest(in: path) else { return nil }
            return DXVKBuild(name: manifest.name, version: manifest.version, runsOnMoltenVK: manifest.runsOnMoltenVK,
                             path: path, importedAt: manifest.importedAt,
                             bySikarugir: isSikarugir(path.appendingPathComponent("x86_64-windows/d3d11.dll")))
        }
        .sorted { $0.importedAt > $1.importedAt }
    }

    /// Unpacks a release into the library, ready to be copied into `lib/dxvk` as it is.
    static func importArchive(_ archive: URL, directory: URL = Self.directory, token: CancellationToken? = nil,
                              log: (String) -> Void) throws -> DXVKBuild {
        let lock = try OperationLock()
        defer { lock.unlock() }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let unpack = directory.appendingPathComponent(".unpacking", isDirectory: true)
        let staging = directory.appendingPathComponent(".importing", isDirectory: true)
        for folder in [unpack, staging] {
            if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(at: unpack); try? fm.removeItem(at: staging) }

        log("Unpacking \(archive.lastPathComponent)…")
        try Shell.check("/usr/bin/tar", ["-xf", archive.path, "-C", unpack.path], token: token)
        let folders = architectureFolders(under: unpack)
        guard let x64 = folders["x86_64-windows"] else {
            throw PatchError.io("That archive doesn't contain a DXVK build. Expected an x64 folder with d3d11.dll inside, like the dxvk-x.y.z.tar.gz from a DXVK release.")
        }
        let runsOnMoltenVK = isVersion1(x64.appendingPathComponent("d3d11.dll"))

        for (arch, source) in folders {
            let target = staging.appendingPathComponent(arch, isDirectory: true)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            for file in libraries where fm.fileExists(atPath: source.appendingPathComponent(file).path) {
                // DXVK 1.x draws through Wine's own dxgi, as CrossOver's build does. Its dxgi.dll
                // would replace that and break D3D10 and D3D11 games.
                if file == "dxgi.dll", runsOnMoltenVK { continue }
                let dll = target.appendingPathComponent(file)
                try fm.copyItem(at: source.appendingPathComponent(file), to: dll)
                if try markAsBuiltin(dll) { log("Marked \(arch)/\(file) as a Wine built-in DLL") }
            }
        }
        try Shell.check("/bin/chmod", ["-R", "u+w", staging.path], token: token)
        try Quarantine.strip(under: staging, token: token)

        let name = stem(of: archive.lastPathComponent)
        guard FileSafety.isSafeComponent(name) else {
            throw PatchError.io("Rename the archive to something simpler; “\(name)” cannot be used as a name.")
        }
        let version = Self.version(in: name)
        let manifest = Manifest(name: name, version: version, runsOnMoltenVK: runsOnMoltenVK,
                                importedAt: Date(), sourceName: archive.lastPathComponent)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: staging.appendingPathComponent(manifestName))

        let target = directory.appendingPathComponent(name, isDirectory: true)
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.moveItem(at: staging, to: target)
        let build = DXVKBuild(name: name, version: version, runsOnMoltenVK: runsOnMoltenVK, path: target, importedAt: manifest.importedAt,
                              bySikarugir: isSikarugir(target.appendingPathComponent("x86_64-windows/d3d11.dll")))
        log("Added \(build.displayName) to the library. \(build.detail).")
        return build
    }

    static func remove(_ build: DXVKBuild) throws {
        guard build.path.path.hasPrefix(directory.path) else { return }
        try FileManager.default.removeItem(at: build.path)
    }

    /// The folders holding d3d11.dll, keyed by the name CrossOver gives that architecture. When an
    /// archive holds more than one build, the shallowest 64-bit one wins and its 32-bit half is
    /// taken from beside it, so the two never come from different builds.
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

    /// DXVK 1.x asks for a Vulkan 1.1 instance and 2.x for 1.3; the message naming it is the
    /// most reliable sign of which one a build is, whatever the fork calls itself.
    static func isVersion1(_ d3d11: URL) -> Bool {
        guard let data = try? Data(contentsOf: d3d11, options: .mappedIfSafe) else { return false }
        return data.range(of: Data("Failed to create Vulkan 1.1 instance".utf8)) != nil
    }

    /// Sikarugir's builds log as "DXVK-Sikarugir".
    static func isSikarugir(_ d3d11: URL) -> Bool {
        guard let data = try? Data(contentsOf: d3d11, options: .mappedIfSafe) else { return false }
        return data.range(of: Data("DXVK-Sikarugir".utf8)) != nil
    }

    /// The 26.x stock DXVK is a 1.x build but still rejects every D3D11
    /// feature level on drivers without fillModeNonSolid. Sarek and Sikarugir
    /// have different requirements, so use the embedded build marker.
    static func isCrossOver1103(_ d3d11: URL) -> Bool {
        guard let data = try? Data(contentsOf: d3d11, options: .mappedIfSafe) else { return false }
        return data.range(of: Data("cxaddon-1.10.3-".utf8)) != nil
    }

    static func needsFillModeNonSolid(_ d3d11: URL) -> Bool {
        FileManager.default.fileExists(atPath: d3d11.path) && !isSikarugir(d3d11)
            && (!isVersion1(d3d11) || isCrossOver1103(d3d11))
    }

    static let builtinMark = Data("Wine builtin DLL".utf8)

    /// Wine only loads a DLL from CrossOver's folders when it carries this mark, and otherwise
    /// falls back to its own without saying so. It goes where winebuild puts it, in the unused
    /// DOS stub. Returns false when the file already had it.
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

    private static func stem(of file: String) -> String {
        for suffix in [".tar.gz", ".tar.xz", ".tgz", ".tar", ".zip"] where file.lowercased().hasSuffix(suffix) {
            return String(file.dropLast(suffix.count))
        }
        return file
    }

    private static func readManifest(in folder: URL) -> Manifest? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(manifestName)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Manifest.self, from: data)
    }
}
