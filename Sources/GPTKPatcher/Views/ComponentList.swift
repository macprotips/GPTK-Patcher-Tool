import SwiftUI
import UniformTypeIdentifiers

struct ComponentList: View {
    @Bindable var engine: PatchEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ToolkitTile(engine: engine)
                DXMTTile(engine: engine)
                DXVKTile(engine: engine)
                VulkanTile(engine: engine)
            }
            .fixedSize(horizontal: false, vertical: true)

            // Use the full width for errors and compatibility advice, even on a narrow screen.
            message("Game Porting Toolkit", engine.toolkitStatus, dismiss: engine.dismissToolkitError,
                    issue: engine.compatibilityIssue)
            message("DXMT", engine.dxmtStatus, dismiss: engine.dismissDXMTError)
            message("DXVK", engine.dxvkStatus, dismiss: engine.dismissDXVKError,
                    issue: engine.dxvkIssue, note: engine.dxvkPerGameNote)
            message("Vulkan", engine.vulkanStatus, dismiss: engine.dismissVulkanError,
                    issue: engine.vulkanIssue, note: engine.vulkanNote)
        }
    }

    @ViewBuilder private func message(_ layer: String, _ status: DropStatus, dismiss: @escaping () -> Void,
                                      issue: String? = nil, note: String? = nil) -> some View {
        if case .failed(let error) = status {
            HStack(alignment: .firstTextBaseline) {
                CaptionWarning("\(layer): \(error)", tint: .red).textSelection(.enabled)
                Spacer(minLength: 8)
                Button("Dismiss", action: dismiss).controlSize(.small)
            }
        } else if let text = issue ?? note {
            CaptionWarning("\(layer): \(text)", tint: issue == nil ? .orange : .red)
        }
    }
}

private struct ComponentTile<Choices: View>: View {
    @Bindable var engine: PatchEngine
    let name: String
    var beta = false
    var glyphText: String?
    var glyphSymbol: String?
    let choice: String?
    let detail: String
    let status: DropStatus
    var importing = false
    let hasBuilds: Bool
    let addTitle: String
    let onAdd: () -> Void
    @ViewBuilder let choices: () -> Choices

    private var failed: Bool {
        if case .failed = status { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onAdd) {
                VStack(spacing: 0) {
                    TileGlyph(text: glyphText, symbol: glyphSymbol, active: choice != nil, size: 38)
                        .padding(.bottom, 10)
                    HStack(spacing: 5) {
                        Text(name)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                            .layoutPriority(1)
                        if beta { BetaTag() }
                    }
                    .frame(height: 16)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 15)
                        .padding(.top, 3)
                }
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Add a \(name) build")
            .accessibilityLabel("Add a \(name) build")
            .accessibilityValue(detail)
            .modifier(PointingHandOnHover(enabled: !engine.isBusy))

            Group {
                if importing {
                    ProgressView().controlSize(.small).accessibilityLabel("Adding to the library")
                } else if hasBuilds {
                    Menu {
                        choices()
                    } label: {
                        Text(choice?.shortened(to: 15) ?? "Unchanged").lineLimit(1).truncationMode(.middle)
                    }
                    .help(choice ?? "Choose a \(name) build, or add one")
                    .accessibilityLabel(name)
                    .accessibilityValue(choice ?? "Unchanged")
                } else {
                    Button("Add…", action: onAdd)
                        .help(addTitle)
                        .accessibilityLabel(addTitle)
                }
            }
            .controlSize(.regular)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 21)
            .padding(.top, 13)
        }
        .disabled(engine.isBusy)
        .padding(.horizontal, 9)
        .padding(.top, 16)
        .padding(.bottom, 13)
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .modifier(BoxChrome(isError: failed, cornerRadius: 12))
        .overlay {
            if choice != nil && !failed {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.82), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
        .accessibilityValue(choice ?? "Unchanged")
    }
}

