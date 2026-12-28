import Foundation

/// A MoltenVK build, included with the app or added by the user.
struct MoltenVKBuild: Identifiable, Hashable, Sendable {
    /// The file's own name, since builds for different games report the same version.
    let name: String
    let version: String?
    let path: URL
    let architectures: [String]
    let importedAt: Date
    /// Included with the app, so it can't be removed.
    var isBuiltIn = false

    var id: String { name }
    var dylib: URL { path.appendingPathComponent(MoltenVKLibrary.dylibName) }
    var catalogue: MoltenVKLibrary.KnownBuild? { MoltenVKLibrary.known(for: name) }
    var displayName: String { catalogue?.title ?? name }
    /// The MoltenVK settings written with this build.
    var settings: [String: String] { catalogue?.settings ?? MoltenVKLibrary.allSettings }
    var menuTitle: String { catalogue.map { "\(displayName), for \($0.games)" } ?? displayName }
}

/// Imported MoltenVK builds, by file name.
enum MoltenVKLibrary {
    static let dylibName = "libMoltenVK.dylib"

    /// A build made for particular games.
    struct KnownBuild {
        let title: String
        let games: String
        /// Short enough for the patched app's name.
        let tag: String
        /// A step left to the user, in Steam or in the game.
        let setup: String?
        /// The launch option that step asks for.
        var launchOption: String?
        /// The games by Steam id, and the argument each needs. Under NotProton they also get the
        /// settings as launch options, since it doesn't read CrossOver's config.
        var steamApps: [(id: String, argument: String?)] = []
        /// The MoltenVK settings its games need.
        var settings = MoltenVKLibrary.argumentBuffers
    }

    /// Lifts Metal's limit of 16 samplers per shader, which id Tech games go past.
    static let argumentBuffers = ["MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS": "1"]

    /// Argument buffers and the shader cache settings Detroit needs. Also used for unknown builds.
    static let allSettings = argumentBuffers.merging([
        "MVK_CONFIG_SHADER_COMPRESSION_ALGORITHM": "3",
        "MVK_CONFIG_SHOULD_MAXIMIZE_CONCURRENT_COMPILATION": "1",
    ]) { $1 }

    /// Matches part of the name, since a build is named after its file: MoltenVK-standard-v1.4.2.
    static func known(for name: String) -> KnownBuild? {
        let lower = name.lowercased()
        let catalogue: [(key: String, build: KnownBuild)] = [
            ("doometernal", KnownBuild(title: "Doom Eternal build", games: "Doom Eternal", tag: "DOOM Eternal",
                                       setup: nil, steamApps: [("782330", nil)])),
            ("detroit", KnownBuild(title: "Detroit build", games: "Detroit: Become Human", tag: "Detroit",
                                   setup: "Detroit also needs its own game-side fixes. Follow the MoltenVK-Detroit instructions.",
                                   steamApps: [("1222140", nil)], settings: allSettings)),
            ("standard", KnownBuild(title: "Standard build", games: "Doom (2016) · Wolfenstein II", tag: "DOOM + Wolf",
                                    setup: "Doom (2016) needs +r_renderapi 1 in its Steam launch options, or it starts in OpenGL and quits. Wolfenstein II needs nothing.",
                                    launchOption: "+r_renderapi 1",
                                    steamApps: [("379720", "+r_renderapi 1"), ("612880", nil)]))
        ]
        return catalogue.first { lower.contains($0.key) }?.build
    }

    static let directory = BuildLibrary.directory("MoltenVK")

    private struct Manifest: Codable {
        var name: String
        var version: String?
        var architectures: [String]
        var importedAt: Date
        var sourceName: String?
    }

    static let manifestName = "moltenvk.json"

    /// A `.dylib`, or an archive holding one.
    static func looksLikeBuild(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "dylib" || DXMTLibrary.looksLikeArchive(url) || url.pathExtension.lowercased() == "zip"
    }

