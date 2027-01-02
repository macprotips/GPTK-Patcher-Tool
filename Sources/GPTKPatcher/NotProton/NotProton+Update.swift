import Foundation

/// Carrying a patch into NotProton's copies of the patched CrossOver.
extension NotProton {
    /// Treat an unreadable process list as a busy runner.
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

    /// Each runner can have a different GPTK version and needs its own downgrade approval.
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

    private static let missingRunner = PatchError.io("Set up this CrossOver in NotProton again, then retry.")
    private static let incomplete = PatchError.io("The CrossOver patch is incomplete. Patch CrossOver again before updating NotProton.")
    private static let gameRunning = PatchError.io("A game is still running through NotProton. Quit it, then try again.")

    static func requireReady(for app: CrossOverBundle, in directory: URL = runnersDirectory,
                             isRunning: (URL) -> Bool = NotProton.isRunning) throws {
        let runners = runners(for: app.url, in: directory)
        guard !runners.isEmpty else { throw missingRunner }
        try withInstallationLock(directory) {}
        guard !runners.contains(where: isRunning) else { throw gameRunning }
    }

    /// Stage every runner before swapping. Roll back all swaps on failure.
    static func update(from app: URL, in directory: URL = runnersDirectory,
                       approved: [URL: D3DMetalSafety.Downgrade] = [:],
                       isRunning: (URL) -> Bool = NotProton.isRunning) throws -> Bool {
        let source = app.appendingPathComponent(sharedSupport)
        guard let receipt = PatchReceipt.read(source.appendingPathComponent(PatchedAppRegistry.receiptName)) else { throw incomplete }
        let items = try patchedItems(receipt, in: CrossOverBundle(url: app))
        return try withInstallationLock(directory) {
            let runners = runners(for: app, in: directory)
            guard !runners.isEmpty else { throw missingRunner }
            guard !runners.contains(where: isRunning) else { throw gameRunning }

            var swaps: [Swap] = []
            defer { swaps.compactMap(\.staged).forEach { try? FileManager.default.removeItem(at: $0) } }
            for runner in runners {
                try FileSafety.requireContained(runner, in: directory)
                try stage(items, from: source, into: runner, approved: approved, swaps: &swaps)
                // Plugin copies are removed. NotProton makes them again from the updated runner.
                for variant in variants(of: runner) {
                    swaps.append(Swap(staged: nil, target: variant, old: variant.deletingLastPathComponent()
                        .appendingPathComponent(".\(variant.lastPathComponent).\(UUID().uuidString).removing")))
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
        defer {
            flock(lock, LOCK_UN)
            close(lock)
        }
        return try body()
    }

    private struct Swap {
        let staged: URL?
        let target: URL
        let old: URL
    }

    /// Derive the allowed paths from the app layout and verify the receipt against them.
    private static func patchedItems(_ receipt: PatchReceipt, in app: CrossOverBundle) throws -> [String] {
        let prefix = sharedSupport + "/"
        var paths: [String] = []
        if receipt.gptkDirectory != nil || receipt.stockBackup != nil || receipt.gptkD3DMetalVersion != nil {
            let toolkit = try app.gptkDirectory()
            let path = app.relativePath(toolkit)
            guard receipt.gptkDirectory == path, receipt.stockBackup == path + ".stock" else { throw incomplete }
            let relative = String(path.dropFirst(prefix.count))
            paths += [relative, relative + ".stock"]
        }
        for (layer, backup, version) in [("lib/dxmt", receipt.dxmtStock, receipt.dxmtVersion),
                                        ("lib/dxvk", receipt.dxvkStock, receipt.dxvkBuild)] where backup != nil || version != nil {
            let dll = app.sharedSupport.appendingPathComponent(layer + "/x86_64-windows/d3d11.dll")
            guard backup == prefix + layer + ".stock", FileManager.default.fileExists(atPath: dll.path) else { throw incomplete }
            paths += [layer, layer + ".stock"]
        }
        if let files = receipt.dxvkARM64Files, !files.isEmpty {
            guard receipt.dxvkBuild != nil, app.hasARM64Wine,
                  DXVKLibrary.validARMFiles(files, in: app.sharedSupport.appendingPathComponent("lib/dxvk")) else { throw incomplete }
        }
        if receipt.kosmicKrispBuild != nil {
            let installed = app.installedKosmicKrispArchitectures
            let expected = receipt.kosmicKrispArchitectures.map(Set.init) ?? installed
            guard !installed.isEmpty, expected == installed else {
                throw incomplete
            }
            for slot in app.kosmicKrispSlots where installed.contains(slot.arch) {
                guard FileSafety.exists(slot.folder.appendingPathComponent(KosmicKrispLibrary.loaderName)) else { throw incomplete }
                paths += [slot.folder, slot.switchFile].map { String(app.relativePath($0).dropFirst(prefix.count)) }
            }
        }
        return paths
    }

    private static let driverPaths = [
        "x86_64": ["lib/wine/x86_64-unix/libMoltenVK.dylib", "lib64/kosmickrisp", "lib/x86_64/kosmickrisp"],
        "arm64": ["lib/wine/aarch64-unix/libMoltenVK.dylib", "lib/aarch64/kosmickrisp"]
    ]

    /// Copies each item in beside the one it replaces.
    private static func stage(_ items: [String], from source: URL, into runner: URL,
                              approved: [URL: D3DMetalSafety.Downgrade], swaps: inout [Swap]) throws {
        let fm = FileManager.default
        let previous = PatchReceipt.read(runner.appendingPathComponent(PatchedAppRegistry.receiptName))
        var removals: [String] = []
        for (arch, paths) in driverPaths {
            // Older receipts have no architecture list. Require a matching driver and switch.
            let folders = paths.dropFirst().filter { path in
                let folder = runner.appendingPathComponent(path)
                return FileSafety.exists(folder.appendingPathComponent(KosmicKrispLibrary.icdName))
                    && MachO.architectures(of: folder.appendingPathComponent(KosmicKrispLibrary.driverName)).contains(arch)
            }
            let hasSwitch = FileSafety.exists(runner.appendingPathComponent(paths[0]))
            let recorded = previous?.kosmicKrispArchitectures?.contains(arch) ?? (hasSwitch && folders.count == 1)
            for path in paths where FileSafety.exists(runner.appendingPathComponent(path)) {
                let managed = previous?.kosmicKrispBuild != nil && recorded && (path == paths[0] || folders.contains(path))
                if managed && !items.contains(path) { removals.append(path) }
                if !managed && items.contains(path) {
                    throw leftUnchanged("The runner has driver files GPTK Patcher Tool doesn’t manage.")
                }
            }
        }
        for item in items + removals + [PatchedAppRegistry.receiptName] {
            let original = source.appendingPathComponent(item)
            let target = runner.appendingPathComponent(item)
            try FileSafety.requireContained(target, in: runner)
            try FileSafety.requireContained(original, in: source)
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
                try checkToolkit(original)
            }
            let id = UUID().uuidString
            let old = folder.appendingPathComponent(".\(target.lastPathComponent).\(id).old")
            if removals.contains(item) {
                swaps.append(Swap(staged: nil, target: target, old: old))
                continue
            }
            guard FileSafety.exists(original) else { throw incomplete }
            guard fm.isDirectory(folder) else { throw missingRunner }
            let staged = folder.appendingPathComponent(".\(target.lastPathComponent).\(id).new")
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
                if FileSafety.exists(swap.target) { try fm.moveItem(at: swap.target, to: swap.old) }
                made.append(swap)
                if let staged = swap.staged { try fm.moveItem(at: staged, to: swap.target) }
            }
        } catch {
            var failures: [String] = []
            for swap in made.reversed() {
                do {
                    if FileSafety.exists(swap.target) { try fm.removeItem(at: swap.target) }
                    if FileSafety.exists(swap.old) { try fm.moveItem(at: swap.old, to: swap.target) }
                } catch {
                    failures.append(FileSafety.exists(swap.old) ? swap.old.path : swap.target.path)
                }
            }
            if !failures.isEmpty {
                throw PatchError.io("NotProton recovery needs attention. Check \(failures.joined(separator: ", ")).")
            }
            throw error
        }
        swaps.forEach { try? fm.removeItem(at: $0.old) }
    }
}
