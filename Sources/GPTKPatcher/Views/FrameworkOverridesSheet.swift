import SwiftUI

struct FrameworkOverridesSheet: View {
    @Bindable var engine: PatchEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Custom D3DMetal Paths").font(.headline)
            Text("These settings make games load D3DMetal from somewhere other than CrossOver. Removing one keeps a backup of the file it was in.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(engine.frameworkOverrides) { entry in
                        if entry.id != engine.frameworkOverrides.first?.id { Divider() }
                        VStack(alignment: .leading, spacing: 6) {
                            Text(entry.steamAppID.flatMap { id in engine.steamGames.first { $0.id == id }?.name } ?? entry.label).fontWeight(.medium)
                            if entry.versionSelection {
                                Text("Set in CrossOver's Graphics settings. Intel bottles use GPTK 3, and ARM64 bottles may use Wine's own graphics instead. Change it there to use the patched toolkit.")
                                    .fixedSize(horizontal: false, vertical: true)
                                if let path = entry.config?.path {
                                    Text(path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            } else {
                                pathControls(entry)
                            }
                        }
                    }
                    if engine.frameworkOverrides.isEmpty, engine.frameworkScanError == nil {
                        Text("No custom paths left.").foregroundStyle(.secondary)
                    }
                    if let message = engine.frameworkResetMessage {
                        Text(message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    if let error = engine.frameworkScanError { CaptionWarning(error, tint: .red) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 360)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Check Again", action: engine.refreshFrameworkOverrides).disabled(engine.isBusy)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).disabled(engine.isBusy)
            }
        }
        .padding(24)
        .frame(width: 560)
        .interactiveDismissDisabled(engine.isBusy)
    }

    @ViewBuilder private func pathControls(_ entry: D3DMetalOverrides.Entry) -> some View {
        if let arch = entry.wineArch, arch == "arm64" || arch == "win64" {
            Text(arch == "arm64" ? "ARM64 bottle" : "Intel bottle").font(.caption).foregroundStyle(.secondary)
        }
        if let warning = entry.compatibilityWarning {
            CaptionWarning(warning)
        }
        Text(entry.value.isEmpty ? "Empty path" : entry.value)
            .font(.caption.monospaced()).textSelection(.enabled)
        if let config = entry.config {
            Text(config.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            if entry.canKeep {
                Toggle("Keep this path for the next patch", isOn: Binding(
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
                Text("Duplicate leaves this CrossOver as it is. Choose Patch Existing to remove the path.").font(.caption)
            } else {
                if config == engine.crossOver?.globalConfig {
                    CaptionWarning("Removing this changes the CrossOver you chose and signs it again on this Mac.")
                }
                Button("Remove This Path") { engine.resetFrameworkOverride(entry) }
                    .disabled(engine.isBusy || engine.keptOverrides.contains(entry))
            }
        } else {
            Text("Remove D3DMETAL_FRAMEWORK_PATH from the launch environment, then reopen this app.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
