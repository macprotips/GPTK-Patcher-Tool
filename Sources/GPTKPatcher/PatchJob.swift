import Foundation

enum PatchMode: String, Sendable, CaseIterable {
    case copy, inPlace
}

/// Everything a patch needs, captured before the job starts so later UI changes cannot affect it.
struct PatchRequest: Sendable {
    let crossOver: CrossOverBundle
    /// Optional when a DXMT build is given: the patch then only replaces DXMT.
    var toolkit: Toolkit?
    /// Optional: also replace the CrossOver's bundled DXMT with this build.
    var dxmt: DXMTBuild?
    /// Optional: also replace the CrossOver's bundled MoltenVK with this build. Removes
    /// KosmicKrisp, since the Vulkan menu picks one driver.
    var moltenVK: MoltenVKBuild?
    /// Optional: replace CrossOver's DXVK with this build.
    var dxvk: DXVKBuild?
    /// Optional: add KosmicKrisp beside MoltenVK.
    var kosmicKrisp: KosmicKrispBuild?
    /// Every game in the app uses KosmicKrisp. Off for NotProton, where games opt in one by one.
    var kosmicKrispEverywhere = false
    /// Where the Vulkan loader and the switch come from: the app's own resources.
    var kosmicKrispSupport: URL? = KosmicKrispLibrary.bundled
    let mode: PatchMode
    /// Whether an in-place patch outside Applications is moved into it. Off for NotProton, which
    /// tracks a CrossOver it was given by its path.
    var moveToApplications = true
    /// Where the copy goes (`.copy` mode). For `.inPlace` this is the source app itself.
    let destination: URL
    /// Applications folder an in-place patched app is moved into when it lives somewhere like Downloads.
    let applicationsFolder: URL
    let replaceExisting: Bool
    let graphics: GraphicsSettings
    let bottles: [BottleEnv.Bottle]
    /// Nil discovers local bottles at execution time. Tests supply isolated bottles here.
    var bottlesToInspect: [BottleEnv.Bottle]? = nil
    var forNotProton = false
    /// Where NotProton keeps its copies of CrossOver; tests point it at a scratch folder.
    var notProtonRunners = NotProton.runnersDirectory
    var keptOverrides = Set<D3DMetalOverrides.Entry>()
    var approvedDowngrade: D3DMetalSafety.Downgrade?
    var approvedRunners: [URL: D3DMetalSafety.Downgrade] = [:]
}

struct PatchReceipt: Codable {
    let tool: String
    let date: Date
    let sourceCrossOver: String
    let sourceCrossOverVersion: String
    let stockD3DMetalVersion: String?
    let toolkitSource: String?
    var toolkitPath: String?
    var gptkD3DMetalVersion: String?
    var gptkDirectory: String?
    var stockBackup: String?
    var dlssAliases: [String] = []
    var dxmtVersion: String?
    var dxmtStock: String?
    var moltenVKBuild: String?
    var moltenVKVersion: String?
    var moltenVKSlots: [String]?
    var dxvkBuild: String?
    var dxvkStock: String?
    var kosmicKrispBuild: String?
    /// Whether that build can run DXVK 2.x, as its check found when it was added. Nil when unknown.
    var kosmicKrispRunsDXVK2: Bool?
    let environment: [String: String]

    static func read(_ file: URL) -> PatchReceipt? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PatchReceipt.self, from: data)
    }
}

/// Coarse phases of a patch, reported to the UI as they start. These are real boundaries in
/// `PatchJob.run`, not a timer.
enum PatchStep: Int, CaseIterable, Sendable {
    case verifying, checkingToolkit, copying, installing, finalizing, signing

    /// The source is verified before copying; the modified app is verified after signing.
    static func sequence(for mode: PatchMode) -> [PatchStep] {
        [.checkingToolkit, .verifying, .copying, .installing, .finalizing, .signing]
    }

    func title(for mode: PatchMode) -> String {
        switch self {
        case .verifying: return "Verifying CrossOver"
        case .checkingToolkit: return "Checking the toolkit"
        case .copying: return mode == .copy ? "Copying CrossOver" : "Preparing CrossOver"
        case .installing: return "Installing components"
        case .finalizing: return "Applying settings"
        case .signing: return "Signing and verifying the patched app"
        }
    }
}

/// Swaps a CrossOver's bundled GPTK (`apple_gptk`) for a toolkit from the library, in a duplicate
/// or in the app itself. The stored toolkit is validated before anything is touched, the stock
/// `apple_gptk` is kept as `apple_gptk.stock`, and a failure part-way restores what was there.
struct PatchJob {
    static var toolVersion: String {
        guard Bundle.main.bundleIdentifier == "com.macprotips.CrossOverGPTKPatcher" else { return "development" }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
    }
    let request: PatchRequest
    let log: (String) -> Void
    var onStep: (PatchStep) -> Void = { _ in }
    var token = CancellationToken()

    private let fm = FileManager.default
    private let aliasPrefix = "nvngx-on-metalfx."

    init(request: PatchRequest, log: @escaping (String) -> Void, onStep: @escaping (PatchStep) -> Void = { _ in }, token: CancellationToken = CancellationToken()) {
        self.request = request
        self.log = log
        self.onStep = onStep
        self.token = token
    }

