import Foundation

/// Swapping CrossOver's `apple_gptk` for a toolkit from the library, keeping the original as
/// `apple_gptk.stock`.
extension PatchJob {
    struct InstalledToolkit {
        let directory: URL
        let stock: URL
        /// The GPTK an earlier patch put in, set aside until the new one is signed.
        let previousPatch: URL?
        let aliases: [String]
    }

    func installToolkit(_ toolkit: Toolkit, in app: CrossOverBundle, changes: Changes) throws -> InstalledToolkit {
        let gptkDir = try app.gptkDirectory()
        let stockBackup = gptkDir.deletingLastPathComponent().appendingPathComponent("apple_gptk.stock")
        try FileSafety.requireContained(stockBackup, in: app.url)
        log("GPTK directory: \(gptkDir.path)")
        if fm.isDirectory(gptkDir.deletingLastPathComponent().appendingPathComponent("apple_gptk3")) {
            log("Preserved apple_gptk3. Intel bottles requesting D3DMetal 3 can still load it. ARM64 bottles may fall back to Wine.")
        }
        // Copied in beside the current one first, so a force quit never leaves half a toolkit in use.
        let staged = Self.staged(beside: gptkDir)
        defer { try? fm.removeItem(at: staged) }
        try fm.createDirectory(at: staged, withIntermediateDirectories: false)
        log("Copying GPTK \(toolkit.version) files from the library…")
        try Shell.check("/bin/cp", ["-Rp", toolkit.lib.path + "/.", staged.path], token: token)
        try? fm.removeItem(at: staged.appendingPathComponent("toolkit.json"))
        try? fm.removeItem(at: staged.appendingPathComponent(ToolkitLibrary.documentsFolder))
        try Shell.check("/bin/chmod", ["-R", "u+w", staged.path], token: token)
        let stripped = try Quarantine.strip(under: staged, token: token)
        if stripped > 0 { log("Removed the quarantine flag from \(stripped) copied item(s)") }

        var previousPatch: URL?
        if fm.fileExists(atPath: stockBackup.path) {
            log("Found an earlier patch; keeping the original \(stockBackup.lastPathComponent)")
            let previous = Self.setAside(beside: gptkDir)
            try fm.moveItem(at: gptkDir, to: previous)
            previousPatch = previous
            changes.restoreToolkit = { restore(previous, to: gptkDir, what: "previous") }
        } else {
            try fm.moveItem(at: gptkDir, to: stockBackup)
            log("Kept the stock GPTK as \(stockBackup.lastPathComponent)")
            changes.restoreToolkit = { restore(stockBackup, to: gptkDir, what: "stock") }
        }
        try fm.moveItem(at: staged, to: gptkDir)

        try carryOverLooseExternalFiles(stock: stockBackup, new: gptkDir)
        reportMissingWineFiles(stock: stockBackup, new: gptkDir)
        let aliases = try createNvngxAliases(in: gptkDir)
        if aliases.isEmpty {
            log("No additional nvngx aliases were created.")
        }
        try verify(gptkDir: gptkDir, expectAliases: !aliases.isEmpty)
        if let issue = D3DMetalSafety.replacementIssue(gptkDir, replacing: previousPatch ?? stockBackup, approved: request.approvedDowngrade) {
            throw PatchError.io(issue)
        }
        return InstalledToolkit(directory: gptkDir, stock: stockBackup, previousPatch: previousPatch, aliases: aliases)
    }

    /// Moves the earlier patch's GPTK out of the app before signing. It is kept until the end, so
    /// a failed signature can still be undone.
    func setAsidePreviousToolkit(_ installed: InstalledToolkit?, changes: Changes) throws {
        guard let installed, let previous = installed.previousPatch else { return }
        let kept = changes.backup.directory.appendingPathComponent("previous-toolkit")
        try fm.moveItem(at: previous, to: kept)
        changes.restoreToolkit = { restore(kept, to: installed.directory, what: "previous") }
    }

    private static func staged(beside gptkDir: URL) -> URL {
        gptkDir.deletingLastPathComponent().appendingPathComponent(".apple_gptk.new")
    }

    private static func setAside(beside gptkDir: URL) -> URL {
        gptkDir.deletingLastPathComponent().appendingPathComponent(".apple_gptk.previous")
    }

