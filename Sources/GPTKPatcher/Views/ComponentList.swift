import SwiftUI
import UniformTypeIdentifiers

struct ComponentList: View {
    @Bindable var engine: PatchEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                ToolkitRow(engine: engine)
                divider
                DXMTRow(engine: engine)
                divider
                DXVKRow(engine: engine)
                divider
                KosmicKrispRow(engine: engine)
            }
            .modifier(BoxChrome())
            .disabled(engine.isBusy)

            if let issue = engine.graphicsBlocker {
                CaptionWarning("Can’t patch. \(issue)", tint: .red).textSelection(.enabled)
            } else if let warning = engine.graphicsWarning {
                CaptionWarning(warning).textSelection(.enabled)
            }
            fileError("Game Porting Toolkit", engine.toolkitStatus, dismiss: engine.dismissToolkitError)
            fileError("DXMT", engine.dxmtStatus, dismiss: engine.dismissDXMTError)
            fileError("DXVK", engine.dxvkStatus, dismiss: engine.dismissDXVKError)
            fileError("KosmicKrisp", engine.vulkanStatus, dismiss: engine.dismissVulkanError)
        }
    }

    private var divider: some View {
        Divider().padding(.leading, RowMetrics.textInset).padding(.trailing, RowMetrics.padding)
    }

    @ViewBuilder private func fileError(_ layer: String, _ status: DropStatus, dismiss: @escaping () -> Void) -> some View {
        if case .failed(let error) = status {
            HStack(alignment: .firstTextBaseline) {
                CaptionWarning("\(layer): \(error)", tint: .red).textSelection(.enabled)
                Spacer(minLength: 8)
                Button("Dismiss", action: dismiss).controlSize(.small)
            }
        }
    }
}

private struct ComponentRow<Choices: View>: View {
    let name: String
    var beta = false
    var glyphText: String?
    var glyphSymbol: String?
    let choice: String?
    let detail: String
    var importing = false
    let hasBuilds: Bool
    let addTitle: String
    let onAdd: () -> Void
    @ViewBuilder let choices: () -> Choices

