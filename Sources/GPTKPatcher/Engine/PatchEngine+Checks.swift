import Foundation

extension PatchEngine {
    var hasSomethingToInstall: Bool {
        selectedToolkit != nil || selectedDXMT != nil || removingKosmicKrisp
            || selectedDXVK != nil || selectedKosmicKrisp != nil
    }

    var isReady: Bool {
        !needsAppManagement && crossOver != nil && hasSomethingToInstall && !isBusy && unpacking == nil
            && graphicsBlocker == nil && !toolkitImportFailed
            && !overrideBlocksPatch && (selectedToolkit == nil || frameworkScanError == nil)
    }

    private var toolkitImportFailed: Bool {
        if case .failed = toolkitStatus { return true }
        return false
    }

    var graphicsBlocker: String? {
        compatibilityIssue ?? crossOver?.kosmicKrispIssue(selectedKosmicKrisp)
            ?? crossOver?.missingLayer(dxmt: selectedDXMT != nil, dxvk: selectedDXVK != nil)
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

    var toolkitIsOlder: Bool {
        guard let kit = selectedToolkit, let current = try? crossOver?.gptkDirectory() else { return false }
        return D3DMetalSafety.Downgrade(kit.lib, replacing: current) != nil
    }

    var dxmtIsOlder: Bool {
        guard let build = selectedDXMT, let stock = stockDXMT else { return false }
        return DXMTLibrary.isOlder(build.version, than: stock)
    }

    /// Version numbers alone cannot distinguish DXVK forks.
    var dxvkIsInstalled: Bool {
        guard let build = selectedDXVK, build.name == installedDXVKBuild else { return false }
        return crossOver?.hasARM64Wine != true || (build.arm64Files ?? []) == installedDXVKARM64Files
    }

    var canRemoveKosmicKrisp: Bool { crossOverHasKosmicKrisp && installedKosmicKrispName != nil }

    var vulkanIsInstalled: Bool {
        guard let build = selectedKosmicKrisp, let crossOver, build.name == installedKosmicKrispName else { return false }
        let slots = Set(crossOver.kosmicKrispSlots.map(\.arch))
        return crossOverHasKosmicKrisp && installedDrivers == slots.intersection(build.architectures)
    }
}