    /// Runs the whole job. If a step fails or the job is cancelled, a duplicate created during
    /// this run is removed and an in-place app gets its toolkit folder put back.
    func run() throws -> URL {
        let lock = try OperationLock()
        defer { lock.unlock() }
        // Hold the same locks as CrossOver through commit or rollback. A conversion
        // must never race a CLI settings write or restoration of cxbottle.conf.
        let writesSettings = request.graphics.assignments.contains { $0.value != nil } || request.moltenVK != nil
        let bottleLocks = try writesSettings ? request.bottles.map { try BottleConfigLock(config: $0.conf) } : []
        defer { withExtendedLifetime(bottleLocks) {} }
        let backup = try FileBackup()
        var createdCopy: URL?
        var replacedCopy: (original: URL, trashed: URL)?
        var rollback: (() -> [String])?
        do {
            return try perform(createdCopy: &createdCopy, replacedCopy: &replacedCopy, rollback: &rollback, backup: backup)
        } catch {
            var failures = rollback?() ?? []
            failures += backup.restore()
            if let createdCopy, FileSafety.exists(createdCopy) {
                do {
                    try fm.removeItem(at: createdCopy)
                    log("Removed the unfinished copy.")
                } catch { failures.append("Could not remove \(createdCopy.path): \(error.localizedDescription)") }
            }
            if let replacedCopy {
                do { try fm.moveItem(at: replacedCopy.trashed, to: replacedCopy.original) }
                catch { failures.append("The replaced app remains in the Trash at \(replacedCopy.trashed.path).") }
            }
            if !failures.isEmpty {
                backup.keepForRecovery()
                failures.forEach(log)
                throw PatchError.io("\(error.localizedDescription) Recovery needs attention: \(failures.joined(separator: " "))")
            }
            log("Rolled back the patch's file changes.")
            throw error
        }
    }

