import Foundation

/// A Game Porting Toolkit in the library.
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

    /// The minimum macOS, raised for the two betas whose README asks for more than they declare.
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

/// Imported toolkits, by version. Each folder holds the toolkit's `external/` and `wine/` folders.
enum ToolkitLibrary {
    static let directory = BuildLibrary.directory("Toolkits")
    static let manifestName = "toolkit.json"
    /// Apple's licence and read-me, kept with the toolkit they came with.
    static let documentsFolder = "Apple Toolkit Documents"

    private struct Manifest: Codable {
        var version: String
        var importedAt: Date
        var minimumOS: String?
        var sourceName: String?
    }

    static func list(directory: URL = Self.directory) -> [Toolkit] {
        let toolkits = BuildLibrary.folders(in: directory).compactMap { lib -> Toolkit? in
            guard FileSafety.contains(lib, in: directory), GPTKSource.isValidLib(lib) else { return nil }
            let manifest: Manifest? = JSONFile.read(from: lib.appendingPathComponent(manifestName))
            let info = D3DMetalInfo.read(inLib: lib)
            let created = (try? FileManager.default.attributesOfItem(atPath: lib.path))?[.creationDate] as? Date
            return Toolkit(version: info.version ?? manifest?.version ?? lib.lastPathComponent, lib: lib,
                           importedAt: manifest?.importedAt ?? created ?? .distantPast,
                           minimumOS: info.minimumOS ?? manifest?.minimumOS, sourceName: manifest?.sourceName)
        }
        return toolkits.sorted {
            let order = D3DMetalVersion.compare($0.version, to: $1.version)
            return order == .orderedDescending || (order == nil && $0.version > $1.version)
        }
    }

    /// Copies the toolkit out of a disk image. A version already in the library is returned as it is.
    static func importImage(_ dmg: URL, directory: URL = Self.directory, token: CancellationToken? = nil,
                            log: (String) -> Void) throws -> Toolkit {
        let lock = try OperationLock()
        defer { lock.unlock() }
        let payload = try GPTKSource.locate(dmg: dmg, token: token, log: log)
        defer { payload.detachAll(log: log) }

        let fm = FileManager.default
        let version = payload.version
        let target = directory.appendingPathComponent(version, isDirectory: true)
        let toolkit = Toolkit(version: version, lib: target, importedAt: Date(), minimumOS: payload.minimumOS,
                              sourceName: dmg.lastPathComponent)
        try FileSafety.requireContained(target, in: directory)
        if GPTKSource.isValidLib(target) {
            log("GPTK \(version) is already in the library.")
            return list(directory: directory).first { $0.version == version } ?? toolkit
        }

        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        // Left by an import that was force quit.
        for name in try fm.contentsOfDirectory(atPath: directory.path) where name.hasPrefix(".importing-") || name.hasPrefix(".replaced-") {
            try? fm.removeItem(at: directory.appendingPathComponent(name))
        }
        let staging = directory.appendingPathComponent(".importing-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        log("Copying GPTK \(version) into the library…")
        try Shell.check("/bin/cp", ["-Rp", payload.lib.path + "/.", staging.path], token: token)
        try BuildLibrary.clean(staging, token: token)
        try GPTKSource.validateLib(staging)
        try JSONFile.write(Manifest(version: version, importedAt: toolkit.importedAt, minimumOS: toolkit.minimumOS,
                                    sourceName: toolkit.sourceName), to: staging.appendingPathComponent(manifestName))
        copyAppleDocuments(from: payload.documentsRoot, into: staging, log: log)
        try token?.checkpoint()

        // A folder already there is a damaged import of the same version.
        let previous = directory.appendingPathComponent(".replaced-\(UUID().uuidString)")
        let hadPrevious = FileSafety.exists(target)
        if hadPrevious { try fm.moveItem(at: target, to: previous) }
        do { try fm.moveItem(at: staging, to: target) }
        catch {
            if hadPrevious { try fm.moveItem(at: previous, to: target) }
            throw error
        }
        if hadPrevious { try? fm.removeItem(at: previous) }
        log("Added GPTK \(version) to the library at \(target.path)")
        return toolkit
    }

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
}
