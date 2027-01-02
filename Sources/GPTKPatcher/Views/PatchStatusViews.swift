import SwiftUI

struct PatchProgressView: View {
    let engine: PatchEngine
    let current: PatchStep
    let margin: CGFloat
    @Binding var showLog: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(engine.isCancelling ? "Cancelling and restoring files…" : engine.forNotProton ? "Patching NotProton…" : "Patching CrossOver…")
                .font(.headline)
                .padding(.bottom, 20)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(PatchStep.allCases, id: \.self) { step in
                    HStack(spacing: 10) {
                        Group {
                            if step.rawValue < current.rawValue {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            } else if step == current {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "circle").foregroundStyle(.quaternary)
                            }
                        }
                        .frame(width: 18, height: 18)
                        Text(step.title(for: engine.mode))
                            .foregroundStyle(step.rawValue <= current.rawValue ? .primary : .secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(step.rawValue < current.rawValue ? "done" : step == current ? "in progress" : "pending")
                }
            }
            Footer(margin: margin) {
                Text(engine.logLines.last ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Details…") { showLog = true }
                Button("Cancel", action: engine.cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(engine.isCancelling)
            }
        }
    }
}

struct PatchSuccessView: View {
    let engine: PatchEngine
    let url: URL
    let margin: CGFloat
    @Binding var showLog: Bool
    @State private var showGraphicsSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // CrossOver is patched, but NotProton's games use its own copy.
            let behind = engine.forNotProton && engine.notProtonIsBehind
            let updating = engine.forNotProton && engine.notProtonUpdating
            ResultHeader(symbol: updating ? "arrow.triangle.2.circlepath" : behind ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                         tint: updating ? .secondary : behind ? .orange : .green,
                         title: updating ? "Updating NotProton…" : behind ? "NotProton isn't updated yet"
                             : engine.forNotProton ? "NotProton patched successfully" : "CrossOver patched successfully",
                         detail: successDetail)
                .padding(.bottom, 30)

            patchedAppBox

            if engine.forNotProton, !behind, !updating, engine.selectedKosmicKrisp != nil {
                KosmicKrispSetupNote(engine: engine).padding(.top, 20)
            }

            Footer(margin: margin) {
                Button("Details…") { showLog = true }
                Spacer()
                if !behind, !updating, engine.offersKosmicKrisp { KosmicKrispButton(engine: engine) }
                if engine.forNotProton, !behind, !updating { D3DMetalOptionsButton(engine: engine) }
                nextButton
                Button("Done", action: engine.reset)
                    .keyboardShortcut(.cancelAction)
                    .disabled(engine.isBusy)
            }
        }
    }

    private var patchedAppBox: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                AppIcon(app: url, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(url.deletingPathExtension().lastPathComponent)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(url.deletingLastPathComponent().tildePath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 8)
                if let app = engine.finishedCrossOver {
                    Button("Graphics Settings…", systemImage: "gearshape") { showGraphicsSettings.toggle() }
                        .help("Set the frame rate cap, Metal Performance HUD and Metal 4")
                        .popover(isPresented: $showGraphicsSettings, arrowEdge: .top) {
                            PatchedAppSettings(app: app)
                        }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            ForEach(PatchedAppRegistry.components(at: url), id: \.name) { item in
                Divider().padding(.leading, 14)
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.green)
                    Text(item.name)
                    Spacer(minLength: 12)
                    Text(item.detail)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(.subheadline)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .accessibilityElement(children: .combine)
            }
        }
        .modifier(BoxChrome())
    }

    @ViewBuilder private var nextButton: some View {
        if engine.notProtonUpdating {
            ProgressView().controlSize(.small)
        } else if engine.notProtonIsBehind {
            Button("Try Again", action: engine.updateNotProton)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
        } else if engine.forNotProton {
            if let steam = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Steam.bundleIdentifier) {
                Button("Open Steam") { NSWorkspace.shared.open(steam) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        } else {
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Open CrossOver") { NSWorkspace.shared.open(url) }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
        }
    }

    private var successDetail: String {
        guard engine.forNotProton else {
            return engine.mode == .copy
                ? "Open it like any other app. Your original CrossOver was not changed."
                : "The original files are kept inside CrossOver."
        }
        if engine.notProtonUpdating { return "CrossOver is patched. Copying the changes to NotProton." }
        if engine.notProtonIsBehind {
            return engine.notProtonUpdateError ?? "NotProton's copy has not been updated yet."
        }
        return "NotProton's copy is updated. Games use it from their next launch."
    }
}

struct PatchFailureView: View {
    let engine: PatchEngine
    let failure: Failure
    let margin: CGFloat
    @Binding var showLog: Bool
    @State private var confirmQuit = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ResultHeader(symbol: "exclamationmark.triangle.fill", tint: .orange, title: failure.title, detail: nil)
                .padding(.bottom, 16)
            ScrollView {
                Text(failure.message)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 150)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 44)
            Footer(margin: margin) {
                Button("Details…") { showLog = true }
                Spacer()
                if failure.needsPermission {
                    Button("Open Privacy Settings", action: PatchEngine.openAppManagementSettings)
                }
                if !failure.canQuit {
                    Button("Try Again", action: engine.retry)
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                } else if engine.isQuittingCrossOver {
                    ProgressView().controlSize(.small)
                    Text("Quitting…").foregroundStyle(.secondary)
                } else {
                    Button("Try Again", action: engine.retry)
                    Button("Quit All and Patch") { confirmQuit = true }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .confirmationDialog("Quit \(engine.crossOver?.url.lastPathComponent ?? "CrossOver") and its Wine processes?", isPresented: $confirmQuit, titleVisibility: .visible) {
                            Button("Quit All and Patch", role: .destructive, action: engine.quitCrossOverAndPatch)
                        } message: {
                            Text("Windows Steam and games running from this copy will close. Programs that stay open will be forced to quit. Unsaved progress will be lost.")
                        }
                }
            }
        }
    }
}
