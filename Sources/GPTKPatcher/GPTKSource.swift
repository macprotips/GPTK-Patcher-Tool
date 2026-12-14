import Foundation

/// The usable part of a Game Porting Toolkit disk image: the `lib` folder holding
/// `external/D3DMetal.framework` and `wine/x86_64-windows`, plus its version.
struct GPTKPayload: Sendable {
    let lib: URL
    let version: String
    let minimumOS: String?
    /// Top level of the image the payload came from; Apple's licence and read-me sit there.
    let documentsRoot: URL?
    let mounts: [DiskImage]

    func detachAll(log: (String) -> Void) {
        for mount in mounts.reversed() { mount.detach(log: log) }
    }
}

enum GPTKSource {
    /// Mounts the image (and, if needed, the "Evaluation environment" image nested inside the
    /// full toolkit download) and locates the redistributable `lib` folder.
    static func locate(dmg: URL, token: CancellationToken? = nil, log: (String) -> Void) throws -> GPTKPayload {
        var mounts: [DiskImage] = []
        var queue: [URL] = [dmg]
        var seen = 0
        do {
            while !queue.isEmpty && seen < 4 {
                try token?.checkpoint()
                let image = queue.removeFirst()
                seen += 1
                let mount = try DiskImage.attach(image, token: token, log: log)
                mounts.append(mount)
                try token?.checkpoint()
                if let lib = findLib(under: mount.mountPoint) {
                    try validateLib(lib)
                    let (version, minOS) = D3DMetalInfo.read(inLib: lib)
                    let resolved = version ?? versionFromFilename(dmg.lastPathComponent) ?? "unknown"
                    guard FileSafety.isSafeComponent(resolved) else { throw PatchError.notGPTK("invalid toolkit version") }
                    log("Found GPTK payload at \(lib.path) (D3DMetal \(resolved))")
                    return GPTKPayload(lib: lib, version: resolved, minimumOS: minOS,
                                       documentsRoot: mount.mountPoint, mounts: mounts)
                }
                let nested = findFiles(withExtension: "dmg", under: mount.mountPoint, maxDepth: 2)
                if !nested.isEmpty {
                    log("No payload at the top level; found nested image(s): \(nested.map(\.lastPathComponent).joined(separator: ", "))")
                    queue.append(contentsOf: nested)
                }
            }
        } catch {
            for mount in mounts.reversed() { mount.detach(log: log) }
            throw error
        }
        let top = (try? FileManager.default.contentsOfDirectory(atPath: mounts.first?.mountPoint.path ?? "")) ?? []
        for mount in mounts.reversed() { mount.detach(log: log) }
        throw PatchError.notGPTK("no folder containing external/D3DMetal.framework and wine/x86_64-windows was found. Top level contains: \(top.joined(separator: ", "))")
    }

    static func isValidLib(_ lib: URL) -> Bool {
        requiredFiles.allSatisfy { FileManager.default.fileExists(atPath: lib.appendingPathComponent($0).path) }
    }

    static let requiredFiles = [
        "external/D3DMetal.framework/Versions/A/D3DMetal",
        "external/D3DMetal.framework/D3DMetal",
        "wine/x86_64-windows/d3d12.dll",
        "wine/x86_64-windows/dxgi.dll"
    ]

