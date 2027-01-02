import AppKit
import Foundation
import Observation

enum DropStatus: Equatable {
    case empty
    case checking(String)
    case ok(String)
    case failed(String)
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
    /// The window and Finder open events share one engine.
    static let shared = PatchEngine()

    // MARK: CrossOver

    private var crossOverSelection: CrossOverBundle?
    var crossOver: CrossOverBundle? {
        get { crossOverSelection }
        set {
            if newValue?.url != crossOverSelection?.url { removingKosmicKrisp = false }
            crossOverSelection = newValue
            refreshInstalledVersions()
            refreshCompatibility()
        }
    }
    var crossOverURL: URL?
    var crossOverStatus: DropStatus = .empty
    var crossOverInstructions: String?
    var crossOverStamp: [Date?] = []

    private(set) var installedD3DMetal: String?
    private(set) var installedDXMT: String?
    private(set) var stockDXMT: String?
    private(set) var installedDXVK: String?
    private(set) var installedVulkan: String?
    private(set) var installedDrivers: Set<String> = []
    var crossOverHasKosmicKrisp: Bool { !installedDrivers.isEmpty }
    private(set) var graphicsWarning: String?
    private(set) var installedKosmicKrispName: String?
    /// The library builds a patch put in, by name. Nil for what CrossOver came with.
    private(set) var installedDXVKBuild: String?
    private(set) var installedDXVKARM64Files: [String] = []
    private(set) var installedKosmicKrispRunsDXVK2: Bool?

    // MARK: Libraries

    var toolkitDirectory = ToolkitLibrary.directory
    var toolkits: [Toolkit] = []
    private var toolkitSelection: Toolkit?
    var selectedToolkit: Toolkit? {
        get { toolkitSelection }
        set {
            guard newValue != toolkitSelection else { return }
            toolkitSelection = newValue
            frameCapAfterPatch = newValue.map { NotProton.reads(FrameCap.variable, toolkit: $0.lib) } == true
            metal4AfterPatch = newValue.map { NotProton.reads(Metal4Option.variable, toolkit: $0.lib) } == true
            refreshCompatibility()
        }
    }
    var importingImage: URL?
    var toolkitStatus: DropStatus = .empty

    var dxmtBuilds: [DXMTBuild] = []
    var selectedDXMT: DXMTBuild?
    var importingDXMT: URL?
    var dxmtStatus: DropStatus = .empty

    var dxvkBuilds: [DXVKBuild] = []
    var selectedDXVK: DXVKBuild? { didSet { refreshGraphicsWarning() } }
    var importingDXVK: URL?
    var dxvkStatus: DropStatus = .empty

    var removingKosmicKrisp = false { didSet { refreshGraphicsWarning() } }
    var kosmicKrispBuilds: [KosmicKrispBuild] = []
    var selectedKosmicKrisp: KosmicKrispBuild? { didSet { refreshGraphicsWarning() } }
    var importingVulkan: URL?
    var vulkanStatus: DropStatus = .empty

    var unpacking: URL?
    var unpackError: String?

    // MARK: Patching

    var phase: Phase = .idle
    var logLines: [String] = []
    var patchedApps: [PatchedApp] = []
    var token: CancellationToken?
    var importToken: CancellationToken?
    var isCancelling = false
    var isQuittingCrossOver = false
    var pendingDowngrade: DowngradeReview?
    private(set) var compatibilityIssue: String?

    private static let modeKey = "patchMode"
    private var chosenMode: PatchMode = PatchMode(rawValue: UserDefaults.standard.string(forKey: PatchEngine.modeKey) ?? "") ?? .copy {
        didSet {
            UserDefaults.standard.set(chosenMode.rawValue, forKey: Self.modeKey)
            refreshAppManagement()
        }
    }

    /// NotProton tracks CrossOver by path and requires in-place patching.
    var mode: PatchMode {
        get { forNotProton ? .inPlace : chosenMode }
        set { chosenMode = newValue }
    }

    private static let folderKey = "outputFolder"
    /// /Applications, or the account's own when that isn't writable.
    nonisolated static var defaultFolder: URL {
        let system = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if FileManager.default.isWritableFile(atPath: system.path) { return system }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
    }

    var outputFolder: URL {
        didSet { if persistsOutputFolder { UserDefaults.standard.set(outputFolder.path, forKey: Self.folderKey) } }
    }
    private var persistsOutputFolder = true

    var needsAppManagement = false
    var permissionBlocksForm: Bool {
        destination != nil && needsAppManagement && (phase == .idle || phase == .cancelled)
    }

    // MARK: Custom D3DMetal paths