    private func perform(createdCopy: inout URL?, replacedCopy: inout (original: URL, trashed: URL)?,
                         rollback: inout (() -> [String])?, backup: FileBackup) throws -> URL {
        let src = try CrossOverBundle(url: request.crossOver.url)
        try src.requireFirstLaunchApproval()
        log("GPTK Patcher \(Self.toolVersion) · \(ProcessInfo.processInfo.operatingSystemVersionString) · mode: \(request.mode.rawValue)")
        log("\(src.displayVersion) (build \(src.build)) at \(src.url.path)")
        if request.mode == .copy { try Self.validateDestination(request.destination, source: src.url) }
        else { try src.requireNotRunning() }
        if let stock = src.installedD3DMetalVersion { log("Bundled D3DMetal before patch: \(stock)") }
        log("Graphics settings: \(request.graphics.summary)")

        // 1. Make sure the stored toolkit is intact before touching anything.
        onStep(.checkingToolkit)
        try token.checkpoint()
        guard request.toolkit != nil || request.dxmt != nil || request.moltenVK != nil
                || request.dxvk != nil || request.kosmicKrisp != nil else {
            throw PatchError.io("Nothing to install: choose a Game Porting Toolkit, DXMT, DXVK or a Vulkan driver.")
        }
        if request.kosmicKrisp != nil, let issue = src.kosmicKrispLayoutIssue { throw PatchError.io(issue) }
        if let build = request.dxvk, !build.runsOnMoltenVK, request.kosmicKrisp == nil,
           request.moltenVK != nil || !src.hasKosmicKrisp {
            throw PatchError.io("\(build.displayName) needs KosmicKrisp, and this CrossOver would only have MoltenVK. Choose KosmicKrisp in the Vulkan menu too, or a DXVK 1.x build.")
        }
        let previousReceipt = existingReceipt(in: src)
        if request.forNotProton {
            try NotProton.requireReady(for: src, in: request.notProtonRunners)
            // With GPTK left Unchanged, NotProton's copy still gets the app's own GPTK.
            if request.toolkit == nil, previousReceipt?.gptkDirectory != nil {
                try NotProton.checkToolkit(try src.gptkDirectory(), for: src, in: request.notProtonRunners, approved: request.approvedRunners)
            }
        }
        if request.dxvk != nil || request.kosmicKrisp != nil,
           request.dxvk?.needsFillModeNonSolid ?? src.dxvkNeedsFillModeNonSolid {
            let hasFillMode = request.kosmicKrisp.map(\.runsDXVK2)
                ?? (request.moltenVK == nil ? previousReceipt?.kosmicKrispRunsDXVK2 : nil)
            if hasFillMode == false {
                throw PatchError.io("\(request.kosmicKrisp?.displayName ?? "This CrossOver's KosmicKrisp") lacks fillModeNonSolid, which \(request.dxvk?.displayName ?? "its DXVK") needs. Use Gcenx's DXVK, or a KosmicKrisp build with fillModeNonSolid.")
            }
        }
        // Taking KosmicKrisp out would leave a DXVK 2.x already in here with no driver it runs on.
        if request.moltenVK != nil, request.dxvk == nil, src.hasKosmicKrisp, src.hasDXVK2 {
            throw PatchError.io("This CrossOver has DXVK 2.x or later, which needs KosmicKrisp. Choose a DXVK 1.x build too, or keep KosmicKrisp.")
        }
        var installedVersion: String?
        if let toolkit = request.toolkit {
            try GPTKSource.validateLib(toolkit.lib)
            guard FileSafety.isSafeComponent(toolkit.version) else { throw PatchError.notGPTK("invalid version") }
            if let issue = toolkit.compatibilityIssue { throw PatchError.io(issue) }
            if let issue = D3DMetalSafety.replacementIssue(toolkit.lib, replacing: try src.gptkDirectory(), approved: request.approvedDowngrade) {
                throw PatchError.io(issue)
            }
            if request.forNotProton {
                try NotProton.checkToolkit(toolkit.lib, for: src, in: request.notProtonRunners, approved: request.approvedRunners)
            }
            if let change = request.approvedDowngrade {
                log("Confirmed GPTK downgrade from \(change.installed) to \(change.candidate).")
            }
            try requireBundledFramework(in: src)
            let version = D3DMetalInfo.read(inLib: toolkit.lib).version ?? toolkit.version
            log("Toolkit: GPTK \(toolkit.version) (D3DMetal \(version)) from the library")
            guard FileSafety.isSafeComponent(version) else { throw PatchError.notGPTK("invalid D3DMetal version") }
            installedVersion = version
            let patchedBefore = fm.fileExists(atPath: src.sharedSupport.appendingPathComponent(PatchedAppRegistry.receiptName).path)
            if patchedBefore {
                log("This CrossOver was patched before; the stock toolkit kept back then stays as the backup.")
            } else if let stock = src.installedD3DMetalVersion, stock == version {
                log("Note: this CrossOver already ships D3DMetal \(stock); it will carry the same build plus the nvngx aliases.")
            }
        } else {
            log("No toolkit chosen; leaving this CrossOver's Game Porting Toolkit alone.")
        }
        onStep(.verifying)
        try AppSigning.validateSource(src, token: token, log: log)

        // 2. Duplicate CrossOver (an APFS clone when possible, which is instant and shares storage),
        //    or work on the source app itself.
        onStep(.copying)
        try token.checkpoint()
        let dst: URL
        switch request.mode {
        case .copy:
            dst = request.destination
            replacedCopy = try prepareDestination(dst)
            createdCopy = dst
            try copyBundle(from: src.url, to: dst)
        case .inPlace:
            dst = src.url
            log("Patching \(src.url.lastPathComponent) in place.")
        }
        let copy = try CrossOverBundle(url: dst)
        // What an earlier patch left behind, if this app (or the app it was copied from) has one.
        let previous = existingReceipt(in: copy)

        // 3. Swap apple_gptk, when a toolkit was chosen.
        onStep(.installing)
        try token.checkpoint()
        if let current = try? copy.gptkDirectory() { try clearUnfinishedPatch(at: current, in: dst) }
        var outerGptkDir: URL?
        var outerStockBackup: URL?
        var outerPreviousPatch: URL?
        var aliases: [String] = []
        if let toolkit = request.toolkit {
        let gptkDir = try copy.gptkDirectory()
        let stockBackup = gptkDir.deletingLastPathComponent().appendingPathComponent("apple_gptk.stock")
        try FileSafety.requireContained(stockBackup, in: dst)
        log("GPTK directory: \(gptkDir.path)")
        if fm.isDirectory(gptkDir.deletingLastPathComponent().appendingPathComponent("apple_gptk3")) {
            log("Preserved apple_gptk3. Intel bottles requesting D3DMetal 3 can still load it. ARM64 bottles may fall back to Wine.")
        }
        // Copied beside the current folder first, so a force quit never leaves half a toolkit in use.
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

        if fm.fileExists(atPath: stockBackup.path) {
            // Patched before: the real stock is already backed up and the current folder is an
            // earlier patch. Set it aside until the new one is verified.
            log("Found an earlier patch; keeping the original \(stockBackup.lastPathComponent)")
            let previous = Self.setAside(beside: gptkDir)
            try fm.moveItem(at: gptkDir, to: previous)
            outerPreviousPatch = previous
            rollback = { restore(previous, to: gptkDir, what: "previous") }
        } else {
            try fm.moveItem(at: gptkDir, to: stockBackup)
            log("Kept the stock GPTK as \(stockBackup.lastPathComponent)")
            rollback = { restore(stockBackup, to: gptkDir, what: "stock") }
        }
        try fm.moveItem(at: staged, to: gptkDir)

        // 4. Make sure nothing CrossOver relies on went missing, then add the DLSS aliases.
        try carryOverLooseExternalFiles(stock: stockBackup, new: gptkDir)
        reportMissingWineFiles(stock: stockBackup, new: gptkDir)
        aliases = try createNvngxAliases(in: gptkDir)
        if aliases.isEmpty {
            log("No additional nvngx aliases were created.")
        }
        try verify(gptkDir: gptkDir, expectAliases: !aliases.isEmpty)
        if let issue = D3DMetalSafety.replacementIssue(gptkDir, replacing: outerPreviousPatch ?? stockBackup, approved: request.approvedDowngrade) {
            throw PatchError.io(issue)
        }
        outerGptkDir = gptkDir
        outerStockBackup = stockBackup
        }

        // 5. Optionally replace DXMT, the other translation layer CrossOver bundles. Re-patching
        //    with the build that is already in there leaves it alone; only the toolkit changes.
        var dxmtStock: URL?
        if let build = request.dxmt {
            if let kept = installedDXMT(build, in: copy, receipt: previous) {
                log("DXMT \(build.version) is already installed here; leaving it as it is.")
                dxmtStock = kept
            } else {
                dxmtStock = try installDXMT(build, in: copy, within: dst, backup: backup)
            }
        }

        // 6. Optionally replace MoltenVK, the Vulkan driver Doom, Wolfenstein and Detroit use.
        var moltenVKSlots: [String] = []
        if let build = request.moltenVK {
            if let kept = installedMoltenVK(build, in: copy, receipt: previous, within: dst) {
                log("MoltenVK \u{201C}\(build.name)\u{201D} is already installed here; leaving it as it is.")
                moltenVKSlots = kept
            } else {
                moltenVKSlots = try installMoltenVK(build, in: copy, within: dst, backup: backup)
            }
        }

        // 6b. DXVK, which games set to DXVK in CrossOver or NotProton load from lib/dxvk.
        var dxvkStock: URL?
        if let build = request.dxvk {
            if let kept = installedDXVK(build, in: copy, receipt: previous) {
                log("\(build.displayName) is already installed here; leaving it as it is.")
                dxvkStock = kept
            } else {
                dxvkStock = try installDXVK(build, in: copy, within: dst, backup: backup)
            }
        }

        // 6c. KosmicKrisp goes in beside MoltenVK, and choosing MoltenVK takes it out again.
        var kosmicKrispChange: Bool?
        if let build = request.kosmicKrisp {
            try installKosmicKrisp(build, in: copy, within: dst, backup: backup)
            kosmicKrispChange = true
        } else if request.moltenVK != nil, copy.hasKosmicKrisp {
            try removeKosmicKrisp(from: copy, within: dst, backup: backup)
            kosmicKrispChange = false
        }

        // 7. Verify and record what happened. A component this run left alone is still in the app,
        //    so what an earlier patch recorded about it is carried forward rather than dropped:
        //    the receipt has to describe the app as it now is, not just this one run.
        onStep(.finalizing)
        try token.checkpoint()
        // Worked out first: one expression with this many fallbacks takes the type checker
        // longer than it is willing to spend.
        let stockVersion = outerStockBackup.map { D3DMetalInfo.read(inLib: $0).version }
            ?? previous?.stockD3DMetalVersion ?? src.installedD3DMetalVersion
        let relativeGptkDir: String? = outerGptkDir.map { String($0.path.dropFirst(dst.path.count + 1)) }
            ?? previous?.gptkDirectory
        let relativeStock: String? = outerStockBackup.map { String($0.path.dropFirst(dst.path.count + 1)) }
            ?? previous?.stockBackup
        let relativeDXMTStock: String? = dxmtStock.map { String($0.path.dropFirst(dst.path.count + 1)) }
            ?? previous?.dxmtStock
        let carriedSlots: [String]? = (moltenVKSlots.isEmpty ? nil : moltenVKSlots) ?? previous?.moltenVKSlots
        // Worked out here rather than at step 6, so the receipt records what was actually written.
        var settings = request.graphics
        if let build = request.moltenVK, !moltenVKSlots.isEmpty { settings.moltenVK = build.settings }
        let environment = Dictionary(uniqueKeysWithValues:
            settings.assignments.compactMap { key, value in value.map { (key, $0) } })
        let toolkitSource: String? = request.toolkit?.sourceName ?? previous?.toolkitSource
        let toolkitPath: String? = request.toolkit?.lib.path ?? previous?.toolkitPath
        let gptkVersion: String? = installedVersion ?? previous?.gptkD3DMetalVersion
        let carriedAliases = request.toolkit == nil ? (previous?.dlssAliases ?? []) : aliases
        // A build counts only if it went in: a CrossOver without the slot for it is skipped.
        let dxmt = dxmtStock == nil ? nil : request.dxmt
        let moltenVK = moltenVKSlots.isEmpty ? nil : request.moltenVK
        let dxmtVersion: String? = dxmt?.version ?? previous?.dxmtVersion
        let moltenVKName: String? = moltenVK?.name ?? previous?.moltenVKBuild
        let moltenVKVersion: String? = moltenVK?.version ?? previous?.moltenVKVersion
        let dxvk = dxvkStock == nil ? nil : request.dxvk
        let dxvkName: String? = dxvk?.name ?? previous?.dxvkBuild
        let relativeDXVKStock: String? = dxvkStock.map { String($0.path.dropFirst(dst.path.count + 1)) }
            ?? previous?.dxvkStock
        let kosmicKrispName: String? = switch kosmicKrispChange {
        case true?: request.kosmicKrisp?.name
        case false?: nil
        case nil: previous?.kosmicKrispBuild
        }
        let kosmicKrispRunsDXVK2: Bool? = switch kosmicKrispChange {
        case true?: request.kosmicKrisp?.runsDXVK2
        case false?: nil
        case nil: previous?.kosmicKrispRunsDXVK2
        }
        let receipt = PatchReceipt(
            tool: "GPTKPatcher " + Self.toolVersion, date: Date(),
            // Preview builds put a date in CFBundleShortVersionString and the real version in
            // CFBundleVersion, so record what the app shows rather than the raw short string.
            sourceCrossOver: src.url.path, sourceCrossOverVersion: src.isPreview ? src.build : src.version,
            stockD3DMetalVersion: stockVersion,
            toolkitSource: toolkitSource,
            toolkitPath: toolkitPath,
            gptkD3DMetalVersion: gptkVersion,
            gptkDirectory: relativeGptkDir,
            stockBackup: relativeStock,
            dlssAliases: carriedAliases,
            dxmtVersion: dxmtVersion,
            dxmtStock: relativeDXMTStock,
            moltenVKBuild: moltenVKName,
            moltenVKVersion: moltenVKVersion,
            moltenVKSlots: carriedSlots,
            dxvkBuild: dxvkName,
            dxvkStock: relativeDXVKStock,
            kosmicKrispBuild: kosmicKrispName,
            kosmicKrispRunsDXVK2: kosmicKrispRunsDXVK2,
            environment: environment)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let receiptURL = copy.sharedSupport.appendingPathComponent(PatchedAppRegistry.receiptName)
        try FileSafety.requireContained(receiptURL, in: dst)
        try backup.capture(receiptURL)
        try encoder.encode(receipt).write(to: receiptURL, options: .atomic)
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dst.path)

        // 8. Environment: app-wide in the copy's etc/CrossOver.conf, then per bottle on top.
        if settings.storeInCopy && !environment.isEmpty {
            let conf = copy.globalConfig
            try FileSafety.requireContained(conf, in: dst)
            if fm.fileExists(atPath: conf.path) {
                try backup.capture(conf)
                try backup.capture(conf.appendingPathExtension("gptkpatcher.bak"))
                let changes = try settings.apply(to: conf)
                log("App-wide settings: \(settings.describe(changes)) in etc/CrossOver.conf")
            } else {
                throw PatchError.io("CrossOver.conf is missing. Graphics settings cannot be saved. Use a fresh CrossOver download.")
            }
        }
        // Read by the switch: on for every game in a CrossOver patched for itself whenever it has
        // KosmicKrisp, including one first given it for NotProton, and off once it is gone.
        let everyGame: Bool? = kosmicKrispChange == false ? false
            : request.kosmicKrispEverywhere && copy.hasKosmicKrisp ? true : nil
        if let everyGame {
            let conf = copy.globalConfig
            try FileSafety.requireContained(conf, in: dst)
            try backup.capture(conf)
            try backup.capture(conf.appendingPathExtension("gptkpatcher.bak"))
            if try CXConfig.set(KosmicKrispLibrary.switchVariable, to: everyGame ? "1" : nil, in: conf) {
                log(everyGame ? "Every game in this CrossOver now uses KosmicKrisp." : "Games use MoltenVK again.")
            }
        }
        // 1.4.1 and earlier forced DLSS on app-wide. CrossOver's own DLSS switch decides it now.
        // Only lines the original CrossOver.conf, kept as the .gptkpatcher.bak, did not have.
        let original = copy.globalConfig.appendingPathExtension("gptkpatcher.bak")
        let forced = FileSafety.exists(original) ? AppSettings.legacyDLSSKeys.filter {
            CXConfig.value(of: $0, in: copy.globalConfig) == "1" && CXConfig.rawValue(of: $0, in: original) == nil
        } : []
        if !forced.isEmpty {
            try FileSafety.requireContained(copy.globalConfig, in: dst)
            try backup.capture(copy.globalConfig)
            try CXConfig.apply(forced.map { ($0, nil) }, to: copy.globalConfig)
            log("Removed the DLSS setting earlier versions forced on. CrossOver's DLSS switch decides it now.")
        }
        for bottle in request.bottles where !environment.isEmpty {
            try token.checkpoint()
            try backup.capture(bottle.conf)
            try backup.capture(bottle.conf.appendingPathExtension("gptkpatcher.bak"))
            let changes = try settings.apply(to: bottle.conf)
            log("Bottle “\(bottle.name)”: \(settings.describe(changes)) in cxbottle.conf")
        }

        // Another app may have edited bottle settings while the copy was being made.
        if request.toolkit != nil { try requireBundledFramework(in: copy) }
        onStep(.signing)
        // Repatching's temporary backup is inside the bundle: remove it before sealing, but
        // keep it in the transaction directory until success so signing can still roll back.
        if let previousPatch = outerPreviousPatch, let gptkDir = outerGptkDir {
            let kept = backup.directory.appendingPathComponent("previous-toolkit")
            try fm.moveItem(at: previousPatch, to: kept)
            rollback = { restore(kept, to: gptkDir, what: "previous") }
        }
        try AppSigning.seal(copy, backup: backup, token: token, log: log)
        try token.checkpoint()
        rollback = nil

        // 9. An in-place patch keeps its name: bottles store CrossOver's path in their launchers
        //    and registry, so renaming it breaks every bottle it already set up.
        var finalURL = dst

        // 10. A CrossOver patched where it was downloaded belongs in Applications, as CrossOver itself
        //    offers on first launch. Move it there unless something with that name is already there.
        if request.mode == .inPlace, request.moveToApplications, !isInApplicationsFolder(finalURL) {
            let target = request.applicationsFolder.appendingPathComponent(finalURL.lastPathComponent)
            if fm.fileExists(atPath: target.path) {
                log("Left in \(finalURL.deletingLastPathComponent().path): \(target.lastPathComponent) already exists in \(request.applicationsFolder.path).")
            } else {
                do {
                    try fm.createDirectory(at: request.applicationsFolder, withIntermediateDirectories: true)
                    try fm.moveItem(at: finalURL, to: target)
                    finalURL = target
                    log("Moved to \(target.path)")
                } catch {
                    log("Left in \(finalURL.deletingLastPathComponent().path): move failed (\(error.localizedDescription)).")
                }
            }
        }

        // 11. A CrossOver that moved leaves Wine's temporary loader folder pointing at its old path,
        //     and every Wine process then fails to start.
        let cleared = WineTemp.removeBroken()
        if cleared > 0 { log("Cleared \(cleared) stale Wine loader folder(s) left from an earlier location.") }

        var carries: [String] = []
        if let installedVersion { carries.append("D3DMetal \(installedVersion)") }
        if let build = dxmt { carries.append("DXMT \(build.version)") }
        if let build = moltenVK { carries.append("MoltenVK “\(build.name)”") }
        if let build = dxvk { carries.append(build.displayName) }
        if let build = request.kosmicKrisp { carries.append(build.displayName) }
        log("Done. \(finalURL.lastPathComponent) now carries \(carries.joined(separator: " and ")).")
        return finalURL
    }

