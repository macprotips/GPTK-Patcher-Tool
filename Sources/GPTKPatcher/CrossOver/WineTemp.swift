import Foundation

/// Wine's loader folders in the temporary folder. Each is named after the loader's inode and links
/// to ntdll.so by full path, so moving CrossOver leaves a broken one that Wine still tries to use.
enum WineTemp {
    /// Removes the broken folders and returns how many. Wine makes new ones at the next launch.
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
