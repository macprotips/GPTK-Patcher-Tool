import Foundation

/// A KosmicKrisp build in the library: the driver and the libraries it loads from beside itself.
struct KosmicKrispBuild: Identifiable, Hashable, Sendable {
    let name: String
    let path: URL
    let architectures: [String]
    let importedAt: Date
    /// Whether upstream DXVK 2.x runs on it, which takes fillModeNonSolid. Nil when not checked.
    var runsDXVK2: Bool?

    var id: String { name }
    var driver: URL { path.appendingPathComponent(KosmicKrispLibrary.driverName) }

    /// The files for one architecture: the build's own folder, or the matching half added later.
    func folder(for arch: String) -> URL? {
        if MoltenVKLibrary.architectures(of: driver).contains(arch) { return path }
        let half = path.appendingPathComponent(arch, isDirectory: true)
        return KosmicKrispLibrary.isValid(half) ? half : nil
    }

    var displayName: String { KosmicKrispLibrary.displayName(for: name) }
    var version: String? { KosmicKrispLibrary.version(in: name) }
    var menuTitle: String { name.lowercased().contains("maclauncher") ? "\(displayName), MacLauncher build" : displayName }
}

/// Imported builds of KosmicKrisp, LunarG's Vulkan driver for Apple silicon. Wine reaches it through
/// the Vulkan loader and the switch in this app's Resources/KosmicKrisp folder.
enum KosmicKrispLibrary {
    static let driverName = "libvulkan_kosmickrisp.dylib"
    static let manifestName = "kosmickrisp.json"
    /// The driver description the loader reads.
    static let icdName = "kosmickrisp_icd.json"
    static let loaderName = "libvulkan.1.dylib"
    static let probeName = "vulkan-probe"
    /// Read by the switch: 1 gives a game KosmicKrisp instead of MoltenVK.
    static let switchVariable = "KOSMICKRISP"

    static func displayName(for name: String) -> String {
        version(in: name).map { "KosmicKrisp \($0)" } ?? "KosmicKrisp"
    }

