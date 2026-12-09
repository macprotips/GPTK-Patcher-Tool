import SwiftUI

/// Opens a game's D3DMetal options. They only change its launch options, so they are offered
/// before a patch and after one alike.
struct D3DMetalOptionsButton: View {
    @Bindable var engine: PatchEngine
    @State private var shown = false

    var body: some View {
        Button("D3DMetal Options…") { shown.toggle() }
            .popover(isPresented: $shown, arrowEdge: .top) { D3DMetalOptionsPopover(engine: engine) }
            .help("Set a game's D3DMetal frame rate cap and Metal 4")
    }
}

/// One game's D3DMetal frame rate cap and Metal 4 switch, in its Steam launch options.
/// NotProton passes D3DM_ variables to the game; its panel in Steam has the cap for DXMT.
struct D3DMetalOptionsPopover: View {
    @Bindable var engine: PatchEngine
    @State private var gameID = ""
    @State private var fps = 0
    @State private var metal4 = Metal4Mode.automatic
    @State private var confirmRestart = false

    private var game: Steam.Game? { engine.steamGames.first { $0.id == gameID } }
    private var currentFPS: Int { engine.frameCaps[gameID] ?? 0 }
    private var currentMetal4: Metal4Mode { engine.metal4Modes[gameID] ?? .automatic }
    private var capUsable: Bool { engine.frameCapSupported || engine.frameCapAfterPatch }
    private var metal4Usable: Bool { engine.metal4Supported || engine.metal4AfterPatch }
    private var changed: Bool { fps != currentFPS || metal4 != currentMetal4 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("D3DMetal Options")
                .font(.headline)
                .padding(.bottom, 16)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    Text("Game:").gridColumnAlignment(.trailing)
                    Picker("Game", selection: $gameID) {
                        Text("Choose a game").tag("")
                        Divider()
                        ForEach(engine.steamGames) { Text($0.name).tag($0.id) }
                    }
                }
                GridRow {
                    Text("Frame rate:")
                    Picker("Frame rate", selection: $fps) {
                        Text("No cap").tag(0)
                        Divider()
                        ForEach(FrameCap.choices(including: currentFPS), id: \.self) { Text("\($0) fps").tag($0) }
                    }
                    .fixedSize()
                    .disabled(game == nil || !capUsable)
                }
                GridRow {
                    Text("Metal 4:")
                    Picker("Metal 4", selection: $metal4) {
                        ForEach(Metal4Mode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .disabled(game == nil || !metal4Usable)
                }
            }
            .labelsHidden()

            Text(note)
                .font(.caption)
                .foregroundStyle(engine.launchOptionsError == nil && (capUsable || metal4Usable)
                                 ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)

            HStack(spacing: 8) {
                Spacer()
                if engine.launchOptionsBusy { ProgressView().controlSize(.small) }
                Button("Apply") {
                    if Steam.running.isEmpty { apply() } else { confirmRestart = true }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(game == nil || !changed || engine.launchOptionsBusy)
            }
            .padding(.top, 16)
        }
        .padding(20)
        .frame(width: 380)
        .onAppear(perform: engine.refreshSteam)
        .onChange(of: gameID) {
            fps = currentFPS
            metal4 = currentMetal4
        }
        .steamRestartConfirmation(isPresented: $confirmRestart, button: "Restart Steam and Apply", action: apply)
    }

    private var note: String {
        if let error = engine.launchOptionsError { return error }
        if let message = engine.launchOptionsMessage { return message }
        if !capUsable, !metal4Usable {
            return "NotProton's D3DMetal is too old for these. Patch with Game Porting Toolkit 4.0 or later."
        }
        let laterOnly = (!engine.frameCapSupported && engine.frameCapAfterPatch) || (!engine.metal4Supported && engine.metal4AfterPatch)
        if laterOnly, let toolkit = engine.selectedToolkit {
            return "Takes effect once you patch NotProton with \(toolkit.displayName)."
        }
        return "Goes in the game's Steam launch options. Metal 4 Default lets the toolkit decide. DXMT has its own cap in NotProton."
    }

    private func apply() {
        if let game { engine.setD3DMetalOptions(fps: capUsable ? fps : currentFPS, metal4: metal4Usable ? metal4 : currentMetal4, for: game) }
    }
}

