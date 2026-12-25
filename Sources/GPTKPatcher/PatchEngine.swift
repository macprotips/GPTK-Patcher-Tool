import AppKit
import Foundation
import Observation

enum DropStatus: Equatable {
    case empty
    case checking(String)
    case ok(String)
    case failed(String)
}

struct Failure: Equatable {
    let title: String
    let message: String
    /// macOS refused the write, which the App Management privacy setting can lift.
    var needsPermission = false
    /// CrossOver or something it started is running, which can be quit from the failure screen.
    var canQuit = false
}

enum Phase: Equatable {
    case idle
    case running(PatchStep)
    case done(URL)
    case failed(Failure)
    case cancelled
}

@MainActor
@Observable
final class PatchEngine {
    /// One engine for the window and for files opened via the Dock or Finder.
    static let shared = PatchEngine()

    private var crossOverSelection: CrossOverBundle?
    var crossOver: CrossOverBundle? {
        get { crossOverSelection }
        set {
            crossOverSelection = newValue
            refreshInstalledVersions()
            refreshCompatibility()
        }
    }
    var crossOverURL: URL?
    var crossOverStatus: DropStatus = .empty
    var crossOverInstructions: String?

    var toolkits: [Toolkit] = []
    private var toolkitSelection: Toolkit?
    var selectedToolkit: Toolkit? {
        get { toolkitSelection }
        set {
            guard newValue != toolkitSelection else { return }
            toolkitSelection = newValue
            frameCapAfterPatch = newValue.map { NotProton.reads("D3DM_MAX_FPS", toolkit: $0.lib) } == true
            refreshCompatibility()
            metal4AfterPatch = newValue.map { NotProton.reads(Metal4Option.variable, toolkit: $0.lib) } == true
        }
    }
    var importingImage: URL?
    var toolkitStatus: DropStatus = .empty
    var gptkVersion: String? { selectedToolkit?.version }

    /// The Vulkan menu offers both drivers and picks one, so at most one of these is set.
    var moltenVKBuilds: [MoltenVKBuild] = []
    var selectedMoltenVK: MoltenVKBuild?
    var kosmicKrispBuilds: [KosmicKrispBuild] = []
    var selectedKosmicKrisp: KosmicKrispBuild?
    var importingVulkan: URL?
    var vulkanStatus: DropStatus = .empty

    var dxvkBuilds: [DXVKBuild] = []
    var selectedDXVK: DXVKBuild?
    var importingDXVK: URL?
    var dxvkStatus: DropStatus = .empty

    var dxmtBuilds: [DXMTBuild] = []
    var selectedDXMT: DXMTBuild?
    var importingDXMT: URL?
    var dxmtStatus: DropStatus = .empty

    var patchedApps: [PatchedApp] = []

    private static let modeKey = "patchMode"
    private var chosenMode: PatchMode = PatchMode(rawValue: UserDefaults.standard.string(forKey: PatchEngine.modeKey) ?? "") ?? .copy {
        didSet {
            UserDefaults.standard.set(chosenMode.rawValue, forKey: Self.modeKey)
            refreshAppManagement()
        }
    }

    /// Always in place for NotProton, which never uses a duplicate beside its original.
    var mode: PatchMode {
        get { forNotProton ? .inPlace : chosenMode }
        set { chosenMode = newValue }
    }

    var forNotProton: Bool { destination == .notProton }

    var phase: Phase = .idle
    var logLines: [String] = []

    private static let folderKey = "outputFolder"
    /// /Applications, alongside the user's other apps, unless it isn't writable for this account.
    private static var defaultFolder: URL {
        let system = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if FileManager.default.isWritableFile(atPath: system.path) { return system }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
    }

    /// Where the copy goes. Remembered between launches; falls back to the default folder if the
    /// remembered one is gone.
    var outputFolder: URL {
        didSet { if persistsOutputFolder { UserDefaults.standard.set(outputFolder.path, forKey: Self.folderKey) } }
    }
    private var persistsOutputFolder = true
    private var token: CancellationToken?
    private var importToken: CancellationToken?
    var isCancelling = false

    private let inspectionBottles: [BottleEnv.Bottle]?

    init(bottles: [BottleEnv.Bottle]? = nil) {
        inspectionBottles = bottles
        let saved = UserDefaults.standard.string(forKey: Self.folderKey).map { URL(fileURLWithPath: $0) }
        if let saved, FileManager.default.isDirectory(saved) {
            outputFolder = saved
        } else {
            outputFolder = Self.defaultFolder
        }
    }

    /// Uses a folder for this launch only, without remembering it (used by the QA hooks).
    func useTemporaryOutputFolder(_ url: URL) {
        persistsOutputFolder = false
        outputFolder = url
    }

    var isRunning: Bool { if case .running = phase { return true } else { return false } }
    var isImporting: Bool { importToken != nil }
    var isBusy: Bool { isRunning || isImporting || notProtonUpdating || resettingFramework }
    private(set) var compatibilityIssue: String?
    private func refreshCompatibility() { compatibilityIssue = computeCompatibility() }
    private func computeCompatibility() -> String? {
        guard let toolkit = selectedToolkit else { return nil }
        if let issue = toolkit.compatibilityIssue { return issue }
        guard let crossOver else { return nil }
        do {
            return D3DMetalSafety.compatibilityIssue(toolkit.lib, replacing: try crossOver.gptkDirectory())
        } catch { return error.localizedDescription }
    }
    /// Either component is enough to patch; both is the usual case.
    var hasSomethingToInstall: Bool {
        selectedToolkit != nil || selectedDXMT != nil || selectedMoltenVK != nil
            || selectedDXVK != nil || selectedKosmicKrisp != nil
    }
    var isReady: Bool {
        !needsAppManagement && crossOver != nil && hasSomethingToInstall && importingImage == nil
            && importingDXMT == nil && importingDXVK == nil && importingVulkan == nil && !isBusy
            && compatibilityIssue == nil && dxvkIssue == nil && vulkanIssue == nil && unpacking == nil
            && !overrideBlocksPatch && (selectedToolkit == nil || frameworkScanError == nil)
    }
    /// A toolkit waits until each custom D3DMetal path is removed or kept.
    var overrideBlocksPatch: Bool {
        selectedToolkit != nil && frameworkOverrides.contains { $0.blocksPatch(keeping: keptOverrides) }
    }

    /// CrossOver Preview comes with DXMT from after the 0.80 release, which draws nothing in
    /// 32-bit games there.
    var dxmtIssue: String? {
        guard let build = selectedDXMT, let stock = stockDXMT, DXMTLibrary.isOlder(build.version, than: stock) else { return nil }
        return "Older than the DXMT this CrossOver came with. 32-bit games may not work, so choose Unchanged or a newer release."
    }

    /// Choosing MoltenVK takes KosmicKrisp out, which a DXVK 2.x already in this CrossOver needs.
    var vulkanIssue: String? {
        if let build = selectedKosmicKrisp, let issue = crossOver?.kosmicKrispIssue(build) { return issue }
        guard selectedDXVK == nil else { return nil }
        if selectedMoltenVK != nil, crossOverHasKosmicKrisp, crossOverHasDXVK2 {
            return "This CrossOver has DXVK 2.x or later, which needs KosmicKrisp. Choose a DXVK 1.x build too, or keep KosmicKrisp."
        }
        if let build = selectedKosmicKrisp, build.runsDXVK2 == false, crossOverDXVKNeedsFillModeNonSolid {
            return "\(build.displayName) doesn't work with this CrossOver's DXVK. Choose Gcenx's DXVK too."
        }
        return nil
    }

