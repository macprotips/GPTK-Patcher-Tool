import Foundation

/// Running a patch: where it goes, what needs confirming first, and how it ends.
extension PatchEngine {
    /// The name a duplicate gets, numbered when it is taken so nothing is ever replaced.
    var outputName: String {
        let component = hasSomethingToInstall
            ? PatchJob.components(gptk: selectedToolkit?.version, dxmt: selectedDXMT?.version,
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

    func patch() {
        startPatch(approved: nil)
    }

    /// Quits CrossOver and everything running from it, then patches again.
    func quitCrossOverAndPatch() {
        guard let crossOver, mode == .inPlace, !isBusy, !isQuittingCrossOver else { return }
        isQuittingCrossOver = true
        Task.detached(priority: .userInitiated) {
            let outcome = Result { try crossOver.quitEverything() }
            await MainActor.run {
                self.isQuittingCrossOver = false
                guard self.crossOver?.url == crossOver.url else { return }
                if case .failure(let error) = outcome {
                    self.logLines.append(error.localizedDescription)
                    self.phase = .failed(Failure(title: "Couldn't finish quitting CrossOver",
                                                 message: error.localizedDescription, canQuit: true))
                    return
                }
                self.retry()
            }
        }
    }

    /// Back to the form, then patches again if nothing stands in the way.
    func retry() {
        reset()
        patch()
    }

    private func startPatch(approved: DowngradeReview?) {
        guard let crossOver, isReady else { return }
        if mode == .inPlace, !crossOver.runningInstances().isEmpty {
            logLines = ["CrossOver is running from \(crossOver.url.path)."]
            phase = .failed(Failure(title: "CrossOver is open", message: "Quit CrossOver before patching it in place, then try again.",
                                    canQuit: true))
            return
        }
        if approved == nil, let review = review(syncOnly: false) {
            pendingDowngrade = review
            return
        }
        let token = CancellationToken()
        self.token = token
        isCancelling = false
        phase = .running(.checkingToolkit)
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
            mode: mode, moveToApplications: !forNotProton,
            destination: mode == .inPlace ? crossOver.url : outputURL,
            applicationsFolder: Self.defaultFolder,
            replaceExisting: false, graphics: GraphicsSettings(storeInCopy: true), bottles: [],
            bottlesToInspect: inspectionBottles, forNotProton: forNotProton,
            keptOverrides: keptOverrides, approvedDowngrade: approved?.change, approvedRunners: approved?.runners ?? [:])
        Task.detached(priority: .userInitiated) {
            let outcome: Result<URL, Error> = Result {
                try PatchJob(request: request, log: log, onStep: onStep, token: token).run()
            }
            await MainActor.run {
                self.token = nil
                self.isCancelling = false
                switch outcome {
                case .success(let url):
                    // Kept for one patch, so a failed one can be tried again as it was.
                    self.keptOverrides.removeAll()
                    self.finishPatch(request, at: url)
                case .failure(is CancellationError):
                    self.phase = .cancelled
                case .failure(let error):
                    self.logLines.append("Failed: \(error.localizedDescription)")
                    self.phase = .failed(Self.failure(for: error, destination: request.destination, inPlace: request.mode == .inPlace,
                                                        forNotProton: request.forNotProton))
                }
            }
        }
    }

    /// The result can be a new copy, while the input still points at the original.
    var finishedCrossOver: PatchedApp? {
        guard !forNotProton, case .done(let url) = phase else { return nil }
        return patchedApps.first { $0.id == url.path }
    }

    private func finishPatch(_ request: PatchRequest, at url: URL) {
        PatchedAppRegistry.remember(url)
        refreshPatchedApps()
        phase = .done(url)
        if request.mode == .inPlace { setCrossOver(url) }
        if notProtonIsBehind { syncNotProton(approved: request.approvedRunners) }
        // With Steam open, the finish screen asks before closing it to add launch options.
        if forNotProton, let build = request.moltenVK?.catalogue, Steam.running.isEmpty,
           !steamGames(for: build).isEmpty, !moltenVKIsSetUp(for: build) {
            setUpMoltenVK(for: build)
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

    // MARK: Downgrades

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

    func review(syncOnly: Bool) -> DowngradeReview? {
        // With GPTK left Unchanged, NotProton's copy still gets the app's own GPTK.
        guard let app = crossOver, let current = try? app.gptkDirectory() else { return nil }
        let lib = syncOnly ? current : selectedToolkit?.lib ?? current
        let change = syncOnly || selectedToolkit == nil ? nil : D3DMetalSafety.Downgrade(lib, replacing: current)
        let carriesGPTK = syncOnly || selectedToolkit != nil
            || PatchReceipt.read(app.receiptURL)?.gptkDirectory != nil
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
}
