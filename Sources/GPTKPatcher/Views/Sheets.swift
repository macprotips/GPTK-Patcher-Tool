import SwiftUI

struct WhatChangesPopover: View {
    let engine: PatchEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What patching does").font(.headline)
            if engine.hasSomethingToInstall {
                ForEach(changes, id: \.self) { bullet($0) }
                Text("A patched CrossOver is not supported by CodeWeavers.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            } else {
                Text("Choose a graphics layer to see what will change.").font(.callout)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    var changes: [String] {
        guard engine.hasSomethingToInstall else { return [] }
        var items: [String] = []
        if engine.forNotProton {
            items.append("Patches CrossOver in place, then updates NotProton’s copy and preserves its customizations.")
        } else {
            items.append(engine.mode == .copy
                ? "Creates a patched copy and leaves the original CrossOver unchanged."
                : "Patches the selected CrossOver in place.")
        }
        if let toolkit = engine.selectedToolkit {
            items.append("Installs D3DMetal from \(toolkit.displayName) and keeps the original.")
            let providesDLSS = ["x86_64", "aarch64"].contains { arch in
                FileSafety.exists(toolkit.lib.appendingPathComponent("wine/\(arch)-windows/nvngx-on-metalfx.dll"))
            }
            if providesDLSS {
                items.append(engine.forNotProton
                    ? "Includes the MetalFX files for DLSS. Enable DLSS per game in NotProton."
                    : "Includes the MetalFX files for DLSS. CrossOver controls whether DLSS is enabled.")
            }
        }
        if let dxmt = engine.selectedDXMT {
            items.append("Installs \(dxmt.displayName) and keeps the original DXMT files.")
        }
        if let dxvk = engine.selectedDXVK {
            items.append("Installs \(dxvk.displayName) and keeps the original DXVK files.")
        }
        if engine.removingKosmicKrisp {
            items.append("Removes KosmicKrisp and switches back to MoltenVK.")
        } else if let driver = engine.selectedKosmicKrisp {
            items.append("Installs \(driver.displayName) alongside MoltenVK. " + (engine.forNotProton
                ? "Enable it per game in NotProton."
                : "Supported bottles use KosmicKrisp. Other bottles keep using MoltenVK."))
        }
        items.append("Signs the patched app locally.")
        return items
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•").foregroundStyle(.secondary)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct LogSheet: View {
    let lines: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Details").font(.headline)
            ScrollView {
                Text(lines.joined(separator: "\n"))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: 240, alignment: .topLeading)
            }
            .defaultScrollAnchor(.bottom)
            .frame(height: 240)
            .modifier(BoxChrome())
            HStack {
                CopyButton(text: lines.joined(separator: "\n"))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}

struct SupportNoticeSheet: View {
    let onContinue: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                Text("Before You Begin")
                    .font(.title3.weight(.semibold))
                Text("CodeWeavers does not support a patched CrossOver.")
                Text("Patching can break games. Don't report those problems to CodeWeavers or the NotProton developers.")
                Text("To reset NotProton, use Remove Everything in the NotProton app, then set it up again.")
                HStack {
                    Spacer()
                    Button("Quit") { NSApp.terminate(nil) }
                    Button("Continue") {
                        onContinue()
                        dismiss()
                    }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                }
                .padding(.top, 14)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 28)
        .padding(.bottom, 24)
        .padding(.horizontal, 28)
        .frame(width: 480)
        .interactiveDismissDisabled()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Before you begin")
    }
}
