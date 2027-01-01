import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var engine = PatchEngine.shared
    var loadsData = true
    @State private var contentHeight: CGFloat = 0
    @State private var showLog = false
    @AppStorage("patchedVersionsExpanded") private var patchedVersionsExpanded = false
    @State private var showWhatChanges = false
    @State private var showSupportNotice = false
    @State private var showFrameworkOverrides = false
    /// Bottles set to GPTK 3 that the user was already told about.
    @AppStorage("seenGPTK3Selections") private var seenGPTK3Selections = ""
    @State private var windowTargeted = false
    @AppStorage("acknowledgedSupportNotice2") private var acknowledgedSupportNotice = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let width: CGFloat = 720
    private let margin: CGFloat = 36
    private let actionSpacing: CGFloat = 18
    private let disclosureSpacing: CGFloat = 12

    private var showsPatchedList: Bool { !engine.forNotProton && !engine.patchedApps.isEmpty }

    private var bottomInset: CGFloat {
        if engine.destination == nil { return 32 }
        // Centre the collapsed disclosure between the divider and the window edge.
        if isChoosing && showsPatchedList && !patchedVersionsExpanded { return disclosureSpacing }
        return 24
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 0) {
            if engine.destination == nil {
                ChoiceView(engine: engine)
            } else {
                header
                    .padding(.bottom, isChoosing ? 20 : 24)
                    .id("patchHeader")
                if engine.permissionBlocksForm {
                    Notice(.warning, "Allow GPTK Patcher Tool in Privacy & Security > App Management so it can change \(engine.crossOverURL?.deletingPathExtension().lastPathComponent ?? "CrossOver").",
                           symbol: "lock.fill") {
                        Button("Open Privacy Settings", action: PatchEngine.openAppManagementSettings)
                    }
                    .padding(.bottom, 20)
                }
                Group {
                    switch engine.phase {
                    case .idle, .cancelled:
                        form
                            .disabled(engine.permissionBlocksForm)
                            .allowsHitTesting(!engine.permissionBlocksForm)
                            .saturation(engine.permissionBlocksForm ? 0 : 1)
                            .opacity(engine.permissionBlocksForm ? 0.55 : 1)
                    case .running(let step):
                        PatchProgressView(engine: engine, current: step, margin: margin, showLog: $showLog)
                    case .done(let url):
                        PatchSuccessView(engine: engine, url: url, margin: margin, showLog: $showLog)
                    case .failed(let failure):
                        PatchFailureView(engine: engine, failure: failure, margin: margin, showLog: $showLog)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: engine.phase)
            }
        }
        .padding(.horizontal, margin)
        .padding(.top, engine.destination == nil ? 34 : 8)
        .padding(.bottom, bottomInset)
        .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView(.vertical) {
                page
                    .background(GeometryReader { proxy in
                        Color.clear.onChange(of: proxy.size.height, initial: true) { _, height in contentHeight = height }
                    })
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: engine.permissionBlocksForm) { _, blocked in
                if blocked { scroll.scrollTo("patchHeader", anchor: .top) }
            }
        }
        .frame(width: width)
        .dropDestination(for: URL.self) { urls, _ in
            engine.receive(urls) > 0
        } isTargeted: { windowTargeted = $0 }
        .overlay {
            if windowTargeted && !engine.isBusy && !engine.permissionBlocksForm {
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
        // Something may have changed in System Settings or NotProton meanwhile.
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
            engine.refreshKosmicKrisp()
            engine.refreshNotProton()
            engine.selectNotProtonsCrossOver()
            engine.selectDefaultCrossOver()
            engine.refreshPatchedApps()
            DebugHooks.apply(to: engine)
        }
        .task {
            guard loadsData else { return }
            // A sheet asked for before the window is on screen may never appear.
            try? await Task.sleep(for: .milliseconds(250))
            if !acknowledgedSupportNotice { showSupportNotice = true }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            BackButton { backAction?() }
                .disabled(engine.isBusy || engine.isQuittingCrossOver || backAction == nil)
            Text("GPTK Patcher Tool")
                .font(.title2.weight(.semibold))
            Spacer(minLength: 16)
            if isChoosing {
                Button(engine.forNotProton ? "Patching NotProton" : "Patching CrossOver") { engine.destination = nil }
                    .buttonStyle(.link)
                    .disabled(engine.isBusy || engine.permissionBlocksForm)
                    .help("Choose between CrossOver and NotProton")
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var backAction: (() -> Void)? {
        switch engine.phase {
        case .idle, .cancelled: return { engine.destination = nil }
        case .done, .failed: return engine.reset
        case .running: return nil
        }
    }

    private var isChoosing: Bool {
        switch engine.phase {
        case .idle, .cancelled: return true
        default: return false
        }
    }

    private var hasNotices: Bool {
        (engine.forNotProton && (engine.notProtonIsBehind || engine.notProtonUpdating))
            || engine.crossOverInstructions != nil || engine.isImporting || engine.phase == .cancelled
            || engine.unpacking != nil || engine.unpackError != nil
            || !pathOverrides.isEmpty || !unseenGPTK3Selections.isEmpty || engine.frameworkScanError != nil
    }

    private var pathOverrides: [D3DMetalOverrides.Entry] { engine.frameworkOverrides.filter { !$0.versionSelection } }
    private var unseenGPTK3Selections: [String] {
        let seen = Set(seenGPTK3Selections.split(separator: "\n").map(String.init))
        return engine.frameworkOverrides.filter { $0.versionSelection && !seen.contains($0.id) }.map(\.id)
    }

    @ViewBuilder private var notices: some View {
        let stack = VStack(spacing: 8) {
            if !pathOverrides.isEmpty {
                Notice(.warning, (pathOverrides.contains { $0.compatibilityWarning != nil }
                       ? "A bottle loads D3DMetal from its own path, which may fail after switching it to ARM64 or Intel."
                       : "A bottle or game loads D3DMetal from its own path, not the one you patch in.")
                       + (engine.overrideBlocksPatch ? " Review it to continue." : "")) {
                    Button("Review…") {
                        engine.frameworkResetMessage = nil
                        showFrameworkOverrides = true
                    }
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
            TransferNotices(engine: engine)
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
        }
        if hasNotices { stack.padding(.top, actionSpacing) }
    }

    // MARK: Form

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            CrossOverSection(engine: engine, destination: destinationText, chooseFolder: chooseFolder)

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    SectionLabel("Graphics Layers")
                    if engine.crossOver != nil, !engine.hasSomethingToInstall {
                        Text("- Choose at least one to patch.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                ComponentList(engine: engine)
            }
            .padding(.top, 24)

            actionBar.padding(.top, actionSpacing)
            notices

            if showsPatchedList {
                Divider().padding(.top, actionSpacing).padding(.bottom, disclosureSpacing)
                patchedList
            }
        }
    }

    private var showsPlannedOutput: Bool {
        engine.mode == .copy && engine.crossOver != nil && engine.hasSomethingToInstall
    }

    /// How many patched copies show before the list scrolls.
    private var patchedRows: Int { min(engine.patchedApps.count, hasNotices || engine.permissionBlocksForm ? 1 : 3) }

    private var patchedList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                patchedVersionsExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                        .rotationEffect(.degrees(patchedVersionsExpanded ? 90 : 0))
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: patchedVersionsExpanded)
                    SectionLabel("Already Patched Versions (\(engine.patchedApps.count))")
                }
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(patchedVersionsExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint(patchedVersionsExpanded ? "Hide patched versions" : "Show patched versions")

            if patchedVersionsExpanded {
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
                .frame(height: CGFloat(patchedRows) * 53)
                .modifier(BoxChrome())
            }
        }
    }

    private var destinationText: String {
        let url = showsPlannedOutput ? engine.outputURL : engine.outputFolder
        return url.tildePath
    }

    private var actionBar: some View {
        HStack(spacing: 10) {
            whatChangesLink
            Spacer()
            if engine.offersKosmicKrisp { KosmicKrispButton(engine: engine) }
            if engine.forNotProton { D3DMetalOptionsButton(engine: engine) }
            Button(action: engine.patch) {
                Text(engine.forNotProton ? "Patch NotProton" : "Patch CrossOver")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(minWidth: 144, minHeight: 26)
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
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
        .popover(isPresented: $showWhatChanges, arrowEdge: .top) { WhatChangesPopover(engine: engine) }
    }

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
