import SwiftUI

/// Measurements every grouped box shares, so everything lines up.
enum RowMetrics {
    static let padding: CGFloat = 14
    static let iconSize: CGFloat = 32
    static let iconGap: CGFloat = 12
    /// Where a row's text and its divider start.
    static let textInset = padding + iconSize + iconGap
}

/// One row of a grouped box: content on the left, its control on the right.
struct FormRow<Leading: View, Trailing: View>: View {
    /// What clicking the content does, if anything, and how that is described.
    var onTap: (() -> Void)?
    var hint = ""
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 14) {
            if let onTap {
                Button(action: onTap) { content }
                    .buttonStyle(.plain)
                    .help(hint)
                    .accessibilityHint(hint)
                    .modifier(PointingHandOnHover())
            } else {
                content
            }
            trailing()
        }
        .padding(.trailing, RowMetrics.padding)
    }

    private var content: some View {
        leading()
            .padding(.leading, RowMetrics.padding)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
    }
}

/// A row's title with a quieter line under it.
struct RowText: View {
    let title: String
    var detail: String?
    var isError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
            if let detail, !detail.isEmpty {
                Group {
                    if isError {
                        CaptionWarning(detail, tint: .red)
                    } else {
                        Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .lineLimit(isError ? 4 : 2)
                .help(detail)
            }
        }
    }
}

/// The CrossOver being patched, and whether to duplicate it. NotProton decides its own, so there it
/// is only shown.
struct CrossOverSection: View {
    @Bindable var engine: PatchEngine
    let destination: String
    let chooseFolder: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(engine.forNotProton ? "NotProton's CrossOver" : "CrossOver Being Patched")
            VStack(spacing: 0) {
                appRow
                if !engine.forNotProton {
                    Divider().padding(.horizontal, RowMetrics.padding)
                    FormRow {
                        RowText(title: "Mode", detail: engine.mode == .copy
                                ? "Makes a patched copy. This CrossOver stays as it is."
                                : movesToApplications ? "Patches this CrossOver directly and moves it to Applications."
                                : "Patches this CrossOver directly.")
                    } trailing: {
                        Picker("Mode", selection: $engine.mode) {
                            Text("Duplicate").tag(PatchMode.copy)
                            Text("Patch Existing").tag(PatchMode.inPlace)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                    if engine.mode == .copy {
                        Divider().padding(.horizontal, RowMetrics.padding)
                        FormRow {
                            RowText(title: "Save to", detail: destination)
                        } trailing: {
                            Button("Change…", action: chooseFolder)
                        }
                    }
                }
            }
            .disabled(engine.isBusy)
            .modifier(BoxChrome(isError: isError))
        }
    }

    private var movesToApplications: Bool {
        engine.crossOverURL.map { FileSafety.contains($0, in: PatchJob.downloadsFolder) } == true
    }

    private var isError: Bool {
        if case .failed = engine.crossOverStatus { return true } else { return false }
    }

    @ViewBuilder private var appRow: some View {
        if let app = engine.crossOverURL {
            FormRow(onTap: engine.forNotProton || engine.isBusy ? nil : choose, hint: "Choose a CrossOver to patch") {
                HStack(spacing: RowMetrics.iconGap) {
                    AppIcon(app: app).opacity(isError ? 0.6 : 1)
                    RowText(title: app.deletingPathExtension().lastPathComponent, detail: caption(app), isError: isError)
                }
            } trailing: {
                if case .checking = engine.crossOverStatus {
                    ProgressView().controlSize(.small).accessibilityLabel("Checking")
                }
                if engine.forNotProton {
                    if engine.notProtonCrossOvers.count > 1 {
                        Menu("Change") {
                            Picker("CrossOver", selection: Binding(get: { engine.crossOverURL?.path ?? "" },
                                                                   set: { engine.setCrossOver(URL(fileURLWithPath: $0)) })) {
                                ForEach(engine.notProtonCrossOvers, id: \.path) { other in
                                    Text("\(other.deletingPathExtension().lastPathComponent), \(other.deletingLastPathComponent().path)")
                                        .tag(other.path)
                                }
                            }
                            .pickerStyle(.inline)
                            .labelsHidden()
                        }
                        .fixedSize()
                        .help("Choose which of NotProton's CrossOver versions to patch")
                    }
                } else {
                    Button("Change…", action: choose)
                }
            }
        } else if engine.forNotProton {
            FormRow {
                HStack(spacing: RowMetrics.iconGap) {
                    rowIcon("exclamationmark.circle")
                    let missing = PatchEngine.missingCrossOver(versions: NotProton.linkedVersions())
                    RowText(title: missing.title, detail: missing.detail)
                }
            } trailing: {
                if let notProton = NotProton.appURL {
                    Button("Open NotProton") { NSWorkspace.shared.open(notProton) }
                }
            }
        } else {
            FormRow(onTap: engine.isBusy ? nil : choose, hint: "Choose a CrossOver to patch") {
                HStack(spacing: RowMetrics.iconGap) {
                    rowIcon("app.dashed")
                    RowText(title: "No CrossOver chosen", detail: "Drop CrossOver.app anywhere in this window.")
                }
            } trailing: {
                Button("Choose…", action: choose)
            }
        }
    }

    private func rowIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 22, weight: .light))
            .foregroundStyle(.secondary)
            .frame(width: RowMetrics.iconSize, height: RowMetrics.iconSize)
    }

    /// The version and what it holds, then where it is.
    private func caption(_ app: URL) -> String {
        switch engine.crossOverStatus {
        case .ok(let text), .checking(let text):
            var lines = text.split(separator: "\n").map(String.init)
            // The name is already the title, so the first line keeps only the version.
            if let name = engine.crossOver?.name, let first = lines.first, first.hasPrefix(name + " ") {
                lines[0] = "Version " + first.dropFirst(name.count + 1)
            }
            if engine.crossOverIsPatched { lines.insert("Previously patched by this app", at: min(1, lines.count)) }
            let folder = app.deletingLastPathComponent().tildePath
            return (lines + [folder]).joined(separator: " · ")
        case .failed(let text):
            return text
        case .empty:
            return ""
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = "Choose CrossOver"
        if panel.runModal() == .OK, let url = panel.url { engine.route(url) }
    }
}
