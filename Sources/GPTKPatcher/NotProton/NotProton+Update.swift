import Foundation

/// Carrying a patch into NotProton's copies of the patched CrossOver.
extension NotProton {
    /// Whether anything runs from this runner, a plugin copy of it or a game launcher, which is what
    /// NotProton checks before removing one. True when that can't be told.
    static func isRunning(from runner: URL) -> Bool {
        guard let result = try? Shell.run("/bin/ps", ["-axww", "-o", "comm="]), result.status == 0 else { return true }
        let build = runner.deletingLastPathComponent()
        let support = build.deletingLastPathComponent().deletingLastPathComponent()
        let prefixes = [build.path + "/", build.path + "+", support.appendingPathComponent("launchers").path + "/"]
        return result.stdout.split(separator: "\n").contains { line in
            prefixes.contains { line.trimmingCharacters(in: .whitespaces).hasPrefix($0) }
        }
    }

    // MARK: Toolkit checks

    /// The GPTK in each of NotProton's copies. One can be newer than the app's, so a downgrade is
    /// approved for each separately.
    private static func toolkitTargets(for app: CrossOverBundle, in directory: URL) -> [URL] {
        guard let current = try? app.gptkDirectory() else { return [] }
        let parent = current.deletingLastPathComponent().lastPathComponent
        return runners(for: app.url, in: directory).map {
            $0.appendingPathComponent(parent + "/apple_gptk")
        }.filter(FileSafety.exists)
    }

    static func downgrades(_ lib: URL, for app: CrossOverBundle, in directory: URL = runnersDirectory) -> [URL: D3DMetalSafety.Downgrade] {
        var changes: [URL: D3DMetalSafety.Downgrade] = [:]
        for target in toolkitTargets(for: app, in: directory) {
            changes[target.standardizedFileURL] = D3DMetalSafety.Downgrade(lib, replacing: target)
        }
        return changes
    }

    static func checkToolkit(_ lib: URL, for app: CrossOverBundle, in directory: URL = runnersDirectory,
                             approved: [URL: D3DMetalSafety.Downgrade]) throws {
        for target in toolkitTargets(for: app, in: directory) {
            if let issue = D3DMetalSafety.replacementIssue(lib, replacing: target, approved: approved[target.standardizedFileURL]) {
                throw leftUnchanged(issue)
            }
        }
    }

    private static func leftUnchanged(_ issue: String) -> PatchError { .io("NotProton's copy was left unchanged. " + issue) }

    // MARK: Updating the copies

    private static let gameRunning = PatchError.io("A game is still running through NotProton. Quit it, then try again.")

    /// Checks before a patch that `update` can follow it, so the app and NotProton's copy stay the same.
    static func requireReady(for app: CrossOverBundle, in directory: URL = runnersDirectory,
                             isRunning: (URL) -> Bool = NotProton.isRunning) throws {
        let runners = runners(for: app.url, in: directory)
        guard !runners.isEmpty else { return }
        try withInstallationLock(directory) {}
        guard !runners.contains(where: isRunning) else { throw gameRunning }
    }

    /// Copies what a patch put in `app` into NotProton's copies of it. Returns false when there are
    /// none. Everything is copied before anything is swapped, and a failed swap is undone.
    static func update(from app: URL, in directory: URL = runnersDirectory,
                       approved: [URL: D3DMetalSafety.Downgrade] = [:],
                       isRunning: (URL) -> Bool = NotProton.isRunning) throws -> Bool {
        let source = app.appendingPathComponent(sharedSupport)
        guard let receipt = PatchReceipt.read(source.appendingPathComponent(PatchedAppRegistry.receiptName)) else { return false }
        return try withInstallationLock(directory) {
            let runners = runners(for: app, in: directory)
            guard !runners.isEmpty else { return false }
            guard !runners.contains(where: isRunning) else { throw gameRunning }

            var swaps: [Swap] = []
            defer { swaps.compactMap(\.staged).forEach { try? FileManager.default.removeItem(at: $0) } }
            for runner in runners {
                try stage(patchedItems(receipt), from: source, into: runner, approved: approved, swaps: &swaps)
                // Plugin copies are removed. NotProton makes them again from the updated runner.
                for variant in variants(of: runner) {
                    swaps.append(Swap(staged: nil, target: variant, old: variant.deletingLastPathComponent()
                        .appendingPathComponent(".\(variant.lastPathComponent).removing")))
                }
            }
            // Copying takes a while, and a game may have started.
            guard !runners.contains(where: isRunning) else { throw gameRunning }
            try commit(swaps)
            return true
        }
    }

