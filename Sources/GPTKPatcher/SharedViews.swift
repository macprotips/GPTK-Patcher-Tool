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

/// The look of a grouped box: quiet fill and a hairline border, red when it holds an error, and
/// accent while something is dragged over it.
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

/// The optional components replace layers CrossOver relies on, and have been tried on far fewer
/// machines than the toolkit swap has.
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

/// The mark on a component: a rounded square with letters or a symbol cut out of it. In colour
/// when the patch changes that component, grey when it is left alone.
struct TileGlyph: View {
    var text: String?
    var symbol: String?
    var active = true
    /// Drawn at the size it is shown, so the letters stay sharp. The proportions were set at 38.
    var size: CGFloat = 38

    var body: some View {
        let scale = size / 38
        ZStack {
            RoundedRectangle(cornerRadius: 9 * scale, style: .continuous)
                .fill(active ? AnyShapeStyle(Color.accentColor.opacity(0.9)) : AnyShapeStyle(.tertiary))
            Group {
                if let text {
                    // Two short lines stack, as DX over MT. Each line gets a fixed height, so
                    // the gap between them is set here and not by the font's own leading.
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