    /// What a patched app is named after: everything it carries, so a copy with a newer DXMT or a
    /// game's MoltenVK in it can be told apart from one with only a toolkit swapped.
    static func nameComponent(for receipt: PatchReceipt) -> String {
        components(gptk: receipt.gptkD3DMetalVersion, dxmt: receipt.dxmtVersion,
                   moltenVK: receipt.moltenVKBuild.map { _ in receipt.moltenVKVersion },
                   dxvk: receipt.dxvkBuild.map(DXVKLibrary.displayName(for:)),
                   kosmicKrisp: receipt.kosmicKrispBuild.map(KosmicKrispLibrary.displayName(for:)),
                   games: games(moltenVKBuild: receipt.moltenVKBuild))
    }

    /// The games a copy was set up for, for its name. A MoltenVK build nobody recognises
    /// contributes nothing.
    static func games(moltenVKBuild: String?) -> [String] {
        [moltenVKBuild.flatMap { MoltenVKLibrary.known(for: $0)?.tag }].compactMap { $0 }
    }

    /// The same list, from what is about to be installed rather than from a receipt.
    static func components(gptk: String?, dxmt: String?, moltenVK: String??, dxvk: String? = nil,
                           kosmicKrisp: String? = nil, games: [String] = []) -> String {
        var parts: [String] = []
        if let gptk { parts.append("GPTK \(gptk)") }
        if let dxmt { parts.append("DXMT \(dxmt)") }
        if let dxvk { parts.append(dxvk) }
        if let moltenVK {
            // The version, never the build's own name, which is a file name nobody chose.
            parts.append(moltenVK.flatMap { $0.isEmpty ? nil : "MoltenVK \($0)" } ?? "MoltenVK")
        }
        if let kosmicKrisp { parts.append(kosmicKrisp) }
        // The games a change was made for, so a copy set up for one game is not mistaken for a
        // general one. The name has to survive being a file name, so no slashes or colons.
        parts += games.map { $0.replacingOccurrences(of: "/", with: " ") }
        return parts.isEmpty ? "patched" : parts.joined(separator: ", ")
    }