    let inspectionBottles: [BottleEnv.Bottle]?
    var keptOverrides = Set<D3DMetalOverrides.Entry>()
    var frameworkOverrides: [D3DMetalOverrides.Entry] = []
    var frameworkScanError: String?
    var frameworkResetMessage: String?
    var resettingFramework = false

    // MARK: NotProton

    /// Nil shows the destination picker, including when NotProton is no longer available.
    var destination: Destination? = Destination.remembered == .notProton && !NotProton.isInstalled ? nil : Destination.remembered {
        didSet {
            if let destination { Destination.remember(destination) }
            refreshNotProton()
            selectNotProtonsCrossOver()
            refreshGraphicsWarning()
            refreshFrameworkOverrides()
            if destination == .notProton, needsAppManagement { Self.openAppManagementSettings() }
        }
    }
    var forNotProton: Bool { destination == .notProton }

    var notProtonInstalled = NotProton.isInstalled
    var notProtonLocateError: String?
    /// The CrossOver apps NotProton was set up with, the only ones patched in NotProton mode.
    var notProtonCrossOvers: [URL] = []
    var notProtonIsBehind = false
    var notProtonUpdateError: String?
    var notProtonUpdating = false

    // MARK: Steam launch options

    var steamGames: [Steam.Game] = []
    var steamLaunchOptions: [String: String] = [:]
    var frameCaps: [String: Int] = [:]
    var metal4Modes: [String: Metal4Mode] = [:]
    /// D3DMetal options supported before and after the proposed patch.
    var frameCapSupported = true
    var frameCapAfterPatch = false
    var metal4Supported = true
    var metal4AfterPatch = false
    var launchOptionsBusy = false
    var launchOptionsMessage: String?
    var launchOptionsError: String?

    // MARK: -

    init(bottles: [BottleEnv.Bottle]? = nil) {
        inspectionBottles = bottles
        let saved = UserDefaults.standard.string(forKey: Self.folderKey).map { URL(fileURLWithPath: $0) }
        if let saved, FileManager.default.isDirectory(saved) {
            outputFolder = saved
        } else {
            outputFolder = Self.defaultFolder
        }
    }

    /// Uses a folder for this launch only. For the debug hooks.
    func useTemporaryOutputFolder(_ url: URL) {
        persistsOutputFolder = false
        outputFolder = url
    }

    var isRunning: Bool { if case .running = phase { return true } else { return false } }
    var isImporting: Bool { importToken != nil }
    var isBusy: Bool { isRunning || isImporting || notProtonUpdating || resettingFramework }

    private func refreshGraphicsWarning() {
        graphicsWarning = crossOver?.dxvkWarning(selectedDXVK, driver: selectedKosmicKrisp, removing: removingKosmicKrisp,
                                                 forNotProton: forNotProton, installedDrivers: installedDrivers,
                                                 installedRunsDXVK2: installedKosmicKrispRunsDXVK2)
    }

    private func refreshCompatibility() { compatibilityIssue = toolkitIssue() }

    /// Read when the selection is set, since an in-place patch changes them without changing it.
    private func refreshInstalledVersions() {
        let receipt = crossOver.flatMap { PatchReceipt.read($0.receiptURL) }
        installedD3DMetal = crossOver?.installedD3DMetalVersion
        installedDXMT = crossOver?.installedDXMTVersion
        stockDXMT = crossOver?.stockDXMTVersion
        installedDXVK = receipt?.dxvkBuild.flatMap(BuildLibrary.version(in:)) ?? crossOver?.installedDXVKVersion
        installedDrivers = crossOver?.installedKosmicKrispArchitectures ?? []
        installedKosmicKrispName = receipt?.kosmicKrispBuild
        installedDXVKBuild = receipt?.dxvkBuild
        installedDXVKARM64Files = crossOver.map { DXVKLibrary.armLibraries(in: $0.sharedSupport.appendingPathComponent("lib/dxvk")) } ?? []
        if !canRemoveKosmicKrisp { removingKosmicKrisp = false }
        installedKosmicKrispRunsDXVK2 = receipt?.kosmicKrispRunsDXVK2
        refreshGraphicsWarning()
        if crossOverHasKosmicKrisp {
            installedVulkan = installedKosmicKrispName.map(KosmicKrispLibrary.displayName(for:)) ?? "KosmicKrisp"
        } else {
            installedVulkan = crossOver?.moltenVKSlots().first.flatMap(MoltenVKLibrary.version(of:))
                .map { "MoltenVK \($0)" }
        }
        refreshFrameworkOverrides()
    }
}
