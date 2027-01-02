import Foundation

/// Shared GUI and CLI patch transaction with rollback on failure or cancellation.
struct PatchJob {
    static var toolVersion: String {
        guard Bundle.main.bundleIdentifier == "com.macprotips.CrossOverGPTKPatcher" else { return "development" }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
    }

    let request: PatchRequest
    let log: (String) -> Void
    let onStep: (PatchStep) -> Void
    let token: CancellationToken
    let fm = FileManager.default

    init(request: PatchRequest, log: @escaping (String) -> Void, onStep: @escaping (PatchStep) -> Void = { _ in }, token: CancellationToken = CancellationToken()) {
        self.request = request
        self.log = log
        self.onStep = onStep
        self.token = token
    }

    /// Rollback state for one patch.
    final class Changes {
        let backup: FileBackup
        var createdCopy: URL?
        var replacedCopy: (original: URL, trashed: URL)?
        /// Puts the GPTK folder back. Returns what went wrong.
        var restoreToolkit: (() -> [String])?

        init() throws { backup = try FileBackup() }
    }

    func run() throws -> URL {
        let lock = try OperationLock()
        defer { lock.unlock() }
        // Hold the bottle locks through rollback to prevent concurrent conversion.
        let writesSettings = request.graphics.assignments.contains { $0.value != nil }
        let bottleLocks = try writesSettings ? request.bottles.map { try BottleConfigLock(config: $0.conf) } : []
        defer { withExtendedLifetime(bottleLocks) {} }
        let changes = try Changes()
        do {
            return try perform(changes)
        } catch {
            try undo(changes, after: error)
            throw error
        }
    }

    private func undo(_ changes: Changes, after error: Error) throws {
        var failures = changes.restoreToolkit?() ?? []
        failures += changes.backup.restore()
        if let copy = changes.createdCopy, FileSafety.exists(copy) {
            do {
                try fm.removeItem(at: copy)
                log("Removed the unfinished copy.")
            } catch { failures.append("Could not remove \(copy.path): \(error.localizedDescription)") }
        }
        if let replaced = changes.replacedCopy {
            do { try fm.moveItem(at: replaced.trashed, to: replaced.original) }
            catch { failures.append("The replaced app remains in the Trash at \(replaced.trashed.path).") }
        }
        guard failures.isEmpty else {
            changes.backup.keepForRecovery()
            failures.forEach(log)
            throw PatchError.io("\(error.localizedDescription) Recovery needs attention: \(failures.joined(separator: " "))")
        }
        log("Rolled back the patch's file changes.")
    }

    private func perform(_ changes: Changes) throws -> URL {
        let source = try CrossOverBundle(url: request.crossOver.url)
        try source.requireFirstLaunchApproval()
        log("GPTK Patcher Tool \(Self.toolVersion) · \(ProcessInfo.processInfo.operatingSystemVersionString) · mode: \(request.mode.rawValue)")
        log("\(source.displayVersion) (build \(source.build)) at \(source.url.path)")
        if request.mode == .copy { try Self.validateDestination(request.destination, source: source.url) }
        else { try source.requireNotRunning() }
        if let stock = source.installedD3DMetalVersion { log("Bundled D3DMetal before patch: \(stock)") }
        log("Graphics settings: \(request.graphics.summary)")

        onStep(.checkingToolkit)
        try token.checkpoint()
        try FileSafety.requireContained(source.receiptURL, in: source.url)
        let previous = PatchReceipt.read(source.receiptURL)
        if previous == nil, FileSafety.exists(source.receiptURL) {
            throw PatchError.io("The previous patch record is unreadable. Use a fresh CrossOver download.")
        }
        try checkComponents(for: source, previous: previous)
        let toolkitVersion = try checkToolkit(for: source)

        onStep(.verifying)
        try AppSigning.validateSource(source, token: token, log: log)

        onStep(.copying)
        try token.checkpoint()
        if request.mode == .inPlace { try source.requireNotRunning() }
        let app = try prepareApp(from: source, changes: changes)

        onStep(.installing)
        try token.checkpoint()
        // Preserve receipt entries for unchanged layers.
        var receipt = previous ?? PatchReceipt(tool: "", date: Date(), sourceCrossOver: "", sourceCrossOverVersion: "",
                                               environment: [:])
        receipt.stockD3DMetalVersion = receipt.stockD3DMetalVersion ?? source.installedD3DMetalVersion
        receipt.tool = "GPTKPatcher " + Self.toolVersion
        receipt.date = Date()
        receipt.sourceCrossOver = source.url.path
        // Preview's short version is a date, so its build is what the app shows.
        receipt.sourceCrossOverVersion = source.isPreview ? source.build : source.version
        let installed = try installComponents(in: app, toolkitVersion: toolkitVersion, receipt: &receipt, changes: changes)

        onStep(.finalizing)
        try token.checkpoint()
        let settings = request.graphics
        receipt.environment = settings.assignments.reduce(into: [:]) { $0[$1.key] = $1.value }
        try FileSafety.requireContained(app.receiptURL, in: app.url)
        try changes.backup.capture(app.receiptURL)
        try receipt.write(to: app.receiptURL)
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: app.url.path)
        try writeSettings(settings, in: app, kosmicKrispRemoved: installed.kosmicKrispRemoved, backup: changes.backup)