    /// Only CrossOver's own MoltenVK has geometry shaders. Wine's DirectX 10 and 11, which 32-bit
    /// games get by default, and CrossOver's DXVK don't start without them.
    var vulkanNote: String? {
        guard selectedMoltenVK != nil || selectedKosmicKrisp != nil else { return nil }
        var note = "With this driver, set 32-bit DirectX 10 and 11 games to DXMT."
        // Those run on Wine's own graphics, as 32-bit games do on Auto.
        if crossOver?.hasARM64Wine == true {
            if let build = selectedKosmicKrisp, !build.architectures.contains("arm64") {
                let needsIt = selectedDXVK.map { !$0.runsOnMoltenVK } ?? crossOverHasDXVK2
                note += " Add this build's arm64 file too, or ARM64 bottles " + (needsIt ? "can't use this DXVK." : "stay on MoltenVK.")
            } else {
                note += " In ARM64 bottles, don't set 64-bit games to DXVK."
            }
        }
        if selectedDXVK == nil, crossOverDXVKNeedsFillModeNonSolid, !crossOverHasDXVK2 {
            return note + " For DXVK games, choose DXVK-Sarek too."
        }
        // Gcenx's 1.10.3 lifts that for DirectX 10 and 11 but not for 9.
        return (selectedDXVK?.version ?? installedDXVK) == "1.10.3" ? note + " DirectX 9 games set to DXVK need DXVK-Sarek." : note
    }

    /// What is left to do in CrossOver or NotProton once the chosen builds are in.
    var nextStep: String? {
        let layers = [selectedDXMT == nil ? nil : "DXMT", selectedDXVK == nil ? nil : "DXVK"].compactMap { $0 }
        let use = layers.isEmpty ? nil : "To use \(layers.joined(separator: " or ")), choose it "
            + (forNotProton ? "for each game in NotProton." : "in the bottle's Graphics settings in CrossOver.")
        let parts = [use, vulkanNote].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Under NotProton a DXVK 2.x replaces DXVK for every game, but only games given KosmicKrisp
    /// can run it.
    var dxvkPerGameNote: String? {
        guard forNotProton, let build = selectedDXVK, !build.runsOnMoltenVK, dxvkIssue == nil else { return nil }
        return "Replaces DXVK for every game, so each game set to DXVK needs KosmicKrisp turned on for it."
    }

    /// DXVK 2.x and later need Vulkan 1.3, which MoltenVK does not have, and upstream's builds
    /// a KosmicKrisp with fillModeNonSolid.
    var dxvkIssue: String? {
        guard let build = selectedDXVK else { return nil }
        if !build.runsOnMoltenVK, let crossOver, crossOver.kosmicKrispIssue() != nil {
            return "\(build.displayName) needs KosmicKrisp, which doesn't work with this CrossOver. Choose a DXVK 1.x build or leave DXVK unchanged."
        }
        let kosmicKrisp = selectedKosmicKrisp ?? (selectedMoltenVK == nil ? installedKosmicKrisp : nil)
        if !build.runsOnMoltenVK, kosmicKrisp == nil, selectedMoltenVK != nil || !crossOverHasKosmicKrisp {
            if !KosmicKrispLibrary.isSupported {
                return "\(build.displayName) needs KosmicKrisp, which needs macOS 26. Choose a DXVK 1.x build."
            }
            return kosmicKrispBuilds.isEmpty
                ? "\(build.displayName) needs KosmicKrisp. Add a KosmicKrisp build in the Vulkan menu, or choose a DXVK 1.x build."
                : "\(build.displayName) needs KosmicKrisp. Choose it in the Vulkan menu, or choose a DXVK 1.x build."
        }
        // The library's record of the build, or what the receipt kept when it has gone from there.
        let runsDXVK2 = kosmicKrisp?.runsDXVK2 ?? (selectedKosmicKrisp == nil && selectedMoltenVK == nil ? installedKosmicKrispRunsDXVK2 : nil)
        if runsDXVK2 == false, build.needsFillModeNonSolid {
            return "\(build.displayName) doesn't work with \(kosmicKrisp?.displayName ?? "this KosmicKrisp"). Use Gcenx's DXVK instead."
        }
        return nil
    }

    /// The library's copy of the KosmicKrisp already in the selected CrossOver, if it has one.
    private var installedKosmicKrisp: KosmicKrispBuild? {
        guard crossOverHasKosmicKrisp, let name = installedKosmicKrispName else { return nil }
        return kosmicKrispBuilds.first { $0.name == name }
    }
    private var installedKosmicKrispName: String?
    private var installedKosmicKrispRunsDXVK2: Bool?
    private(set) var crossOverHasDXVK2 = false
    private var crossOverDXVKNeedsFillModeNonSolid = false

    /// The name the copy will get. Never replaces anything: if the name is taken, a counter is added.
    var outputName: String {
        let component = hasSomethingToInstall
            ? PatchJob.components(gptk: gptkVersion, dxmt: selectedDXMT?.version,
                                  moltenVK: selectedMoltenVK.map { $0.version },
                                  dxvk: selectedDXVK?.displayName, kosmicKrisp: selectedKosmicKrisp?.displayName,
                                  games: PatchJob.games(moltenVKBuild: selectedMoltenVK?.name))
            : "GPTK …"
        let base = "\(crossOver?.name ?? "CrossOver") (\(component))"
        var candidate = base + ".app"
        var n = 2
        while FileManager.default.fileExists(atPath: outputFolder.appendingPathComponent(candidate).path) {
            candidate = "\(base) \(n).app"
            n += 1
        }
        return candidate
    }

    var outputURL: URL { outputFolder.appendingPathComponent(outputName) }

    var graphics: GraphicsSettings {
        GraphicsSettings(storeInCopy: true)
    }

    // MARK: NotProton

    /// What is being patched, which decides the screen the window shows. Nil until the question
    /// has been answered once, or when the answer was NotProton and it has since gone.
    var destination: Destination? = Destination.remembered == .notProton && !NotProton.isInstalled ? nil : Destination.remembered {
        didSet {
            if let destination { Destination.remember(destination) }
            refreshNotProton()
            selectNotProtonsCrossOver()
            refreshFrameworkOverrides()
            // NotProton's CrossOver is patched where it is, which macOS has to allow first.
            if destination == .notProton, needsAppManagement { Self.openAppManagementSettings() }
        }
    }

    /// macOS will refuse to let this app change the CrossOver it is about to patch in place
    /// until App Management is turned on for it. A duplicate is this app's own, so it is exempt.
    var needsAppManagement = false

    func refreshAppManagement() {
        needsAppManagement = mode == .inPlace && crossOver?.allowsChanges == false
    }

    static func openAppManagementSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles")!)
    }

