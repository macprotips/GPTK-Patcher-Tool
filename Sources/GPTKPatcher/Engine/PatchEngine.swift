import AppKit
import Foundation
import Observation

/// What one row of the window shows about its file.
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

/// The window's state. What it does is split by subject across the PatchEngine+ files.
@MainActor
@Observable
final class PatchEngine {
    /// One engine for the window and for files opened from the Dock or Finder.
    static let shared = PatchEngine()

    // MARK: CrossOver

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
    var crossOverStamp: [Date?] = []

    /// What the selected CrossOver has now, for each component's row.
    private(set) var installedD3DMetal: String?
    private(set) var installedDXMT: String?
    private(set) var stockDXMT: String?
    private(set) var installedDXVK: String?
    private(set) var installedVulkan: String?
    private(set) var crossOverHasKosmicKrisp = false
    private(set) var crossOverHasDXVK2 = false
    private(set) var crossOverDXVKNeedsFillModeNonSolid = false
    private(set) var installedKosmicKrispName: String?
    /// The library builds a patch put in, by name. Nil for what CrossOver came with.
    private(set) var installedDXVKBuild: String?
    private(set) var installedMoltenVKBuild: String?
    private(set) var installedKosmicKrispRunsDXVK2: Bool?

    // MARK: Libraries

    /// Where toolkits are read from. Tests point it at a scratch folder.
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
    var selectedDXVK: DXVKBuild?
    var importingDXVK: URL?
    var dxvkStatus: DropStatus = .empty

    /// The Vulkan menu picks one driver, so at most one of the two selections is set.
    var moltenVKBuilds: [MoltenVKBuild] = []
    var selectedMoltenVK: MoltenVKBuild?
    var kosmicKrispBuilds: [KosmicKrispBuild] = []
    var selectedKosmicKrisp: KosmicKrispBuild?
    var importingVulkan: URL?
    var vulkanStatus: DropStatus = .empty

    /// The .zip being unpacked, and why the last file could not be used.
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

    /// Always in place for NotProton, which never uses a duplicate beside its original.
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

    /// Where a duplicate goes, remembered between launches.
    var outputFolder: URL {
        didSet { if persistsOutputFolder { UserDefaults.standard.set(outputFolder.path, forKey: Self.folderKey) } }
    }
    private var persistsOutputFolder = true

    /// macOS won't let this app change the selected CrossOver until App Management is on for it.
    var needsAppManagement = false
    var permissionBlocksForm: Bool {
        destination != nil && needsAppManagement && (phase == .idle || phase == .cancelled)
    }

    // MARK: Custom D3DMetal paths

    /// Bottles to check, or nil to find them. Tests pass their own.
    let inspectionBottles: [BottleEnv.Bottle]?
    var keptOverrides = Set<D3DMetalOverrides.Entry>()
    var frameworkOverrides: [D3DMetalOverrides.Entry] = []
    var frameworkScanError: String?
    var frameworkResetMessage: String?
    var resettingFramework = false

    // MARK: NotProton

    /// What is being patched, which decides the screen shown. Nil until the question is
    /// answered, or when the answer was NotProton and it has since gone.
    var destination: Destination? = Destination.remembered == .notProton && !NotProton.isInstalled ? nil : Destination.remembered {
        didSet {
            if let destination { Destination.remember(destination) }
            refreshNotProton()
            selectNotProtonsCrossOver()
            refreshFrameworkOverrides()
            if destination == .notProton, needsAppManagement { Self.openAppManagementSettings() }
        }
    }
    var forNotProton: Bool { destination == .notProton }

    /// Read at launch and when the user points at the app, not on every redraw.
    var notProtonInstalled = NotProton.isInstalled
    var notProtonLocateError: String?
    /// The CrossOver apps NotProton was set up with, the only ones patched in NotProton mode.
    var notProtonCrossOvers: [URL] = []
    /// NotProton's copy of the selected CrossOver lacks the patch the app has.
    var notProtonIsBehind = false
    var notProtonUpdateError: String?
    var notProtonUpdating = false

    // MARK: Steam launch options

    var steamGames: [Steam.Game] = []
    var steamLaunchOptions: [String: String] = [:]
    var frameCaps: [String: Int] = [:]
    var metal4Modes: [String: Metal4Mode] = [:]
    /// Whether the D3DMetal NotProton runs now, and the one chosen for the next patch, read each option.
    var frameCapSupported = true
    var frameCapAfterPatch = false
    var metal4Supported = true
    var metal4AfterPatch = false
    /// The last launch option change, shown beside the control that made it.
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

    private func refreshCompatibility() { compatibilityIssue = toolkitIssue() }

    /// Read when the selection is set, since an in-place patch changes them without changing it.
    private func refreshInstalledVersions() {
        let receipt = crossOver.flatMap { PatchReceipt.read($0.receiptURL) }
        installedD3DMetal = crossOver?.installedD3DMetalVersion
        installedDXMT = crossOver?.installedDXMTVersion
        stockDXMT = crossOver?.stockDXMTVersion
        installedDXVK = receipt?.dxvkBuild.flatMap(BuildLibrary.version(in:)) ?? crossOver?.installedDXVKVersion
        crossOverHasKosmicKrisp = crossOver?.hasKosmicKrisp == true
        installedKosmicKrispName = receipt?.kosmicKrispBuild
        installedDXVKBuild = receipt?.dxvkBuild
        installedMoltenVKBuild = receipt?.moltenVKBuild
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
}