    static func validateLib(_ lib: URL) throws {
        for relative in requiredFiles {
            let file = lib.appendingPathComponent(relative)
            guard FileManager.default.fileExists(atPath: file.path), !FileManager.default.isDirectory(file) else {
                throw PatchError.notGPTK("\(relative) is missing. Import a complete toolkit disk image again.")
            }
            try FileSafety.requireContained(file, in: lib)
        }
        var enumerationError: Error?
        guard let items = FileManager.default.enumerator(at: lib, includingPropertiesForKeys: [.isSymbolicLinkKey],
            errorHandler: { _, error in enumerationError = error; return false }) else {
            throw PatchError.notGPTK("the toolkit folder cannot be read")
        }
        for case let file as URL in items {
            if try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                try FileSafety.requireContained(file, in: lib)
                guard FileManager.default.fileExists(atPath: file.path) else {
                    throw PatchError.notGPTK("a toolkit link is broken: \(file.lastPathComponent)")
                }
            }
        }
        if let enumerationError { throw enumerationError }
    }

    private static func findLib(under root: URL) -> URL? {
        let fm = FileManager.default
        let direct = root.appendingPathComponent("redist/lib")
        if isValidLib(direct) { return direct }
        let rootDepth = root.pathComponents.count
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        for case let url as URL in enumerator {
            if url.pathComponents.count - rootDepth > 6 { enumerator.skipDescendants(); continue }
            if url.lastPathComponent == "D3DMetal.framework" {
                let lib = url.deletingLastPathComponent().deletingLastPathComponent()
                if isValidLib(lib) { return lib }
            }
        }
        return nil
    }

    private static func findFiles(withExtension ext: String, under root: URL, maxDepth: Int) -> [URL] {
        let fm = FileManager.default
        let rootDepth = root.pathComponents.count
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: nil,
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [URL] = []
        for case let url as URL in enumerator {
            if url.pathComponents.count - rootDepth > maxDepth { enumerator.skipDescendants(); continue }
            if url.pathExtension.lowercased() == ext { found.append(url) }
        }
        return found.sorted { $0.path < $1.path }
    }

    private static func versionFromFilename(_ name: String) -> String? {
        guard let range = name.range(of: #"\d+\.\d+"#, options: .regularExpression) else { return nil }
        return String(name[range])
    }
}

enum D3DMetalVersion {
    /// A final release follows its betas; numeric string comparison gets that case backwards.
    static func compare(_ candidate: String, to installed: String) -> ComparisonResult? {
        func parts(_ value: String) -> (numbers: [Int], beta: Int?)? {
            guard value.range(of: #"^[0-9]+(?:\.[0-9]+)*(?:b[0-9]+)?$"#, options: .regularExpression) != nil else { return nil }
            let pieces = value.split(separator: "b")
            let numbers = pieces[0].split(separator: ".").compactMap { Int($0) }
            guard numbers.count == pieces[0].split(separator: ".").count else { return nil }
            let beta = pieces.count == 2 ? Int(pieces[1]) : nil
            guard pieces.count == 1 || beta != nil else { return nil }
            return (numbers, beta)
        }
        guard let a = parts(candidate), let b = parts(installed) else { return nil }
        for i in 0..<max(a.numbers.count, b.numbers.count) {
            let x = i < a.numbers.count ? a.numbers[i] : 0
            let y = i < b.numbers.count ? b.numbers[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        switch (a.beta, b.beta) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending
        case (_, nil): return .orderedAscending
        case let (x?, y?): return x == y ? .orderedSame : x < y ? .orderedAscending : .orderedDescending
        }
    }

    static func isOlder(_ candidate: String, than installed: String) -> Bool {
        compare(candidate, to: installed) == .orderedAscending
    }
}

enum D3DMetalInfo {
    /// Reads the D3DMetal framework version (and its minimum macOS) from a GPTK `lib` folder.
    static func read(inLib lib: URL) -> (version: String?, minimumOS: String?) {
        let resources = lib.appendingPathComponent("external/D3DMetal.framework/Versions/A/Resources")
        var version: String?
        var minimumOS: String?
        for name in ["Info.plist", "version.plist"] {
            let plist = resources.appendingPathComponent(name)
            guard let dict = NSDictionary(contentsOf: plist) as? [String: Any] else { continue }
            if version == nil {
                let value = (dict["CFBundleShortVersionString"] as? String) ?? (dict["CFBundleVersion"] as? String)
                if let value, !value.isEmpty { version = value }
            }
            minimumOS = minimumOS ?? dict["LSMinimumSystemVersion"] as? String
        }
        return (version, minimumOS)
    }
}