    var body: some View {
        FormRow(onTap: onAdd, hint: "Add a \(name) build") {
            HStack(spacing: RowMetrics.iconGap) {
                TileGlyph(text: glyphText, symbol: glyphSymbol, active: choice != nil, size: RowMetrics.iconSize)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(name).font(.body.weight(.medium))
                        if beta { BetaTag() }
                    }
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } trailing: {
            if importing {
                ProgressView().controlSize(.small).accessibilityLabel("Adding to the library")
            } else if hasBuilds {
                Menu {
                    choices()
                } label: {
                    Text(choice?.shortened() ?? "Unchanged")
                }
                .fixedSize()
                .help(choice ?? "Choose a \(name) build, or add one")
                .accessibilityLabel(name)
                .accessibilityValue(choice ?? "Unchanged")
            } else {
                Button(addTitle, action: onAdd)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
        .accessibilityValue(choice ?? "Unchanged")
    }
}

/// Show the installed and selected versions together, including builds that share a version.
private func detailLine(now: String?, next: String? = nil, installed: Bool? = nil, note: String? = nil, purpose: String) -> String {
    var change: String?
    switch (now, next) {
    case let (now?, next?) where installed ?? (now == next): change = "Current \(now) · Already installed"
    case let (now?, next?) where now == next: change = "Current \(now) · Different build"
    case let (now?, next?): change = "Current \(now) → \(next)"
    case let (now?, nil): change = "Current \(now)"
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

private struct ToolkitRow: View {
    @Bindable var engine: PatchEngine

    var body: some View {
        ComponentRow(name: "Game Porting Toolkit", glyphSymbol: "gamecontroller.fill",
                     choice: engine.selectedToolkit?.displayName, detail: detail,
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
            if engine.toolkitIsOlder { notes.append("Older version") }
            else if let os = kit.requiredOS { notes.append("macOS \(os)+") }
        }
        return detailLine(now: current, next: next, note: notes.isEmpty ? nil : notes.joined(separator: " · "),
                          purpose: "Apple's D3DMetal, for DirectX 11 and 12")
    }

    private func add() {
        if let url = openPanel("Choose a Game Porting Toolkit disk image, or the .zip it came in", types: [.diskImage, .zip]) { engine.route(url) }
    }
}

private struct DXMTRow: View {
    @Bindable var engine: PatchEngine

    var body: some View {
        ComponentRow(name: "DXMT", beta: true, glyphText: "DX\nMT",
                     choice: engine.selectedDXMT?.displayName,
                     detail: engine.dxmtBuilds.isEmpty && engine.installedDXMT == nil ? "Drop a DXMT release here"
                         : detailLine(now: engine.installedDXMT, next: engine.selectedDXMT?.version,
                                      note: engine.dxmtBuilds.isEmpty ? "Drop a DXMT release here" : engine.dxmtIsOlder ? "Older version" : nil, purpose: "DirectX 10 and 11 on Metal"),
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

private struct DXVKRow: View {
    @Bindable var engine: PatchEngine

    var body: some View {
        ComponentRow(name: "DXVK", beta: true, glyphText: "DX\nVK",
                     choice: engine.selectedDXVK?.menuTitle, detail: detail,
                     importing: engine.importingDXVK != nil,
                     hasBuilds: !engine.dxvkBuilds.isEmpty, addTitle: "Add DXVK Release…", onAdd: add) {
            Picker("DXVK", selection: Binding(get: { engine.selectedDXVK },
                                              set: { if let b = $0 { engine.selectDXVK(b) } else { engine.clearDXVK() } })) {
                Text("Unchanged").tag(DXVKBuild?.none)
                ForEach(engine.dxvkBuilds) { Text($0.menuTitle).tag(Optional($0)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Add DXVK Release…", action: add)
            if let build = engine.selectedDXVK {
                Button("Remove \(build.menuTitle) from Library", role: .destructive) { engine.removeDXVK(build) }
            }
        }
    }

    private var detail: String {
        if engine.dxvkBuilds.isEmpty, engine.installedDXVK == nil { return "Drop a DXVK release here" }
        var notes: [String] = []
        if engine.dxvkBuilds.isEmpty { notes.append("Drop a DXVK release here") }
        if engine.crossOver?.hasARM64Wine == true {
            let current = engine.dxvkBuilds.first { $0.name == engine.installedDXVKBuild }
            if let build = engine.selectedDXVK ?? current, build.arm64Files == nil,
               engine.selectedDXVK != nil || engine.installedDXVKARM64Files.isEmpty {
                notes.append("Reimport a release with ARM64X for 64-bit games in ARM64 bottles")
            } else if let build = engine.selectedDXVK, build.arm64Files?.isEmpty == true {
                let has32 = FileManager.default.isDirectory(build.path.appendingPathComponent("i386-windows"))
                notes.append(has32 ? "ARM64 bottles use this build for 32-bit games only" : "Intel bottles only")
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

private struct KosmicKrispRow: View {
    @Bindable var engine: PatchEngine

    private enum Choice: Hashable {
        case unchanged, remove, build(KosmicKrispBuild)
    }

    var body: some View {
        ComponentRow(name: "KosmicKrisp", beta: true, glyphText: "KK",
                     choice: engine.removingKosmicKrisp ? "Remove" : engine.selectedKosmicKrisp?.displayName,
                     detail: detail, importing: engine.importingVulkan != nil,
                     hasBuilds: true, addTitle: "Add KosmicKrisp Build…", onAdd: add) {
            Picker("KosmicKrisp", selection: selection) {
                Text("Unchanged").tag(Choice.unchanged)
                ForEach(engine.kosmicKrispBuilds) { Text($0.menuTitle).tag(Choice.build($0)) }
                if engine.canRemoveKosmicKrisp {
                    Text("Remove KosmicKrisp").tag(Choice.remove)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            if KosmicKrispLibrary.isSupported {
                Divider()
                Button("Add KosmicKrisp Build…", action: add)
                if let build = engine.selectedKosmicKrisp {
                    Button("Remove \(build.displayName) from Library", role: .destructive) { engine.removeKosmicKrisp(build) }
                }
            }
        }
        .disabled(!KosmicKrispLibrary.isSupported && !engine.canRemoveKosmicKrisp)
    }

    private var detail: String {
        if engine.removingKosmicKrisp { return "Switch back to the existing MoltenVK driver" }
        if !KosmicKrispLibrary.isSupported { return "Requires macOS 26 or later" }
        let drivers = engine.selectedKosmicKrisp.map { Set($0.architectures) } ?? engine.installedDrivers
        var notes: [String] = []
        if engine.crossOver?.hasARM64Wine == true {
            if drivers == ["arm64"] { notes.append("ARM64 bottles only") }
            if drivers == ["x86_64"] { notes.append("Intel bottles only") }
        }
        if engine.forNotProton && !drivers.isEmpty { notes.append("Enable per game") }
        return detailLine(now: engine.installedVulkan, next: engine.selectedKosmicKrisp?.displayName,
                          installed: engine.vulkanIsInstalled, note: notes.isEmpty ? nil : notes.joined(separator: " · "),
                          purpose: "Optional driver for Vulkan and DXVK")
    }

    private var selection: Binding<Choice> {
        Binding(get: {
            if engine.removingKosmicKrisp { return .remove }
            return engine.selectedKosmicKrisp.map(Choice.build) ?? .unchanged
        }, set: { choice in
            switch choice {
            case .build(let build): engine.selectKosmicKrisp(build)
            case .remove: engine.chooseKosmicKrispRemoval()
            case .unchanged: engine.clearVulkan()
            }
        })
    }

    private func add() {
        guard KosmicKrispLibrary.isSupported,
              let url = openPanel("Choose a KosmicKrisp archive, folder or libvulkan_kosmickrisp.dylib", folders: true) else { return }
        guard PatchEngine.kind(of: url) == .kosmicKrisp else {
            engine.vulkanStatus = .failed("Choose a KosmicKrisp build.")
            return
        }
        engine.route(url)
    }
}
