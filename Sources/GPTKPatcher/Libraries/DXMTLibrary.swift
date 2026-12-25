import Foundation

/// A DXMT build stored in the app's library.
struct DXMTBuild: Identifiable, Hashable, Sendable {
    let version: String
    let path: URL

    var id: String { version }
    var displayName: String { "DXMT \(version)" }
}

/// Imported DXMT builds, by version. A release holds the same `x86_64-windows`, `i386-windows` and
/// `x86_64-unix` folders CrossOver keeps in `lib/dxmt`.
enum DXMTLibrary {
    static let directory = BuildLibrary.directory("DXMT")
    static let manifestName = "dxmt.json"

    private struct Manifest: Codable {
        var version: String
        var importedAt: Date
        var sourceName: String?
    }

    /// Releases come as .tar.gz.
    static func looksLikeArchive(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return name.hasSuffix(".tar.gz") || name.hasSuffix(".tgz") || name.hasSuffix(".tar")
    }

    /// A usable build has at least the 64-bit Windows DLLs CrossOver loads.
    static func isValid(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent("x86_64-windows/d3d11.dll").path)
    }

    static func list(directory: URL = Self.directory) -> [DXMTBuild] {
        BuildLibrary.folders(in: directory).filter(isValid).map { path in
            let manifest: Manifest? = JSONFile.read(from: path.appendingPathComponent(manifestName))
            return DXMTBuild(version: manifest?.version ?? path.lastPathComponent, path: path)
        }
        .sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
    }

    /// Adds a release archive. A version already in the library is returned as it is.
    static func importArchive(_ archive: URL, directory: URL = Self.directory, token: CancellationToken? = nil,
                              log: (String) -> Void) throws -> DXMTBuild {
        try BuildLibrary.withImportFolders(in: directory) { unpacked, _ in
            try BuildLibrary.unpack(archive, into: unpacked, token: token, log: log)
            // Most releases wrap everything in one folder named after the version.
            let folders = BuildLibrary.folders(in: unpacked)
            let wrapper = folders.count == 1 && FileManager.default.isDirectory(folders[0]) ? folders[0] : nil
            let payload = wrapper ?? unpacked
            guard isValid(payload) else {
                throw PatchError.io("That archive doesn't contain a DXMT build. Expected a folder with x86_64-windows/d3d11.dll inside, like the .tar.gz from the DXMT releases page.")
            }
            guard let version = wrapper.flatMap({ BuildLibrary.version(in: $0.lastPathComponent) })
                    ?? BuildLibrary.version(in: archive.lastPathComponent) else {
                throw PatchError.io("Could not tell which DXMT version that archive is. Keep the release's original name, such as dxmt-v0.81.tar.gz.")
            }
            if let known = list(directory: directory).first(where: { $0.version == version }) {
                log("DXMT \(version) is already in the library.")
                return known
            }
            try BuildLibrary.clean(payload, token: token)
            try JSONFile.write(Manifest(version: version, importedAt: Date(), sourceName: archive.lastPathComponent),
                               to: payload.appendingPathComponent(manifestName))
            let target = try BuildLibrary.store(payload, as: version, in: directory)
            log("Added DXMT \(version) to the library at \(target.path)")
            return DXMTBuild(version: version, path: target)
        }
    }

    static func remove(_ build: DXMTBuild) throws { try BuildLibrary.remove(build.path, from: directory) }

    /// Compares versions and the tags CrossOver's builds carry: "0.80" is older than
    /// "0.80-477-gd7e6a00b", 477 changes later, and "0.81" is newer than both.
    static func isOlder(_ version: String, than other: String) -> Bool {
        func numbers(_ tag: String) -> [Int] {
            tag.components(separatedBy: "-g")[0].split { ".-".contains($0) }.compactMap { Int($0) }
        }
        return numbers(version).lexicographicallyPrecedes(numbers(other))
    }
}