    /// Whether NotProton is on this Mac. Read at launch and again when the user points at it,
    /// rather than on every redraw.
    var notProtonInstalled = NotProton.isInstalled

    /// Why the app the user pointed at was refused, shown under the question.
    var notProtonLocateError: String?

    /// The CrossOver apps NotProton has been set up with. In NotProton mode these are the only
    /// ones that can be patched.
    var notProtonCrossOvers: [URL] = []

    /// NotProton's copy of the selected CrossOver lacks the patch the app now has.
    var notProtonIsBehind = false

    /// Why the last attempt to update NotProton's copy failed.
    var notProtonUpdateError: String?

    /// True while NotProton's copy is being updated.
    var notProtonUpdating = false

    /// Reads NotProton's state for the selected CrossOver. Called when the selection or the
    /// destination changes rather than on every redraw, since it hashes files.
    func refreshNotProton() {
        notProtonCrossOvers = forNotProton ? NotProton.linkedApps() : []
        refreshAppManagement()
        guard forNotProton, let app = crossOver?.url else {
            (notProtonIsBehind, frameCapSupported, metal4Supported) = (false, true, true)
            if forNotProton { refreshSteam() }
            return
        }
        let runners = NotProton.runners(for: app)
        notProtonIsBehind = NotProton.isBehind(app, runners: runners)
        frameCapSupported = NotProton.reads("D3DM_MAX_FPS", app: app, runners: runners)
        metal4Supported = NotProton.reads(Metal4Option.variable, app: app, runners: runners)
        refreshSteam()
    }

    /// What can change while the window is in the background: the App Management setting,
    /// the CrossOver versions set up in NotProton, and a CrossOver since opened for the first time.
    func windowBecameActive() {
        guard !isBusy else { return }
        refreshPatchedApps()
        guard forNotProton else {
            if let url = crossOverURL { refreshIfChanged(url) }
            else { refreshAppManagement() }
            return
        }
        refreshNotProton()
        if let url = crossOverURL, isNotProtons(url) {
            refreshIfChanged(url)
        } else {
            selectNotProtonsCrossOver()
        }
    }

    func locateNotProton(_ app: URL) {
        guard NotProton.locate(app) else {
            notProtonLocateError = "\(app.lastPathComponent) is not NotProton."
            return
        }
        notProtonLocateError = nil
        notProtonInstalled = true
        refreshNotProton()
    }

    private func isNotProtons(_ app: URL) -> Bool {
        let path = app.resolvingSymlinksInPath().path
        return notProtonCrossOvers.contains { $0.path == path }
    }

    /// In NotProton mode the CrossOver is not the user's to pick: it is the one NotProton was
    /// set up with, the first when there are several, and none until one has been set up.
    func selectNotProtonsCrossOver() {
        guard forNotProton, !isBusy else { return }
        if let current = crossOverURL, isNotProtons(current) { return }
        if let first = notProtonCrossOvers.first { setCrossOver(first) } else { clearCrossOver() }
    }

    /// Copies the selected CrossOver's patch into NotProton's copy of it, off the main thread
    /// since it copies files, and under the lock patches take.
    func updateNotProton() {
        guard forNotProton, !isBusy else { return }
        if let review = review(syncOnly: true) {
            pendingDowngrade = review
            return
        }
        syncNotProton(approved: [:])
    }

    private func syncNotProton(approved: [URL: D3DMetalSafety.Downgrade]) {
        guard let crossOver, !isBusy else { return }
        notProtonUpdating = true
        notProtonUpdateError = nil
        let app = crossOver.url, build = crossOver.build
        Task.detached(priority: .userInitiated) {
            let result = Result {
                let lock = try OperationLock()
                defer { lock.unlock() }
                return try NotProton.update(from: app, approved: approved)
            }
            await MainActor.run {
                switch result {
                case .success(let updated):
                    if updated { self.logLines.append("Updated NotProton's copy of build \(build).") }
                case .failure(let error):
                    self.notProtonUpdateError = "NotProton's copy was not updated. \(error.localizedDescription)"
                }
                self.notProtonUpdating = false
                self.refreshNotProton()
            }
        }
    }

    // MARK: Steam launch options

    /// Installed Steam games, and the D3DMetal options in each one's launch options.
    var steamGames: [Steam.Game] = []
    var steamLaunchOptions: [String: String] = [:]
    var frameCaps: [String: Int] = [:]
    var metal4Modes: [String: Metal4Mode] = [:]
    /// False when the D3DMetal that NotProton's games run is too old to have the cap.
    var frameCapSupported = true
    /// The toolkit chosen for the next patch has the cap, so a cap set now works once it is in.
    var frameCapAfterPatch = false
    /// The same two for the Metal 4 switch.
    var metal4Supported = true
    var metal4AfterPatch = false

    /// The state of the last launch option change, shown beside the control that made it.
    var launchOptionsBusy = false
    var launchOptionsMessage: String?
    var launchOptionsError: String?

    func refreshSteam() {
        steamGames = Steam.games()
        steamLaunchOptions = Steam.launchOptions(for: steamGames)
        frameCaps = steamLaunchOptions.mapValues(FrameCap.current(in:))
        metal4Modes = steamLaunchOptions.mapValues(Metal4Option.current(in:))
    }

    /// Writes a game's D3DMetal cap and Metal 4 switch in one Steam edit.
    func setD3DMetalOptions(fps: Int, metal4: Metal4Mode, for game: Steam.Game) {
        editLaunchOptions([(game.id, { Metal4Option.apply(metal4, to: FrameCap.apply(fps, to: $0)) })],
                          done: "Saved for \(game.name).")
    }

    /// The launch option the switch reads, as NotProton passes it on.
    nonisolated static let kosmicKrispOption = "NOTPROTON_ENV_" + KosmicKrispLibrary.switchVariable

    /// NotProton's CrossOver has KosmicKrisp, or is about to.
    var offersKosmicKrisp: Bool {
        forNotProton && KosmicKrispLibrary.isSupported && (crossOverHasKosmicKrisp || selectedKosmicKrisp != nil)
    }

    func usesKosmicKrisp(_ gameID: String) -> Bool {
        LaunchOptions.value(of: Self.kosmicKrispOption, in: steamLaunchOptions[gameID] ?? "") == "1"
    }

    func setKosmicKrisp(_ on: Bool, for game: Steam.Game) {
        editLaunchOptions([(game.id, { LaunchOptions.setting(Self.kosmicKrispOption, to: on ? "1" : nil, in: $0) })],
                          done: "\(game.name) uses \(on ? "KosmicKrisp" : "MoltenVK").")
    }

    /// Turns KosmicKrisp on for every installed game that does not have it yet, in one Steam edit.
    func turnOnKosmicKrispForAllGames() {
        let games = steamGames.filter { !usesKosmicKrisp($0.id) }
        guard !games.isEmpty else { return }
        editLaunchOptions(games.map { game in (game.id, { LaunchOptions.setting(Self.kosmicKrispOption, to: "1", in: $0) }) },
                          done: "Every game uses KosmicKrisp.")
    }

