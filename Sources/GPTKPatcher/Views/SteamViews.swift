import SwiftUI

struct D3DMetalOptionsButton: View {
    @Bindable var engine: PatchEngine
    @State private var shown = false

    var body: some View {
        Button("D3DMetal Options…") { shown.toggle() }
            .popover(isPresented: $shown, arrowEdge: .top) { D3DMetalOptionsPopover(engine: engine) }
            .help("Set a game's D3DMetal frame rate cap and Metal 4")
    }
}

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

            OptionsNote(text: note, isWarning: engine.launchOptionsError != nil || (!capUsable && !metal4Usable))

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
        .onAppear {
            engine.clearLaunchOptionsResult()
            engine.refreshSteam()
        }
        .onChange(of: gameID) {
            engine.clearLaunchOptionsResult()
            fps = currentFPS
            metal4 = currentMetal4
        }
        .steamRestartConfirmation(isPresented: $confirmRestart, button: "Restart Steam and Apply", action: apply)
    }

    private var note: String {
        if let error = engine.launchOptionsError { return error }
        if let message = engine.launchOptionsMessage { return message }
        if engine.steamGames.isEmpty { return OptionsNote.noGames }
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

/// What an options popover says under its controls.
private struct OptionsNote: View {
    static let noGames = "No games found in Steam. Install one, then open this again."
    let text: String
    let isWarning: Bool

    var body: some View {
        Group {
            if isWarning {
                CaptionWarning(text)
            } else {
                Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 16)
    }
}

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
    @State private var on = false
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

            OptionsNote(text: engine.launchOptionsError ?? engine.launchOptionsMessage
                            ?? (engine.steamGames.isEmpty ? OptionsNote.noGames
                                : "Goes in the game's Steam launch options. Its Vulkan and DXVK rendering then runs on KosmicKrisp."),
                        isWarning: engine.launchOptionsError != nil)
        }
        .padding(20)
        .frame(width: 360)
        .onAppear {
            engine.clearLaunchOptionsResult()
            engine.refreshSteam()
        }
        .onChange(of: gameID) {
            engine.clearLaunchOptionsResult()
            on = current
        }
        .steamRestartConfirmation(isPresented: $confirmRestart, button: "Restart Steam and Apply", action: apply)
    }

    private func apply() {
        if let game { engine.setKosmicKrisp(on, for: game) }
    }
}

struct KosmicKrispSetupNote: View {
    @Bindable var engine: PatchEngine
    @State private var confirmRestart = false

    private var waiting: Int { engine.steamGames.filter { !engine.usesKosmicKrisp($0.id) }.count }

    var body: some View {
        Group {
            if engine.steamGames.isEmpty {
                EmptyView()
            } else if waiting == 0 {
                Notice(.success, "Every game uses KosmicKrisp. The KosmicKrisp button switches one back to MoltenVK.")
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
                            CaptionWarning(error)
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

private extension View {
    /// Steam rewrites launch options on exit.
    func steamRestartConfirmation(isPresented: Binding<Bool>, button: String, action: @escaping () -> Void) -> some View {
        confirmationDialog("Restart Steam to save this?", isPresented: isPresented) {
            Button(button, action: action)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Steam saves launch options only while it is closed. Any running game will quit.")
        }
    }
}