        // Another app may have edited bottle settings while the copy was being made.
        if request.toolkit != nil { try requireBundledFramework(in: app) }
        onStep(.signing)
        try setAsidePreviousToolkit(installed.toolkit, changes: changes)
        try AppSigning.seal(app, backup: changes.backup, token: token, log: log)
        try token.checkpoint()
        changes.restoreToolkit = nil

        let final = moveToApplications(request.mode == .inPlace ? source.url : request.destination)
        let cleared = WineTemp.removeBroken()
        if cleared > 0 { log("Cleared \(cleared) stale Wine loader folder(s) left from an earlier location.") }
        if !installed.names.isEmpty {
            log("Done. \(final.lastPathComponent) now carries \(installed.names.joined(separator: " and ")).")
        } else {
            log("Done. \(final.lastPathComponent) now uses its existing MoltenVK driver.")
        }
        return final
    }

    // MARK: Installing

    private struct Installed {
        var toolkit: InstalledToolkit?
        var kosmicKrispRemoved = false
        var names: [String] = []
    }

    /// Record only installed components in the receipt.
    private func installComponents(in app: CrossOverBundle, toolkitVersion: String?, receipt: inout PatchReceipt,
                                   changes: Changes) throws -> Installed {
        var installed = Installed()
        if let current = try? app.gptkDirectory() { try clearUnfinishedPatch(at: current, in: app.url) }
        try clearUnfinishedFiles(in: app)
        if let toolkit = request.toolkit {
            let result = try installToolkit(toolkit, in: app, changes: changes)
            installed.toolkit = result
            receipt.stockD3DMetalVersion = D3DMetalInfo.read(inLib: result.stock).version
            receipt.toolkitSource = toolkit.sourceName ?? receipt.toolkitSource
            receipt.toolkitPath = toolkit.lib.path
            receipt.gptkD3DMetalVersion = toolkitVersion
            receipt.gptkDirectory = app.relativePath(result.directory)
            receipt.stockBackup = app.relativePath(result.stock)
            receipt.dlssAliases = result.aliases
            if let toolkitVersion { installed.names.append("D3DMetal \(toolkitVersion)") }
        }
        if let build = request.dxmt {
            let stock = try installLayer("DXMT", name: build.displayName, from: build.path, alreadyIn: receipt.dxmtVersion == build.version,
                                        in: app, backup: changes.backup)
            receipt.dxmtVersion = build.version
            receipt.dxmtStock = app.relativePath(stock)
            installed.names.append(build.displayName)
        }
        // CrossOver's d3d10.dll belongs to DXVK 1.x, so it only fills in for builds of that.
        if let build = request.dxvk {
            let stock = try installLayer("DXVK", name: build.displayName, from: build.path, alreadyIn: receipt.dxvkBuild == build.name,
                                        fillingFrom1x: build.runsOnMoltenVK, in: app, backup: changes.backup)
            receipt.dxvkBuild = build.name
            receipt.dxvkStock = app.relativePath(stock)
            receipt.dxvkARM64Files = app.hasARM64Wine ? build.arm64Files : nil
            installed.names.append(build.displayName)
        }
        if !app.hasKosmicKrisp {
            receipt.kosmicKrispBuild = nil
            receipt.kosmicKrispRunsDXVK2 = nil
        }
        if let build = request.kosmicKrisp {
            try installKosmicKrisp(build, in: app, backup: changes.backup)
            receipt.kosmicKrispBuild = build.name
            receipt.kosmicKrispArchitectures = app.installedKosmicKrispArchitectures.sorted()
            receipt.kosmicKrispRunsDXVK2 = build.runsDXVK2
            installed.names.append(build.displayName)
        } else if request.removeKosmicKrisp {
            try removeKosmicKrisp(from: app, backup: changes.backup)
            receipt.kosmicKrispBuild = nil
            receipt.kosmicKrispRunsDXVK2 = nil
            installed.kosmicKrispRemoved = true
        }
        if receipt.kosmicKrispBuild == nil { receipt.kosmicKrispArchitectures = nil }
        return installed
    }

    // MARK: Settings

    /// Writes settings app-wide in CrossOver.conf, then in each chosen bottle.
    private func writeSettings(_ settings: GraphicsSettings, in app: CrossOverBundle, kosmicKrispRemoved: Bool,
                               backup: FileBackup) throws {
        let conf = app.globalConfig
        func capture(_ conf: URL) throws {
            try backup.capture(conf)
            try backup.capture(conf.appendingPathExtension("gptkpatcher.bak"))
        }
        let hasSettings = settings.assignments.contains { $0.value != nil }
        if settings.storeInCopy, hasSettings {
            try FileSafety.requireContained(conf, in: app.url)
            guard fm.fileExists(atPath: conf.path) else {
                throw PatchError.io("CrossOver.conf is missing. Graphics settings cannot be saved. Use a fresh CrossOver download.")
            }
            try capture(conf)
            log("App-wide settings: \(settings.describe(try settings.apply(to: conf))) in etc/CrossOver.conf")
        }
        // Read by the switch. NotProton's games turn it on themselves.
        if kosmicKrispRemoved || (request.kosmicKrispEverywhere && request.kosmicKrisp != nil) {
            let everyGame = !kosmicKrispRemoved
            try FileSafety.requireContained(conf, in: app.url)
            try capture(conf)
            if try CXConfig.set(KosmicKrispLibrary.switchVariable, to: everyGame ? "1" : nil, in: conf) {
                log(everyGame ? "KosmicKrisp is enabled for supported bottles." : "Games use MoltenVK again.")
            }
        }
        try removeForcedDLSS(in: app, backup: backup)
        for bottle in request.bottles where hasSettings {
            try token.checkpoint()
            try capture(bottle.conf)
            log("Bottle “\(bottle.name)”: \(settings.describe(try settings.apply(to: bottle.conf, inheriting: conf))) in cxbottle.conf")
        }
    }

    /// 1.4.1 and earlier forced DLSS on for every bottle. Lines the original file had are kept.
    private func removeForcedDLSS(in app: CrossOverBundle, backup: FileBackup) throws {
        let conf = app.globalConfig
        let original = conf.appendingPathExtension("gptkpatcher.bak")
        guard FileSafety.exists(original) else { return }
        let forced = AppSettings.legacyDLSSKeys.filter {
            CXConfig.value(of: $0, in: conf) == "1" && CXConfig.rawValue(of: $0, in: original) == nil
        }
        guard !forced.isEmpty else { return }
        try FileSafety.requireContained(conf, in: app.url)
        try backup.capture(conf)
        try CXConfig.apply(forced.map { ($0, nil) }, to: conf)
        log("Removed the DLSS setting earlier versions forced on. CrossOver's DLSS switch decides it now.")
    }

    // MARK: Copying and moving

    private func prepareApp(from source: CrossOverBundle, changes: Changes) throws -> CrossOverBundle {
        guard request.mode == .copy else {
            log("Patching \(source.url.lastPathComponent) in place.")
            return source
        }
        changes.replacedCopy = try prepareDestination(request.destination)
        changes.createdCopy = request.destination
        try copyBundle(from: source.url, to: request.destination)
        return try CrossOverBundle(url: request.destination)
    }

    static func validateDestination(_ destination: URL, source: URL) throws {
        let dst = destination.resolvingSymlinksInPath().standardizedFileURL
        let src = source.resolvingSymlinksInPath().standardizedFileURL
        guard destination.pathExtension.lowercased() == "app", dst != src,
              !FileSafety.contains(dst, in: src), !FileSafety.contains(src, in: dst) else {
            throw PatchError.io("Choose a separate .app destination outside the original CrossOver. A duplicate cannot replace or contain its source.")
        }
        guard (try? destination.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else {
            throw PatchError.io("The destination is a symbolic link. Choose a new app name.")
        }
    }

    private func prepareDestination(_ dst: URL) throws -> (original: URL, trashed: URL)? {
        let parent = dst.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        guard FileSafety.exists(dst) else { return nil }
        guard request.replaceExisting else { throw PatchError.destinationExists(dst.path) }
        // Only ever replaces another CrossOver.
        try CrossOverBundle(url: dst).requireNotRunning()
        log("Moving the existing \(dst.lastPathComponent) to the Trash…")
        var trashed: NSURL?
        try fm.trashItem(at: dst, resultingItemURL: &trashed)
        guard let trashed else { throw PatchError.io("The replaced app was moved to the Trash, but its recovery path could not be read.") }
        return (dst, trashed as URL)
    }

    private func copyBundle(from src: URL, to dst: URL) throws {
        log("Copying \(src.lastPathComponent) → \(dst.path)")
        let clone = try Shell.run("/bin/cp", ["-cRp", src.path, dst.path], token: token)
        try token.checkpoint()
        if clone.status != 0 {
            log("APFS clone failed (\(clone.stderr.trimmingCharacters(in: .whitespacesAndNewlines))); copying normally…")
            if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
            try Shell.check("/usr/bin/ditto", [src.path, dst.path], token: token)
        }
        guard (try? dst.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true else {
            try? fm.removeItem(at: dst)
            throw PatchError.io("\(src.lastPathComponent) is a link to another app rather than the app itself. Drop in the real CrossOver.app.")
        }
        guard fm.fileExists(atPath: dst.appendingPathComponent("Contents/MacOS").path) else {
            throw PatchError.io("The copy at \(dst.path) is incomplete.")
        }
    }

    static var downloadsFolder: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads") }

    /// Only move downloads. Existing bottles may depend on the current app path.
    private func moveToApplications(_ app: URL) -> URL {
        guard request.mode == .inPlace, request.moveToApplications, FileSafety.contains(app, in: request.downloadsFolder) else { return app }
        let folder = app.deletingLastPathComponent().path
        let target = request.applicationsFolder.appendingPathComponent(app.lastPathComponent)
        guard !fm.fileExists(atPath: target.path) else {
            log("Left in \(folder): \(target.lastPathComponent) already exists in \(request.applicationsFolder.path).")
            return app
        }
        do {
            try fm.createDirectory(at: request.applicationsFolder, withIntermediateDirectories: true)
            try fm.moveItem(at: app, to: target)
            log("Moved to \(target.path)")
            return target
        } catch {
            log("Left in \(folder): move failed (\(error.localizedDescription)).")
            return app
        }
    }
}