    static func version(in name: String) -> String? {
        name.range(of: #"\d+\.\d+(\.\d+)?(-devel)?"#, options: .regularExpression).map { String(name[$0]) }
    }

    /// The Mesa version and git hash in the driver, "27.0.0-devel (git-738cc953de". The x86_64 and
    /// arm64 files of one release have the same one.
    static func driverStamp(of driver: URL) -> String? {
        guard let data = try? Data(contentsOf: driver, options: .alwaysMapped) else { return nil }
        let marker = Data(" (git-".utf8)
        var from = data.startIndex
        while let hit = data.range(of: marker, in: from..<data.endIndex) {
            let start = data[..<hit.lowerBound].lastIndex { $0 == 0 || $0 == 0x20 }.map { $0 + 1 } ?? data.startIndex
            let found = String(decoding: data[start..<hit.lowerBound], as: UTF8.self)
            if version(in: found) != nil {
                return found + String(decoding: data[hit.lowerBound...].prefix { $0 != 0x29 && $0 != 0 }.prefix(64), as: UTF8.self)
            }
            from = hit.upperBound
        }
        return nil
    }

    /// Built on Metal 4, so nothing older can run it.
    static var isSupported: Bool { ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)) }

    static let directory = BuildLibrary.directory("KosmicKrisp")

    /// The loader and the switch included with the app.
    static var bundled: URL? { Bundle.main.resourceURL?.appendingPathComponent("KosmicKrisp", isDirectory: true) }

    private struct Manifest: Codable {
        var name: String
        var architectures: [String]
        var importedAt: Date
        var sourceName: String?
        var runsDXVK2: Bool?
    }

    static func looksLikeBuild(_ url: URL) -> Bool { url.lastPathComponent == driverName || isValid(url) }

    static func isValid(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(driverName).path)
    }

    static func list(directory: URL = Self.directory) -> [KosmicKrispBuild] {
        BuildLibrary.folders(in: directory).filter(isValid).compactMap { path in
            JSONFile.read(from: path.appendingPathComponent(manifestName)).map { build(at: path, $0) }
        }
        .sorted { $0.importedAt > $1.importedAt }
    }

    private static func build(at path: URL, _ manifest: Manifest) -> KosmicKrispBuild {
        KosmicKrispBuild(name: manifest.name, path: path, architectures: manifest.architectures,
                         importedAt: manifest.importedAt, runsDXVK2: manifest.runsDXVK2)
    }

    /// Adds a build from an archive, a folder or the driver itself, once it has started on this Mac.
    static func importBuild(_ source: URL, directory: URL = Self.directory, support: URL? = Self.bundled,
                            token: CancellationToken? = nil, log: (String) -> Void) throws -> KosmicKrispBuild {
        try BuildLibrary.withImportFolders(in: directory) { unpacked, staging in
            let driver = try locateDriver(in: source, unpackingInto: unpacked, token: token, log: log)
            // Intel bottles load an x86_64 driver, and CrossOver Preview's ARM64 bottles an arm64 one.
            let archs = MoltenVKLibrary.architectures(of: driver)
            guard archs.contains("x86_64") || archs.contains("arm64") else {
                throw PatchError.io(archs.isEmpty
                    ? "\(driverName) is not a macOS library."
                    : "This KosmicKrisp build is \(archs.joined(separator: " + ")) only. CrossOver needs an x86_64 or arm64 build.")
            }
            // Only the build's own files, since a driver can be picked straight from Downloads.
            let folder = driver.deletingLastPathComponent()
            for item in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where belongsToBuild(item) {
                try Shell.check("/bin/cp", ["-Rp", folder.appendingPathComponent(item).path, staging.path], token: token)
            }
            try BuildLibrary.clean(staging, token: token)

            let stamp = driverStamp(of: driver)
            var name = buildName(from: source, driver: driver)
            if version(in: name) == nil, let found = stamp.flatMap(version(in:)) { name += "-" + found }
            guard FileSafety.isSafeComponent(name) else { throw BuildLibrary.unusableName(name) }
            let runsDXVK2 = try probe(staging, arch: archs.contains("x86_64") ? "x86_64" : "arm64",
                                      support: support, token: token, log: log)
            let manifest = Manifest(name: name, architectures: archs, importedAt: Date(),
                                    sourceName: source.lastPathComponent, runsDXVK2: runsDXVK2)
            if archs.count == 1, let stamp, let joined = try join(staging, manifest, stamp: stamp, in: directory, log: log) {
                return joined
            }
            try JSONFile.write(manifest, to: staging.appendingPathComponent(manifestName))
            // The same driver added again, under any name, replaces the earlier copy.
            for other in list(directory: directory) where isSameDriver(other.driver, staging) {
                try FileManager.default.removeItem(at: other.path)
            }
            let build = build(at: try BuildLibrary.store(staging, as: name, in: directory), manifest)
            log("Added \(build.displayName) to the library.")
            return build
        }
    }

    /// Gcenx ships a file per architecture. Adds this half to the build in the library that has the
    /// other half of the same release, or returns nil when there isn't one.
    private static func join(_ staging: URL, _ added: Manifest, stamp: String, in directory: URL,
                             log: (String) -> Void) throws -> KosmicKrispBuild? {
        let fm = FileManager.default
        let arch = added.architectures[0]
        for other in list(directory: directory) where driverStamp(of: other.driver) == stamp && other.runsDXVK2 == added.runsDXVK2 {
            if let known = other.folder(for: arch) {
                if other.architectures.count > 1, isSameDriver(known.appendingPathComponent(driverName), staging) { return other }
                continue
            }
            let half = other.path.appendingPathComponent(arch, isDirectory: true)
            if fm.fileExists(atPath: half.path) { try fm.removeItem(at: half) }
            try fm.moveItem(at: staging, to: half)
            var joined = added
            joined.name = other.name
            joined.architectures = (other.architectures + [arch]).sorted().reversed()
            try JSONFile.write(joined, to: other.path.appendingPathComponent(manifestName))
            log("Added the \(arch) half of \(other.displayName) to the library.")
            return build(at: other.path, joined)
        }
        return nil
    }

    private static func isSameDriver(_ driver: URL, _ folder: URL) -> Bool {
        FileManager.default.contentsEqual(atPath: driver.path, andPath: folder.appendingPathComponent(driverName).path)
    }

    private static func locateDriver(in source: URL, unpackingInto folder: URL, token: CancellationToken?,
                                     log: (String) -> Void) throws -> URL {
        if source.lastPathComponent == driverName { return source }
        if FileManager.default.isDirectory(source) { return source.appendingPathComponent(driverName) }
        try BuildLibrary.unpack(source, into: folder, token: token, log: log)
        guard let found = findDriver(under: folder) else {
            throw PatchError.io("No \(driverName) was found inside \(source.lastPathComponent). Pick a KosmicKrisp build, or the archive it came in.")
        }
        return found
    }

    /// Starts the build on this Mac's GPU through the app's loader, as Wine will. Returns whether
    /// upstream DXVK 2.x runs on it, or nil when the app has no probe.
    private static func probe(_ folder: URL, arch: String, support: URL?, token: CancellationToken?, log: (String) -> Void) throws -> Bool? {
        let fm = FileManager.default
        guard let support, fm.isExecutableFile(atPath: support.appendingPathComponent(probeName).path) else { return nil }
        let loader = folder.appendingPathComponent(loaderName)
        try? fm.removeItem(at: loader)
        try fm.copyItem(at: support.appendingPathComponent(loaderName), to: loader)
        try driverDescription(for: folder).write(to: folder.appendingPathComponent(icdName))
        let result = try Shell.run("/usr/bin/arch", ["-" + arch, support.appendingPathComponent(probeName).path, folder.path],
                                   token: token, timeout: 60)
        try token?.checkpoint()
        guard result.status == 0 else {
            let reason = result.stderr.split(separator: "\n").last.map(String.init) ?? "it exited with status \(result.status)"
            throw PatchError.io("This KosmicKrisp build did not start on this Mac (\(reason)). Try another build.")
        }
        let values = Dictionary(result.stdout.split(separator: "\n").compactMap { line -> (String, String)? in
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }) { $1 }
        log("KosmicKrisp started on \(values["device"] ?? "the GPU") with Vulkan \(values["api"] ?? "?").")
        return values["fillModeNonSolid"].map { $0 == "1" }
    }

    static func remove(_ build: KosmicKrispBuild) throws { try BuildLibrary.remove(build.path, from: directory) }

    /// The description the loader needs, with the Vulkan version the build's own one declares. The
    /// loader withholds newer features from a driver it takes for Vulkan 1.0.
    static func driverDescription(for folder: URL) -> Data {
        var api = "1.4.0"
        let fm = FileManager.default
        for file in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where file.hasSuffix(".json") && file != icdName {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(file)),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let icd = json["ICD"] as? [String: Any], let declared = icd["api_version"] as? String else { continue }
            api = declared
        }
        let description: [String: Any] = [
            "file_format_version": "1.0.1",
            "ICD": ["library_path": "./" + driverName, "api_version": api, "is_portability_driver": false],
        ]
        return (try? JSONSerialization.data(withJSONObject: description, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    /// The x86_64 driver when an archive holds one per architecture, otherwise the first.
    private static func findDriver(under root: URL) -> URL? {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles]) else { return nil }
        let drivers = walker.compactMap { $0 as? URL }.filter { $0.lastPathComponent == driverName }
        return drivers.first { MoltenVKLibrary.architectures(of: $0).contains("x86_64") } ?? drivers.first
    }

    /// Libraries, their descriptions, game fixes and licences.
    private static func belongsToBuild(_ item: String) -> Bool {
        let lower = item.lowercased()
        return lower.hasSuffix(".dylib") || lower.hasSuffix(".json") || lower.hasSuffix(".conf")
            || lower == "lib" || lower == "licenses"
    }

    /// The archive's or folder's name, or the folder a bare driver is in.
    private static func buildName(from source: URL, driver: URL) -> String {
        let name = BuildLibrary.stem(of: (source == driver ? driver.deletingLastPathComponent() : source).lastPathComponent)
        return name.isEmpty ? "KosmicKrisp" : name
    }
}
