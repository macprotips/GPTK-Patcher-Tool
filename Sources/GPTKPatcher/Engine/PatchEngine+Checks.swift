import Foundation

/// What stands between the current choices and a patch, and what to tell the user about them.
extension PatchEngine {
    var hasSomethingToInstall: Bool {
        selectedToolkit != nil || selectedDXMT != nil || selectedMoltenVK != nil
            || selectedDXVK != nil || selectedKosmicKrisp != nil
    }
    var isReady: Bool {
        !needsAppManagement && crossOver != nil && hasSomethingToInstall && !isBusy && unpacking == nil
            && compatibilityIssue == nil && dxvkIssue == nil && vulkanIssue == nil && !toolkitImportFailed
            && !overrideBlocksPatch && (selectedToolkit == nil || frameworkScanError == nil)
    }
    private var toolkitImportFailed: Bool { if case .failed = toolkitStatus { return true } else { return false } }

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

    /// Choosing MoltenVK removes KosmicKrisp, which a DXVK 2.x already in this CrossOver needs.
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

    /// Only CrossOver's own MoltenVK has geometry shaders. CrossOver's DXVK and Wine's DirectX 10
    /// and 11, the default for 32-bit games, don't start without them.
    var vulkanNote: String? {
        guard selectedMoltenVK != nil || selectedKosmicKrisp != nil else { return nil }
        var note = "With this driver, set 32-bit DirectX 10 and 11 games to DXMT."
        // ARM64 bottles run 64-bit DXVK games on Wine's own graphics, which need them too.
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
        // Gcenx's 1.10.3 does without them in DirectX 10 and 11 but not in 9.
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

    /// NotProton uses one DXVK for every game, but only games given KosmicKrisp can run 2.x.
    var dxvkPerGameNote: String? {
        guard forNotProton, let build = selectedDXVK, !build.runsOnMoltenVK, dxvkIssue == nil else { return nil }
        return "Replaces DXVK for every game, so each game set to DXVK needs KosmicKrisp turned on for it."
    }

    /// DXVK 2.x needs Vulkan 1.3, which only KosmicKrisp has. Upstream builds also need
    /// fillModeNonSolid, which some KosmicKrisp builds lack.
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
        // From the library, or from the receipt when the build is no longer in it.
        let runsDXVK2 = kosmicKrisp?.runsDXVK2 ?? (selectedKosmicKrisp == nil && selectedMoltenVK == nil ? installedKosmicKrispRunsDXVK2 : nil)
        if runsDXVK2 == false, build.needsFillModeNonSolid {
            return "\(build.displayName) doesn't work with \(kosmicKrisp?.displayName ?? "this KosmicKrisp"). Use Gcenx's DXVK instead."
        }
        return nil
    }

    /// The library's copy of the KosmicKrisp already in the selected CrossOver.
    private var installedKosmicKrisp: KosmicKrispBuild? {
        guard crossOverHasKosmicKrisp, let name = installedKosmicKrispName else { return nil }
        return kosmicKrispBuilds.first { $0.name == name }
    }
}
