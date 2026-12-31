import Foundation

/// Copies of files made before changing them, put back by `restore`. If one can't be put back, the
/// copies are kept and their location reported.
final class FileBackup {
    private let fm = FileManager.default
    let directory: URL
    private var files: [(original: URL, backup: URL?)] = []
    private var quarantine: [(url: URL, data: Data)] = []
    private var retainForRecovery = false

    init() throws {
        directory = fm.temporaryDirectory.appendingPathComponent("GPTKPatcher-backup-\(UUID().uuidString)")
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    func capture(_ url: URL) throws {
        guard !files.contains(where: { $0.original == url }) else { return }
        var backup: URL?
        if FileSafety.exists(url) {
            let target = directory.appendingPathComponent(String(files.count))
            try fm.copyItem(at: url, to: target)
            backup = target
        }
        files.append((url, backup))
    }

    /// Remembers a download mark that is about to be cleared.
    func captureQuarantine(_ url: URL, data: Data) {
        quarantine.append((url, data))
    }

    func keepForRecovery() { retainForRecovery = true }

    /// Puts everything back and returns what went wrong.
    func restore(skipping unchanged: URL? = nil) -> [String] {
        var failures: [String] = []
        for (original, backup) in files.reversed() where original != unchanged {
            do {
                if FileSafety.exists(original) { try fm.removeItem(at: original) }
                if let backup { try fm.copyItem(at: backup, to: original) }
            } catch { failures.append("Could not restore \(original.path): \(error.localizedDescription)") }
        }
        for (url, data) in quarantine where FileSafety.exists(url) {
            let result = data.withUnsafeBytes {
                setxattr(url.path, "com.apple.quarantine", $0.baseAddress, data.count, 0, XATTR_NOFOLLOW)
            }
            if result != 0 { failures.append("Could not restore download metadata on \(url.path).") }
        }
        if !failures.isEmpty {
            retainForRecovery = true
            failures.append("Recovery files are at \(directory.path).")
        }
        return failures
    }

    deinit { if !retainForRecovery { try? fm.removeItem(at: directory) } }
}