/// The menu shows the choice. The caption keeps the current version and any important differences.
private func detailLine(now: String?, next: String? = nil, installed: Bool? = nil, note: String? = nil, purpose: String) -> String {
    var lines: [String] = []
    if let now {
        lines.append("Current \(now)")
        if let next {
            if installed ?? (now == next) { lines.append("Already installed") }
            else if now == next { lines.append("Different build") }
        }
    }
    if let note { lines.append(note) }
    return lines.isEmpty ? purpose : lines.joined(separator: "\n")
}

private func openPanel(_ message: String, types: [UTType] = [], folders: Bool = false) -> URL? {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = folders
    if !types.isEmpty { panel.allowedContentTypes = types }
    panel.message = message
    return panel.runModal() == .OK ? panel.url : nil
}

private struct ToolkitTile: View {
    @Bindable var engine: PatchEngine

    var body: some View {
        ComponentTile(engine: engine, name: "Game Porting Toolkit", glyphSymbol: "gamecontroller.fill",
                     choice: engine.selectedToolkit?.displayName, detail: detail,
                     status: engine.toolkitStatus,
                     importing: engine.importingImage != nil,
                     hasBuilds: !engine.toolkits.isEmpty, addTitle: "Add Toolkit…", onAdd: add) {
            Picker("Toolkit", selection: Binding(get: { engine.selectedToolkit },
                                                 set: { if let t = $0 { engine.selectToolkit(t) } else { engine.clearToolkit() } })) {
                Text("Unchanged").tag(Toolkit?.none)
                ForEach(engine.toolkits) { Text($0.displayName).tag(Optional($0)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Add Toolkit…", action: add)
            if let toolkit = engine.selectedToolkit {
                Button("Remove \(toolkit.displayName) from Library", role: .destructive) { engine.removeToolkit(toolkit) }
            }
        }
    }

    private var detail: String {
        if engine.toolkits.isEmpty, engine.installedD3DMetal == nil { return "Drop the toolkit .dmg here" }
        let next = engine.selectedToolkit.map { "D3DMetal " + (D3DMetalInfo.read(inLib: $0.lib).version ?? $0.version) }
        let current = engine.installedD3DMetal.map { "D3DMetal \($0)" }
        var notes: [String] = []
        if engine.toolkits.isEmpty { notes.append("Drop Apple's toolkit .dmg here") }
        if let kit = engine.selectedToolkit, let next, next != current {
            if next != "D3DMetal \(kit.version)" { notes.append("Installs \(next)") }
            if engine.toolkitIsOlder { notes.append("Older version") }
            else if let os = kit.requiredOS { notes.append("macOS \(os)+") }
        }
        return detailLine(now: current, next: next, note: notes.isEmpty ? nil : notes.joined(separator: "\n"),
                          purpose: "Apple's D3DMetal, for DirectX 11 and 12")
    }

    private func add() {
        if let url = openPanel("Choose a Game Porting Toolkit disk image, or the .zip it came in", types: [.diskImage, .zip]) { engine.route(url) }
    }
}

private struct DXMTTile: View {
    @Bindable var engine: PatchEngine

    var body: some View {
        ComponentTile(engine: engine, name: "DXMT", beta: true, glyphText: "DX\nMT",
                     choice: engine.selectedDXMT?.displayName,
                     detail: engine.dxmtBuilds.isEmpty && engine.installedDXMT == nil ? "Drop a DXMT release here"
                         : detailLine(now: engine.installedDXMT, next: engine.selectedDXMT?.version,
                                      note: engine.dxmtBuilds.isEmpty ? "Drop a DXMT release here" : engine.dxmtIsOlder ? "Older version" : nil, purpose: "DirectX 10 and 11 on Metal"),
                     status: engine.dxmtStatus,
                     importing: engine.importingDXMT != nil,
                     hasBuilds: !engine.dxmtBuilds.isEmpty, addTitle: "Add DXMT Release…", onAdd: add) {
            Picker("DXMT", selection: Binding(get: { engine.selectedDXMT },
                                              set: { if let b = $0 { engine.selectDXMT(b) } else { engine.clearDXMT() } })) {
                Text("Unchanged").tag(DXMTBuild?.none)
                ForEach(engine.dxmtBuilds) { Text($0.displayName).tag(Optional($0)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Add DXMT Release…", action: add)
            if let build = engine.selectedDXMT {
                Button("Remove \(build.displayName) from Library", role: .destructive) { engine.removeDXMT(build) }
            }
        }
    }

    private func add() {
        guard let url = openPanel("Choose a DXMT release archive") else { return }
        if !engine.route(url) { engine.dxmtStatus = .failed("Not a DXMT release archive.") }
    }
}

private struct DXVKTile: View {
    @Bindable var engine: PatchEngine

    var body: some View {
        ComponentTile(engine: engine, name: "DXVK", beta: true, glyphText: "DX\nVK",
                     choice: engine.selectedDXVK?.displayName, detail: detail,
                     status: engine.dxvkStatus,
                     importing: engine.importingDXVK != nil,
                     hasBuilds: !engine.dxvkBuilds.isEmpty, addTitle: "Add DXVK Release…", onAdd: add) {
            Picker("DXVK", selection: Binding(get: { engine.selectedDXVK },
                                              set: { if let b = $0 { engine.selectDXVK(b) } else { engine.clearDXVK() } })) {
                Text("Unchanged").tag(DXVKBuild?.none)
                ForEach(engine.dxvkBuilds) { Text($0.displayName).tag(Optional($0)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Add DXVK Release…", action: add)
            if let build = engine.selectedDXVK {
                Button("Remove \(build.displayName) from Library", role: .destructive) { engine.removeDXVK(build) }
            }
        }
    }

    private var detail: String {
        if engine.dxvkBuilds.isEmpty, engine.installedDXVK == nil { return "Drop a DXVK release here" }
        var notes: [String] = []
        if engine.dxvkBuilds.isEmpty { notes.append("Drop a DXVK release here") }
        if let build = engine.selectedDXVK {
            if !build.runsOnMoltenVK { notes.append("Needs KosmicKrisp") }
            // CrossOver runs 64-bit games on Wine's own graphics there.
            if engine.crossOver?.hasARM64Wine == true,
               !FileManager.default.isDirectory(build.path.appendingPathComponent("aarch64-windows")) {
                notes.append("In ARM64 bottles, for 32-bit games only")
            }
        }
        // Forks are shown by name, upstream builds by version alone.
        let next = engine.selectedDXVK.map { $0.displayName.hasPrefix("DXVK ") ? String($0.displayName.dropFirst(5)) : $0.displayName }
        return detailLine(now: engine.installedDXVK, next: next, installed: engine.dxvkIsInstalled,
                          note: notes.isEmpty ? nil : notes.joined(separator: " · "), purpose: "DirectX 8 to 11 on Vulkan, for games set to DXVK")
    }

    private func add() {
        guard let url = openPanel("Choose a DXVK release archive") else { return }
        if !engine.route(url) { engine.dxvkStatus = .failed("Not a DXVK release archive.") }
    }
}

/// MoltenVK and KosmicKrisp in one menu, since a CrossOver uses one Vulkan driver.
private struct VulkanTile: View {
    @Bindable var engine: PatchEngine

    enum Choice: Hashable {
        case moltenVK(MoltenVKBuild)
        case kosmicKrisp(KosmicKrispBuild)
    }

    var body: some View {
        ComponentTile(engine: engine, name: "Vulkan", beta: true, glyphText: "VK",
                     choice: engine.selectedMoltenVK?.displayName ?? engine.selectedKosmicKrisp?.displayName,
                     detail: detail,
                     status: engine.vulkanStatus,
                     importing: engine.importingVulkan != nil,
                     hasBuilds: true, addTitle: "Add MoltenVK Build…", onAdd: addEither) {
            Picker("Vulkan driver", selection: selection) {
                Text("Unchanged").tag(Choice?.none)
                Section("MoltenVK") {
                    ForEach(engine.moltenVKBuilds) { Text($0.menuTitle).tag(Optional(Choice.moltenVK($0))) }
                }
                if !engine.kosmicKrispBuilds.isEmpty {
                    Section("KosmicKrisp") {
                        ForEach(engine.kosmicKrispBuilds) { Text($0.menuTitle).tag(Optional(Choice.kosmicKrisp($0))) }
                    }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Add MoltenVK Build…") { add(kosmicKrisp: false) }
            if KosmicKrispLibrary.isSupported {
                Button("Add KosmicKrisp Build…") { add(kosmicKrisp: true) }
            }
            if let build = engine.selectedMoltenVK {
                if !build.isBuiltIn {
                    Button("Remove \(build.displayName) from Library", role: .destructive) { engine.removeMoltenVK(build) }
                }
            } else if let build = engine.selectedKosmicKrisp {
                Button("Remove \(build.displayName) from Library", role: .destructive) { engine.removeKosmicKrisp(build) }
            }
        }
    }

    private var detail: String {
        var notes: [String] = []
        if let build = engine.selectedKosmicKrisp {
            if let version = KosmicKrispLibrary.version(in: build.name) { notes.append(version) }
            notes.append(engine.forNotProton ? "Turned on per game" : "Every game uses it")
            if build.runsDXVK2 == false { notes.append("Runs Gcenx's DXVK") }
        } else if let build = engine.selectedMoltenVK {
            if let version = build.version, engine.installedVulkan != "MoltenVK \(version)" {
                notes.append("Installs MoltenVK \(version)")
            }
            if let games = build.catalogue?.games {
                notes.append("For " + games.components(separatedBy: " · ").formatted(.list(type: .and)))
            }
        }
        let next = engine.selectedMoltenVK.map { "MoltenVK \($0.version ?? $0.displayName)" } ?? engine.selectedKosmicKrisp?.displayName
        return detailLine(now: engine.installedVulkan, next: next, installed: engine.vulkanIsInstalled,
                          note: notes.isEmpty ? nil : notes.joined(separator: "\n"), purpose: "The driver for Vulkan games and DXVK")
    }

    private var selection: Binding<Choice?> {
        Binding(get: {
            if let build = engine.selectedMoltenVK { return .moltenVK(build) }
            return engine.selectedKosmicKrisp.map { .kosmicKrisp($0) }
        }, set: { choice in
            switch choice {
            case .moltenVK(let build)?: engine.selectMoltenVK(build)
            case .kosmicKrisp(let build)?: engine.selectKosmicKrisp(build)
            case nil: engine.clearVulkan()
            }
        })
    }

    /// MoltenVK or KosmicKrisp, whichever the file turns out to be.
    private func addEither() {
        let kosmicKrisp = KosmicKrispLibrary.isSupported
        guard let url = openPanel(kosmicKrisp ? "Choose a MoltenVK or KosmicKrisp build" : "Choose a MoltenVK build (libMoltenVK.dylib, or the archive it came in)",
                                  folders: kosmicKrisp) else { return }
        if !engine.route(url) { engine.vulkanStatus = .failed(kosmicKrisp ? "Not a MoltenVK or KosmicKrisp build." : "Not a MoltenVK build.") }
    }

    private func add(kosmicKrisp: Bool) {
        guard let url = openPanel(kosmicKrisp ? "Choose a KosmicKrisp build: the archive, its folder, or libvulkan_kosmickrisp.dylib"
                                              : "Choose a MoltenVK build (libMoltenVK.dylib, or the archive it came in)",
                                  folders: kosmicKrisp) else { return }
        if !engine.route(url) { engine.vulkanStatus = .failed(kosmicKrisp ? "Not a KosmicKrisp build." : "Not a MoltenVK build.") }
    }
}
