import SwiftUI
import UniformTypeIdentifiers

/// What goes into the CrossOver: one row per component, in one grouped list.
struct ComponentList: View {
    @Bindable var engine: PatchEngine

    var body: some View {
        VStack(spacing: 0) {
            ToolkitRow(engine: engine)
            Divider().padding(.leading, RowMetrics.textInset)
            DXMTRow(engine: engine)
            Divider().padding(.leading, RowMetrics.textInset)
            DXVKRow(engine: engine)
            Divider().padding(.leading, RowMetrics.textInset)
            VulkanRow(engine: engine)
        }
        .modifier(BoxChrome())
    }
}

/// One component: its glyph, its name, a line on what the CrossOver has now and what this patch
/// does to it, and the menu that chooses.
struct ComponentRow<Choices: View>: View {
    @Bindable var engine: PatchEngine
    let name: String
    var beta = false
    var glyphText: String?
    var glyphSymbol: String?
    /// The build this patch installs, or nil to leave the component alone.
    let choice: String?
    let detail: String
    var error: String?
    var onDismissError: (() -> Void)?
    /// Something to know before patching, shown in place of the detail.
    var warning: String?
    var importing = false
    /// Without anything in the library the menu would only hold Add, so it is a button instead.
    let hasBuilds: Bool
    let addTitle: String
    let onAdd: () -> Void
    /// The whole menu: the builds, then Add and Remove.
    @ViewBuilder let choices: () -> Choices

