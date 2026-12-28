import Foundation

/// Checks CrossOver's signature before a patch, and signs the changed app on this Mac after it.
enum AppSigning {
    /// Signs an app this tool patched again, for one that macOS no longer opens.
    static func repair(_ bundle: CrossOverBundle, token: CancellationToken? = nil, log: (String) -> Void) throws {
        guard bundle.hasPatchBackup else {
            throw PatchError.io("Launch repair is only for an app previously patched by GPTK Patcher Tool. Use a fresh CodeWeavers download for an unrecognized app.")
        }
        let lock = try OperationLock()
        defer { lock.unlock() }
        try bundle.requireNotRunning()
        let backup = try FileBackup()
        do { try seal(bundle, backup: backup, token: token, log: log) }
        catch {
            let failures = backup.restore()
            if !failures.isEmpty { throw PatchError.io("\(error.localizedDescription) \(failures.joined(separator: " "))") }
            throw error
        }
    }

    /// Refuses an app that was changed by something other than this tool.
    static func validateSource(_ bundle: CrossOverBundle, token: CancellationToken, log: (String) -> Void) throws {
        if bundle.hasPatchBackup {
            log("Previously patched CrossOver; its local signature will be renewed.")
            return
        }
        let result = try Shell.run("/usr/bin/codesign", ["--verify", "--strict", bundle.url.path], token: token)
        try token.checkpoint()
        guard result.status == 0 else {
            log(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
            throw PatchError.io("This CrossOver was changed after it was downloaded, or its first patch was cut off. Download CrossOver again and patch that copy.")
        }
        log("Verified the original CrossOver signature.")
    }

    static func seal(_ bundle: CrossOverBundle, backup: FileBackup, token: CancellationToken? = nil,
                     log: (String) -> Void) throws {
        let executable = try bundle.executableURL()
        let signature = bundle.url.appendingPathComponent("Contents/_CodeSignature")
        try FileSafety.requireContained(signature, in: bundle.url)
        try backup.capture(executable)
        try backup.capture(signature)

        let result = try Shell.check("/usr/bin/codesign", ["--display", "--entitlements", "-", "--xml", bundle.url.path], token: token)
        var entitlements: [String: Any] = [:]
        if !result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let parsed = try PropertyListSerialization.propertyList(from: Data(result.stdout.utf8), format: nil) as? [String: Any] else {
                throw PatchError.io("Could not read CrossOver's signing entitlements.")
            }
            entitlements = parsed
        }
        // The libraries inside keep CodeWeavers' signature, which this allows beside a local one.
        entitlements["com.apple.security.cs.disable-library-validation"] = true
        let plist = backup.directory.appendingPathComponent("entitlements.plist")
        try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0).write(to: plist)
        log("Signing the modified app locally, preserving its embedded libraries and entitlements…")
        try Shell.check("/usr/bin/codesign", ["--force", "--sign", "-", "--timestamp=none",
                         "--preserve-metadata=identifier,flags,runtime", "--entitlements", plist.path, bundle.url.path], token: token)
        let cleared = try Quarantine.strip(under: bundle.url, backup: backup, token: token)
        if cleared > 0 { log("Cleared download metadata from \(cleared) item(s) in the local patched app.") }
        try Shell.check("/usr/bin/codesign", ["--verify", "--deep", "--strict", bundle.url.path], token: token)
        log("Verified the patched app's signature. This is a local build, not a CodeWeavers-signed distribution.")
    }
}
