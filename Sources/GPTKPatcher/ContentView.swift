import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var engine = PatchEngine.shared
    var loadsData = true
    @State private var contentHeight: CGFloat = 0
    @State private var showLog = false
    @State private var confirmQuit = false
    @State private var showWhatChanges = false
    @State private var showSupportNotice = false
    @State private var showFrameworkOverrides = false
    /// GPTK 3 selections the user has seen. CrossOver set them on purpose, so they are only mentioned once.
    @AppStorage("seenGPTK3Selections") private var seenGPTK3Selections = ""
    @State private var windowTargeted = false
    @AppStorage("acknowledgedSupportNotice2") private var acknowledgedSupportNotice = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let width: CGFloat = 720
    private let margin: CGFloat = 36

    private var page: some View {
        VStack(alignment: .leading, spacing: 0) {
            if engine.destination == nil {
                ChoiceView(engine: engine)
            } else {
                header
                    .padding(.bottom, 24)
                Group {
                    switch engine.phase {
                    case .idle, .cancelled: form
                    case .running(let step): progress(step)
                    case .done(let url): success(url)
                    case .failed(let failure): failed(failure)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: engine.phase)
            }
        }
        .padding(.horizontal, margin)
        // The title bar's strip is already above this, so the header starts just under the
        // window buttons. The launch question is centred in the window and keeps its own.
        .padding(.top, engine.destination == nil ? 34 : 8)
        // A screen with a footer ends on its buttons, which sit closer to the edge.
        .padding(.bottom, engine.destination == nil ? 32 : 24)
        .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        ScrollView(.vertical) {
            page
                .background(GeometryReader { proxy in
                    Color.clear.onChange(of: proxy.size.height, initial: true) { _, height in contentHeight = height }
                })
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: width)
        // A file dropped anywhere in the window goes where it belongs, judged by what is in it.
        .dropDestination(for: URL.self) { urls, _ in
            engine.receive(urls) > 0
        } isTargeted: { windowTargeted = $0 }
        .overlay {
            if windowTargeted && !engine.isBusy {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .background {
            WindowConfigurator(contentHeight: contentHeight, width: width)
            if loadsData {
                PasteCatcher { engine.pasteFromPasteboard() }
            }
        }
        // Coming back from System Settings or NotProton is when things may have changed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if loadsData { engine.windowBecameActive() }
        }
        .onChange(of: engine.destination) { if loadsData { engine.selectDefaultCrossOver() } }
        .alert("Install an older version of GPTK?", isPresented: Binding(
            get: { engine.pendingDowngrade != nil },
            set: { if !$0 { engine.pendingDowngrade = nil } }
        ), presenting: engine.pendingDowngrade) { review in
            Button("Cancel", role: .cancel) { engine.pendingDowngrade = nil }
            Button("Downgrade Anyway", role: .destructive) { engine.confirmDowngrade(review) }
        } message: { review in
            Text(review.message)
        }
        .sheet(isPresented: $showLog) { LogSheet(lines: engine.logLines) }
        .sheet(isPresented: $showFrameworkOverrides) { FrameworkOverridesSheet(engine: engine) }
        .sheet(isPresented: $showSupportNotice) { SupportNoticeSheet { acknowledgedSupportNotice = true } }
        .onAppear {
            guard loadsData else { return }
            NSApp.activate(ignoringOtherApps: true)
            engine.refreshToolkits()
            engine.refreshDXMT()
            engine.refreshDXVK()
            engine.refreshMoltenVK()
            engine.refreshKosmicKrisp()
            engine.refreshNotProton()
            engine.selectNotProtonsCrossOver()
            engine.selectDefaultCrossOver()
            engine.refreshPatchedApps()
            DebugHooks.apply(to: engine)
        }

        .task {
            guard loadsData else { return }
            // Presented after the window is on screen; a sheet requested earlier can be dropped.
            try? await Task.sleep(for: .milliseconds(250))
            if !acknowledgedSupportNotice { showSupportNotice = true }
        }
    }

    // MARK: Header

    private var header: some View {
        // The sections below say what is being patched, so the title stands alone.
        HStack(alignment: .center, spacing: 8) {
            if let back = backAction {
                BackButton(action: back)
                    .disabled(engine.isBusy)
            }
            Text("GPTK Patcher Tool")
                .font(.title2.weight(.semibold))
            Spacer(minLength: 16)
            // What is being patched, and the way back to choosing it.
            if isChoosing {
                Button(engine.forNotProton ? "Patching NotProton" : "Patching CrossOver") { engine.destination = nil }
                    .buttonStyle(.link)
                    .disabled(engine.isBusy)
                    .help("Choose between CrossOver and NotProton")
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// Where the back arrow goes: from the form to the question, and from a result to the form.
    /// None while a patch runs, which has its own Cancel.
    private var backAction: (() -> Void)? {
        switch engine.phase {
        case .idle, .cancelled: return { engine.destination = nil }
        case .done, .failed: return engine.reset
        case .running: return nil
        }
    }


    /// The form is on screen: idle, or back from a cancelled patch.
    private var isChoosing: Bool {
        switch engine.phase {
        case .idle, .cancelled: return true
        default: return false
        }
    }

    private var importingWhat: String {
        engine.importingDXMT != nil ? "DXMT" : engine.importingDXVK != nil ? "DXVK"
            : engine.importingVulkan != nil ? "the Vulkan build" : "the toolkit"
    }

    private var hasNotices: Bool {
        return (engine.forNotProton && (engine.notProtonIsBehind || engine.notProtonUpdating))
            || engine.crossOverInstructions != nil || engine.isImporting || engine.phase == .cancelled
            || engine.unpacking != nil || engine.unpackError != nil
            || !pathOverrides.isEmpty || !unseenGPTK3Selections.isEmpty || engine.frameworkScanError != nil
    }

    private var pathOverrides: [D3DMetalOverrides.Entry] { engine.frameworkOverrides.filter { !$0.versionSelection } }
    private var unseenGPTK3Selections: [String] {
        let seen = Set(seenGPTK3Selections.split(separator: "\n").map(String.init))
        return engine.frameworkOverrides.filter { $0.versionSelection && !seen.contains($0.id) }.map(\.id)
    }

    /// What affects the whole patch, under the components, most pressing first. Anything about
    /// one component is shown on its row instead.

    @ViewBuilder private var notices: some View {
        let stack = VStack(spacing: 8) {
            if !pathOverrides.isEmpty {
                Notice(.warning, (pathOverrides.contains { $0.compatibilityWarning != nil }
                       ? "A bottle loads D3DMetal from its own path, which may fail after switching it to ARM64 or Intel."
                       : "A bottle or game loads D3DMetal from its own path, not the one you patch in.")
                       + (engine.overrideBlocksPatch ? " Review it to continue." : "")) {
                    Button("Review…") { engine.frameworkResetMessage = nil; showFrameworkOverrides = true }
                }
            } else if !unseenGPTK3Selections.isEmpty {
                Notice(.info, "A bottle is set to use GPTK 3 in CrossOver's Graphics settings, so it won't use the toolkit you patch in.") {
                    Button("OK") {
                        seenGPTK3Selections = (seenGPTK3Selections.split(separator: "\n").map(String.init) + unseenGPTK3Selections)
                            .joined(separator: "\n")
                    }
                }
            } else if let error = engine.frameworkScanError {
                Notice(.warning, error) {
                    Button("Check Again", action: engine.refreshFrameworkOverrides)
                }
            }
            if let zip = engine.unpacking {
                Notice(.info, "Unpacking \(zip.lastPathComponent)…", symbol: "doc.zipper")
            } else if let error = engine.unpackError {
                Notice(.warning, error) {
                    Button("Dismiss") { engine.unpackError = nil }
                }
            }
            if engine.phase == .cancelled {
                Notice(.info, "Patch cancelled. Nothing was changed.", symbol: "xmark.circle.fill") {
                    Button("Details…") { showLog = true }
                }
            }
            if engine.forNotProton, engine.notProtonUpdating {
                Notice(.info, "Updating NotProton's copy…", symbol: "arrow.triangle.2.circlepath")
            } else if engine.forNotProton, engine.notProtonIsBehind {
                Notice(.warning, engine.notProtonUpdateError ?? "This CrossOver is patched, but NotProton's copy is not yet.") {
                    Button("Update NotProton", action: engine.updateNotProton)
                }
            }
            if let instructions = engine.crossOverInstructions {
                Notice(.warning, instructions)
            }
            if engine.isImporting {
                Notice(.info, engine.isCancelling ? "Cancelling import…" : "Adding \(importingWhat) to the library…", symbol: "arrow.down.circle.fill") {
                    Button("Cancel Import", action: engine.cancel).disabled(engine.isCancelling)
                }
            }
        }
        if hasNotices { stack.padding(.top, 20) }
    }

    // MARK: Idle form

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            CrossOverSection(engine: engine, destination: destinationText, chooseFolder: chooseFolder)
            // Under the Mode switch that causes it.
            if engine.needsAppManagement {
                Notice(.warning, "Allow GPTK Patcher Tool in Privacy & Security > App Management so it can change \(engine.crossOverURL?.deletingPathExtension().lastPathComponent ?? "CrossOver").",
                       symbol: "lock.fill") {
                    Button("Open Privacy Settings", action: PatchEngine.openAppManagementSettings)
                }
                .padding(.top, 12)
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionLabel("Graphics Layers")
                ComponentList(engine: engine)
                if engine.crossOver != nil, !engine.hasSomethingToInstall {
                    Text("Choose at least one to patch.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 24)

            notices

            if !engine.forNotProton, !engine.patchedApps.isEmpty {
                patchedList.padding(.top, 24)
            }

            actionBar
        }
    }

    /// True once the copy this patch will make has a real name.
    private var showsPlannedOutput: Bool {
        engine.mode == .copy && engine.crossOver != nil && engine.hasSomethingToInstall
    }

    private var patchedList: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Already Patched Versions")
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(engine.patchedApps.enumerated()), id: \.element.id) { index, app in
                        if index > 0 { Divider().padding(.leading, RowMetrics.textInset) }
                        PatchedAppRow(app: app, onForget: {
                            PatchedAppRegistry.forget(app.url)
                            engine.refreshPatchedApps()
                        })
                    }
                }
            }
            .frame(height: CGFloat(min(engine.patchedApps.count, hasNotices ? 1 : 3)) * 53)
            .modifier(BoxChrome())
        }
    }

    private var destinationText: String {
        let url = showsPlannedOutput ? engine.outputURL : engine.outputFolder
        return url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private var actionBar: some View {
        Footer(margin: margin) {
            whatChangesLink
            Spacer()
            if engine.offersKosmicKrisp { KosmicKrispButton(engine: engine) }
            if engine.forNotProton { D3DMetalOptionsButton(engine: engine) }
            Button(engine.forNotProton ? "Patch NotProton" : "Patch CrossOver", action: engine.patch)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!engine.isReady)
        }
    }

    private var whatChangesLink: some View {
        Button {
            showWhatChanges.toggle()
        } label: {
            HStack(spacing: 3) {
                Text("What changes?")
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
        }
        .buttonStyle(.link)
        .font(.callout)
        .popover(isPresented: $showWhatChanges, arrowEdge: .top) { WhatChangesPopover(mode: engine.mode, forNotProton: engine.forNotProton) }
    }

    // MARK: Running

    private func progress(_ current: PatchStep) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(engine.isCancelling ? "Cancelling and restoring files…" : engine.forNotProton ? "Patching NotProton…" : "Patching CrossOver…")
                .font(.headline)
                .padding(.bottom, 20)
            let sequence = PatchStep.sequence(for: engine.mode)
            let position = sequence.firstIndex(of: current) ?? 0
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(sequence.enumerated()), id: \.element.rawValue) { index, step in
                    HStack(spacing: 10) {
                        Group {
                            if index < position {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            } else if index == position {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "circle").foregroundStyle(.quaternary)
                            }
                        }
                        .frame(width: 18, height: 18)
                        Text(step.title(for: engine.mode))
                            .foregroundStyle(index <= position ? .primary : .secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(index < position ? "done" : index == position ? "in progress" : "pending")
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

    // MARK: Done

    private func success(_ url: URL) -> some View {
        let carried = PatchedAppRegistry.components(at: url)
        return VStack(alignment: .leading, spacing: 0) {
            ResultHeader(symbol: "checkmark.circle.fill", tint: .green,
                         title: engine.forNotProton ? "NotProton patched successfully" : "CrossOver patched successfully",
                         detail: successDetail(url))
                .padding(.bottom, 30)

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 38, height: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(url.deletingPathExtension().lastPathComponent)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(url.deletingLastPathComponent().path
                            .replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                ForEach(carried, id: \.name) { item in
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

            if let nextStep = engine.nextStep {
                Notice(.info, nextStep).padding(.top, 20)
            }
            if let build = engine.selectedMoltenVK?.catalogue {
                SetupNote(engine: engine, build: build).padding(.top, 20)
            }
            if engine.forNotProton, engine.selectedKosmicKrisp != nil {
                KosmicKrispSetupNote(engine: engine).padding(.top, 20)
            }

            Footer(margin: margin) {
                Button("Details…") { showLog = true }
                Spacer()
                if engine.offersKosmicKrisp { KosmicKrispButton(engine: engine) }
                if engine.forNotProton { D3DMetalOptionsButton(engine: engine) }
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
                Button("Done", action: engine.reset)
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func successDetail(_ url: URL) -> String {
        guard engine.forNotProton else {
            return engine.mode == .copy
                ? "Open it like any other app. Your original CrossOver was not changed."
                : "The original files are kept inside CrossOver."
        }
        if engine.notProtonUpdating { return "Updating NotProton's copy…" }
        if engine.notProtonIsBehind {
            return engine.notProtonUpdateError ?? "NotProton's copy has not been updated yet."
        }
        return "NotProton's copy is updated. Games use it from their next launch."
    }

    // MARK: Failed

    private func failed(_ failure: Failure) -> some View {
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
                    Button("Try Again", action: engine.reset)
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                } else if engine.isQuittingCrossOver {
                    ProgressView().controlSize(.small)
                    Text("Quitting…").foregroundStyle(.secondary)
                } else {
                    Button("Try Again", action: engine.reset)
                    Button("Quit All and Patch") { confirmQuit = true }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .confirmationDialog("Quit CrossOver and everything running from it?", isPresented: $confirmQuit) {
                            Button("Quit All and Patch", role: .destructive, action: engine.quitCrossOverAndPatch)
                        } message: {
                            Text("Unsaved progress in open games is lost.")
                        }
                }
            }
        }
    }

    // MARK: Helpers

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = engine.outputFolder
        panel.prompt = "Choose"
        panel.message = "Choose where to save the patched copy of CrossOver."
        if panel.runModal() == .OK, let url = panel.url { engine.outputFolder = url }
    }
}

// MARK: - Supporting views

/// The back arrow at the top left of a screen.
private struct BackButton: View {
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(hovering && isEnabled ? .primary : .secondary)
                .frame(width: 26, height: 26)
                .background(Color.primary.opacity(hovering && isEnabled ? 0.08 : 0),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .keyboardShortcut("[", modifiers: .command)
        .help("Back")
        .accessibilityLabel("Back")
    }
}

/// The outcome at the top of the result screens: a large icon, then what happened beside it.
private struct ResultHeader: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String?

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 30))
                .foregroundStyle(tint)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title3.weight(.semibold))
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
