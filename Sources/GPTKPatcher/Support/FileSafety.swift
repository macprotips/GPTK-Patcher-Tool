import Foundation

enum FileSafety {
    /// Include dangling symlinks that FileManager reports as missing.
    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
            || (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    static func contains(_ child: URL, in parent: URL) -> Bool {
        let root = parent.resolvingSymlinksInPath().standardizedFileURL.path
        let path = child.resolvingSymlinksInPath().standardizedFileURL.path
        return path.hasPrefix(root + "/")
    }

    static func requireContained(_ child: URL, in parent: URL) throws {
        guard contains(child, in: parent) else {
            throw PatchError.io("An app or toolkit file points outside its folder: \(child.path). Use a fresh copy of the download.")
        }
    }

    /// Imported files move between folders. Only relative links within the payload survive that move.
    static func validateLinks(in folder: URL) throws {
        let fm = FileManager.default
        var failure: Error?
        guard let files = fm.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                       errorHandler: { _, error in failure = error; return false }) else {
            throw PatchError.io("Couldn’t read \(folder.lastPathComponent).")
        }
        for case let file as URL in files where try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
            let link = try fm.destinationOfSymbolicLink(atPath: file.path)
            guard !link.hasPrefix("/"), fm.fileExists(atPath: file.path), contains(file, in: folder) else {
                throw PatchError.io("The download contains a broken or external link. Use a complete release archive.")
            }
        }
        if let failure { throw failure }
    }

    static func isSafeComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".."
            && value.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil
    }
}

extension FileManager {
    func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}