/// Turns KosmicKrisp on for one game, since under NotProton every game picks its own driver.
struct KosmicKrispButton: View {
    @Bindable var engine: PatchEngine
    var title = "KosmicKrisp…"
    @State private var shown = false

    var body: some View {
        Button(title) { shown.toggle() }
            .popover(isPresented: $shown, arrowEdge: .top) { KosmicKrispPopover(engine: engine) }
            .help("Choose which games use KosmicKrisp instead of MoltenVK")
    }
}

struct KosmicKrispPopover: View {
    @Bindable var engine: PatchEngine
    @State private var gameID = ""
    @State private var on = true
    @State private var confirmRestart = false

    private var game: Steam.Game? { engine.steamGames.first { $0.id == gameID } }
    private var current: Bool { engine.usesKosmicKrisp(gameID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("KosmicKrisp")
                .font(.headline)
                .padding(.bottom, 16)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    Text("Game:").gridColumnAlignment(.trailing)
                    Picker("Game", selection: $gameID) {
                        Text("Choose a game").tag("")
                        Divider()
                        ForEach(engine.steamGames) { game in
                            Text(engine.usesKosmicKrisp(game.id) ? "\(game.name) (KosmicKrisp)" : game.name).tag(game.id)
                        }
                    }
                }
                GridRow {
                    Text("Driver:")
                    HStack(spacing: 8) {
                        Picker("Driver", selection: $on) {
                            Text("MoltenVK").tag(false)
                            Text("KosmicKrisp").tag(true)
                        }
                        .fixedSize()
                        Spacer(minLength: 8)
                        if engine.launchOptionsBusy { ProgressView().controlSize(.small) }
                        Button("Apply") {
                            if Steam.running.isEmpty { apply() } else { confirmRestart = true }
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(game == nil || on == current || engine.launchOptionsBusy)
                    }
                }
            }
            .labelsHidden()

            Text(engine.launchOptionsError ?? engine.launchOptionsMessage
                 ?? "Goes in the game's Steam launch options. Its Vulkan and DXVK rendering then runs on KosmicKrisp.")
                .font(.caption)
                .foregroundStyle(engine.launchOptionsError == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)
        }
        .padding(20)
        .frame(width: 360)
        .onAppear(perform: engine.refreshSteam)
        .onChange(of: gameID) { on = gameID.isEmpty || !current }
        .steamRestartConfirmation(isPresented: $confirmRestart, button: "Restart Steam and Apply", action: apply)
    }

    private func apply() {
        if let game { engine.setKosmicKrisp(on, for: game) }
    }
}

/// After a NotProton patch adds KosmicKrisp: games keep MoltenVK until they are given it, all at
/// once here or one by one in the popover.
struct KosmicKrispSetupNote: View {
    @Bindable var engine: PatchEngine
    @State private var confirmRestart = false

    private var waiting: Int { engine.steamGames.filter { !engine.usesKosmicKrisp($0.id) }.count }

    var body: some View {
        Group {
            if engine.steamGames.isEmpty {
                EmptyView()
            } else if waiting == 0 {
                Notice(.success, "Every game uses KosmicKrisp. KosmicKrisp… switches one back to MoltenVK.")
            } else {
                Notice(kind: .info, text: "KosmicKrisp is installed. Games keep using MoltenVK until you turn it on for them.",
                       symbol: "cpu", action: { EmptyView() }) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Button("Turn On for All Games") {
                                if Steam.running.isEmpty { engine.turnOnKosmicKrispForAllGames() } else { confirmRestart = true }
                            }
                            .disabled(engine.launchOptionsBusy)
                            KosmicKrispButton(engine: engine, title: "Choose Games…")
                            if engine.launchOptionsBusy { ProgressView().controlSize(.small) }
                        }
                        if let error = engine.launchOptionsError {
                            Text(error).font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
            }
        }
        .onAppear(perform: engine.refreshSteam)
        .steamRestartConfirmation(isPresented: $confirmRestart, button: "Restart Steam and Turn On",
                                  action: engine.turnOnKosmicKrispForAllGames)
    }
}

