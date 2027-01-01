import Foundation

extension PatchJob {
    func checkComponents(for source: CrossOverBundle, previous: PatchReceipt?) throws {
        guard request.toolkit != nil || request.dxmt != nil || request.removeKosmicKrisp
                || request.dxvk != nil || request.kosmicKrisp != nil else {
            throw PatchError.io("Choose a graphics layer to patch.")
        }
        if request.removeKosmicKrisp {
            guard request.kosmicKrisp == nil, source.hasKosmicKrisp, previous?.kosmicKrispBuild != nil else {
                throw PatchError.io("Choose a CrossOver with KosmicKrisp installed by this app to remove it.")
            }
        }
        if let build = request.kosmicKrisp, let issue = source.kosmicKrispIssue(build) { throw PatchError.io(issue) }
        if let build = request.dxvk, !build.runsOnMoltenVK, request.kosmicKrisp == nil,
           request.removeKosmicKrisp || !source.hasKosmicKrisp {
            throw PatchError.io("\(build.displayName) needs KosmicKrisp. Keep or add KosmicKrisp, or choose DXVK 1.x.")
        }
        if request.forNotProton {
            try NotProton.requireReady(for: source, in: request.notProtonRunners)
            // With GPTK left Unchanged, NotProton's copy still gets the app's own GPTK.
            if request.toolkit == nil, previous?.gptkDirectory != nil {
                try NotProton.checkToolkit(try source.gptkDirectory(), for: source, in: request.notProtonRunners, approved: request.approvedRunners)
            }
        }
        if request.dxvk != nil || request.kosmicKrisp != nil,
           request.dxvk?.needsFillModeNonSolid ?? source.dxvkNeedsFillModeNonSolid {
            let hasFillMode = request.kosmicKrisp.map(\.runsDXVK2)
                ?? (request.removeKosmicKrisp ? nil : previous?.kosmicKrispRunsDXVK2)
            if hasFillMode == false {
                throw PatchError.io("\(request.dxvk?.displayName ?? "This CrossOver's DXVK") doesn't work with \(request.kosmicKrisp?.displayName ?? "the KosmicKrisp in it"). Use Gcenx's DXVK instead.")
            }
        }
        if request.removeKosmicKrisp, request.dxvk == nil, source.hasDXVK2 {
            throw PatchError.io("This CrossOver has DXVK 2.x or later, which needs KosmicKrisp. Choose a DXVK 1.x build too, or keep KosmicKrisp.")
        }
    }

    func checkToolkit(for source: CrossOverBundle) throws -> String? {
        guard let toolkit = request.toolkit else {
            log("No toolkit chosen; leaving this CrossOver's Game Porting Toolkit alone.")
            return nil
        }
        try GPTKSource.validateLib(toolkit.lib)
        guard FileSafety.isSafeComponent(toolkit.version) else { throw PatchError.notGPTK("invalid version") }
        if let issue = toolkit.compatibilityIssue { throw PatchError.io(issue) }
        if let issue = D3DMetalSafety.replacementIssue(toolkit.lib, replacing: try source.gptkDirectory(), approved: request.approvedDowngrade) {
            throw PatchError.io(issue)
        }
        if request.forNotProton {
            try NotProton.checkToolkit(toolkit.lib, for: source, in: request.notProtonRunners, approved: request.approvedRunners)
        }
        if let change = request.approvedDowngrade {
            log("Confirmed GPTK downgrade from \(change.installed) to \(change.candidate).")
        }
        try requireBundledFramework(in: source)
        let version = D3DMetalInfo.read(inLib: toolkit.lib).version ?? toolkit.version
        log("Toolkit: GPTK \(toolkit.version) (D3DMetal \(version)) from the library")
        guard FileSafety.isSafeComponent(version) else { throw PatchError.notGPTK("invalid D3DMetal version") }
        if fm.fileExists(atPath: source.receiptURL.path) {
            log("This CrossOver was patched before; the stock toolkit kept back then stays as the backup.")
        } else if let stock = source.installedD3DMetalVersion, stock == version {
            log("Note: this CrossOver already ships D3DMetal \(stock); it will carry the same build plus the nvngx aliases.")
        }
        return version
    }

    func requireBundledFramework(in app: CrossOverBundle) throws {
        var overrides = try D3DMetalOverrides.scan(app: app,
            bottles: request.bottlesToInspect, forNotProton: request.forNotProton)
        if !request.bottles.isEmpty, !request.forNotProton {
            let chosen = try D3DMetalOverrides.scan(app: app, bottles: request.bottles, environment: [:])
            overrides += chosen.filter { entry in !overrides.contains { $0.id == entry.id } }
        }
        let blocking = overrides.filter { $0.blocksPatch(keeping: request.keptOverrides) }
        for entry in overrides where !entry.blocksPatch(keeping: request.keptOverrides) {
            let key = entry.versionSelection ? D3DMetalOverrides.versionKey : D3DMetalOverrides.key
            log("\(entry.label) retains \(key). Games may use a different D3DMetal version.")
        }
        if !blocking.isEmpty {
            throw PatchError.io("A bottle or game loads D3DMetal from its own path, not the toolkit you chose. Review it before patching. Found in: "
                + blocking.map { entry in
                    "\(entry.label) (\(entry.config?.path ?? "launch environment"))"
                        + (entry.compatibilityWarning.map { " " + $0 } ?? "")
                }.joined(separator: "; "))
        }
    }
}
