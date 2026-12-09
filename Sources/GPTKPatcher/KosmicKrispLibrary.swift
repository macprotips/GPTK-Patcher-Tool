import Foundation

/// A KosmicKrisp build stored in the app's library: the driver and the libraries it loads from
/// beside itself, as they came.
struct KosmicKrispBuild: Identifiable, Hashable, Sendable {
    let name: String
    let path: URL
    let architectures: [String]
    let importedAt: Date
    /// Whether it has fillModeNonSolid, which upstream DXVK 2.x and later need, as the probe found. Nil when not checked.
    var runsDXVK2: Bool?

    var id: String { name }
    var driver: URL { path.appendingPathComponent(KosmicKrispLibrary.driverName) }

    var displayName: String { KosmicKrispLibrary.displayName(for: name) }
    var version: String? { KosmicKrispLibrary.version(in: name) }
    var menuTitle: String { name.lowercased().contains("maclauncher") ? "\(displayName), MacLauncher build" : displayName }

    var detail: String {
        let dxvk = switch runsDXVK2 {
        case true?: "Runs every DXVK"
        case false?: "Runs DXVK 1.x and Sikarugir's DXVK"
        case nil: nil as String?
        }
        return ([architectures.joined(separator: " + "), dxvk, "added by you"] as [String?]).compactMap { $0 }.joined(separator: " · ")
    }
}

/// Keeps imported builds in ~/Library/Application Support/GPTKPatcher/KosmicKrisp/<name>/.
/// KosmicKrisp is LunarG's Vulkan driver for Apple Silicon. Wine reaches it through the Vulkan
/// loader and the switch this app ships, which live in its Resources/KosmicKrisp folder.
enum KosmicKrispLibrary {
    static let driverName = "libvulkan_kosmickrisp.dylib"
    static let manifestName = "kosmickrisp.json"
    /// The driver description the loader reads, written beside the driver when it is installed.
    static let icdName = "kosmickrisp_icd.json"
    static let loaderName = "libvulkan.1.dylib"
    static let probeName = "vulkan-probe"
    /// What the switch reads: 1 hands a game KosmicKrisp instead of MoltenVK.
    static let switchVariable = "KOSMICKRISP"

    static func displayName(for name: String) -> String {
        version(in: name).map { "KosmicKrisp \($0)" } ?? "KosmicKrisp"
    }

