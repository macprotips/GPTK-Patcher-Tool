import Foundation

enum PatchMode: String, Sendable, CaseIterable {
    case copy, inPlace
}

/// Snapshot the selection so UI changes cannot affect a running patch.
struct PatchRequest: Sendable {
    let crossOver: CrossOverBundle
    var toolkit: Toolkit?
    var dxmt: DXMTBuild?
    var removeKosmicKrisp = false
    var dxvk: DXVKBuild?
    var kosmicKrisp: KosmicKrispBuild?
    /// Off for NotProton, where games turn KosmicKrisp on one by one.
    var kosmicKrispEverywhere = false
    var kosmicKrispSupport: URL? = KosmicKrispLibrary.bundled
    let mode: PatchMode
    /// Keep NotProton’s original path even when patching in Downloads.
    var moveToApplications = true
    var downloadsFolder = PatchJob.downloadsFolder
    /// Where a duplicate goes. In place, the source app itself.
    let destination: URL
    let applicationsFolder: URL
    let replaceExisting: Bool
    let graphics: GraphicsSettings
    let bottles: [BottleEnv.Bottle]
    var bottlesToInspect: [BottleEnv.Bottle]? = nil
    var forNotProton = false
    var notProtonRunners = NotProton.runnersDirectory
    var keptOverrides = Set<D3DMetalOverrides.Entry>()
    var approvedDowngrade: D3DMetalSafety.Downgrade?
    var approvedRunners: [URL: D3DMetalSafety.Downgrade] = [:]
}

enum PatchStep: Int, CaseIterable, Sendable {
    case checkingToolkit, verifying, copying, installing, finalizing, signing

    func title(for mode: PatchMode) -> String {
        switch self {
        case .checkingToolkit: return "Checking your choices"
        case .verifying: return "Verifying CrossOver"
        case .copying: return mode == .copy ? "Copying CrossOver" : "Preparing CrossOver"
        case .installing: return "Installing components"
        case .finalizing: return "Applying settings"
        case .signing: return "Signing and verifying the patched app"
        }
    }
}
