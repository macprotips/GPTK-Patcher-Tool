import Foundation

/// What stands between the current choices and a patch, and what to tell the user about them.
extension PatchEngine {
    var hasSomethingToInstall: Bool {
        selectedToolkit != nil || selectedDXMT != nil || selectedMoltenVK != nil
            || selectedDXVK != nil || selectedKosmicKrisp != nil
    }
    var isReady: Bool {
        !needsAppManagement && crossOver != nil && hasSomethingToInstall && !isBusy && unpacking == nil
            && graphicsBlocker == nil && !toolkitImportFailed
            && !overrideBlocksPatch && (selectedToolkit == nil || frameworkScanError == nil)
    }

    private var toolkitImportFailed: Bool { if case .failed = toolkitStatus { return true } else { return false } }

    /// Keep the button and the explanation below the graphics list in sync.
    var graphicsBlocker: String? {
        compatibilityIssue ?? vulkanIssue ?? dxvkIssue
    }

    /// A toolkit waits until each custom D3DMetal path is removed or kept.
    var overrideBlocksPatch: Bool {
        selectedToolkit != nil && frameworkOverrides.contains { $0.blocksPatch(keeping: keptOverrides) }
    }

    func toolkitIssue() -> String? {
        guard let toolkit = selectedToolkit else { return nil }
        if let issue = toolkit.compatibilityIssue { return issue }
        guard let crossOver else { return nil }
        do {
            return D3DMetalSafety.compatibilityIssue(toolkit.lib, replacing: try crossOver.gptkDirectory())
        } catch { return error.localizedDescription }
    }

    /// The chosen toolkit is older than the one in CrossOver. Patching asks to confirm it.
    var toolkitIsOlder: Bool {
        guard let kit = selectedToolkit, let current = try? crossOver?.gptkDirectory() else { return false }
        return D3DMetalSafety.Downgrade(kit.lib, replacing: current) != nil
    }

    /// The chosen DXMT is older than the one CrossOver came with.
    var dxmtIsOlder: Bool {
        guard let build = selectedDXMT, let stock = stockDXMT else { return false }
        return DXMTLibrary.isOlder(build.version, than: stock)
    }

    /// The chosen build is the one already in. Version numbers can't tell, since CrossOver's own
    /// DXVK and other builds share them.
    var dxvkIsInstalled: Bool { selectedDXVK.map { $0.name == installedDXVKBuild } == true }

    var vulkanIsInstalled: Bool {
        if let build = selectedMoltenVK { return !crossOverHasKosmicKrisp && build.name == installedMoltenVKBuild }
        return selectedKosmicKrisp.map { crossOverHasKosmicKrisp && $0.name == installedKosmicKrispName } == true
    }

    var vulkanIssue: String? {
        if let build = selectedKosmicKrisp, let issue = crossOver?.kosmicKrispIssue(build) { return issue }
        guard selectedDXVK == nil else { return nil }
        if selectedMoltenVK != nil, crossOverHasKosmicKrisp, crossOverHasDXVK2 {
            return "The installed DXVK needs KosmicKrisp. Leave Vulkan unchanged or choose DXVK 1.x."
        }
        if let build = selectedKosmicKrisp, build.runsDXVK2 == false, crossOverDXVKNeedsFillModeNonSolid {
            return "\(build.displayName) can't run the installed DXVK. Try Gcenx's DXVK."
        }
        return nil
    }

    /// Check the selected driver, or the installed driver's probe result saved by PatchJob.
    var dxvkIssue: String? {
        guard let build = selectedDXVK else { return nil }
        if !build.runsOnMoltenVK, crossOver?.kosmicKrispIssue() != nil {
            return "This CrossOver can't use KosmicKrisp. Choose DXVK 1.x."
        }
        let keepingKosmicKrisp = selectedMoltenVK == nil && selectedKosmicKrisp == nil && crossOverHasKosmicKrisp
        if !build.runsOnMoltenVK, selectedKosmicKrisp == nil, !keepingKosmicKrisp {
            let name = build.displayName
            if !KosmicKrispLibrary.isSupported {
                return "\(name) needs KosmicKrisp (macOS 26 or later). Choose DXVK 1.x."
            }
            if crossOverHasKosmicKrisp {
                return "\(name) needs KosmicKrisp. Leave Vulkan unchanged or choose DXVK 1.x."
            }
            if !kosmicKrispBuilds.contains(where: { $0.architectures.contains("x86_64") }) {
                return "\(name) needs KosmicKrisp. Add the x86_64 build under Vulkan or choose DXVK 1.x."
            }
            return "\(name) needs KosmicKrisp. Select it under Vulkan or choose DXVK 1.x."
        }
        let runsDXVK2 = keepingKosmicKrisp ? installedKosmicKrispRunsDXVK2 : selectedKosmicKrisp?.runsDXVK2
        if runsDXVK2 == false, build.needsFillModeNonSolid {
            let driver = selectedKosmicKrisp?.displayName ?? "the installed KosmicKrisp"
            return "\(build.displayName) doesn't work with \(driver). Choose Gcenx's DXVK instead."
        }
        return nil
    }
}
