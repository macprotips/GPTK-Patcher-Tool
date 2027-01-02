import Foundation

enum BuildLibrary {
    static func directory(_ name: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/GPTKPatcher/\(name)", isDirectory: true)
    }

    /// Hidden directories are unfinished imports.
    static func folders(in directory: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { !$0.hasPrefix(".") }.sorted()
            .map { directory.appendingPathComponent($0, isDirectory: true) }
    }

    /// Stage extraction and assembly separately under the patch lock.
    static func withImportFolders<Build>(in directory: URL, _ body: (_ unpacked: URL, _ staging: URL) throws -> Build) throws -> Build {
        let lock = try OperationLock()
        defer { lock.unlock() }
        let fm = FileManager.default
        let folders = [".unpacking", ".importing"].map { directory.appendingPathComponent($0, isDirectory: true) }
        for folder in folders {
            if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { folders.forEach { try? fm.removeItem(at: $0) } }
        return try body(folders[0], folders[1])
    }

    static func unpack(_ archive: URL, into folder: URL, token: CancellationToken?, log: (String) -> Void) throws {
        log("Unpacking \(archive.lastPathComponent)…")
        try Shell.check("/usr/bin/tar", ["-xf", archive.path, "-C", folder.path], token: token)
        try FileSafety.validateLinks(in: folder)
    }

    static func clean(_ folder: URL, token: CancellationToken?) throws {
        try FileSafety.validateLinks(in: folder)
        try Shell.check("/bin/chmod", ["-R", "u+w", folder.path], token: token)
        try Quarantine.strip(under: folder, token: token)
    }

    static func store(_ build: URL, as name: String, in directory: URL) throws -> URL {
        guard FileSafety.isSafeComponent(name), !name.hasPrefix(".") else { throw unusableName(name) }
        let target = directory.appendingPathComponent(name, isDirectory: true)
        let fm = FileManager.default
        if FileSafety.exists(target) {
            let previous = directory.appendingPathComponent(".previous-\(UUID().uuidString)")
            try fm.moveItem(at: target, to: previous)
            do { try fm.moveItem(at: build, to: target) }
            catch {
                try fm.moveItem(at: previous, to: target)
                throw error
            }
            try? fm.removeItem(at: previous)
        } else {
            try fm.moveItem(at: build, to: target)
        }
        return target
    }

    static func unusableName(_ name: String) -> PatchError {
        .io("Rename the file or folder to something simpler; “\(name)” cannot be used as a name.")
    }

    static func remove(_ build: URL, from directory: URL) throws {
        let lock = try OperationLock()
        defer { lock.unlock() }
        guard FileSafety.contains(build, in: directory) else { return }
        try FileManager.default.removeItem(at: build)
    }

    static func stem(of file: String) -> String {
        for suffix in [".tar.gz", ".tar.xz", ".tgz", ".tar", ".zip", ".dylib"] where file.lowercased().hasSuffix(suffix) {
            return String(file.dropLast(suffix.count))
        }
        return file
    }

    /// The first version number in a name: "dxmt-v0.80-builtin.tar.gz" gives "0.80".
    static func version(in name: String) -> String? {
        name.range(of: #"\d+\.\d+(\.\d+)?"#, options: .regularExpression).map { String(name[$0]) }
    }
}