    /// The receipt this CrossOver already carries, if it was patched before.
    private func existingReceipt(in copy: CrossOverBundle) -> PatchReceipt? {
        PatchReceipt.read(copy.sharedSupport.appendingPathComponent(PatchedAppRegistry.receiptName))
    }

    /// The stock backup, when this build is already the one installed: the receipt names it, the
    /// folder is intact, and the original is still kept beside it. Nil means install it.
    private func installedDXMT(_ build: DXMTBuild, in copy: CrossOverBundle, receipt: PatchReceipt?) -> URL? {
        guard let version = receipt?.dxmtVersion, version == build.version else { return nil }
        let dir = copy.sharedSupport.appendingPathComponent("lib/dxmt")
        let stock = dir.deletingLastPathComponent().appendingPathComponent("dxmt.stock")
        guard FileSafety.exists(stock), DXMTLibrary.isValid(dir) else { return nil }
        // Same version number is not proof of the same files: a release re-imported under a version
        // already used has to be installed, not assumed to be in there.
        let marker = "x86_64-windows/d3d11.dll"
        guard fileSize(dir.appendingPathComponent(marker)) == fileSize(build.path.appendingPathComponent(marker)) else {
            return nil
        }
        return stock
    }

    /// The slots already holding this build, or nil. Build names come from file names, so the
    /// sizes are compared too: a different library imported under a name used before is not a match.
    private func installedMoltenVK(_ build: MoltenVKBuild, in copy: CrossOverBundle,
                                   receipt: PatchReceipt?, within bundle: URL) -> [String]? {
        guard let name = receipt?.moltenVKBuild, name == build.name,
              let slots = receipt?.moltenVKSlots, !slots.isEmpty,
              let size = fileSize(build.dylib) else { return nil }
        let live = Set(copy.moltenVKSlots().map { $0.path })
        for relative in slots {
            let slot = bundle.appendingPathComponent(relative)
            guard FileSafety.contains(slot, in: bundle), live.contains(slot.path),
                  FileSafety.exists(slot.appendingPathExtension("stock")),
                  fileSize(slot) == size else { return nil }
        }
        return slots
    }

