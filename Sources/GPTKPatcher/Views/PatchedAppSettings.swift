import SwiftUI

/// The settings of one patched CrossOver, opened from the gear in the patched list: for all its
/// bottles, or for one bottle that overrides them.
struct PatchedAppSettings: View {
    let app: PatchedApp

    private enum Scope: Hashable {
        case allBottles
        case bottle(BottleEnv.Bottle)

        var bottle: BottleEnv.Bottle? { if case .bottle(let b) = self { return b } else { return nil } }
    }

    @State private var scope: Scope = .allBottles
    @State private var bottles: [BottleEnv.Bottle] = []
    @State private var values = GraphicsOptions()
    @State private var saved = GraphicsOptions()
    @State private var error: String?
    @State private var applied = false
    @State private var running: BottleEnv.RunningBottle?
    /// Looking for running programs, which takes a moment.
    @State private var checking = false
    /// Bottles with settings of their own.
    @State private var overrides: [String] = []
    @State private var confirmQuit = false
    /// Applying to a running bottle quits it first, since programs keep the settings they started with.
    @State private var promptQuitToApply = false
    @State private var applyAfterQuit = false
    @State private var resetAfterQuit = false
    @State private var quitting = false
    @State private var saving = false
    @State private var scanID = UUID()

    private var busy: Bool { checking || quitting || saving }

    private var isDirty: Bool {
        values.fpsEnabled != saved.fpsEnabled || values.hud != saved.hud || values.metal4 != saved.metal4
            || (values.fpsEnabled && values.fpsValue != saved.fpsValue)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Everything but the buttons scrolls, so a long message never makes it taller than the screen.
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header.padding(.bottom, 20)
                    target
                    Divider().padding(.vertical, 20)
                    settings.disabled(busy)
                    if let running { runningNotice(running).padding(.top, 16) }
                    if let error { errorMessage(error).padding(.top, 16) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 520)
            .fixedSize(horizontal: false, vertical: true)

            footer.padding(.top, 24)
        }
        .padding(24)
        .frame(width: 400)
        .onAppear {
            load()
            do { bottles = try BottleEnv.editableBottles(app: CrossOverBundle(url: app.url)) }
            catch { self.error = error.localizedDescription }
        }
        .onChange(of: scope) { _, _ in load() }
        .confirmationDialog(quitTitle, isPresented: $confirmQuit, titleVisibility: .visible) {
            Button("Quit", role: .destructive, action: quitBottle)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Unsaved progress in its games is lost.")
        }
        .alert(applyQuitTitle, isPresented: $promptQuitToApply) {
            Button("Quit and Apply", role: .destructive) {
                applyAfterQuit = true
                quitBottle()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Quit it to apply the changes. Unsaved progress in its games is lost.")
        }
    }

