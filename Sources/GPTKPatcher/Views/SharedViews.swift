import SwiftUI

/// The label above each box in the window.
struct SectionLabel: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

/// Shows the pointing hand while the mouse is over a view that acts as a button.
struct PointingHandOnHover: ViewModifier {
    var enabled = true
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering = $0 && enabled }
            .onChange(of: hovering) { _, now in now ? NSCursor.pointingHand.push() : NSCursor.pop() }
            .onDisappear { if hovering { NSCursor.pop() } }
    }
}

/// The look of a grouped box. The border is red for an error and accent while a file is dragged over.
struct BoxChrome: ViewModifier {
    var targeted = false
    var isError = false
    var cornerRadius: CGFloat = 10

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(shape.fill(targeted ? AnyShapeStyle(Color.accentColor.opacity(0.14))
                                            : AnyShapeStyle(Color(nsColor: .controlBackgroundColor))))
            .clipShape(shape)
            .overlay(shape.strokeBorder(targeted ? Color.accentColor : isError ? .red.opacity(0.6) : Color(nsColor: .separatorColor),
                                        lineWidth: targeted ? 2 : 1))
    }
}

/// A warning or an error in small text. Only the mark is coloured, since orange text is hard to read.
struct CaptionWarning: View {
    let text: String
    var tint = Color.orange

    init(_ text: String, tint: Color = .orange) {
        self.text = text
        self.tint = tint
    }

    var body: some View {
        Text("\(Text(Image(systemName: "exclamationmark.triangle.fill")).foregroundStyle(tint)) \(text)")
            .font(.caption)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(text)
    }
}

/// Copies its text, and says so until the text changes.
struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : "Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
        }
        .onChange(of: text) { copied = false }
    }
}

extension URL {
    /// The path, with the home folder as ~.
    var tildePath: String { (path as NSString).abbreviatingWithTildeInPath }
}

/// An app's icon, as Finder shows it.
struct AppIcon: View {
    let app: URL
    var size = RowMetrics.iconSize

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}

extension String {
    /// Cuts the middle out of a long name, for a button or menu that can't do it itself.
    func shortened(to limit: Int = 28) -> String {
        count <= limit ? self : prefix(limit / 2) + "…" + suffix(limit - limit / 2 - 1)
    }
}

/// Marks a component that has had less testing than the toolkit.
struct BetaTag: View {
    var body: some View {
        Text("beta")
            .font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.secondary.opacity(0.18)))
            .foregroundStyle(.secondary)
            .accessibilityLabel("beta")
    }
}

/// A component's icon, in colour when the patch changes it and grey when it is left alone.
struct TileGlyph: View {
    var text: String?
    var symbol: String?
    var active = true
    /// The proportions below were drawn at 38 points.
    var size: CGFloat = 38

    var body: some View {
        let scale = size / 38
        ZStack {
            RoundedRectangle(cornerRadius: 9 * scale, style: .continuous)
                .fill(active ? AnyShapeStyle(Color.accentColor.opacity(0.9)) : AnyShapeStyle(.tertiary))
            Group {
                if let text {
                    // Two lines, as in DX over MT, with the gap set here instead of by the font.
                    let lines = text.split(separator: "\n").map(String.init)
                    let stacked = lines.count > 1
                    VStack(spacing: 2 * scale) {
                        ForEach(lines, id: \.self) { Text($0).frame(height: (stacked ? 11 : 22) * scale) }
                    }
                    .font(.system(size: (stacked ? 13.5 : 17) * scale, weight: .black).width(.expanded))
                } else if let symbol {
                    Image(systemName: symbol).font(.system(size: 20.5 * scale, weight: .bold))
                }
            }
            .blendMode(.destinationOut)
        }
        .compositingGroup()
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The back arrow at the top left of a screen.
struct BackButton: View {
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

/// The outcome at the top of the result screens.
struct ResultHeader: View {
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
