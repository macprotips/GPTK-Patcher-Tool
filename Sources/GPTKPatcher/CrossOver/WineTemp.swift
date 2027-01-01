import Foundation

/// Moving CrossOver breaks absolute ntdll.so links in Wine’s cached loader directories.
enum WineTemp {
    @discardableResult
    static func removeBroken(in directory: URL = FileManager.default.temporaryDirectory) -> Int {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix("winetemp-") }.map(directory.appendingPathComponent).filter { folder in
            let link = folder.appendingPathComponent("ntdll.so").path
            return (try? fm.destinationOfSymbolicLink(atPath: link)) != nil && !fm.fileExists(atPath: link)
                && (try? fm.removeItem(at: folder)) != nil
        }.count
    }
}
