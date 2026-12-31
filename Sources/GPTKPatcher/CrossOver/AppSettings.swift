import Foundation

/// Saves settings to a patched CrossOver or one of its bottles, or puts everything back.
enum AppSettings {
    static let keys = ["D3DM_MAX_FPS", "DXMT_CONFIG", "MTL_HUD_ENABLED", "D3DM_MTL4"]
    /// What 1.4.1 and earlier wrote into every patched CrossOver.conf.
    static let legacyDLSSKeys = ["D3DM_ENABLE_METALFX", "DXMT_ENABLE_NVEXT"]

    struct RecoveryError: LocalizedError {
        let cause: Error
        let failures: [String]
        let directory: URL

        var errorDescription: String? {
            ([cause.localizedDescription] + failures).joined(separator: "\n")
        }
    }

    /// Edits the app-wide file, which means signing the app again, or a bottle's. Returns the copy
    /// of the file kept beside it when `keepSnapshot` is on.
    @discardableResult
    static func apply(_ changes: [(String, String?)], to app: CrossOverBundle, bottleConfig: URL? = nil,
                      keepSnapshot: Bool = false, expectedFrameworkPath: String? = nil) throws -> URL? {
        guard !changes.isEmpty else { return nil }
        let lock = try OperationLock()
        defer { lock.unlock() }
        let conf = bottleConfig ?? app.globalConfig
        let bottleLock = conf.lastPathComponent == "cxbottle.conf" ? try BottleConfigLock(config: conf) : nil
        defer { withExtendedLifetime(bottleLock) {} }
        if let expectedFrameworkPath, CXConfig.value(of: D3DMetalOverrides.key, in: conf) != expectedFrameworkPath {
            throw PatchError.io("This path changed. Check again and review it.")
        }
        if bottleConfig == nil {
            try FileSafety.requireContained(conf, in: app.url)
            try app.requireNotRunning()
            guard app.allowsChanges else {
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: conf.path])
            }
        }
        let backup = try FileBackup()
        try backup.capture(conf)
        // CXConfig only creates a missing backup. An existing one is never changed.
        let original = conf.appendingPathExtension("gptkpatcher.bak")
        if !FileSafety.exists(original) { try backup.capture(original) }
        var wroteConfig = false
        do {
            let snapshot = keepSnapshot ? conf.appendingPathExtension("gptkpatcher-\(UUID().uuidString).bak") : nil
            if let snapshot {
                try backup.capture(snapshot)
                try FileManager.default.copyItem(at: conf, to: snapshot)
            }
            let changed = try CXConfig.apply(changes, to: conf)
            wroteConfig = !changed.isEmpty
            if bottleConfig == nil, !changed.isEmpty || snapshot != nil {
                try AppSigning.seal(app, backup: backup, log: { _ in })
            }
            return snapshot
        } catch {
            // A refused atomic write leaves the old config in place. Don't remove it on rollback.
            let failures = backup.restore(skipping: wroteConfig ? nil : conf)
            if !failures.isEmpty {
                throw RecoveryError(cause: error, failures: failures, directory: backup.directory)
            }
            throw error
        }
    }
}