    /// Clears what a force quit leaves behind. The folder set aside is the last GPTK that was finished.
    func clearUnfinishedPatch(at gptkDir: URL, in app: URL) throws {
        let staged = Self.staged(beside: gptkDir), previous = Self.setAside(beside: gptkDir)
        if FileSafety.exists(staged) { try fm.removeItem(at: staged) }
        guard FileSafety.exists(previous) else { return }
        try FileSafety.requireContained(previous, in: app)
        log("The last patch didn't finish. Putting back the GPTK from before it.")
        if let failure = restore(previous, to: gptkDir, what: "previous").first { throw PatchError.io(failure) }
    }

    /// Puts the set-aside toolkit folder back in place of the half-installed one.
    private func restore(_ kept: URL, to gptkDir: URL, what: String) -> [String] {
        do {
            if fm.fileExists(atPath: gptkDir.path) { try fm.removeItem(at: gptkDir) }
            try fm.moveItem(at: kept, to: gptkDir)
            log("Restored the \(what) toolkit folder.")
            return []
        } catch {
            return ["Couldn't restore the \(what) toolkit folder: \(error.localizedDescription). It is still at \(kept.path)."]
        }
    }

    /// Brings along stock files beside D3DMetal.framework that the toolkit doesn't include. The
    /// loader is left out, since the toolkit must supply its own.
    private func carryOverLooseExternalFiles(stock: URL, new: URL) throws {
        let stockExternal = stock.appendingPathComponent("external")
        let newExternal = new.appendingPathComponent("external")
        guard let items = try? fm.contentsOfDirectory(atPath: stockExternal.path) else { return }
        for name in items where !name.hasPrefix(".") && name != "libd3dshared.dylib" {
            let target = newExternal.appendingPathComponent(name)
            guard !fm.fileExists(atPath: target.path) else { continue }
            try fm.copyItem(at: stockExternal.appendingPathComponent(name), to: target)
            log("Carried over external/\(name) from the stock GPTK (not present in the toolkit image)")
        }
    }

    private func reportMissingWineFiles(stock: URL, new: URL) {
        for sub in ["wine/x86_64-windows", "wine/x86_64-unix", "wine/aarch64-windows", "wine/aarch64-unix"] {
            let before = Set((try? fm.contentsOfDirectory(atPath: stock.appendingPathComponent(sub).path)) ?? [])
            let after = Set((try? fm.contentsOfDirectory(atPath: new.appendingPathComponent(sub).path)) ?? [])
            let missing = before.subtracting(after).filter { !$0.hasPrefix(".") && !$0.hasPrefix("nvngx.") }.sorted()
            if !missing.isEmpty {
                log("Note: \(sub) in the toolkit lacks \(missing.joined(separator: ", ")) that the stock build had.")
            }
        }
    }

    /// Games ask for `nvngx.dll`, which GPTK ships as `nvngx-on-metalfx.dll`, so each gets a copy
    /// under the name games use.
    private func createNvngxAliases(in gptkDir: URL) throws -> [String] {
        let prefix = "nvngx-on-metalfx."
        var created: [String] = []
        for sub in ["wine/x86_64-windows", "wine/x86_64-unix", "wine/aarch64-windows", "wine/aarch64-unix"] {
            let dir = gptkDir.appendingPathComponent(sub)
            guard let items = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            for name in items.sorted() where name.hasPrefix(prefix) {
                let alias = "nvngx." + name.dropFirst(prefix.count)
                let target = dir.appendingPathComponent(alias)
                if FileSafety.exists(target) { continue }
                try fm.copyItem(at: dir.appendingPathComponent(name), to: target)
                created.append("\(sub)/\(alias)")
                log("DLSS: \(sub)/\(name) → \(alias)")
            }
        }
        return created
    }

    private func verify(gptkDir: URL, expectAliases: Bool) throws {
        for rel in GPTKSource.requiredFiles where !fm.fileExists(atPath: gptkDir.appendingPathComponent(rel).path) {
            throw PatchError.io("Verification failed: \(rel) is missing from \(gptkDir.path)")
        }
        if expectAliases, !fm.fileExists(atPath: gptkDir.appendingPathComponent("wine/x86_64-windows/nvngx.dll").path) {
            throw PatchError.io("Verification failed: wine/x86_64-windows/nvngx.dll was not created")
        }
        let installed = D3DMetalInfo.read(inLib: gptkDir).version ?? "unknown"
        log("Verified: D3DMetal \(installed) is in place with the DirectX 12 and DXGI shims.")
    }
}
