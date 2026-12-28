import Foundation

/// NotProton's CrossOver apps, and its own copies of them.
extension PatchEngine {
    /// Reads NotProton's state for the selected CrossOver. Hashes files, so not for every redraw.
    func refreshNotProton() {
        notProtonCrossOvers = forNotProton ? NotProton.linkedApps() : []
        refreshAppManagement()
        guard forNotProton, let app = crossOver?.url else {
            (notProtonIsBehind, frameCapSupported, metal4Supported) = (false, true, true)
            if forNotProton { refreshSteam() }
            return
        }
        let runners = NotProton.runners(for: app)
        notProtonIsBehind = NotProton.isBehind(app, runners: runners)
        frameCapSupported = NotProton.reads(FrameCap.variable, app: app, runners: runners)
        metal4Supported = NotProton.reads(Metal4Option.variable, app: app, runners: runners)
        refreshSteam()
    }

    func locateNotProton(_ app: URL) {
        guard NotProton.locate(app) else {
            notProtonLocateError = "\(app.lastPathComponent) is not NotProton."
            return
        }
        notProtonLocateError = nil
        notProtonInstalled = true
        refreshNotProton()
    }

    func isNotProtons(_ app: URL) -> Bool {
        let path = app.resolvingSymlinksInPath().path
        return notProtonCrossOvers.contains { $0.path == path }
    }

    /// Selects the CrossOver NotProton was set up with: the first of several, or none.
    func selectNotProtonsCrossOver() {
        guard forNotProton, !isRunning else { return }
        if let current = crossOverURL, isNotProtons(current) { return }
        if let first = notProtonCrossOvers.first { setCrossOver(first) } else { clearCrossOver() }
    }

    /// Copies the selected CrossOver's patch into NotProton's copy of it.
    func updateNotProton() {
        guard forNotProton, !isBusy else { return }
        if let review = review(syncOnly: true) {
            pendingDowngrade = review
            return
        }
        syncNotProton(approved: [:])
    }

    func syncNotProton(approved: [URL: D3DMetalSafety.Downgrade]) {
        guard let crossOver, !isBusy else { return }
        notProtonUpdating = true
        notProtonUpdateError = nil
        let app = crossOver.url, build = crossOver.build
        Task.detached(priority: .userInitiated) {
            let result = Result {
                let lock = try OperationLock()
                defer { lock.unlock() }
                return try NotProton.update(from: app, approved: approved)
            }
            await MainActor.run {
                switch result {
                case .success(let updated):
                    if updated { self.logLines.append("Updated NotProton's copy of build \(build).") }
                case .failure(let error):
                    self.notProtonUpdateError = "NotProton's copy was not updated. \(error.localizedDescription)"
                }
                self.notProtonUpdating = false
                self.refreshNotProton()
            }
        }
    }
}