    // MARK: Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(app.url.deletingPathExtension().lastPathComponent).font(.headline)
            Text(app.carries).font(.caption).foregroundStyle(.secondary)
        }
    }

    /// All bottles or one of them.
    private var target: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Settings for")
                Spacer()
                Picker("Settings for", selection: $scope) {
                    Text("All Bottles").tag(Scope.allBottles)
                    if !bottles.isEmpty { Divider() }
                    ForEach(bottles) { bottle in
                        Text(bottles.filter { $0.name == bottle.name }.count > 1
                            ? bottle.conf.deletingLastPathComponent().path : bottle.name).tag(Scope.bottle(bottle))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 260)
                .disabled(busy)
            }
            Text(scope == .allBottles
                 ? "Every bottle opened with this CrossOver, unless the bottle has its own settings."
                 : "Only this bottle. Anything you don't change here follows All Bottles.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if scope == .allBottles, !overrides.isEmpty {
                Text("These bottles have their own settings: " + overrides.prefix(3).joined(separator: "; ")
                     + (overrides.count > 3 ? "; and \(overrides.count - 3) more" : "")
                     + ". Choose one above to change it.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                settingLabel("Frame Rate Cap", "Limits the frame rate in D3DMetal and DXMT games. For DXMT, use a number that divides evenly into your display's refresh rate, like 30 or 60.")
                Spacer()
                if values.fpsEnabled {
                    TextField("", value: $values.fpsValue, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 48)
                        .accessibilityLabel("Frame rate limit")
                    Stepper("", value: $values.fpsValue, in: 1...1000).labelsHidden()
                    Text("fps").foregroundStyle(.secondary)
                }
                Toggle("", isOn: $values.fpsEnabled).toggleStyle(.switch).controlSize(.small).labelsHidden()
                    .accessibilityLabel("Frame Rate Cap")
            }
            .frame(minHeight: 24)

            HStack(spacing: 8) {
                settingLabel("Metal Performance HUD", "Shows the frame rate and GPU use on top of games.")
                Spacer()
                Toggle("", isOn: $values.hud).toggleStyle(.switch).controlSize(.small).labelsHidden()
                    .accessibilityLabel("Metal Performance HUD")
            }
            .frame(minHeight: 24)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Metal 4")
                    Spacer()
                    Picker("Metal 4", selection: $values.metal4) {
                        ForEach(Metal4Mode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 190)
                }
                .frame(height: 24)
                Text(scope.bottle == nil ? Metal4Mode.defaultDescription : "Default follows All Bottles.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func settingLabel(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func errorMessage(_ error: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(error, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help("Copy this message")
            .accessibilityLabel("Copy the error message")
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if error == nil, applied, !isDirty {
                Label("Applied", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            Spacer()
            if scope.bottle != nil {
                Button("Reset This Bottle") { apply(reset: true) }
                    .help("Remove this bottle's own settings so it follows All Bottles")
                    .disabled(busy)
            }
            Button("Apply") { apply() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!isDirty || busy || (values.fpsEnabled && !(1...1000).contains(values.fpsValue)))
        }
    }

    // MARK: Running bottle

    private func runningNotice(_ running: BottleEnv.RunningBottle) -> some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(runningTitle(running))
                        .font(.callout.weight(.medium))
                    Text(running.isStale
                         ? "It was started by a CrossOver that was moved or renamed, and won't work until it's quit."
                         : "Changes apply the next time it starts. Quit it to apply them now.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(quitting ? "Quitting…" : "Quit Bottle") { confirmQuit = true }
                .controlSize(.small)
                .fixedSize()
                .disabled(busy)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.orange.opacity(0.22), lineWidth: 1))
    }

    private func runningTitle(_ running: BottleEnv.RunningBottle) -> String {
        let subject = "“\(running.prefix.lastPathComponent)”"
        if running.isStale { return "\(subject) is stuck" }
        if running.serverPID == nil { return "\(subject) still has \(running.clientPIDs.count) program\(running.clientPIDs.count == 1 ? "" : "s") open" }
        return "\(subject) is running"
    }

    private var quitTitle: String {
        if let bottle = scope.bottle { return "Quit everything running in the “\(bottle.name)” bottle?" }
        return "Quit “\(running?.prefix.lastPathComponent ?? "the bottle")”?"
    }

    private var applyQuitTitle: String {
        if let name = scope.bottle?.name ?? running?.prefix.lastPathComponent { return "The “\(name)” bottle is still running" }
        return "A bottle is still running"
    }

    private func refreshOverrides() {
        overrides = bottles.compactMap { bottle in
            var parts: [String] = []
            let cap = CXConfig.value(of: FrameCap.variable, in: bottle.conf).flatMap(Int.init)
                ?? DXMTConfig.frameRate(in: CXConfig.value(of: "DXMT_CONFIG", in: bottle.conf))
            if let cap { parts.append("cap \(cap) fps") }
            if let hud = CXConfig.value(of: "MTL_HUD_ENABLED", in: bottle.conf) { parts.append("HUD \(hud == "1" ? "on" : "off")") }
            if let m4 = CXConfig.value(of: Metal4Option.variable, in: bottle.conf) { parts.append("Metal 4 \(Metal4Mode.from(stored: m4).title.lowercased())") }
            return parts.isEmpty ? nil : "\(bottle.name) (\(parts.joined(separator: ", ")))"
        }
    }

    private nonisolated static func scan(_ bottle: BottleEnv.Bottle?, app: URL) -> BottleEnv.RunningBottle? {
        if let bottle { return BottleEnv.runningBottle(for: bottle) }
        return BottleEnv.runningBottles(startedFrom: app).first
    }

    private func refreshRunning(then completion: @escaping @MainActor () -> Void = {}) {
        let bottle = scope.bottle
        let location = app.url
        let id = UUID()
        scanID = id
        checking = true
        Task {
            let result = await Task.detached { Self.scan(bottle, app: location) }.value
            guard scanID == id else { return }
            running = result
            checking = false
            completion()
        }
    }

    /// Quits what is running, then applies a waiting change if nothing is left.
    private func quitBottle() {
        guard running != nil else { return }
        let bottle = scope.bottle
        let location = app.url
        quitting = true
        Task {
            let left = await Task.detached { () -> BottleEnv.RunningBottle? in
                let targets = bottle.map { [BottleEnv.runningBottle(for: $0)].compactMap { $0 } }
                    ?? BottleEnv.runningBottles(startedFrom: location)
                for target in targets { try? BottleEnv.quit(target) }
                return Self.scan(bottle, app: location)
            }.value
            quitting = false
            running = left
            let pending = applyAfterQuit
            applyAfterQuit = false
            if left != nil {
                error = "Some programs in the bottle couldn't be quit."
            } else {
                error = nil
                if pending { write(reset: resetAfterQuit) }
            }
        }
    }

    // MARK: Config

    private var conf: URL { scope.bottle?.conf ?? app.globalConfig }

    private func load() {
        let v = GraphicsOptions.load(from: conf, inheriting: scope.bottle == nil ? nil : app.globalConfig)
        values = v
        saved = v
        error = nil
        applied = false
        refreshRunning()
        refreshOverrides()
    }

    private func apply(reset: Bool = false) {
        resetAfterQuit = reset
        refreshRunning {
            if running != nil { promptQuitToApply = true } else { write(reset: reset) }
        }
    }

    private func write(reset: Bool = false) {
        guard !saving, !quitting else { return }
        let changes = reset ? values.reset() : values.changes(from: saved)
        let location = app.url
        let bottleConf = scope.bottle?.conf
        saving = true
        error = nil
        Task {
            let outcome = await Task.detached { () -> Result<Void, Error> in
                Result { try AppSettings.apply(changes, to: CrossOverBundle(url: location), bottleConfig: bottleConf) }
            }.value
            saving = false
            switch outcome {
            case .success:
                load()
                applied = true
            case .failure(let failure):
                error = "Couldn't save: \(failure.localizedDescription)"
            }
        }
    }
}
