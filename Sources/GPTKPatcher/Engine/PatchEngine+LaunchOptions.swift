import AppKit

/// Reads and edits the Steam launch options of NotProton's games.
extension PatchEngine {
    func refreshSteam() {
        steamGames = Steam.games()
        steamLaunchOptions = Steam.launchOptions(for: steamGames)
        frameCaps = steamLaunchOptions.mapValues(FrameCap.current(in:))
        metal4Modes = steamLaunchOptions.mapValues(Metal4Option.current(in:))
    }

    /// Forgets how the last change went, so it isn't shown beside another game.
    func clearLaunchOptionsResult() {
        guard !launchOptionsBusy else { return }
        launchOptionsMessage = nil
        launchOptionsError = nil
    }

    /// Sets a game's frame rate cap and Metal 4 switch in one edit.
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
                          done: "\(game.name) uses \(on ? "KosmicKrisp" : "MoltenVK").")
    }

    /// Turns KosmicKrisp on for every game that doesn't have it yet.
    func turnOnKosmicKrispForAllGames() {
        let games = steamGames.filter { !usesKosmicKrisp($0.id) }
        guard !games.isEmpty else { return }
        editLaunchOptions(games.map { game in (game.id, { LaunchOptions.setting(Self.kosmicKrispOption, to: "1", in: $0) }) },
                          done: "Every game uses KosmicKrisp.")
    }

    // MARK: MoltenVK

    /// The installed games a MoltenVK build was made for.
    func steamGames(for build: MoltenVKLibrary.KnownBuild) -> [Steam.Game] {
        steamGames.filter { game in build.steamApps.contains { $0.id == game.id } }
    }

    /// True when every game the build is for has the launch options it needs.
    func moltenVKIsSetUp(for build: MoltenVKLibrary.KnownBuild) -> Bool {
        let games = steamGames(for: build)
        return !games.isEmpty && games.allSatisfy { moltenVKIsSetUp(game: $0, for: build) }
    }

    func moltenVKIsSetUp(game: Steam.Game, for build: MoltenVKLibrary.KnownBuild) -> Bool {
        let argument = build.steamApps.first { $0.id == game.id }?.argument
        let options = steamLaunchOptions[game.id] ?? ""
        // Each setting is looked up by name, since options added later go in front.
        return LaunchOptions.moltenVKVariables(build.settings).allSatisfy { LaunchOptions.value(of: $0.name, in: options) == $0.value }
            && argument.map { LaunchOptions.adding($0, to: options) == options } != false
    }

    /// Gives those games, or just one of them, the launch options the build needs.
    func setUpMoltenVK(for build: MoltenVKLibrary.KnownBuild, only game: Steam.Game? = nil) {
        let games = game.map { [$0] } ?? steamGames(for: build)
        let edits = build.steamApps.filter { app in games.contains { $0.id == app.id } }.map { app in
            (app.id, { LaunchOptions.settingUpMoltenVK(in: $0, settings: build.settings, argument: app.argument) })
        }
        editLaunchOptions(edits, done: nil)
    }

    /// Rewrites launch options. Steam is closed first when it is open, and reopened after.
    private func editLaunchOptions(_ edits: [Steam.Edit], done: String?) {
        launchOptionsBusy = true
        launchOptionsError = nil
        launchOptionsMessage = nil
        Task { @MainActor in
            defer { launchOptionsBusy = false; refreshSteam() }
            let wasRunning = !Steam.running.isEmpty
            do {
                // Checked first, so Steam is not closed for an edit that cannot be made.
                try Steam.validate(edits)
                if wasRunning {
                    launchOptionsMessage = "Waiting for Steam to quit…"
                    Steam.running.forEach { $0.terminate() }
                    let deadline = Date().addingTimeInterval(30)
                    while !Steam.running.isEmpty, Date() < deadline { try? await Task.sleep(for: .milliseconds(500)) }
                }
                try Steam.editLaunchOptions(edits)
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
