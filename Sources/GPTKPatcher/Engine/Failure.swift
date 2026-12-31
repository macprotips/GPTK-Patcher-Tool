import Foundation

/// Why a patch failed, as the failure screen shows it.
struct Failure: Equatable {
    let title: String
    let message: String
    /// macOS refused the write, which the App Management setting can allow.
    var needsPermission = false
    /// CrossOver or something it started is running, and can be quit from the screen.
    var canQuit = false
}

struct SettingsIssue {
    let message: String
    let details: String
    var needsPermission = false
    var recovery: URL?

    init(_ message: String) {
        self.message = message
        details = message
    }

    @MainActor init(saving error: Error, app: URL, bottle: Bool) {
        let restore = error as? AppSettings.RecoveryError
        let cause = restore?.cause ?? error
        let denied = PatchEngine.failure(for: cause, destination: app).needsPermission
        needsPermission = denied && !bottle
        recovery = restore?.directory
        details = error.localizedDescription
        if recovery != nil {
            message = denied
                ? "Access denied. Some files couldn’t be restored. Check the recovery files before retrying."
                : "Some files couldn’t be restored. Check the recovery files before retrying."
        } else if needsPermission {
            message = "Allow GPTK Patcher Tool in App Management, then click Apply again."
        } else if denied {
            message = "Couldn’t save. Check write access to this bottle."
        } else {
            message = "Couldn’t save. \(details)"
        }
    }
}

extension PatchEngine {
    /// One-line reason shown under an input that was rejected.
    static func reason(for error: Error) -> String {
        switch error {
        case PatchError.firstLaunchRequired:
            return "Open CrossOver once first."
        case PatchError.notCrossOver:
            return "This isn't a working copy of CrossOver. Choose another one, or download CrossOver again."
        case PatchError.unsupportedLayout:
            return "This CrossOver version doesn't include D3DMetal, so there's nothing to patch."
        case PatchError.notGPTK:
            return "This disk image doesn't contain the Game Porting Toolkit's evaluation environment."
        case PatchError.command(let command, _) where command.contains("hdiutil"):
            return "The disk image couldn't be mounted. Make sure it isn't damaged or still downloading."
        case PatchError.command(let command, _) where command.contains("tar"):
            return "This archive couldn't be unpacked. It may be damaged, so download it again."
        case PatchError.command:
            return "This couldn't be copied into the library. Check free space and try again."
        default:
            return error.localizedDescription
        }
    }

    static func failure(for error: Error, destination: URL, inPlace: Bool = true, forNotProton: Bool = false) -> Failure {
        let title = forNotProton ? "Couldn't patch NotProton" : "Couldn't patch CrossOver"
        let folder = destination.deletingLastPathComponent().tildePath
        // In place, App Management is what refuses. A duplicate's folder just isn't writable.
        let denied = inPlace
            ? Failure(title: title, message: "macOS did not let this app change files in \(folder). Allow GPTK Patcher Tool in Privacy & Security > App Management, then try again.", needsPermission: true)
            : Failure(title: title, message: "\(folder) can't be written to. Choose another folder, then try again.")
        let nsError = error as NSError
        let posix = nsError.domain == NSPOSIXErrorDomain ? nsError.code :
            (nsError.userInfo[NSUnderlyingErrorKey] as? NSError).flatMap { $0.domain == NSPOSIXErrorDomain ? $0.code : nil }

        if nsError.domain == NSCocoaErrorDomain {
            switch CocoaError.Code(rawValue: nsError.code) {
            case .fileWriteNoPermission, .fileReadNoPermission:
                return denied
            case .fileWriteOutOfSpace:
                return Failure(title: title, message: "There isn't enough free space in \(folder).")
            case .fileWriteVolumeReadOnly:
                return Failure(title: title, message: "\(folder) is on a read-only volume. Choose a different location.")
            case .fileNoSuchFile, .fileReadNoSuchFile:
                return Failure(title: title, message: "A file went missing while patching. Make sure CrossOver and the disk image aren't being moved or deleted.")
            default: break
            }
        }
        if posix == Int(EACCES) || posix == Int(EPERM) {
            return denied
        }
        if posix == Int(ENOSPC) {
            return Failure(title: title, message: "There isn't enough free space in \(folder).")
        }
        switch error {
        case PatchError.leftoverServices, PatchError.stillRunning:
            return Failure(title: title, message: error.localizedDescription, canQuit: true)
        case PatchError.notCrossOver, PatchError.unsupportedLayout, PatchError.notGPTK:
            return Failure(title: title, message: reason(for: error))
        case PatchError.command(let command, let result):
            let detail = result.stderr.lowercased()
            if command.contains("hdiutil") {
                return Failure(title: title, message: "The disk image couldn't be mounted. Make sure it isn't damaged or still downloading.")
            }
            if detail.contains("no space") {
                return Failure(title: title, message: "There isn't enough free space in \(folder).")
            }
            if detail.contains("permission denied") || detail.contains("operation not permitted") {
                return denied
            }
            if command.hasPrefix("/bin/cp") || command.hasPrefix("/usr/bin/ditto") {
                return Failure(title: title, message: "CrossOver couldn't be copied. Make sure it isn't being moved or modified, then try again.")
            }
            return Failure(title: title, message: "A step in the patch didn't complete. See Details for what happened.")
        case PatchError.io(let why):
            return Failure(title: title, message: why)
        default:
            return Failure(title: title, message: error.localizedDescription)
        }
    }
}