    /// Holds the lock NotProton takes for set-up and Reinstall, on the folder its own is in.
    private static func withInstallationLock<Result>(_ runners: URL, _ body: () throws -> Result) throws -> Result {
        let folder = runners.deletingLastPathComponent().deletingLastPathComponent()
        let lock = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            if lock >= 0 { close(lock) }
            throw PatchError.io("NotProton is changing its files. Wait for it to finish, then try again.")
        }
        defer { flock(lock, LOCK_UN); close(lock) }
        return try body()
    }

    /// Replaces a file or folder in a runner, or removes it when `staged` is nil.
    private struct Swap {
        let staged: URL?
        let target: URL
        let old: URL
    }

    /// Where KosmicKrisp goes, listed here because removing it has to reach the runner too.
    static let kosmicKrispItems = ["lib/wine/x86_64-unix/libMoltenVK.dylib", "lib/wine/aarch64-unix/libMoltenVK.dylib",
                                   "lib64/kosmickrisp", "lib/x86_64/kosmickrisp", "lib/aarch64/kosmickrisp"]

    /// Everything a patch may have changed, by its path in SharedSupport/CrossOver.
    private static func patchedItems(_ receipt: PatchReceipt) -> [String] {
        let prefix = sharedSupport + "/"
        var paths = [receipt.gptkDirectory, receipt.stockBackup, receipt.dxmtStock, receipt.dxvkStock].compactMap { $0 }
        if receipt.dxmtStock != nil { paths.append(prefix + "lib/dxmt") }
        if receipt.dxvkStock != nil { paths.append(prefix + "lib/dxvk") }
        for slot in receipt.moltenVKSlots ?? [] { paths += [slot, slot + ".stock"] }
        return paths.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
            + kosmicKrispItems + [PatchedAppRegistry.receiptName]
    }

    /// Copies each item in beside the one it replaces.
    private static func stage(_ items: [String], from source: URL, into runner: URL,
                              approved: [URL: D3DMetalSafety.Downgrade], swaps: inout [Swap]) throws {
        let fm = FileManager.default
        // KosmicKrisp is only removed when this app put it there.
        let hadKosmicKrisp = PatchReceipt.read(runner.appendingPathComponent(PatchedAppRegistry.receiptName))?.kosmicKrispBuild != nil
        for item in items {
            let original = source.appendingPathComponent(item)
            let target = runner.appendingPathComponent(item)
            try FileSafety.requireContained(target, in: runner)
            let folder = target.deletingLastPathComponent()
            let isToolkit = item == "lib/apple_gptk" || item == "lib64/apple_gptk"
            func checkToolkit(_ lib: URL) throws {
                try GPTKSource.validateLib(lib)
                guard fm.isDirectory(folder) else {
                    throw PatchError.io("NotProton's toolkit folder does not match this CrossOver. Reinstall the runner in NotProton.")
                }
                if FileSafety.exists(target), let issue = D3DMetalSafety.replacementIssue(lib, replacing: target, approved: approved[target.standardizedFileURL]) {
                    throw leftUnchanged(issue)
                }
            }
            if isToolkit {
                try FileSafety.requireContained(original, in: source)
                try checkToolkit(original)
            }
            let old = folder.appendingPathComponent(".\(target.lastPathComponent).old")
            guard FileSafety.exists(original) else {
                if kosmicKrispItems.contains(item), hadKosmicKrisp, FileSafety.exists(target) {
                    swaps.append(Swap(staged: nil, target: target, old: old))
                }
                continue
            }
            // A runner without the folder has no use for the item.
            guard fm.isDirectory(folder) else { continue }
            let staged = folder.appendingPathComponent(".\(target.lastPathComponent).new")
            try? fm.removeItem(at: staged)
            swaps.append(Swap(staged: staged, target: target, old: old))
            try fm.copyItem(at: original, to: staged)
            if isToolkit { try checkToolkit(staged) }
            // As NotProton does to what it copies.
            for marker in ["com.apple.quarantine", "com.apple.provenance"] {
                _ = try? Shell.run("/usr/bin/xattr", ["-r", "-d", marker, staged.path])
            }
        }
    }

    private static func commit(_ swaps: [Swap]) throws {
        let fm = FileManager.default
        var made: [Swap] = []
        do {
            for swap in swaps {
                try? fm.removeItem(at: swap.old)
                if FileSafety.exists(swap.target) { try fm.moveItem(at: swap.target, to: swap.old) }
                made.append(swap)
                if let staged = swap.staged { try fm.moveItem(at: staged, to: swap.target) }
            }
        } catch {
            for swap in made.reversed() {
                try? fm.removeItem(at: swap.target)
                if FileSafety.exists(swap.old) { try? fm.moveItem(at: swap.old, to: swap.target) }
            }
            throw error
        }
        swaps.forEach { try? fm.removeItem(at: $0.old) }
    }
}
