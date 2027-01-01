import Foundation

enum Quarantine {
    private static let name = "com.apple.quarantine"

    /// True for a download that was never opened. Copies can lose the mark, so its absence means
    /// nothing.
    static func hasPendingApproval(at url: URL) throws -> Bool {
        let size = getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
        if size < 0 {
            if errno == ENOATTR || errno == ENOTSUP { return false }
            throw PatchError.io("Could not check CrossOver's first-launch approval: \(String(cString: strerror(errno))).")
        }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        guard read >= 0 else { throw PatchError.io("Could not read CrossOver's first-launch approval. Add the app again to retry.") }
        guard let marker = String(data: data.prefix(read), encoding: .utf8),
              let field = marker.split(separator: ";", omittingEmptySubsequences: false).first,
              let flags = UInt32(field, radix: 16) else { return false }
        // QTN_FLAG_USER_APPROVED
        return flags & 0x0040 == 0
    }

    /// Clears the mark from a folder and everything in it, and returns how many items had it.
    @discardableResult
    static func strip(under root: URL, backup: FileBackup? = nil, token: CancellationToken? = nil) throws -> Int {
        var count = 0
        func clear(_ url: URL) throws {
            try token?.checkpoint()
            let size = getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
            if size < 0 {
                if errno == ENOATTR || errno == ENOTSUP { return }
                throw PatchError.io("Could not check download metadata on \(url.path): \(String(cString: strerror(errno))).")
            }
            var data = Data(count: size)
            let read = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
            guard read >= 0 else { throw PatchError.io("Could not read download metadata on \(url.path).") }
            backup?.captureQuarantine(url, data: data)
            guard removexattr(url.path, name, XATTR_NOFOLLOW) == 0 else {
                throw PatchError.io("Could not remove download metadata from \(url.path): \(String(cString: strerror(errno))). The app may be reported as damaged; check that you own the app and can write to it.")
            }
            count += 1
        }
        try clear(root)
        guard FileManager.default.isDirectory(root) else { return count }
        var enumerationError: Error?
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                errorHandler: { _, error in
                    enumerationError = error
                    return false
                })
        else {
            throw PatchError.io("Could not inspect files in \(root.path).")
        }
        for case let url as URL in enumerator { try clear(url) }
        if let enumerationError { throw enumerationError }
        return count
    }
}
