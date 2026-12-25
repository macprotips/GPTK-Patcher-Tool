import Foundation

/// Lets only one patch, import or settings change run at a time, in the window or on the command
/// line. macOS releases it if the app crashes.
final class OperationLock {
    private var descriptor: Int32 = -1
    private static let stateLock = NSLock()
    private static var held = 0
    static var isHeld: Bool { stateLock.withLock { held > 0 } }

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/GPTKPatcher")) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        descriptor = open(directory.appendingPathComponent(".operation.lock").path,
                          O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            descriptor = -1
            throw PatchError.io("Another patch, toolkit import, or settings change is in progress. Wait for it to finish, then try again.")
        }
        Self.stateLock.withLock { Self.held += 1 }
    }

    func unlock() {
        if descriptor >= 0 {
            flock(descriptor, LOCK_UN); close(descriptor); descriptor = -1
            Self.stateLock.withLock { Self.held -= 1 }
        }
    }

    deinit { unlock() }
}

/// The lock CrossOver holds while it changes a bottle, such as converting its type. The file
/// belongs to CrossOver, so it is never deleted.
final class BottleConfigLock {
    private var fd: Int32 = -1

    /// The device and inode of a bottle's folder, which Wine and CrossOver name its files after.
    static func id(of bottle: URL) -> String? {
        var info = stat()
        guard stat(bottle.path, &info) == 0 else { return nil }
        return String(UInt32(bitPattern: info.st_dev), radix: 16) + "-" + String(info.st_ino, radix: 16)
    }

    init(config: URL) throws {
        let folder = config.deletingLastPathComponent()
        let failure = PatchError.io("Cannot lock the \(folder.lastPathComponent) bottle. Check its location and permissions.")
        let temp = ProcessInfo.processInfo.environment["TMPDIR"].flatMap { $0.isEmpty ? nil : $0 } ?? "/tmp"
        let dir = URL(fileURLWithPath: temp).appendingPathComponent(".wine-\(geteuid())")
        guard let id = Self.id(of: folder),
              mkdir(dir.path, 0o700) == 0 || errno == EEXIST else { throw failure }
        let directory = open(dir.path, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { throw failure }
        defer { close(directory) }
        var info = stat()
        guard fstat(directory, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw failure }
        let file = openat(directory, "bottle-\(id).lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw failure }
        guard fstat(file, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG else {
            close(file)
            throw failure
        }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
            close(file)
            throw PatchError.io("CrossOver is busy with the \(folder.lastPathComponent) bottle. Wait for the operation or bottle type change to finish and try again.")
        }
        fd = file
    }

    deinit { if fd >= 0 { close(fd) } }
}
