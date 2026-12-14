import Foundation

/// A Game Porting Toolkit payload stored in the app's library.
struct Toolkit: Identifiable, Hashable, Sendable {
    let version: String
    let lib: URL
    let importedAt: Date
    let minimumOS: String?
    let sourceName: String?

    var id: String { version }
    var displayName: String { "GPTK \(version)" }

    var compatibilityIssue: String? {
        let disk = D3DMetalInfo.read(inLib: lib)
        return Self.compatibilityIssue(version: disk.version ?? version, minimumOS: disk.minimumOS ?? minimumOS)
    }

    // Apple's evaluation environment README is stricter than LSMinimumSystemVersion.
    static func requiredOS(version: String, declared: String?) -> String? {
        guard ["4.0b3", "4.0b4"].contains(version) else { return declared }
        guard let declared else { return "15.0" }
        let parts = declared.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), parts.allSatisfy({ (Int($0) ?? -1) >= 0 }),
              let major = Int(parts[0]), major < 15 else { return declared }
        return "15.0"
    }

    static let appleSilicon: Bool = {
        var flag: Int32 = 0
        var size = MemoryLayout.size(ofValue: flag)
        return sysctlbyname("hw.optional.arm64", &flag, &size, nil, 0) == 0 && flag == 1
    }()

    var requiredOS: String? {
        Self.requiredOS(version: version, declared: minimumOS)
    }

    static func compatibilityIssue(version: String, minimumOS: String?,
                                   running: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                                   appleSilicon: Bool = Toolkit.appleSilicon) -> String? {
        guard appleSilicon else { return "GPTK requires a Mac with Apple silicon." }
        guard let minimumOS = requiredOS(version: version, declared: minimumOS) else { return nil }
        let parts = minimumOS.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...3).contains(parts.count), parts.allSatisfy({ $0 != nil && $0! >= 0 }) else {
            return "GPTK \(version) has an unreadable minimum macOS version. Import the disk image again."
        }
        let required = parts.map { $0! } + Array(repeating: 0, count: 3 - parts.count)
        let current = [running.majorVersion, running.minorVersion, running.patchVersion]
        guard current.lexicographicallyPrecedes(required) else { return nil }
        return "GPTK \(version) requires macOS \(minimumOS) or later. This Mac runs macOS \(running.majorVersion).\(running.minorVersion). Choose a compatible toolkit before patching."
    }
}

