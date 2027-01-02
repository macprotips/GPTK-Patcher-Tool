import AppKit

extension PatchEngine {
    func refreshSteam() {
        steamGames = Steam.games()
        steamLaunchOptions = Steam.launchOptions(for: steamGames)
        frameCaps = steamLaunchOptions.mapValues(FrameCap.current(in:))
        metal4Modes = steamLaunchOptions.mapValues(Metal4Option.current(in:))
    }

    func clearLaunchOptionsResult() {
        guard !launchOptionsBusy else { return }
        launchOptionsMessage = nil
        launchOptionsError = nil
    }

    func setD3DMetalOptions(fps: Int, metal4: Metal4Mode, for game: Steam.Game) {
        editLaunchOptions([(game.id, { Metal4Option.apply(metal4, to: FrameCap.apply(fps, to: $0)) })],
                          done: "Saved for \(game.name).")
    }

    // MARK: KosmicKrisp

    /// The launch option that turns KosmicKrisp on, as NotProton passes it to the game.
    nonisolated static let kosmicKrispOption = "NOTPROTON_ENV_" + KosmicKrispLibrary.switchVariable

    /// NotProton's CrossOver has KosmicKrisp, or is about to.
    var offersKosmicKrisp: Bool {
        forNotProton && KosmicKrispLibrary.isSupported && (crossOverHasKosmicKrisp || selectedKosmicKrisp != nil)
    }

    func usesKosmicKrisp(_ gameID: String) -> Bool {
        LaunchOptions.value(of: Self.kosmicKrispOption, in: steamLaunchOptions[gameID] ?? "") == "1"
    }

    func setKosmicKrisp(_ on: Bool, for game: Steam.Game) {
        editLaunchOptions([(game.id, { LaunchOptions.setting(Self.kosmicKrispOption, to: on ? "1" : nil, in: $0) })],
                          done: "Saved the driver setting for \(game.name).")
    }

    func turnOnKosmicKrispForAllGames() {
        let games = steamGames.filter { !usesKosmicKrisp($0.id) }
        guard !games.isEmpty else { return }
        editLaunchOptions(games.map { game in (game.id, { LaunchOptions.setting(Self.kosmicKrispOption, to: "1", in: $0) }) },
                          done: "Enabled KosmicKrisp for all games in supported bottles.")
    }

    /// Steam must be closed while editing launch options.
    private func editLaunchOptions(_ edits: [Steam.Edit], done: String?) {
        guard !launchOptionsBusy else { return }
        launchOptionsBusy = true
        launchOptionsError = nil
        launchOptionsMessage = nil
        let config = Steam.localConfig()
        let wasRunning = !Steam.running.isEmpty
        Task { @MainActor in
            defer {
                launchOptionsBusy = false
                refreshSteam()
            }
            do {
                // Checked first, so Steam is not closed for an edit that cannot be made.
                try Steam.validate(edits, config: config)
                if wasRunning {
                    launchOptionsMessage = "Waiting for Steam to quit…"
                    Steam.running.forEach { $0.terminate() }
                    let deadline = Date().addingTimeInterval(30)
                    while !Steam.running.isEmpty, Date() < deadline { try? await Task.sleep(for: .milliseconds(500)) }
                }
                guard Steam.localConfig() == config else {
                    throw PatchError.io("The active Steam account changed. Select the game again.")
                }
                try Steam.editLaunchOptions(edits, config: config)
                launchOptionsMessage = done
            } catch {
                launchOptionsMessage = nil
                launchOptionsError = error.localizedDescription
            }
            if wasRunning, let steam = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Steam.bundleIdentifier) {
                NSWorkspace.shared.open(steam)
            }
        }
    }
}
