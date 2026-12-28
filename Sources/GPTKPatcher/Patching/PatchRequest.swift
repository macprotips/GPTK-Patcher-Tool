import Foundation

enum PatchMode: String, Sendable, CaseIterable {
    case copy, inPlace
}

/// Everything a patch needs, captured before it starts so later UI changes cannot affect it.
/// Each component is optional, and nil leaves what CrossOver has.
struct PatchRequest: Sendable {
    let crossOver: CrossOverBundle
    var toolkit: Toolkit?
    var dxmt: DXMTBuild?
    /// Removes KosmicKrisp, since a CrossOver uses one Vulkan driver.
    var moltenVK: MoltenVKBuild?
    var dxvk: DXVKBuild?
    /// Goes in beside MoltenVK, which stays as the fallback.
    var kosmicKrisp: KosmicKrispBuild?
    /// Off for NotProton, where games turn KosmicKrisp on one by one.
    var kosmicKrispEverywhere = false
    /// Where the Vulkan loader and the switch come from.
    var kosmicKrispSupport: URL? = KosmicKrispLibrary.bundled
    let mode: PatchMode
    /// Moves an app patched in place into Applications, for one still in Downloads. Off for NotProton,
    /// which tracks it by path.
    var moveToApplications = true
    var downloadsFolder = PatchJob.downloadsFolder
    /// Where a duplicate goes. In place, the source app itself.
    let destination: URL
    let applicationsFolder: URL
    let replaceExisting: Bool
    let graphics: GraphicsSettings
    let bottles: [BottleEnv.Bottle]
    /// Bottles to check for custom D3DMetal paths, or nil to find them. Tests pass their own.
    var bottlesToInspect: [BottleEnv.Bottle]? = nil
    var forNotProton = false
    /// Where NotProton keeps its copies of CrossOver. Tests point it at a scratch folder.
    var notProtonRunners = NotProton.runnersDirectory
    var keptOverrides = Set<D3DMetalOverrides.Entry>()
    var approvedDowngrade: D3DMetalSafety.Downgrade?
    var approvedRunners: [URL: D3DMetalSafety.Downgrade] = [:]
}

/// The stages of a patch, reported to the window as they start.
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
