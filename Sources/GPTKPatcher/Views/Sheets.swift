import SwiftUI

struct WhatChangesPopover: View {
    let mode: PatchMode
    var forNotProton = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What patching does").font(.headline)
            if forNotProton {
                notProton
            } else {
                crossOver
            }
            Text("A patched CrossOver is not supported by CodeWeavers.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 380)
    }

    @ViewBuilder private var notProton: some View {
        bullet("Patches the CrossOver NotProton copies from, then updates NotProton's own copy and keeps NotProton's changes there.")
        bullet("Replaces D3DMetal with the toolkit's, keeping the original.")
        bullet("Replaces DXMT, DXVK or MoltenVK when you choose a build, keeping the original. MoltenVK games get the launch options they need, and Steam restarts first, with your OK, if it is open.")
        bullet("Adds KosmicKrisp when you choose it. Turn it on for each game with the KosmicKrisp button.")
        bullet("Adds the file DLSS games look for. Turn DLSS on per game in NotProton's panel in Steam.")
        bullet("Signs the patched app so macOS opens it.")
        bullet("On NotProton's ARM64 versions, D3DMetal needs NotProton 1.3.1 or later and GPTK 4 beta 4 or later.")
        bullet("Choose the graphics backend in NotProton for each game. CrossOver's bottle settings don't apply there.")
    }

    @ViewBuilder private var crossOver: some View {
        if mode == .copy {
            bullet("Makes a copy of CrossOver.app. On APFS it takes almost no extra space.")
        } else {
            bullet("Patches CrossOver.app in place.")
        }
        bullet("Replaces D3DMetal with the toolkit's, keeping the original.")
        bullet("Adds the file DLSS games look for when the toolkit provides MetalFX. Your CrossOver DLSS settings stay as they are.")
        bullet("Replaces MoltenVK, DXMT or DXVK when you choose a build, keeping the original. MoltenVK games get the settings they need.")
        bullet("Adds KosmicKrisp instead of MoltenVK when you choose it. Every Vulkan and DXVK game then uses it, and choosing MoltenVK again takes it out.")
        bullet("Signs the patched app so macOS opens it.")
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
            // Opens on the newest line and follows it.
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

/// Shown once. What Changes keeps the same information.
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
                    Button("Continue") { onContinue(); dismiss() }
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