    private func fileSize(_ url: URL) -> Int? {
        (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
    }

    /// Replaces `lib/dxmt` with a build from the library, keeping the first stock copy as
    /// `dxmt.stock`. Anything the release does not ship is carried over from the stock folder, so a
    /// CrossOver that bundles ARM64 DXMT keeps it. Returns the backup path.
    private func installDXMT(_ build: DXMTBuild, in copy: CrossOverBundle, within bundle: URL,
                             backup: FileBackup) throws -> URL? {
        try token.checkpoint()
        guard DXMTLibrary.isValid(build.path) else {
            throw PatchError.io("The library copy of DXMT \(build.version) is incomplete. Remove it from the DXMT menu and import the archive again.")
        }
        let dir = copy.sharedSupport.appendingPathComponent("lib/dxmt")
        guard fm.isDirectory(dir) else {
            log("Warning: this CrossOver has no lib/dxmt folder, so DXMT was skipped.")
            return nil
        }
        let stock = dir.deletingLastPathComponent().appendingPathComponent("dxmt.stock")
        try FileSafety.requireContained(stock, in: bundle)

        try Shell.check("/bin/chmod", ["-R", "u+w", dir.path], token: token)
        // The job's backup holds this folder as it is right now, the stock DXMT or the build an
        // earlier patch installed, so any later failure puts that exact folder back rather than
        // dropping to stock. Capturing the backup path too removes a stock copy made here.
        try backup.capture(dir)
        try backup.capture(stock)
        if !FileSafety.exists(stock) {
            try fm.copyItem(at: dir, to: stock)
            log("Kept the stock DXMT as \(stock.lastPathComponent)")
        }
        try fm.removeItem(at: dir)

        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        log("Copying DXMT \(build.version) files from the library…")
        try Shell.check("/bin/cp", ["-Rp", build.path.path + "/.", dir.path], token: token)
        try? fm.removeItem(at: dir.appendingPathComponent(DXMTLibrary.manifestName))
        try Shell.check("/bin/chmod", ["-R", "u+w", dir.path], token: token)
        try Quarantine.strip(under: dir, token: token)

        // Upstream releases ship x86_64 and i386 only; CrossOver Preview also bundles aarch64
        // builds for its native bottles. Keep whatever this release leaves out.
        for name in ((try? fm.contentsOfDirectory(atPath: stock.path)) ?? []).sorted() where !name.hasPrefix(".") {
            let target = dir.appendingPathComponent(name)
            guard !FileSafety.exists(target) else { continue }
            try fm.copyItem(at: stock.appendingPathComponent(name), to: target)
            log("Kept the stock \(name) DXMT files; this release does not ship them.")
        }

        guard DXMTLibrary.isValid(dir) else {
            throw PatchError.io("DXMT \(build.version) did not install correctly: x86_64-windows/d3d11.dll is missing afterwards.")
        }
        log("DXMT \(build.version) is in place.")
        return stock
    }

    /// Replaces every libMoltenVK.dylib the build ships, keeping each original as
    /// `libMoltenVK.dylib.stock`. A slot is only written when the supplied build actually contains
    /// that slot's architecture: an arm64-only library in CrossOver 26's x86_64 slot would leave
    /// Vulkan broken with no obvious cause. Returns the slots written, relative to the bundle.
    private func installMoltenVK(_ build: MoltenVKBuild, in copy: CrossOverBundle, within bundle: URL,
                                 backup: FileBackup) throws -> [String] {
        try token.checkpoint()
        guard MoltenVKLibrary.isValid(build.path) else {
            throw PatchError.io("The library copy of the MoltenVK build \u{201C}\(build.name)\u{201D} is incomplete. Remove it from the MoltenVK menu and add it again.")
        }
        let slots = copy.moltenVKSlots()
        guard !slots.isEmpty else {
            log("Warning: this CrossOver has no libMoltenVK.dylib, so MoltenVK was skipped.")
            return []
        }
        let supplied = Set(MoltenVKLibrary.architectures(of: build.dylib))
        var relative: [String] = []

        for slot in slots {
            try token.checkpoint()
            let stock = slot.appendingPathExtension("stock")
            try FileSafety.requireContained(stock, in: bundle)
            let needed = MoltenVKLibrary.architectures(of: FileSafety.exists(stock) ? stock : slot)
            guard !needed.isEmpty, Set(needed).isSubset(of: supplied) else {
                log("Skipped \(slot.deletingLastPathComponent().lastPathComponent)/libMoltenVK.dylib. Required architectures: \(needed.joined(separator: ", ")). Available: \(supplied.sorted().joined(separator: ", ")).")
                continue
            }
            // The job's backup holds what this slot has right now, the stock library or the build
            // an earlier patch put there, so a failure anywhere later puts that exact file back
            // instead of dropping to stock. Capturing the .stock path too removes one made here.
            try backup.capture(slot)
            try backup.capture(stock)
            if !FileSafety.exists(stock) {
                try fm.copyItem(at: slot, to: stock)
                log("Kept the stock \(slot.lastPathComponent) in \(slot.deletingLastPathComponent().lastPathComponent)/ as \(stock.lastPathComponent)")
            }
            try fm.removeItem(at: slot)
            try fm.copyItem(at: build.dylib, to: slot)
            guard Set(needed).isSubset(of: Set(MoltenVKLibrary.architectures(of: slot))) else {
                throw PatchError.io("The installed MoltenVK is missing a required architecture.")
            }
            try Shell.check("/bin/chmod", ["755", slot.path], token: token)
            relative.append(String(slot.path.dropFirst(bundle.path.count + 1)))
            log("Installed MoltenVK \u{201C}\(build.name)\u{201D} into \(slot.deletingLastPathComponent().lastPathComponent)/")
        }

        guard !relative.isEmpty else {
            throw PatchError.io("This MoltenVK build does not match the required architectures. Use a build made for this CrossOver.")
        }
        try Quarantine.strip(under: bundle, token: token)
        return relative
    }

    /// The stock backup when this build is already in `lib/dxvk`, or nil to install it.
    private func installedDXVK(_ build: DXVKBuild, in copy: CrossOverBundle, receipt: PatchReceipt?) -> URL? {
        guard receipt?.dxvkBuild == build.name else { return nil }
        let dir = copy.sharedSupport.appendingPathComponent("lib/dxvk")
        let stock = dir.deletingLastPathComponent().appendingPathComponent("dxvk.stock")
        let marker = "x86_64-windows/d3d11.dll"
        guard FileSafety.exists(stock), DXVKLibrary.isValid(dir),
              fileSize(dir.appendingPathComponent(marker)) == fileSize(build.path.appendingPathComponent(marker)) else { return nil }
        return stock
    }

    /// Replaces `lib/dxvk`, keeping the first stock copy as `dxvk.stock`. A 1.x build gets the
    /// stock files it leaves out, as Gcenx's leaves out d3d9. A 2.x build does not: CrossOver's
    /// d3d10.dll is the 1.x one and would not work with it, while Wine's own does.
    private func installDXVK(_ build: DXVKBuild, in copy: CrossOverBundle, within bundle: URL,
                             backup: FileBackup) throws -> URL? {
        try token.checkpoint()
        guard DXVKLibrary.isValid(build.path) else {
            throw PatchError.io("The library copy of \(build.displayName) is incomplete. Remove it from the DXVK menu and add it again.")
        }
        let dir = copy.sharedSupport.appendingPathComponent("lib/dxvk")
        guard fm.isDirectory(dir) else {
            log("Warning: this CrossOver has no lib/dxvk folder, so DXVK was skipped.")
            return nil
        }
        let stock = dir.deletingLastPathComponent().appendingPathComponent("dxvk.stock")
        try FileSafety.requireContained(stock, in: bundle)
        try Shell.check("/bin/chmod", ["-R", "u+w", dir.path], token: token)
        try backup.capture(dir)
        try backup.capture(stock)
        if !FileSafety.exists(stock) {
            try fm.copyItem(at: dir, to: stock)
            log("Kept the stock DXVK as \(stock.lastPathComponent)")
        }
        try fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        log("Copying \(build.displayName) files from the library…")
        try Shell.check("/bin/cp", ["-Rp", build.path.path + "/.", dir.path], token: token)
        try? fm.removeItem(at: dir.appendingPathComponent(DXVKLibrary.manifestName))
        try Shell.check("/bin/chmod", ["-R", "u+w", dir.path], token: token)
        try Quarantine.strip(under: dir, token: token)

        for arch in ((try? fm.contentsOfDirectory(atPath: stock.path)) ?? []).sorted() where !arch.hasPrefix(".") {
            let target = dir.appendingPathComponent(arch)
            if !FileSafety.exists(target) {
                try fm.copyItem(at: stock.appendingPathComponent(arch), to: target)
                log("Kept the stock \(arch) DXVK files; this build does not ship them.")
                continue
            }
            guard build.runsOnMoltenVK else { continue }
            for file in ((try? fm.contentsOfDirectory(atPath: stock.appendingPathComponent(arch).path)) ?? []).sorted()
            where !FileSafety.exists(target.appendingPathComponent(file)) {
                try fm.copyItem(at: stock.appendingPathComponent(arch).appendingPathComponent(file),
                                to: target.appendingPathComponent(file))
                log("Kept the stock \(arch)/\(file); this build does not ship it.")
            }
        }
        guard DXVKLibrary.isValid(dir) else {
            throw PatchError.io("\(build.displayName) did not install correctly: x86_64-windows/d3d11.dll is missing afterwards.")
        }
        log("\(build.displayName) is in place.")
        return stock
    }

    /// Puts the switch where Wine looks for MoltenVK first, and the loader, the driver and the
    /// description the loader reads in lib64/kosmickrisp. MoltenVK itself is not touched.
    private func installKosmicKrisp(_ build: KosmicKrispBuild, in copy: CrossOverBundle, within bundle: URL,
                                    backup: FileBackup) throws {
        try token.checkpoint()
        guard KosmicKrispLibrary.isValid(build.path) else {
            throw PatchError.io("The library copy of \(build.displayName) is incomplete. Remove it from the Vulkan menu and add it again.")
        }
        guard let support = request.kosmicKrispSupport,
              fm.fileExists(atPath: support.appendingPathComponent(KosmicKrispLibrary.loaderName).path),
              fm.fileExists(atPath: support.appendingPathComponent(MoltenVKLibrary.dylibName).path) else {
            throw PatchError.io("This copy of GPTK Patcher Tool is missing its Vulkan loader. Download the app again.")
        }
        let moltenVK = copy.sharedSupport.appendingPathComponent("lib64").appendingPathComponent(MoltenVKLibrary.dylibName)
        guard fm.fileExists(atPath: moltenVK.path), fm.isDirectory(copy.kosmicKrispSwitch.deletingLastPathComponent()) else {
            throw PatchError.io("This CrossOver keeps its Vulkan driver somewhere this app doesn't know, so KosmicKrisp can't be added to it.")
        }
        let folder = copy.kosmicKrispFolder
        let switchFile = copy.kosmicKrispSwitch
        try FileSafety.requireContained(folder, in: bundle)
        try FileSafety.requireContained(switchFile, in: bundle)
        try backup.capture(folder)
        try backup.capture(switchFile)
        if FileSafety.exists(folder) { try fm.removeItem(at: folder) }

        log("Copying \(build.displayName) from the library…")
        try Shell.check("/bin/cp", ["-Rp", build.path.path + "/", folder.path], token: token)
        try? fm.removeItem(at: folder.appendingPathComponent(KosmicKrispLibrary.manifestName))
        // The loader shipped with this app, in place of any the build brought.
        let loader = folder.appendingPathComponent(KosmicKrispLibrary.loaderName)
        try? fm.removeItem(at: loader)
        try fm.copyItem(at: support.appendingPathComponent(KosmicKrispLibrary.loaderName), to: loader)
        try KosmicKrispLibrary.driverDescription(for: folder).write(to: folder.appendingPathComponent(KosmicKrispLibrary.icdName))
        if FileSafety.exists(switchFile) { try fm.removeItem(at: switchFile) }
        try fm.copyItem(at: support.appendingPathComponent(MoltenVKLibrary.dylibName), to: switchFile)
        try Shell.check("/bin/chmod", ["-R", "u+w", folder.path], token: token)
        try Quarantine.strip(under: folder, token: token)
        try Quarantine.strip(under: switchFile, token: token)
        log("\(build.displayName) is in place beside MoltenVK.")
    }

    private func removeKosmicKrisp(from copy: CrossOverBundle, within bundle: URL, backup: FileBackup) throws {
        for item in [copy.kosmicKrispSwitch, copy.kosmicKrispFolder] {
            try FileSafety.requireContained(item, in: bundle)
            try backup.capture(item)
            try fm.removeItem(at: item)
        }
        log("Removed KosmicKrisp; MoltenVK is the Vulkan driver again.")
    }

    // MARK: - Rollback

    private static func staged(beside gptkDir: URL) -> URL {
        gptkDir.deletingLastPathComponent().appendingPathComponent(".apple_gptk.new")
    }

    private static func setAside(beside gptkDir: URL) -> URL {
        gptkDir.deletingLastPathComponent().appendingPathComponent(".apple_gptk.previous")
    }

    /// A force quit can leave these two folders. The one set aside is the last GPTK whose patch finished.
    private func clearUnfinishedPatch(at gptkDir: URL, in app: URL) throws {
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

    // MARK: - Steps

    private func isInApplicationsFolder(_ url: URL) -> Bool {
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        let home = fm.homeDirectoryForCurrentUser.path
        return parent == "/Applications" || parent == home + "/Applications"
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
        // Refuse to replace anything that isn't a CrossOver bundle, so a typo can't wipe an unrelated app.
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

    /// Preserve loose helpers beside D3DMetal.framework. The toolkit must supply its own loader.
    /// If a toolkit build doesn't include one of them, bring the stock file along rather than break the loader.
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

    private func requireBundledFramework(in app: CrossOverBundle) throws {
        var overrides = try D3DMetalOverrides.scan(app: app,
            bottles: request.bottlesToInspect, forNotProton: request.forNotProton)
        if !request.bottles.isEmpty, !request.forNotProton {
            overrides += try D3DMetalOverrides.scan(app: app, bottles: request.bottles, environment: [:])
        }
        let blocking = overrides.filter { $0.blocksPatch(keeping: request.keptOverrides) }
        for entry in overrides where !entry.blocksPatch(keeping: request.keptOverrides) {
            let key = entry.versionSelection ? D3DMetalOverrides.versionKey : D3DMetalOverrides.key
            log("\(entry.label) retains \(key). Games may use a different D3DMetal version.")
        }
        if !blocking.isEmpty {
            throw PatchError.io("A custom D3DMetal framework can bypass the toolkit being installed. Review the override before patching. Found in: "
                + blocking.map { entry in
                    "\(entry.label) (\(entry.config?.path ?? "launch environment"))"
                        + (entry.compatibilityWarning.map { " " + $0 } ?? "")
                }.joined(separator: "; "))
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

    /// GPTK ships its DLSS shim as `nvngx-on-metalfx.dll` / `.so`. Games ask for `nvngx.dll`,
    /// so provide copies under that name while leaving the originals in place.
    private func createNvngxAliases(in gptkDir: URL) throws -> [String] {
        var created: [String] = []
        for sub in ["wine/x86_64-windows", "wine/x86_64-unix", "wine/aarch64-windows", "wine/aarch64-unix"] {
            let dir = gptkDir.appendingPathComponent(sub)
            guard let items = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            for name in items.sorted() where name.hasPrefix(aliasPrefix) {
                let alias = "nvngx." + name.dropFirst(aliasPrefix.count)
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
        let required = [
            "external/D3DMetal.framework/Versions/A/D3DMetal",
            "external/D3DMetal.framework/D3DMetal",
            "wine/x86_64-windows/d3d12.dll",
            "wine/x86_64-windows/dxgi.dll",
        ]
        for rel in required where !fm.fileExists(atPath: gptkDir.appendingPathComponent(rel).path) {
            throw PatchError.io("Verification failed: \(rel) is missing from \(gptkDir.path)")
        }
        if expectAliases, !fm.fileExists(atPath: gptkDir.appendingPathComponent("wine/x86_64-windows/nvngx.dll").path) {
            throw PatchError.io("Verification failed: wine/x86_64-windows/nvngx.dll was not created")
        }
        let installed = D3DMetalInfo.read(inLib: gptkDir).version ?? "unknown"
        log("Verified: D3DMetal \(installed) is in place with the DirectX 12 and DXGI shims.")
    }
}