/// The step a MoltenVK build leaves for its games. For CrossOver, the launch option to copy.
/// For NotProton, where Steam is the Mac's own, a button that sets the games up.
struct SetupNote: View {
    @Bindable var engine: PatchEngine
    let build: MoltenVKLibrary.KnownBuild
    /// The game whose Add for Me is waiting on the user's OK to restart Steam.
    @State private var restarting: Steam.Game?

    private var games: [Steam.Game] { engine.forNotProton ? engine.steamGames(for: build) : [] }

    var body: some View {
        if engine.forNotProton {
            if !games.isEmpty {
                if engine.moltenVKIsSetUp(for: build) {
                    let names = games.map(\.name).formatted(.list(type: .and))
                    card(.success, "\(names) \(games.count == 1 ? "is" : "are") set up in Steam. Added to the launch options:") {
                        added
                    }
                } else {
                    let waiting = games.filter { !engine.moltenVKIsSetUp(game: $0, for: build) }
                    let names = waiting.map(\.name).formatted(.list(type: .and))
                    card(.warning, "\(names) \(waiting.count == 1 ? "needs" : "need") these launch options in Steam. Copy them in yourself, or let the app add them, which restarts Steam if it is open.") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(waiting) { game in
                                needed(for: game)
                            }
                            if let error = engine.launchOptionsError {
                                Text(error).font(.caption).foregroundStyle(.orange)
                            } else if engine.launchOptionsBusy, let progress = engine.launchOptionsMessage {
                                Text(progress).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .steamRestartConfirmation(isPresented: Binding(get: { restarting != nil }, set: { if !$0 { restarting = nil } }),
                                              button: "Restart Steam and Add") {
                        if let game = restarting { engine.setUpMoltenVK(for: build, only: game) }
                    }
                }
            }
        } else if let setup = build.setup {
            card(.warning, setup) {
                if let option = build.launchOption {
                    HStack(spacing: 8) {
                        code(option)
                        CopyButton(text: option)
                    }
                }
            }
        }
    }

    /// One game's launch options as they need to read in Steam, with a button to copy them.
    private func needed(for game: Steam.Game) -> some View {
        let argument = build.steamApps.first { $0.id == game.id }?.argument
        let options = LaunchOptions.settingUpMoltenVK(in: "", settings: build.settings, argument: argument)
        return VStack(alignment: .leading, spacing: 4) {
            Text(game.name).font(.caption.weight(.semibold))
            HStack(alignment: .top, spacing: 8) {
                code(options)
                CopyButton(text: options)
                Button("Add for Me") {
                    if Steam.running.isEmpty { engine.setUpMoltenVK(for: build, only: game) } else { restarting = game }
                }
                .controlSize(.small)
                .disabled(engine.launchOptionsBusy)
            }
        }
    }

    /// What the app wrote: the settings every game got, then each game's own argument.
    private var added: some View {
        VStack(alignment: .leading, spacing: 6) {
            code(LaunchOptions.moltenVKVariables(build.settings).map { "\($0.name)=\($0.value)" }.joined(separator: "\n"))
            ForEach(games) { game in
                if let argument = build.steamApps.first(where: { $0.id == game.id })?.argument {
                    HStack(spacing: 8) {
                        code(argument)
                        Text("\(game.name) only").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func code(_ text: String) -> some View {
        Text(text)
            .font(.system(.caption, design: .monospaced))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func card<Controls: View>(_ kind: Notice<EmptyView, Controls>.Kind, _ text: String,
                                      @ViewBuilder controls: @escaping () -> Controls) -> some View {
        Notice(kind: kind, text: text, action: { EmptyView() }, extra: controls)
    }
}

/// Copies its text, and says so until the text changes.
private struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : "Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
        }
        .controlSize(.small)
        .onChange(of: text) { copied = false }
    }
}

private extension View {
    /// Asks before closing Steam, which is the only way a launch option change is kept.
    func steamRestartConfirmation(isPresented: Binding<Bool>, button: String, action: @escaping () -> Void) -> some View {
        confirmationDialog("Restart Steam to save this?", isPresented: isPresented) {
            Button(button, action: action)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Steam saves launch options only while it is closed. Any running game will quit.")
        }
    }
}