    var body: some View {
        HStack(spacing: 14) {
            // Everything but the menu opens the file picker, as Add does.
            Button(action: { if !engine.isBusy { onAdd() } }) {
                HStack(spacing: RowMetrics.iconGap) {
                    TileGlyph(text: glyphText, symbol: glyphSymbol, active: choice != nil, size: RowMetrics.iconSize)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(name).font(.body.weight(.medium))
                            if beta { BetaTag() }
                        }
                        Text(error ?? warning ?? detail)
                            .font(.caption)
                            .foregroundStyle(error != nil ? AnyShapeStyle(.red) : warning != nil ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.leading, RowMetrics.padding)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(error ?? warning ?? "Add a \(name) build")
            .accessibilityLabel("Add a \(name) build")
            .modifier(PointingHandOnHover(enabled: !engine.isBusy))

            if error != nil, let onDismissError {
                Button("Dismiss", action: onDismissError)
            }
            Group {
                if importing {
                    ProgressView().controlSize(.small).accessibilityLabel("Adding to the library")
                } else if hasBuilds {
                    Menu {
                        choices()
                    } label: {
                        Text(choice ?? "Unchanged")
                    }
                    .help("Choose what \(name) becomes, add a build, or remove one")
                } else {
                    Button(addTitle, action: onAdd)
                }
            }
            .fixedSize()
            .disabled(engine.isBusy)
            .padding(.trailing, RowMetrics.padding)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
        .accessibilityValue(choice ?? "Unchanged")
    }
}

/// "Current 0.72 → 0.80 · Needs KosmicKrisp": what the CrossOver has, what the patch changes it to,
/// then what that means. What the component is for when none of it is known yet.
private func detailLine(now: String?, next: String? = nil, note: String? = nil, purpose: String, currentLabel: String = "Current") -> String {
    var change: String?
    switch (now, next) {
    case let (now?, next?) where now == next: change = "\(currentLabel) \(now) · Already installed"
    case let (now?, next?): change = "\(currentLabel) \(now) → \(next)"
    case let (now?, nil): change = "\(currentLabel) \(now)"
    case let (nil, next?): change = "Installs \(next)"
    case (nil, nil): change = nil
    }
    let parts = [change, note].compactMap { $0 }
    return parts.isEmpty ? purpose : parts.joined(separator: " · ")
}

private func openPanel(_ message: String, types: [UTType] = [], folders: Bool = false) -> URL? {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = folders
    if !types.isEmpty { panel.allowedContentTypes = types }
    panel.message = message
    return panel.runModal() == .OK ? panel.url : nil
}

struct ToolkitRow: View {
    @Bindable var engine: PatchEngine

    var body: some View {
        ComponentRow(engine: engine, name: "Game Porting Toolkit", glyphSymbol: "gamecontroller.fill",
                     choice: engine.selectedToolkit?.displayName, detail: detail,
                     error: error, onDismissError: engine.dismissToolkitError,
                     warning: engine.compatibilityIssue ?? engine.downgradeNotice,
                     importing: engine.importingImage != nil && error == nil,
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
        let note = engine.selectedToolkit?.requiredOS.flatMap { next == engine.installedD3DMetal.map { "D3DMetal \($0)" } ? nil : "macOS \($0)+" }
        return detailLine(now: engine.installedD3DMetal.map { "D3DMetal \($0)" }, next: next, note: note,
                          purpose: "Apple's D3DMetal, for DirectX 11 and 12", currentLabel: "Bundled")
    }

    private var error: String? {
        if case .failed(let text) = engine.toolkitStatus { return text }
        return nil
    }

    private func add() {
        if let url = openPanel("Choose a Game Porting Toolkit disk image, or the .zip it came in", types: [.diskImage, .zip]) { engine.route(url) }
    }
}

struct DXMTRow: View {
    @Bindable var engine: PatchEngine

    private var dxmtScope: String? {
        guard let build = engine.selectedDXMT, let app = engine.crossOver, app.hasARM64Wine,
              FileManager.default.isDirectory(app.sharedSupport.appendingPathComponent("lib/dxmt/aarch64-windows")),
              !FileManager.default.isDirectory(build.path.appendingPathComponent("aarch64-windows")) else { return nil }
        return "Intel bottles get this DXMT build. ARM64 bottles keep CrossOver’s bundled DXMT."
    }

    var body: some View {
        ComponentRow(engine: engine, name: "DXMT", beta: true, glyphText: "DX\nMT",
                     choice: engine.selectedDXMT?.displayName,
                     detail: engine.dxmtBuilds.isEmpty && engine.installedDXMT == nil ? "Drop a DXMT release here"
                         : detailLine(now: engine.installedDXMT, next: engine.selectedDXMT?.version, purpose: "DirectX 10 and 11 on Metal"),
                     error: error, onDismissError: { engine.dxmtStatus = engine.selectedDXMT.map { .ok($0.version) } ?? .empty },
                     warning: dxmtScope,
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

    private var error: String? {
        if case .failed(let text) = engine.dxmtStatus { return text }
        return nil
    }

    private func add() {
        guard let url = openPanel("Choose a DXMT release archive") else { return }
        if !engine.route(url) { engine.dxmtStatus = .failed("Not a DXMT release archive.") }
    }
}

struct DXVKRow: View {
    @Bindable var engine: PatchEngine

    private var dxvkScope: String? {
        guard let build = engine.selectedDXVK, engine.crossOver?.hasARM64Wine == true,
              !FileManager.default.isDirectory(build.path.appendingPathComponent("aarch64-windows")) else { return nil }
        return "This DXVK build targets Intel bottles. ARM64 bottles may use WineD3D instead."
    }

    var body: some View {
        ComponentRow(engine: engine, name: "DXVK", beta: true, glyphText: "DX\nVK",
                     choice: engine.selectedDXVK?.displayName, detail: detail,
                     error: error, onDismissError: { engine.dxvkStatus = engine.selectedDXVK.map { .ok($0.name) } ?? .empty },
                     warning: engine.dxvkIssue ?? engine.dxvkPerGameNote ?? dxvkScope,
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
        let note: String? = switch engine.selectedDXVK?.runsOnMoltenVK {
        case false?: "Needs KosmicKrisp"
        default: nil
        }
        // Upstream builds by version alone, as the CrossOver's is shown; forks by name.
        let next = engine.selectedDXVK.map { $0.displayName.hasPrefix("DXVK ") ? String($0.displayName.dropFirst(5)) : $0.displayName }
        return detailLine(now: engine.installedDXVK, next: next, note: note, purpose: "DirectX 8 to 11 on Vulkan, for games set to DXVK")
    }

    private var error: String? {
        if case .failed(let text) = engine.dxvkStatus { return text }
        return nil
    }

    private func add() {
        guard let url = openPanel("Choose a DXVK release archive") else { return }
        if !engine.route(url) { engine.dxvkStatus = .failed("Not a DXVK release archive.") }
    }
}

/// MoltenVK builds and KosmicKrisp builds in one menu, since a patch picks one Vulkan driver.
struct VulkanRow: View {
    @Bindable var engine: PatchEngine

    enum Choice: Hashable {
        case moltenVK(MoltenVKBuild)
        case kosmicKrisp(KosmicKrispBuild)
    }

    var body: some View {
        ComponentRow(engine: engine, name: "Vulkan", beta: true, glyphText: "VK",
                     choice: engine.selectedMoltenVK.map { "MoltenVK \($0.displayName)" } ?? engine.selectedKosmicKrisp?.displayName,
                     detail: detail,
                     error: error, onDismissError: { engine.vulkanStatus = .empty },
                     warning: engine.vulkanIssue,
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
                // A build that ships with the app is not the user's to remove.
                if !build.isBuiltIn {
                    Button("Remove \(build.displayName) from Library", role: .destructive) { engine.removeMoltenVK(build) }
                }
            } else if let build = engine.selectedKosmicKrisp {
                Button("Remove \(build.displayName) from Library", role: .destructive) { engine.removeKosmicKrisp(build) }
            }
        }
    }

    private var detail: String {
        var note: String?
        if let build = engine.selectedKosmicKrisp {
            note = (engine.forNotProton ? "Turned on per game" : "Every game uses it")
                + (build.runsDXVK2 == false ? " · No fillModeNonSolid support" : "")
        } else if let games = engine.selectedMoltenVK?.catalogue?.games {
            note = "For " + games.components(separatedBy: " · ").formatted(.list(type: .and))
        }
        let next = engine.selectedMoltenVK.map { "MoltenVK \($0.version ?? $0.displayName)" } ?? engine.selectedKosmicKrisp?.displayName
        return detailLine(now: engine.installedVulkan, next: next, note: note, purpose: "The driver for Vulkan games and DXVK")
    }

    private var error: String? {
        if case .failed(let text) = engine.vulkanStatus { return text }
        return nil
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