    static func isValid(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(dylibName).path)
    }

    /// The builds included with the app.
    static let builtInRoot = Bundle.main.resourceURL?.appendingPathComponent("MoltenVK", isDirectory: true)
    static func builtIn(root: URL? = builtInRoot) -> [MoltenVKBuild] {
        (root.map(BuildLibrary.folders) ?? []).filter(isValid).map { path in
            let dylib = path.appendingPathComponent(dylibName)
            return MoltenVKBuild(name: path.lastPathComponent, version: version(of: dylib), path: path,
                                 architectures: architectures(of: dylib), importedAt: .distantPast, isBuiltIn: true)
        }
    }

    /// The user's builds, then the included ones. One added under the same name wins.
    static func all(directory: URL = Self.directory, builtInRoot: URL? = builtInRoot) -> [MoltenVKBuild] {
        let added = list(directory: directory)
        let addedNames = Set(added.map(\.name))
        return added + builtIn(root: builtInRoot).filter { !addedNames.contains($0.name) }
    }

    static func list(directory: URL = Self.directory) -> [MoltenVKBuild] {
        BuildLibrary.folders(in: directory).filter(isValid).map { path in
            let manifest: Manifest? = JSONFile.read(from: path.appendingPathComponent(manifestName))
            let dylib = path.appendingPathComponent(dylibName)
            return MoltenVKBuild(name: manifest?.name ?? path.lastPathComponent, version: manifest?.version ?? version(of: dylib),
                                 path: path, architectures: manifest?.architectures ?? architectures(of: dylib),
                                 importedAt: manifest?.importedAt ?? .distantPast)
        }
        .sorted { $0.importedAt > $1.importedAt }
    }

    /// Adds a `.dylib`, or the one inside an archive.
    static func importBuild(_ source: URL, directory: URL = Self.directory, token: CancellationToken? = nil,
                            log: (String) -> Void) throws -> MoltenVKBuild {
        try BuildLibrary.withImportFolders(in: directory) { unpacked, staging in
            var dylib = source
            if source.pathExtension.lowercased() != "dylib" {
                try BuildLibrary.unpack(source, into: unpacked, token: token, log: log)
                guard let found = firstDylib(under: unpacked) else {
                    throw PatchError.io("No \(dylibName) was found inside \(source.lastPathComponent). Pick the MoltenVK build's .dylib, or the archive that contains it.")
                }
                dylib = found
            }
            // A bad file would break Vulkan for every game.
            let architectures = architectures(of: dylib)
            guard !architectures.isEmpty else {
                throw PatchError.io("\(dylib.lastPathComponent) is not a macOS library. Pick the libMoltenVK.dylib from a MoltenVK build.")
            }
            guard let contents = try? Data(contentsOf: dylib, options: .mappedIfSafe), contents.range(of: Data("MoltenVK".utf8)) != nil else {
                throw PatchError.io("\(dylib.lastPathComponent) isn't MoltenVK. Pick the libMoltenVK.dylib from a MoltenVK build.")
            }
            try FileManager.default.copyItem(at: dylib, to: staging.appendingPathComponent(dylibName))
            try BuildLibrary.clean(staging, token: token)
            let version = version(of: dylib)
            let name = buildName(from: source, version: version)
            let manifest = Manifest(name: name, version: version, architectures: architectures,
                                    importedAt: Date(), sourceName: source.lastPathComponent)
            try JSONFile.write(manifest, to: staging.appendingPathComponent(manifestName))
            let target = try BuildLibrary.store(staging, as: name, in: directory)
            log("Added MoltenVK build “\(name)” (\(architectures.joined(separator: ", "))) to the library")
            return MoltenVKBuild(name: name, version: manifest.version, path: target, architectures: architectures,
                                 importedAt: manifest.importedAt)
        }
    }

    static func remove(_ build: MoltenVKBuild) throws { try BuildLibrary.remove(build.path, from: directory) }

    /// The 64-bit architectures in a Mach-O file, from its header. `lipo` only comes with Xcode.
    static func architectures(of dylib: URL) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: dylib) else { return [] }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4096), head.count >= 8 else { return [] }
        func be32(_ offset: Int) -> UInt32 {
            head[head.startIndex + offset ..< head.startIndex + offset + 4]
                .reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
        func le32(_ offset: Int) -> UInt32 {
            (0..<4).reduce(UInt32(0)) { $0 | (UInt32(head[head.startIndex + offset + $1]) << (8 * UInt32($1))) }
        }
        func name(_ cpu: UInt32) -> String? {
            switch cpu {
            case 0x0100_0007: return "x86_64"
            case 0x0100_000c: return "arm64"
            default: return nil
            }
        }
        // Read big-endian, so today's little-endian files show up as 0xcffaedfe, not 0xfeedfacf.
        let magic = be32(0)
        switch magic {
        case 0xcafe_babe, 0xcafe_babf:                       // fat, always big-endian
            let count = Int(be32(4))
            guard count > 0, count < 32 else { return [] }
            let stride = magic == 0xcafe_babe ? 20 : 32
            return (0..<count).compactMap { i in
                let offset = 8 + i * stride
                return offset + 4 <= head.count ? name(be32(offset)) : nil
            }
        case 0xcffa_edfe, 0xcefa_edfe:                       // thin, little-endian
            return name(le32(4)).map { [$0] } ?? []
        case 0xfeed_facf, 0xfeed_face:                       // thin, big-endian
            return name(be32(4)).map { [$0] } ?? []
        default:
            return []
        }
    }

    /// MoltenVK reports its version as a bare "1.4.2" string inside the binary.
    static func version(of dylib: URL) -> String? {
        guard let result = try? Shell.run("/usr/bin/strings", ["-n", "5", dylib.path]), result.status == 0 else { return nil }
        return result.stdout.split(separator: "\n")
            .first { $0.range(of: "^[0-9]+\\.[0-9]+\\.[0-9]+$", options: .regularExpression) != nil }
            .map(String.init)
    }

    private static func firstDylib(under root: URL) -> URL? {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles]) else { return nil }
        var fallback: URL?
        for case let url as URL in walker where url.pathExtension.lowercased() == "dylib" {
            if url.lastPathComponent == dylibName { return url }
            fallback = fallback ?? url
        }
        return fallback
    }

    /// The file's name, or its folder's for a bare libMoltenVK.dylib. A folder like Downloads says
    /// nothing, so the version is used there.
    private static func buildName(from source: URL, version: String?) -> String {
        let name = BuildLibrary.stem(of: source.lastPathComponent)
        let folder = source.deletingLastPathComponent().lastPathComponent
        guard name.lowercased() == "libmoltenvk", !folder.isEmpty else { return name }
        return ["downloads", "desktop", "documents"].contains(folder.lowercased()) ? "MoltenVK " + (version ?? "build") : folder
    }
}