    /// True when every one of those games already has what `setUpMoltenVK` adds.
    func moltenVKIsSetUp(for build: MoltenVKLibrary.KnownBuild) -> Bool {
        let games = steamGames(for: build)
        return !games.isEmpty && games.allSatisfy { moltenVKIsSetUp(game: $0, for: build) }
    }

    func moltenVKIsSetUp(game: Steam.Game, for build: MoltenVKLibrary.KnownBuild) -> Bool {
        let argument = build.steamApps.first { $0.id == game.id }?.argument
        let options = steamLaunchOptions[game.id] ?? ""
        // Each setting by value, wherever it sits: a frame cap added later goes in front of them.
        return LaunchOptions.moltenVKVariables(build.settings).allSatisfy { LaunchOptions.value(of: $0.name, in: options) == $0.value }
            && argument.map { LaunchOptions.adding($0, to: options) == options } != false
    }

    /// The installed games a MoltenVK build was made for.
    func steamGames(for build: MoltenVKLibrary.KnownBuild) -> [Steam.Game] {
        steamGames.filter { game in build.steamApps.contains { $0.id == game.id } }
    }

    /// Gives those games the launch options they need to use the build under NotProton.
    func setUpMoltenVK(for build: MoltenVKLibrary.KnownBuild, only game: Steam.Game? = nil) {
        let games = game.map { [$0] } ?? steamGames(for: build)
        let edits = build.steamApps.filter { app in games.contains { $0.id == app.id } }.map { app in
            (app.id, { LaunchOptions.settingUpMoltenVK(in: $0, settings: build.settings, argument: app.argument) })
        }
        editLaunchOptions(edits, done: nil)
    }

