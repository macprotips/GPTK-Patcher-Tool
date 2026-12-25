import Foundation

/// What the libraries of imported builds share. Each is a folder in Application Support holding
/// one folder per build, with a small manifest inside.
enum BuildLibrary {
    static func directory(_ name: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/GPTKPatcher/\(name)", isDirectory: true)
    }

    /// The build folders in a library. Hidden ones are imports that never finished.
    static func folders(in directory: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { !$0.hasPrefix(".") }.sorted()
            .map { directory.appendingPathComponent($0, isDirectory: true) }
    }

    /// Runs an import with two empty hidden folders, one to unpack into and one to assemble the
    /// build in, under the lock patches take. Both are removed at the end.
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
    }

    /// Makes the assembled files writable and clears their download flag.
    static func clean(_ folder: URL, token: CancellationToken?) throws {
        try Shell.check("/bin/chmod", ["-R", "u+w", folder.path], token: token)
        try Quarantine.strip(under: folder, token: token)
    }

    /// Moves an assembled build into place, replacing one of the same name.
    static func store(_ build: URL, as name: String, in directory: URL) throws -> URL {
        guard FileSafety.isSafeComponent(name) else { throw unusableName(name) }
        let target = directory.appendingPathComponent(name, isDirectory: true)
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        try FileManager.default.moveItem(at: build, to: target)
        return target
    }

    static func unusableName(_ name: String) -> PatchError {
        .io("Rename the file or folder to something simpler; “\(name)” cannot be used as a name.")
    }

    static func remove(_ build: URL, from directory: URL) throws {
        guard FileSafety.contains(build, in: directory) else { return }
        try FileManager.default.removeItem(at: build)
    }

    /// A file name without its archive or library extension, which is what a build is named after.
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
