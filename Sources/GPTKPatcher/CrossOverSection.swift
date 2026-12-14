import SwiftUI

/// The measurements every grouped box shares, so their icons, text and dividers line up.
enum RowMetrics {
    static let padding: CGFloat = 14
    static let iconSize: CGFloat = 32
    static let iconGap: CGFloat = 12
    /// Where a row's text starts behind its icon, which is where dividers start.
    static let textInset = padding + iconSize + iconGap
}

/// One row of a grouped box: content on the left, its control on the right.
struct FormRow<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 14) {
            leading()
            Spacer(minLength: 16)
            trailing()
        }
        .padding(.horizontal, RowMetrics.padding)
        .padding(.vertical, 10)
        .frame(minHeight: 52)
    }
}

/// A row's title with a quieter line under it.
struct RowText: View {
    let title: String
    var detail: String?
    var detailColor: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(detailColor.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(detail)
            }
        }
    }
}

/// The CrossOver being patched and how, as one grouped box: the app, then for CrossOver the
/// mode and what goes with it. NotProton's is its own choice, so it only shows it.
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
                    Divider().padding(.leading, 14)
                    FormRow {
                        RowText(title: "Mode", detail: engine.mode == .copy
                                ? "Makes a patched copy. This CrossOver stays as it is."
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
                        Divider().padding(.leading, 14)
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

    private var isError: Bool {
        if case .failed = engine.crossOverStatus { return true } else { return false }
    }

    @ViewBuilder private var appRow: some View {
        if let app = engine.crossOverURL {
            FormRow {
                HStack(spacing: RowMetrics.iconGap) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: RowMetrics.iconSize, height: RowMetrics.iconSize)
                        .opacity(isError ? 0.6 : 1)
                    RowText(title: app.deletingPathExtension().lastPathComponent, detail: caption(app),
                            detailColor: isError ? .red : nil)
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
            .modifier(ChoosesCrossOver(enabled: !engine.forNotProton && !engine.isBusy, choose: choose))
        } else if engine.forNotProton {
            FormRow {
                HStack(spacing: RowMetrics.iconGap) {
                    rowIcon("exclamationmark.circle")
                    RowText(title: "No CrossOver set up", detail: "Set up a version of CrossOver in NotProton first.")
                }
            } trailing: {
                if let notProton = NotProton.appURL {
                    Button("Open NotProton") { NSWorkspace.shared.open(notProton) }
                }
            }
        } else {
            FormRow {
                HStack(spacing: RowMetrics.iconGap) {
                    rowIcon("app.dashed")
                    RowText(title: "No CrossOver chosen", detail: "Drop CrossOver.app anywhere in this window.")
                }
            } trailing: {
                Button("Choose…", action: choose)
            }
            .modifier(ChoosesCrossOver(enabled: !engine.isBusy, choose: choose))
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
            if let app = engine.crossOver, !lines.isEmpty {
                lines[0] += app.hasARM64Wine ? " · Intel + ARM64 Wine" : " · Intel Wine"
            }
            if engine.crossOverIsPatched { lines.insert("Previously patched by this app", at: min(1, lines.count)) }
            let folder = app.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            return (lines + [folder]).joined(separator: " · ")
        case .failed(let text):
            return text
        case .empty:
            return ""
        }
    }

    /// The whole row picks a CrossOver, as its button does.
    private struct ChoosesCrossOver: ViewModifier {
        let enabled: Bool
        let choose: () -> Void

        func body(content: Content) -> some View {
            if enabled {
                content
                    .contentShape(Rectangle())
                    .onTapGesture(perform: choose)
                    .help("Choose a CrossOver to patch")
                    .modifier(PointingHandOnHover())
            } else {
                content
            }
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