    /// Rewrites games' launch options, closing Steam first when it is open and reopening it
    /// afterwards.
    private func editLaunchOptions(_ edits: [Steam.Edit], done: String?) {
        launchOptionsBusy = true
        launchOptionsError = nil
        launchOptionsMessage = nil
        Task { @MainActor in
            defer { launchOptionsBusy = false; refreshSteam() }
            let wasRunning = !Steam.running.isEmpty
            do {
                // Checked first, so Steam is not closed for an edit that cannot be made.
                try Steam.validate(edits)
                if wasRunning {
                    launchOptionsMessage = "Waiting for Steam to quit…"
                    Steam.running.forEach { $0.terminate() }
                    let deadline = Date().addingTimeInterval(30)
                    while !Steam.running.isEmpty, Date() < deadline { try? await Task.sleep(for: .milliseconds(500)) }
                }
                try Steam.editLaunchOptions(edits)
                launchOptionsMessage = done
            } catch {
                launchOptionsMessage = nil
                launchOptionsError = error.localizedDescription
            }
            if wasRunning, let steam = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Steam.bundleIdentifier) {
                NSWorkspace.shared.open(steam)
            }
        }
    }

    // MARK: Inputs

    /// Takes file URLs from the pasteboard (⌘V after copying in Finder) and routes them like a drop.
    @discardableResult
    func pasteFromPasteboard() -> Int {
        let urls = (NSPasteboard.general.readObjects(forClasses: [NSURL.self],
                                                     options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        return receive(urls)
    }

    /// Routes files from a drop, a paste or the Dock, and says so when none can be used.
    @discardableResult
    func receive(_ urls: [URL]) -> Int {
        guard !isBusy, unpacking == nil else { return 0 }
        // One import runs at a time, so the rest wait for it.
        var accepted = 0
        var waiting: [URL] = []
        for url in urls {
            if isBusy || unpacking != nil { waiting.append(url) } else if route(url) { accepted += 1 }
        }
        if !waiting.isEmpty {
            Task { @MainActor in
                while isBusy || unpacking != nil { try? await Task.sleep(for: .milliseconds(200)) }
                receive(waiting)
            }
        }
        if accepted == 0, let name = urls.first?.lastPathComponent {
            unpackError = name.lowercased().hasSuffix(".app")
                ? "NotProton uses the CrossOver it was set up with. To patch another one, go back and choose CrossOver."
                : "\(name) isn't something this app can use."
        }
        return accepted
    }

    /// Sends any dropped, opened or chosen file to the component it belongs to.
    @discardableResult
    func route(_ url: URL) -> Bool {
        guard !isRunning, !isCancelling else { return false }
        switch url.pathExtension.lowercased() {
        case "app":
            if forNotProton { return false }
            phase = .idle
            setCrossOver(url)
            return true
        case "dmg":
            guard !isImporting else { return false }
            importToolkit(from: url); return true
        default:
            switch Self.kind(of: url) {
            case .dxmt?:
                guard importingDXMT == nil else { return false }
                importDXMT(from: url)
            case .dxvk?:
                guard importingDXVK == nil else { return false }
                importDXVK(from: url)
            case .moltenVK?:
                guard importingVulkan == nil else { return false }
                importMoltenVK(from: url)
            case .kosmicKrisp?:
                guard importingVulkan == nil else { return false }
                guard KosmicKrispLibrary.isSupported else {
                    vulkanStatus = .failed("KosmicKrisp needs macOS 26 or later.")
                    return true
                }
                importKosmicKrisp(from: url)
            case nil:
                if let reason = Self.refusal(of: url) { unpackError = reason; return true }
                guard url.pathExtension.lowercased() == "zip", unpacking == nil else { return false }
                unpack(url)
            }
            return true
        }
    }

    /// A .zip being unpacked, and why the last one could not be used.
    var unpacking: URL?
    var unpackError: String?

    /// A .zip that only wraps the real download, such as a toolkit .dmg or a release archive, as
    /// GitHub often packs them: unpacked, then each file inside is routed like a drop.
    /// The unpacked copy stays in the temporary folder for macOS to clear, since an import may
    /// still be reading it.
    func unpack(_ url: URL) {
        unpacking = url
        unpackError = nil
        Task.detached(priority: .userInitiated) {
            let result = Result { () -> [URL] in
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("GPTKPatcher-unzip-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Shell.check("/usr/bin/ditto", ["-x", "-k", url.path, folder.path])
                return Self.usableFiles(in: folder)
            }
            await MainActor.run {
                self.unpacking = nil
                switch result {
                case .success(let files) where !files.isEmpty:
                    self.receive(files)
                case .success:
                    self.unpackError = "\(url.lastPathComponent) holds nothing this app can use."
                case .failure:
                    self.unpackError = "\(url.lastPathComponent) could not be unpacked."
                }
            }
        }
    }

    /// The toolkit images and component builds in an unpacked folder. A CrossOver inside is
    /// left out: it has to be opened once from Applications before it can be patched.
    nonisolated static func usableFiles(in folder: URL) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [URL] = []
        for case let url as URL in walker {
            if url.pathComponents.contains("__MACOSX") || url.pathExtension.lowercased() == "app" {
                walker.skipDescendants()
                continue
            }
            if url.pathExtension.lowercased() == "dmg" || kind(of: url) != nil {
                found.append(url)
                // A build folder is used whole, not file by file.
                walker.skipDescendants()
            }
        }
        return found
    }

    enum Component { case dxmt, dxvk, moltenVK, kosmicKrisp }

    /// What a dropped file holds. Archives are told apart by their contents, since DXMT, DXVK
    /// and KosmicKrisp all ship as .tar.gz.
    nonisolated static func kind(of url: URL) -> Component? {
        if KosmicKrispLibrary.looksLikeBuild(url) { return .kosmicKrisp }
        if url.pathExtension.lowercased() == "dylib" { return .moltenVK }
        // CrossOver and toolkits hold a d3d11.dll or a MoltenVK too, but are neither.
        guard isArchive(url), let entries = entries(of: url), !entries.contains("d3dmetal.framework/") else { return nil }
        if entries.contains(KosmicKrispLibrary.driverName) { return .kosmicKrisp }
        if entries.contains("libmoltenvk.dylib") { return .moltenVK }
        if entries.contains("winemetal.dll") { return .dxmt }
        if entries.contains("d3d11.dll") { return .dxvk }
        return nil
    }

    nonisolated private static func isArchive(_ url: URL) -> Bool {
        [".tar.gz", ".tgz", ".tar", ".tar.xz", ".zip"].contains(where: url.lastPathComponent.lowercased().hasSuffix)
    }

    /// The paths in an archive, in lower case. Nil when it can't be read.
    nonisolated private static func entries(of archive: URL) -> String? {
        guard let listing = try? Shell.run("/usr/bin/tar", ["-tf", archive.path], timeout: 30), listing.status == 0 else { return nil }
        return listing.stdout.lowercased()
    }

    /// Why an archive can't be used, when there is something better to do with it.
    nonisolated static func refusal(of url: URL) -> String? {
        guard isArchive(url) else { return nil }
        let name = url.lastPathComponent
        guard let entries = entries(of: url) else { return "\(name) is damaged or didn't finish downloading. Download it again." }
        if entries.contains("contents/sharedsupport/crossover/") {
            return "\(name) is a CrossOver download. Unzip it, move CrossOver to Applications and open it once, then choose it here."
        }
        return entries.contains("d3dmetal.framework/") ? "\(name) isn't Apple's disk image. Choose the Game Porting Toolkit .dmg instead." : nil
    }

    /// When the app's Info.plist and receipt last changed, which a CrossOver update or a patch does.
    private static func stamp(_ url: URL) -> [Date?] {
        let receipt = url.appendingPathComponent("Contents/SharedSupport/CrossOver/" + PatchedAppRegistry.receiptName)
        return [url.appendingPathComponent("Contents/Info.plist"), receipt].map {
            (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
    }
    private var crossOverStamp: [Date?] = []

    /// Reads the whole app again only if it changed. Bottle settings are cheap and checked each time.
    private func refreshIfChanged(_ url: URL) {
        if url == crossOverURL, Self.stamp(url) == crossOverStamp, crossOver != nil {
            refreshAppManagement()
            refreshFrameworkOverrides()
        } else {
            setCrossOver(url)
        }
    }

    func setCrossOver(_ url: URL) {
        guard !isRunning, !resettingFramework else { return }
        crossOverStamp = Self.stamp(url)
        // A duplicate or a CrossOver NotProton has not been given would change nothing there.
        if forNotProton, !isNotProtons(url) { return }
        defer { refreshNotProton() }
        if crossOverURL != url { keptOverrides.removeAll() }
        crossOverURL = url
        crossOverInstructions = nil
        if case .cancelled = phase { phase = .idle }
        do {
            let bundle = try CrossOverBundle(url: url)
            _ = try bundle.gptkDirectory()
            try bundle.requireFirstLaunchApproval()
            crossOver = bundle
            crossOverStatus = .ok(bundle.displayVersion)
        } catch {
            crossOver = nil
            crossOverStatus = .failed(Self.reason(for: error))
            if case PatchError.firstLaunchRequired = error {
                crossOverInstructions = error.localizedDescription
                    + (forNotProton ? " This window checks again when you come back to it."
                                    : " Then drop it here again, or click Change….")
            }
        }
    }

    /// Starts on the CrossOver in Applications, so the components show what it has before
    /// anything is chosen. A choice already made is kept.
    func selectDefaultCrossOver() {
        guard !forNotProton, crossOverURL == nil, !isBusy else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = ["/Applications/CrossOver.app", home.appendingPathComponent("Applications/CrossOver.app").path]
        if let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) {
            setCrossOver(URL(fileURLWithPath: path))
        }
    }

    func clearCrossOver() {
        guard !isRunning else { return }
        crossOver = nil
        keptOverrides.removeAll()
        crossOverURL = nil
        crossOverStatus = .empty
        crossOverInstructions = nil
        refreshNotProton()
    }

    func refreshPatchedApps() {
        patchedApps = PatchedAppRegistry.load()
    }

    // MARK: Toolkit library

    /// Where stored toolkits are read from; tests point it at a scratch folder.
    var toolkitDirectory = ToolkitLibrary.directory

    func refreshToolkits() {
        toolkits = ToolkitLibrary.list(directory: toolkitDirectory)
        if let selected = selectedToolkit, let match = toolkits.first(where: { $0.version == selected.version }) {
            selectedToolkit = match
        } else {
            // An app update may already provide something newer. Installing is an explicit choice.
            selectedToolkit = nil
        }
        if toolkits.isEmpty, case .ok = toolkitStatus { toolkitStatus = .empty }
    }

    /// Leaves the toolkit in the library but takes it out of this patch, so only the other
    /// components are replaced.
    func clearToolkit() {
        selectedToolkit = nil
        toolkitStatus = .empty
    }

    func selectToolkit(_ toolkit: Toolkit) {
        guard !isBusy else { return }
        selectedToolkit = toolkit
        toolkitStatus = .ok(toolkit.version)
    }

    /// Copies the image's payload into the library, then selects it.
    func importToolkit(from url: URL) {
        guard !isBusy else { return }
        let token = CancellationToken()
        importToken = token
        isCancelling = false
        importingImage = url
        toolkitStatus = .checking("Adding to the library…")
        if case .cancelled = phase { phase = .idle }
        Task.detached(priority: .userInitiated) {
            let result: Result<Toolkit, Error> = Result { try ToolkitLibrary.importImage(url, token: token) { _ in } }
            await MainActor.run {
                self.importToken = nil
                self.isCancelling = false
                switch result {
                case .success(let toolkit):
                    self.importingImage = nil
                    self.refreshToolkits()
                    self.selectedToolkit = self.toolkits.first { $0.version == toolkit.version } ?? toolkit
                    self.toolkitStatus = .ok(toolkit.version)
                case .failure(is CancellationError):
                    self.importingImage = nil
                    self.toolkitStatus = self.selectedToolkit.map { .ok($0.version) } ?? .empty
                case .failure(let error):
                    self.toolkitStatus = .failed(Self.reason(for: error))
                }
            }
        }
    }

    func removeToolkit(_ toolkit: Toolkit) {
        guard !isBusy else { return }
        do {
            try ToolkitLibrary.remove(toolkit)
            refreshToolkits()
            toolkitStatus = toolkits.isEmpty ? .empty : .ok(selectedToolkit?.version ?? "")
        } catch {
            logLines = [error.localizedDescription]
            phase = .failed(Failure(title: "Couldn't remove the toolkit", message: error.localizedDescription))
        }
    }

    /// Clears a failed import so the row returns to its drop state (or the library, if any).
    func dismissToolkitError() {
        guard !isBusy else { return }
        importingImage = nil
        toolkitStatus = toolkits.isEmpty ? .empty : .ok(selectedToolkit?.version ?? "")
    }

    /// The D3DMetal the selected CrossOver already has, read when it was chosen.
    private(set) var installedD3DMetal: String?
    /// What the selected CrossOver has now, for each component's row.
    private(set) var installedDXMT: String?
    private var stockDXMT: String?
    private(set) var installedDXVK: String?
    /// The Vulkan driver its games use now.
    private(set) var installedVulkan: String?
    private(set) var crossOverHasKosmicKrisp = false

    /// Read when the selection is set, since an in-place patch changes them without changing it.
    private func refreshInstalledVersions() {
        installedD3DMetal = crossOver?.installedD3DMetalVersion
        installedDXMT = crossOver?.installedDXMTVersion
        stockDXMT = crossOver?.stockDXMTVersion
        let receipt = crossOver.flatMap { PatchReceipt.read($0.sharedSupport.appendingPathComponent(PatchedAppRegistry.receiptName)) }
        installedDXVK = receipt?.dxvkBuild.flatMap(DXVKLibrary.version(in:)) ?? crossOver?.installedDXVKVersion
        crossOverHasKosmicKrisp = crossOver?.hasKosmicKrisp == true
        installedKosmicKrispName = receipt?.kosmicKrispBuild
        installedKosmicKrispRunsDXVK2 = receipt?.kosmicKrispRunsDXVK2
        crossOverHasDXVK2 = crossOver?.hasDXVK2 == true
        crossOverDXVKNeedsFillModeNonSolid = crossOver?.dxvkNeedsFillModeNonSolid == true
        if crossOverHasKosmicKrisp {
            installedVulkan = "KosmicKrisp"
        } else {
            installedVulkan = crossOver?.moltenVKSlots().first.flatMap(MoltenVKLibrary.version(of:))
                .map { "MoltenVK \($0)" }
        }
        refreshFrameworkOverrides()
    }

    var keptOverrides = Set<D3DMetalOverrides.Entry>()
    private(set) var frameworkOverrides: [D3DMetalOverrides.Entry] = []
    private(set) var frameworkScanError: String?
    private(set) var resettingFramework = false
    var frameworkResetMessage: String?

    func refreshFrameworkOverrides() {
        frameworkOverrides = []
        defer { keptOverrides.formIntersection(frameworkOverrides) }
        frameworkScanError = nil
        guard let app = crossOver else { return }
        do {
            frameworkOverrides = try D3DMetalOverrides.scan(app: app, bottles: inspectionBottles, forNotProton: forNotProton)
        } catch {
            frameworkScanError = "Couldn't check your bottles for custom D3DMetal paths, so GPTK can't be patched yet. \(error.localizedDescription)"
        }
    }

    func resetFrameworkOverride(_ entry: D3DMetalOverrides.Entry) {
        guard !isBusy, let app = crossOver else { return }
        guard mode != .copy || entry.config != app.globalConfig else {
            frameworkResetMessage = "Duplicate mode protects the original app. Select Patch Existing to edit its defaults."
            return
        }
        resettingFramework = true
        frameworkResetMessage = nil
        Task.detached(priority: .userInitiated) {
            let result = Result { try D3DMetalOverrides.reset(entry, app: app) }
            await MainActor.run {
                self.resettingFramework = false
                switch result {
                case .success(let backup):
                    self.frameworkResetMessage = "Override removed. Restart the game for this change to take effect."
                        + (backup.map { " Backup: \($0.path)" } ?? "")
                case .failure(let error): self.frameworkResetMessage = error.localizedDescription
                }
                self.refreshFrameworkOverrides()
            }
        }
    }

    struct DowngradeReview: Equatable {
        let source: URL
        let target: URL
        let toolkit: URL
        let forNotProton: Bool
        let syncOnly: Bool
        let change: D3DMetalSafety.Downgrade?
        let runners: [URL: D3DMetalSafety.Downgrade]

        var message: String {
            var lines: [String] = []
            if let change {
                lines.append("\(source.lastPathComponent) has GPTK \(change.installed). This will install GPTK \(change.candidate) \(source == target ? "in place" : "in the duplicate").")
            }
            for url in runners.keys.sorted(by: { $0.path < $1.path }) {
                guard let pair = runners[url] else { continue }
                let name = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
                lines.append("NotProton \(name) will change from GPTK \(pair.installed) to \(pair.candidate).")
            }
            lines.append("Games that need the newer version may stop working.")
            return lines.joined(separator: "\n\n")
        }
    }

    var pendingDowngrade: DowngradeReview?

    var downgradeNotice: String? {
        guard let kit = selectedToolkit, let current = try? crossOver?.gptkDirectory(),
              let change = D3DMetalSafety.Downgrade(kit.lib, replacing: current) else { return nil }
        return "Downgrade from GPTK \(change.installed) to \(change.candidate). You’ll be asked to confirm."
    }

    private func review(syncOnly: Bool) -> DowngradeReview? {
        // With GPTK left Unchanged, NotProton's copy still gets the app's own GPTK.
        guard let app = crossOver, let current = try? app.gptkDirectory() else { return nil }
        let lib = syncOnly ? current : selectedToolkit?.lib ?? current
        let change = syncOnly || selectedToolkit == nil ? nil : D3DMetalSafety.Downgrade(lib, replacing: current)
        let carriesGPTK = syncOnly || selectedToolkit != nil
            || PatchReceipt.read(app.sharedSupport.appendingPathComponent(PatchedAppRegistry.receiptName))?.gptkDirectory != nil
        let runners = forNotProton && carriesGPTK ? NotProton.downgrades(lib, for: app) : [:]
        guard change != nil || !runners.isEmpty else { return nil }
        return DowngradeReview(source: app.url, target: mode == .copy ? outputURL : app.url,
                               toolkit: lib, forNotProton: forNotProton, syncOnly: syncOnly,
                               change: change, runners: runners)
    }

    func confirmDowngrade(_ confirmed: DowngradeReview) {
        pendingDowngrade = nil
        guard confirmed == review(syncOnly: confirmed.syncOnly) else {
            logLines = ["The app, toolkit or destination changed during confirmation."]
            phase = .failed(Failure(title: "Selection changed", message: "Review your selection and try again."))
            return
        }
        if confirmed.syncOnly { syncNotProton(approved: confirmed.runners) }
        else { startPatch(approved: confirmed) }
    }

    /// This app has changed the selected CrossOver in any way, which its receipt records.
    var crossOverIsPatched: Bool {
        crossOverSelection.map { FileManager.default.fileExists(atPath: $0.sharedSupport.appendingPathComponent(PatchedAppRegistry.receiptName).path) } == true
    }

    // MARK: DXMT library

    func refreshDXMT() {
        dxmtBuilds = DXMTLibrary.list()
        if let selected = selectedDXMT, let match = dxmtBuilds.first(where: { $0.version == selected.version }) {
            selectedDXMT = match
        } else if selectedDXMT != nil {
            selectedDXMT = dxmtBuilds.first
        }
        if dxmtBuilds.isEmpty { dxmtStatus = .empty }
    }

    func selectDXMT(_ build: DXMTBuild) {
        selectedDXMT = build
        dxmtStatus = .ok(build.version)
    }

    /// Unpacks the archive into the library, then selects it.
    func importDXMT(from url: URL) {
        guard !isBusy else { return }
        let importing = CancellationToken()
        importToken = importing
        importingDXMT = url
        dxmtStatus = .checking("Adding to the library…")
        if case .cancelled = phase { phase = .idle }
        Task.detached(priority: .userInitiated) {
            let result: Result<DXMTBuild, Error> = Result { try DXMTLibrary.importArchive(url, token: importing) { _ in } }
            await MainActor.run {
                guard self.importingDXMT == url else { return }
                self.importToken = nil
                self.isCancelling = false
                self.importingDXMT = nil
                switch result {
                case .success(let build):
                    self.dxmtBuilds = DXMTLibrary.list()
                    self.selectedDXMT = self.dxmtBuilds.first { $0.version == build.version } ?? build
                    self.dxmtStatus = .ok(build.version)
                case .failure(is CancellationError):
                    self.dxmtStatus = self.selectedDXMT.map { .ok($0.version) } ?? .empty
                case .failure(let error):
                    self.dxmtStatus = .failed(Self.reason(for: error))
                }
            }
        }
    }

    /// Removing the chosen build leaves DXMT unchanged rather than quietly choosing another one:
    /// the next patch would otherwise install something nobody picked.
    func removeDXMT(_ build: DXMTBuild) {
        guard !isBusy else { return }
        try? DXMTLibrary.remove(build)
        dxmtBuilds = DXMTLibrary.list()
        if selectedDXMT?.version == build.version { selectedDXMT = nil }
        dxmtStatus = selectedDXMT.map { .ok($0.version) } ?? .empty
    }

    /// Leaves the build in the library but takes it out of this patch.
    func clearDXMT() {
        guard importingDXMT == nil else { return }
        selectedDXMT = nil
        dxmtStatus = .empty
    }

    // MARK: MoltenVK library

    func refreshMoltenVK() {
        moltenVKBuilds = MoltenVKLibrary.all()
        if let selected = selectedMoltenVK, let match = moltenVKBuilds.first(where: { $0.name == selected.name }) {
            selectedMoltenVK = match
        } else if selectedMoltenVK != nil {
            selectedMoltenVK = moltenVKBuilds.first
        }
        if moltenVKBuilds.isEmpty { vulkanStatus = .empty }
    }

    func selectMoltenVK(_ build: MoltenVKBuild) {
        selectedMoltenVK = build
        selectedKosmicKrisp = nil
        vulkanStatus = .ok(build.name)
    }

    func importMoltenVK(from url: URL) {
        guard !isBusy else { return }
        let importing = CancellationToken()
        importToken = importing
        importingVulkan = url
        vulkanStatus = .checking("Adding to the library…")
        if case .cancelled = phase { phase = .idle }
        Task.detached(priority: .userInitiated) {
            let result: Result<MoltenVKBuild, Error> = Result { try MoltenVKLibrary.importBuild(url, token: importing) { _ in } }
            await MainActor.run {
                guard self.importingVulkan == url else { return }
                self.importToken = nil
                self.isCancelling = false
                self.importingVulkan = nil
                switch result {
                case .success(let build):
                    self.moltenVKBuilds = MoltenVKLibrary.all()
                    self.selectedMoltenVK = self.moltenVKBuilds.first { $0.name == build.name } ?? build
                    self.vulkanStatus = .ok(build.name)
                case .failure(is CancellationError):
                    self.vulkanStatus = self.selectedMoltenVK.map { .ok($0.name) } ?? .empty
                case .failure(let error):
                    self.vulkanStatus = .failed(Self.reason(for: error))
                }
            }
        }
    }

    /// As with DXMT: removing the chosen build leaves MoltenVK unchanged.
    func removeMoltenVK(_ build: MoltenVKBuild) {
        guard !isBusy else { return }
        try? MoltenVKLibrary.remove(build)
        moltenVKBuilds = MoltenVKLibrary.all()
        if selectedMoltenVK?.name == build.name { selectedMoltenVK = nil }
        vulkanStatus = selectedMoltenVK.map { .ok($0.name) } ?? .empty
    }

    /// Leaves the build in the library but takes it out of this patch.
    func clearVulkan() {
        guard importingVulkan == nil else { return }
        selectedMoltenVK = nil
        selectedKosmicKrisp = nil
        vulkanStatus = .empty
    }

    // MARK: KosmicKrisp library

    func refreshKosmicKrisp() {
        kosmicKrispBuilds = KosmicKrispLibrary.isSupported ? KosmicKrispLibrary.list() : []
        if let selected = selectedKosmicKrisp {
            selectedKosmicKrisp = kosmicKrispBuilds.first { $0.name == selected.name }
        }
    }

    func selectKosmicKrisp(_ build: KosmicKrispBuild) {
        selectedKosmicKrisp = build
        selectedMoltenVK = nil
        vulkanStatus = .ok(build.name)
    }

    func importKosmicKrisp(from url: URL) {
        guard importingVulkan == nil, !isBusy else { return }
        let importing = CancellationToken()
        importToken = importing
        importingVulkan = url
        vulkanStatus = .checking("Adding to the library…")
        Task.detached(priority: .userInitiated) {
            let result: Result<KosmicKrispBuild, Error> = Result { try KosmicKrispLibrary.importBuild(url, token: importing) { _ in } }
            await MainActor.run {
                guard self.importingVulkan == url else { return }
                self.importToken = nil
                self.isCancelling = false
                self.importingVulkan = nil
                switch result {
                case .success(let build):
                    self.refreshKosmicKrisp()
                    self.selectKosmicKrisp(self.kosmicKrispBuilds.first { $0.name == build.name } ?? build)
                case .failure(is CancellationError):
                    self.vulkanStatus = self.vulkanSelectionStatus
                case .failure(let error):
                    self.vulkanStatus = .failed(Self.reason(for: error))
                }
            }
        }
    }

    func removeKosmicKrisp(_ build: KosmicKrispBuild) {
        guard !isBusy else { return }
        try? KosmicKrispLibrary.remove(build)
        if selectedKosmicKrisp?.name == build.name { selectedKosmicKrisp = nil }
        refreshKosmicKrisp()
        vulkanStatus = vulkanSelectionStatus
    }

    private var vulkanSelectionStatus: DropStatus {
        if let build = selectedMoltenVK { return .ok(build.name) }
        if let build = selectedKosmicKrisp { return .ok(build.name) }
        return .empty
    }

    // MARK: DXVK library

    func refreshDXVK() {
        dxvkBuilds = DXVKLibrary.list()
        if let selected = selectedDXVK { selectedDXVK = dxvkBuilds.first { $0.name == selected.name } }
        if dxvkBuilds.isEmpty { dxvkStatus = .empty }
    }

    func selectDXVK(_ build: DXVKBuild) {
        selectedDXVK = build
        dxvkStatus = .ok(build.name)
    }

    func importDXVK(from url: URL) {
        guard importingDXVK == nil, !isBusy else { return }
        let importing = CancellationToken()
        importToken = importing
        importingDXVK = url
        dxvkStatus = .checking("Adding to the library…")
        Task.detached(priority: .userInitiated) {
            let result: Result<DXVKBuild, Error> = Result { try DXVKLibrary.importArchive(url, token: importing) { _ in } }
            await MainActor.run {
                guard self.importingDXVK == url else { return }
                self.importToken = nil
                self.isCancelling = false
                self.importingDXVK = nil
                switch result {
                case .success(let build):
                    self.refreshDXVK()
                    self.selectDXVK(self.dxvkBuilds.first { $0.name == build.name } ?? build)
                case .failure(is CancellationError):
                    self.dxvkStatus = self.selectedDXVK.map { .ok($0.name) } ?? .empty
                case .failure(let error):
                    self.dxvkStatus = .failed(Self.reason(for: error))
                }
            }
        }
    }

    func removeDXVK(_ build: DXVKBuild) {
        guard !isBusy else { return }
        try? DXVKLibrary.remove(build)
        if selectedDXVK?.name == build.name { selectedDXVK = nil }
        refreshDXVK()
        dxvkStatus = selectedDXVK.map { .ok($0.name) } ?? .empty
    }

    func clearDXVK() {
        guard importingDXVK == nil else { return }
        selectedDXVK = nil
        dxvkStatus = .empty
    }

    // MARK: Patching

    var isQuittingCrossOver = false

    /// Quits CrossOver and everything running from it, then patches again.
    func quitCrossOverAndPatch() {
        guard let crossOver, !isQuittingCrossOver else { return }
        isQuittingCrossOver = true
        Task.detached(priority: .userInitiated) {
            crossOver.quitEverything()
            await MainActor.run {
                self.isQuittingCrossOver = false
                self.reset()
                self.patch()
            }
        }
    }

    func patch() {
        startPatch(approved: nil)
    }

    private func startPatch(approved: DowngradeReview?) {
        guard let crossOver, isReady else { return }
        if mode == .inPlace {
            if !crossOver.runningInstances().isEmpty {
                logLines = ["CrossOver is running from \(crossOver.url.path)."]
                phase = .failed(Failure(title: "CrossOver is open", message: "Quit CrossOver before patching it in place, then try again.",
                                        canQuit: true))
                return
            }
        }
        if approved == nil, let review = review(syncOnly: false) {
            pendingDowngrade = review
            return
        }
        let applicationsFolder = Self.defaultFolder
        let token = CancellationToken()
        self.token = token
        isCancelling = false
        phase = .running(PatchStep.sequence(for: mode)[0])
        logLines = []
        let log: @Sendable (String) -> Void = { line in
            DispatchQueue.main.async { self.logLines.append(line) }
        }
        let onStep: @Sendable (PatchStep) -> Void = { step in
            DispatchQueue.main.async { if self.isRunning { self.phase = .running(step) } }
        }
        let request = PatchRequest(
            crossOver: crossOver, toolkit: selectedToolkit, dxmt: selectedDXMT, moltenVK: selectedMoltenVK,
            dxvk: selectedDXVK, kosmicKrisp: selectedKosmicKrisp, kosmicKrispEverywhere: !forNotProton,
            mode: mode,
            moveToApplications: !forNotProton,
            destination: mode == .inPlace ? crossOver.url : outputURL,
            applicationsFolder: applicationsFolder,
            replaceExisting: false, graphics: graphics, bottles: [], bottlesToInspect: inspectionBottles, forNotProton: forNotProton,
            keptOverrides: keptOverrides, approvedDowngrade: approved?.change, approvedRunners: approved?.runners ?? [:])
        keptOverrides.removeAll()
        Task.detached(priority: .userInitiated) {
            let outcome: Result<URL, Error> = Result {
                try PatchJob(request: request, log: log, onStep: onStep, token: token).run()
            }
            await MainActor.run {
                self.token = nil
                self.isCancelling = false
                switch outcome {
                case .success(let url):
                    PatchedAppRegistry.remember(url)
                    self.refreshPatchedApps()
                    self.phase = .done(url)
                    if request.mode == .inPlace { self.setCrossOver(url) }
                    // Patch NotProton means its copy as well.
                    if self.notProtonIsBehind { self.syncNotProton(approved: request.approvedRunners) }
                    // And the launch options a MoltenVK build's games need, when that does not
                    // mean closing Steam. With Steam open the finish screen asks first.
                    if self.forNotProton, let build = request.moltenVK?.catalogue,
                       !self.steamGames(for: build).isEmpty, !self.moltenVKIsSetUp(for: build),
                       Steam.running.isEmpty {
                        self.setUpMoltenVK(for: build)
                    }
                case .failure(is CancellationError):
                    self.phase = .cancelled
                case .failure(let error):
                    self.logLines.append("Failed: \(error.localizedDescription)")
                    self.phase = .failed(Self.failure(for: error, destination: request.destination, inPlace: request.mode == .inPlace))
                }
            }
        }
    }

    func cancel() {
        guard isBusy else { return }
        isCancelling = true
        token?.cancel()
        importToken?.cancel()
    }

    func reset() {
        guard !isBusy else { return }
        phase = .idle
        if let url = crossOverURL { setCrossOver(url) }
        launchOptionsMessage = nil
        launchOptionsError = nil
        refreshToolkits()
        refreshPatchedApps()
    }

    // MARK: Human-readable errors

    /// One-line reason shown under an input that was rejected.
    static func reason(for error: Error) -> String {
        switch error {
        case PatchError.firstLaunchRequired:
            return "Open CrossOver once first."
        case PatchError.notCrossOver:
            return "This doesn't appear to be a supported CrossOver installation."
        case PatchError.unsupportedLayout:
            return "This CrossOver version doesn't include D3DMetal, so there's nothing to patch."
        case PatchError.notGPTK:
            return "This disk image doesn't contain the Game Porting Toolkit's evaluation environment."
        case PatchError.command(let command, _) where command.contains("hdiutil"):
            return "The disk image couldn't be mounted. Make sure it isn't damaged or still downloading."
        case PatchError.command:
            return "The toolkit couldn't be copied into the library. Check free space and try again."
        default:
            return error.localizedDescription
        }
    }

    static func failure(for error: Error, destination: URL, inPlace: Bool = true) -> Failure {
        let title = "Couldn't patch CrossOver"
        let folder = destination.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        // In place, macOS's App Management setting is what refuses. A duplicate goes to a folder
        // the user picked, which is simply not writable.
        let denied = inPlace
            ? Failure(title: title, message: "macOS did not let this app change files in \(folder). Allow GPTK Patcher Tool in Privacy & Security > App Management, then try again.", needsPermission: true)
            : Failure(title: title, message: "\(folder) can't be written to. Choose another folder, then try again.")
        let nsError = error as NSError
        let posix = (nsError.userInfo[NSUnderlyingErrorKey] as? NSError).flatMap { $0.domain == NSPOSIXErrorDomain ? $0.code : nil }

        switch error {
        case PatchError.leftoverServices, PatchError.stillRunning:
            return Failure(title: title, message: error.localizedDescription, canQuit: true)
        default: break
        }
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