/// Keeps imported toolkits in ~/Library/Application Support/GPTKPatcher/Toolkits/<version>/.
/// Each folder holds the toolkit's `external/` and `wine/` directories plus a small `toolkit.json`.
enum ToolkitLibrary {
    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/GPTKPatcher/Toolkits", isDirectory: true)
    }

    private struct Manifest: Codable {
        var version: String
        var importedAt: Date
        var minimumOS: String?
        var sourceName: String?
    }

    static func list(directory: URL = Self.directory) -> [Toolkit] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
        let toolkits: [Toolkit] = names.compactMap { name in
            guard !name.hasPrefix(".") else { return nil }   // an import in progress, or one that never finished
            let lib = directory.appendingPathComponent(name, isDirectory: true)
            guard FileSafety.contains(lib, in: directory) else { return nil }
            guard GPTKSource.isValidLib(lib) else { return nil }
            let manifest = readManifest(in: lib)
            let info = D3DMetalInfo.read(inLib: lib)
            let attrs = try? fm.attributesOfItem(atPath: lib.path)
            return Toolkit(
                version: info.version ?? manifest?.version ?? name,
                lib: lib,
                importedAt: manifest?.importedAt ?? (attrs?[.creationDate] as? Date) ?? .distantPast,
                minimumOS: info.minimumOS ?? manifest?.minimumOS,
                sourceName: manifest?.sourceName)
        }
        return toolkits.sorted {
            let order = D3DMetalVersion.compare($0.version, to: $1.version)
            return order == .orderedDescending || (order == nil && $0.version > $1.version)
        }
    }

    /// Mounts the image, copies its payload into the library and returns the stored toolkit.
    /// A version that is already in the library is returned as-is without copying again.
    static func importImage(_ dmg: URL, directory: URL = Self.directory, token: CancellationToken? = nil,
                            log: (String) -> Void) throws -> Toolkit {
        let lock = try OperationLock()
        defer { lock.unlock() }
        let payload = try GPTKSource.locate(dmg: dmg, token: token, log: log)
        defer { payload.detachAll(log: log) }

        let fm = FileManager.default
        let target = directory.appendingPathComponent(payload.version, isDirectory: true)
        try FileSafety.requireContained(target, in: directory)
        if GPTKSource.isValidLib(target) {
            log("GPTK \(payload.version) is already in the library.")
            return list(directory: directory).first { $0.version == payload.version }
                ?? Toolkit(version: payload.version, lib: target, importedAt: Date(), minimumOS: payload.minimumOS, sourceName: dmg.lastPathComponent)
        }

        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appendingPathComponent(".importing-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        do {
            log("Copying GPTK \(payload.version) into the library…")
            try Shell.check("/bin/cp", ["-Rp", payload.lib.path + "/.", staging.path], token: token)
            try Shell.check("/bin/chmod", ["-R", "u+w", staging.path], token: token)
            try Quarantine.strip(under: staging, token: token)
            try GPTKSource.validateLib(staging)
            let manifest = Manifest(version: payload.version, importedAt: Date(), minimumOS: payload.minimumOS, sourceName: dmg.lastPathComponent)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(manifest).write(to: staging.appendingPathComponent("toolkit.json"))
            copyAppleDocuments(from: payload.documentsRoot, into: staging, log: log)
            try token?.checkpoint()
            let previous = directory.appendingPathComponent(".replaced-\(UUID().uuidString)")
            let hadPrevious = FileSafety.exists(target)
            if hadPrevious { try fm.moveItem(at: target, to: previous) }
            do { try fm.moveItem(at: staging, to: target) }
            catch {
                if hadPrevious { try fm.moveItem(at: previous, to: target) }
                throw error
            }
            if hadPrevious { try? fm.removeItem(at: previous) }
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
        log("Added GPTK \(payload.version) to the library at \(target.path)")
        return Toolkit(version: payload.version, lib: target, importedAt: Date(), minimumOS: payload.minimumOS, sourceName: dmg.lastPathComponent)
    }

    /// Apple ships a licence, acknowledgements and read-me beside the redistributable files.
    /// They are kept with the imported copy so the terms travel with the toolkit.
    static let documentsFolder = "Apple Toolkit Documents"

    private static func copyAppleDocuments(from root: URL?, into staging: URL, log: (String) -> Void) {
        let fm = FileManager.default
        guard let root,
              let names = try? fm.contentsOfDirectory(atPath: root.path) else { return }
        let wanted = names.filter { name in
            !name.hasPrefix(".") && ["rtf", "txt", "pdf"].contains((name as NSString).pathExtension.lowercased())
        }
        guard !wanted.isEmpty else { return }
        let folder = staging.appendingPathComponent(documentsFolder, isDirectory: true)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in wanted.sorted() {
                try fm.copyItem(at: root.appendingPathComponent(name), to: folder.appendingPathComponent(name))
            }
            log("Kept Apple's \(wanted.sorted().joined(separator: ", ")) with the toolkit")
        } catch {
            log("Note: could not copy Apple's toolkit documents (\(error.localizedDescription))")
        }
    }

    static func remove(_ toolkit: Toolkit, directory: URL = Self.directory) throws {
        let lock = try OperationLock()
        defer { lock.unlock() }
        guard toolkit.lib.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
                == directory.resolvingSymlinksInPath().standardizedFileURL,
              FileSafety.contains(toolkit.lib, in: directory) else {
            throw PatchError.io("Refusing to remove a toolkit outside the library.")
        }
        try FileManager.default.removeItem(at: toolkit.lib)
    }

    private static func readManifest(in lib: URL) -> Manifest? {
        guard let data = try? Data(contentsOf: lib.appendingPathComponent("toolkit.json")) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Manifest.self, from: data)
    }
}