    static func version(in name: String) -> String? {
        name.range(of: #"\d+\.\d+(\.\d+)?(-devel)?"#, options: .regularExpression).map { String(name[$0]) }
    }

    /// The Mesa version the driver carries beside its git hash, as in "27.0.0-devel (git-738cc953de)".
    static func driverVersion(of driver: URL) -> String? {
        guard let data = try? Data(contentsOf: driver, options: .alwaysMapped) else { return nil }
        let marker = Data(" (git-".utf8)
        var from = data.startIndex
        while let hit = data.range(of: marker, in: from..<data.endIndex) {
            let start = data[..<hit.lowerBound].lastIndex { $0 == 0 || $0 == 0x20 }.map { $0 + 1 } ?? data.startIndex
            if let found = version(in: String(decoding: data[start..<hit.lowerBound], as: UTF8.self)) { return found }
            from = hit.upperBound
        }
        return nil
    }

    /// Built on Metal 4, so nothing older can run it.
    static var isSupported: Bool { ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)) }

    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/GPTKPatcher/KosmicKrisp", isDirectory: true)
    }

    /// The loader and the switch, shipped with the app.
    static var bundled: URL? { Bundle.main.resourceURL?.appendingPathComponent("KosmicKrisp", isDirectory: true) }

    private struct Manifest: Codable {
        var name: String
        var architectures: [String]
        var importedAt: Date
        var sourceName: String?
        var runsDXVK2: Bool?
    }

    static func looksLikeBuild(_ url: URL) -> Bool {
        url.lastPathComponent == driverName
            || FileManager.default.fileExists(atPath: url.appendingPathComponent(driverName).path)
    }

    static func isValid(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(driverName).path)
    }

    static func list(directory: URL = Self.directory) -> [KosmicKrispBuild] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.compactMap { name -> KosmicKrispBuild? in
            guard !name.hasPrefix(".") else { return nil }
            let path = directory.appendingPathComponent(name, isDirectory: true)
            guard isValid(path), let manifest = readManifest(in: path) else { return nil }
            return KosmicKrispBuild(name: manifest.name, path: path, architectures: manifest.architectures,
                                    importedAt: manifest.importedAt, runsDXVK2: manifest.runsDXVK2)
        }
        .sorted { $0.importedAt > $1.importedAt }
    }

    /// Copies the driver's folder out of an archive, a folder or the driver itself.
    static func importBuild(_ source: URL, directory: URL = Self.directory, support: URL? = Self.bundled,
                            token: CancellationToken? = nil, log: (String) -> Void) throws -> KosmicKrispBuild {
        let lock = try OperationLock()
        defer { lock.unlock() }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let unpack = directory.appendingPathComponent(".unpacking", isDirectory: true)
        let staging = directory.appendingPathComponent(".importing", isDirectory: true)
        for folder in [unpack, staging] where fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
        defer { try? fm.removeItem(at: unpack); try? fm.removeItem(at: staging) }

        let driver: URL
        if source.lastPathComponent == driverName {
            driver = source
        } else if fm.isDirectory(source) {
            driver = source.appendingPathComponent(driverName)
        } else {
            log("Unpacking \(source.lastPathComponent)…")
            try fm.createDirectory(at: unpack, withIntermediateDirectories: true)
            try Shell.check("/usr/bin/tar", ["-xf", source.path, "-C", unpack.path], token: token)
            guard let found = findDriver(under: unpack) else {
                throw PatchError.io("No \(driverName) was found inside \(source.lastPathComponent). Pick a KosmicKrisp build, or the archive it came in.")
            }
            driver = found
        }
        // CrossOver's Wine runs as Intel code under Rosetta and can only load an x86_64 driver.
        let archs = MoltenVKLibrary.architectures(of: driver)
        guard archs.contains("x86_64") else {
            throw PatchError.io(archs.isEmpty
                ? "\(driverName) is not a macOS library."
                : "This KosmicKrisp build is \(archs.joined(separator: " + ")) only. CrossOver needs an x86_64 (Intel) build.")
        }

        // The driver and what it loads from beside itself, not whatever else shares its folder:
        // a driver picked in Downloads must not bring Downloads with it.
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let folder = driver.deletingLastPathComponent()
        for item in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where belongsToBuild(item) {
            try Shell.check("/bin/cp", ["-Rp", folder.appendingPathComponent(item).path, staging.path], token: token)
        }
        try Shell.check("/bin/chmod", ["-R", "u+w", staging.path], token: token)
        try Quarantine.strip(under: staging, token: token)

        var name = buildName(from: source, driver: driver)
        // Some builds name no version, so it comes from the driver: "kosmickrisp-x86_64-27.0.0-devel".
        if version(in: name) == nil, let found = driverVersion(of: driver) { name += "-" + found }
        guard FileSafety.isSafeComponent(name) else {
            throw PatchError.io("Rename the file or folder to something simpler; “\(name)” cannot be used as a name.")
        }
        let runsDXVK2 = try probe(staging, support: support, token: token, log: log)
        let manifest = Manifest(name: name, architectures: archs, importedAt: Date(),
                                sourceName: source.lastPathComponent, runsDXVK2: runsDXVK2)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: staging.appendingPathComponent(manifestName))

        // The same driver added again, under any name, replaces the earlier copy.
        let added = staging.appendingPathComponent(driverName).path
        for other in list(directory: directory) where fm.contentsEqual(atPath: other.driver.path, andPath: added) {
            try fm.removeItem(at: other.path)
        }
        let target = directory.appendingPathComponent(name, isDirectory: true)
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.moveItem(at: staging, to: target)
        let build = KosmicKrispBuild(name: name, path: target, architectures: archs, importedAt: manifest.importedAt,
                                     runsDXVK2: runsDXVK2)
        log("Added \(build.displayName) to the library.")
        return build
    }

    /// Starts the build on this Mac's GPU through the app's loader, as Wine will, and reports
    /// whether it has fillModeNonSolid, which upstream DXVK 2.x and later refuse to start
    /// without and upstream KosmicKrisp does not offer yet. Nil when the app has no probe to run.
    private static func probe(_ folder: URL, support: URL?, token: CancellationToken?, log: (String) -> Void) throws -> Bool? {
        let fm = FileManager.default
        guard let support, fm.isExecutableFile(atPath: support.appendingPathComponent(probeName).path) else { return nil }
        let loader = folder.appendingPathComponent(loaderName)
        try? fm.removeItem(at: loader)
        try fm.copyItem(at: support.appendingPathComponent(loaderName), to: loader)
        try driverDescription(for: folder).write(to: folder.appendingPathComponent(icdName))
        // As Intel code, the way CrossOver's Wine will load it.
        let result = try Shell.run("/usr/bin/arch", ["-x86_64", support.appendingPathComponent(probeName).path, folder.path],
                                   token: token, timeout: 60)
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

    static func remove(_ build: KosmicKrispBuild) throws {
        guard build.path.path.hasPrefix(directory.path) else { return }
        try FileManager.default.removeItem(at: build.path)
    }

    /// The description the loader needs. The version the build's own description declares is
    /// kept: the loader withholds Vulkan 1.1 and later from a driver it believes is 1.0.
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

    /// What a build folder holds for the driver: libraries, their descriptions, game fixes and licences.
    private static func belongsToBuild(_ item: String) -> Bool {
        let lower = item.lowercased()
        return lower.hasSuffix(".dylib") || lower.hasSuffix(".json") || lower.hasSuffix(".conf")
            || lower == "lib" || lower == "licenses"
    }

    /// The archive's or folder's name; a bare driver is named after the folder it sits in.
    private static func buildName(from source: URL, driver: URL) -> String {
        var candidate = source == driver ? driver.deletingLastPathComponent().lastPathComponent : source.lastPathComponent
        for suffix in [".tar.gz", ".tar.xz", ".tgz", ".tar", ".zip"] where candidate.lowercased().hasSuffix(suffix) {
            candidate = String(candidate.dropLast(suffix.count))
            break
        }
        return candidate.isEmpty ? "KosmicKrisp" : candidate
    }

    private static func readManifest(in folder: URL) -> Manifest? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(manifestName)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Manifest.self, from: data)
    }
}
