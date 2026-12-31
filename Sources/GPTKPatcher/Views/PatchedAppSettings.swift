import SwiftUI

/// Graphics settings for a patched CrossOver or one of its bottles.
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
    @State private var error: SettingsIssue?
    @State private var applied = false
    @State private var running: [BottleEnv.RunningBottle] = []
    /// Looking for running programs, which takes a moment.
    @State private var checking = false
    /// Bottles with settings of their own.
    @State private var overrides: [(bottle: BottleEnv.Bottle, summary: String)] = []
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

    /// Follows each key, where a number field waits for Return and leaves Apply greyed out until then.
    private var fpsText: Binding<String> {
        Binding(get: { values.fpsValue == 0 ? "" : String(values.fpsValue) },
                set: { values.fpsValue = min(Int($0.filter(\.isNumber).prefix(4)) ?? 0, 1000) })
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
                    if let first = running.first { runningNotice(first).padding(.top, 16) }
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
            let found = Result { try BottleEnv.editableBottles(app: CrossOverBundle(url: app.url)) }
            bottles = (try? found.get()) ?? []
            load()
            if case .failure(let failure) = found { error = SettingsIssue(failure.localizedDescription) }
        }
        .onChange(of: scope) { _, _ in load() }
        .confirmationDialog(quitTitle, isPresented: $confirmQuit, titleVisibility: .visible) {
            Button("Quit", role: .destructive, action: quitBottle)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(quitWarning)
        }
        .alert(applyQuitTitle, isPresented: $promptQuitToApply) {
            Button("Quit and Apply", role: .destructive) {
                applyAfterQuit = true
                quitBottle()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(quitWarning)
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
                Text("These bottles have their own settings: " + overrides.prefix(3).map(\.summary).joined(separator: "; ")
                     + (overrides.count > 3 ? "; and \(overrides.count - 3) more" : "")
                     + ". Choose one above to change it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                    TextField("", text: fpsText)
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 48)
                        .accessibilityLabel("Frame rate limit")
                    Stepper("", value: $values.fpsValue, in: 1...1000).labelsHidden()
                        .accessibilityLabel("Frame rate limit")
                    Text("fps").foregroundStyle(.secondary)
                }
                Toggle("", isOn: $values.fpsEnabled).toggleStyle(.switch).controlSize(.small).labelsHidden()
                    .accessibilityLabel("Frame Rate Cap")
            }
            .frame(minHeight: 24)
            if values.fpsEnabled, values.fpsValue == 0 {
                // Says why Apply is greyed out.
                Text("Enter a frame rate from 1 to 1000.").font(.caption).foregroundStyle(.secondary).padding(.top, -10)
            }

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

    private func errorMessage(_ issue: SettingsIssue) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            CaptionWarning(issue.message)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                if issue.needsPermission {
                    Button("Open App Management", action: PatchEngine.openAppManagementSettings)
                }
                if let folder = issue.recovery {
                    Button("Show Recovery Files") { NSWorkspace.shared.open(folder) }
                }
                Spacer()
                CopyButton(text: issue.details).help("Copy the full error")
            }
            .controlSize(.small)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if busy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(quitting ? "Quitting…" : saving ? "Applying…" : "Checking…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            } else if error == nil, applied, !isDirty {
                // Only the mark is green, since green text is hard to read.
                Text("\(Text(Image(systemName: "checkmark.circle.fill")).foregroundStyle(.green)) Applied")
                    .font(.caption)
            }
            Spacer()
            if scope.bottle != nil {
                Button("Reset This Bottle") { apply(reset: true) }
                    .help("Remove this bottle's own settings so it follows All Bottles")
                    .disabled(busy || !overrides.contains { $0.bottle == scope.bottle })
            }
            Button("Apply") { apply() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!isDirty || busy || (values.fpsEnabled && !(1...1000).contains(values.fpsValue)))
        }
    }

    // MARK: Running bottle

    private func runningNotice(_ running: BottleEnv.RunningBottle) -> some View {
        let multiple = self.running.count > 1
        return Notice(kind: .warning, text: multiple ? "\(self.running.count) bottles are running" : runningTitle(running), action: {
            Button(quitting ? "Quitting…" : multiple ? "Quit Bottles" : "Quit Bottle") { confirmQuit = true }.disabled(busy)
        }) {
            Text(multiple ? "Quit these bottles to change their settings." : running.isStale
                 ? "It was started by a CrossOver that was moved or renamed, and won't work until it's quit."
                 : "Quit it to change its settings.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func runningTitle(_ running: BottleEnv.RunningBottle) -> String {
        let subject = "“\(running.prefix.lastPathComponent)”"
        if running.isStale { return "\(subject) is stuck" }
        if running.serverPID == nil { return "\(subject) still has \(running.clientPIDs.count) program\(running.clientPIDs.count == 1 ? "" : "s") open" }
        return "\(subject) is running"
    }

    private var bottleNames: String {
        running.map { "“\($0.prefix.lastPathComponent)”" }.joined(separator: ", ")
    }

    private var quitTitle: String { "Quit everything running in \(bottleNames)?" }

    private var applyQuitTitle: String {
        running.count > 1 ? "Quit \(bottleNames) to apply changes?" : "The \(bottleNames) bottle is still running"
    }

    private var quitWarning: String {
        "Windows Steam and games will close. Programs that stay open will be forced to quit. Unsaved progress will be lost."
    }

    private func refreshOverrides() {
        overrides = bottles.compactMap { bottle in
            var parts: [String] = []
            let cap = CXConfig.value(of: FrameCap.variable, in: bottle.conf).flatMap(Int.init)
                ?? DXMTConfig.frameRate(in: CXConfig.value(of: "DXMT_CONFIG", in: bottle.conf))
            if let cap { parts.append(cap == 0 ? "no cap" : "cap \(cap) fps") }
            if let hud = CXConfig.value(of: "MTL_HUD_ENABLED", in: bottle.conf) { parts.append("HUD \(hud == "1" ? "on" : "off")") }
            if let m4 = CXConfig.value(of: Metal4Option.variable, in: bottle.conf) { parts.append("Metal 4 \(Metal4Mode.from(stored: m4).title.lowercased())") }
            return parts.isEmpty ? nil : (bottle, "\(bottle.name) (\(parts.joined(separator: ", ")))")
        }
    }

    private func refreshRunning(then completion: @escaping @MainActor () -> Void = {}) {
        let bottle = scope.bottle
        let location = app.url
        let id = UUID()
        scanID = id
        checking = true
        Task {
            let result = await Task.detached {
                Result { () -> [BottleEnv.RunningBottle] in
                    if let bottle { return try BottleEnv.scan([bottle.conf.deletingLastPathComponent()]) }
                    return try BottleEnv.runningBottles(startedFrom: location)
                }
            }.value
            guard scanID == id else { return }
            checking = false
            switch result {
            case .success(let found):
                running = found
                completion()
            case .failure(let failure):
                running = []
                error = SettingsIssue(failure.localizedDescription)
            }
        }
    }

    /// Quit only the bottles named in the confirmation. Recheck before applying changes.
    private func quitBottle() {
        guard !running.isEmpty, !busy else { return }
        let targets = running
        let owner = scope.bottle == nil ? targets.first?.cxRoot : nil
        quitting = true
        error = nil
        Task {
            let result = await Task.detached { Result { try BottleEnv.quit(targets, owner: owner) } }.value
            quitting = false
            let pending = applyAfterQuit
            applyAfterQuit = false
            refreshRunning {
                if case .failure(let failure) = result {
                    error = SettingsIssue(failure.localizedDescription)
                } else if !running.isEmpty {
                    error = SettingsIssue("Some programs are still running. Check the bottles above and try again.")
                } else if pending {
                    write(reset: resetAfterQuit)
                }
            }
        }
    }

    // MARK: Config

    private var conf: URL { scope.bottle?.conf ?? app.globalConfig }

    private func load() {
        running = []
        let v = GraphicsOptions.load(from: conf, inheriting: scope.bottle == nil ? nil : app.globalConfig)
        values = v
        saved = v
        error = nil
        applied = false
        refreshRunning()
        refreshOverrides()
    }

    private func apply(reset: Bool = false) {
        error = nil
        applied = false
        resetAfterQuit = reset
        refreshRunning {
            if !running.isEmpty { promptQuitToApply = true } else { write(reset: reset) }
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
                error = SettingsIssue(saving: failure, app: location, bottle: bottleConf != nil)
            }
        }
    }
}
