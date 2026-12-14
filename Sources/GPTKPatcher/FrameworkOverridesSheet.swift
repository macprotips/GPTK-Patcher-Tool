import SwiftUI

struct FrameworkOverridesSheet: View {
    @Bindable var engine: PatchEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("D3DMetal Framework Overrides").font(.headline)
            Text("These settings can load a different toolkit from the one bundled with CrossOver. Reset only the settings you want to remove. Each reset keeps a backup.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(engine.frameworkOverrides) { entry in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(entry.label).fontWeight(.medium)
                            if entry.versionSelection {
                                Text("CX_GRAPHICS_BACKEND_VERSION=3").font(.caption.monospaced())
                                Text("Intel bottles can load GPTK 3. ARM64 bottles may fall back to Wine. Check Graphics in CrossOver if you want GPTK 4. This setting will be preserved.")
                                    .fixedSize(horizontal: false, vertical: true)
                                if let path = entry.config?.path {
                                    Text(path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            } else {
                                pathControls(entry)
                            }
                        }
                        Divider()
                    }
                    if let message = engine.frameworkResetMessage {
                        Text(message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    if let error = engine.frameworkScanError { Text(error).foregroundStyle(.red) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Refresh", action: engine.refreshFrameworkOverrides).disabled(engine.isBusy)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).disabled(engine.isBusy)
            }
        }
        .padding(24)
        .frame(width: 560, height: 420)
        .interactiveDismissDisabled(engine.isBusy)
    }

    @ViewBuilder private func pathControls(_ entry: D3DMetalOverrides.Entry) -> some View {
        if let arch = entry.wineArch, arch == "arm64" || arch == "win64" {
            Text(arch == "arm64" ? "ARM64 bottle" : "Intel bottle").font(.caption).foregroundStyle(.secondary)
        }
        if let warning = entry.compatibilityWarning {
            Text(warning).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        Text(entry.value.isEmpty ? "Empty framework path" : entry.value)
            .font(.caption.monospaced()).textSelection(.enabled)
        if let config = entry.config {
            Text(config.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            if entry.canKeep {
                Toggle("Keep this path even if it bypasses the new toolkit", isOn: Binding(
                    get: { engine.keptOverrides.contains(entry) },
                    set: { keep in
                        if keep { engine.keptOverrides.insert(entry) }
                        else { engine.keptOverrides.remove(entry) }
                    }
                )).disabled(engine.isBusy)
            }
            if entry.bottle?.managed == true {
                Text("Managed bottle. Ask the administrator to change this path.").font(.caption)
            } else if config == engine.crossOver?.globalConfig && engine.mode == .copy {
                Text("Duplicate mode protects the original. Select Patch Existing to edit app defaults.").font(.caption)
            } else {
                if config == engine.crossOver?.globalConfig {
                    Text("Removing this setting modifies and locally signs the selected app.").foregroundStyle(.orange)
                }
                Button("Remove This Override") { engine.resetFrameworkOverride(entry) }
                    .disabled(engine.isBusy || engine.keptOverrides.contains(entry))
            }
        } else {
            Text("Remove D3DMETAL_FRAMEWORK_PATH from the launch environment, then reopen this app.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
