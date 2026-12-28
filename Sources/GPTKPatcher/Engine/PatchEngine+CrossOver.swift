import AppKit

/// Choosing the CrossOver to patch, and checking it and its bottles.
extension PatchEngine {
    func refreshAppManagement() {
        needsAppManagement = mode == .inPlace && crossOver?.allowsChanges == false
    }

    static func openAppManagementSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles")!)
    }

    /// Rereads what can change while the window is in the background.
    func windowBecameActive() {
        guard !isBusy else { return }
        notProtonInstalled = NotProton.isInstalled
        refreshPatchedApps()
        guard forNotProton else {
            if let url = crossOverURL { refreshIfChanged(url) }
            else { refreshAppManagement() }
            return
        }
        // Deleted since. The first screen says it isn't on this Mac.
        if !notProtonInstalled, phase == .idle || phase == .cancelled {
            destination = nil
            return
        }
        refreshNotProton()
        if let url = crossOverURL, isNotProtons(url) {
            refreshIfChanged(url)
        } else {
            selectNotProtonsCrossOver()
        }
    }

    /// This app has patched the selected CrossOver, as its receipt shows.
    var crossOverIsPatched: Bool {
        crossOver.map { FileManager.default.fileExists(atPath: $0.receiptURL.path) } == true
    }

    /// When Info.plist and the receipt last changed, which a CrossOver update or a patch does.
    private static func stamp(_ url: URL) -> [Date?] {
        [url.appendingPathComponent("Contents/Info.plist"), url.appendingPathComponent(PatchedAppRegistry.receiptPath)].map {
            (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
    }

    /// Rereads the whole app only if it changed. Bottle settings are cheap and checked each time.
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
        // NotProton only uses the CrossOver apps it was set up with.
        if forNotProton, !isNotProtons(url) { return }
        defer { refreshNotProton() }
        if crossOverURL != url {
            keptOverrides.removeAll()
            notProtonUpdateError = nil
        }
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
                crossOverInstructions = error.localizedDescription + " This window checks again when you come back to it."
            }
        }
    }

    /// Starts on the CrossOver in Applications. A choice already made is kept.
    func selectDefaultCrossOver() {
        guard !forNotProton, crossOverURL == nil, !isRunning else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = ["CrossOver.app", "CrossOver Preview.app"].flatMap {
            ["/Applications/" + $0, home.appendingPathComponent("Applications/" + $0).path]
        }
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

    // MARK: Custom D3DMetal paths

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
            frameworkResetMessage = "Duplicate leaves this CrossOver as it is. Choose Patch Existing to remove the path."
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
                    self.frameworkResetMessage = "Path removed. Restart the game for this change to take effect."
                        + (backup.map { " Backup: \($0.path)" } ?? "")
                case .failure(let error): self.frameworkResetMessage = error.localizedDescription
                }
                self.refreshFrameworkOverrides()
            }
        }
    }
}
