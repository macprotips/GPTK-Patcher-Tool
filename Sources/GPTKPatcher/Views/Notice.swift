import SwiftUI

/// A message that needs attention, in a tinted box, with an optional button and content underneath.
struct Notice<Action: View, Extra: View>: View {
    enum Kind {
        case info, warning, success

        var tint: Color {
            switch self {
            case .info: return .secondary
            case .warning: return .orange
            case .success: return .green
            }
        }

        var symbol: String {
            switch self {
            case .info: return "info.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .success: return "checkmark.circle.fill"
            }
        }
    }

    let kind: Kind
    let text: String
    var symbol: String?
    @ViewBuilder let action: () -> Action
    @ViewBuilder let extra: () -> Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The button centres on the text; the icon stays on its first line.
            HStack(alignment: .center, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: symbol ?? kind.symbol)
                        .foregroundStyle(kind.tint)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    Text(text)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .layoutPriority(1)
                action().controlSize(.small).fixedSize()
            }
            extra().padding(.leading, 26)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(kind.tint.opacity(kind == .info ? 0.08 : 0.10), in: shape)
        .overlay(shape.strokeBorder(kind.tint.opacity(kind == .info ? 0.14 : 0.22), lineWidth: 1))
        .accessibilityElement(children: .contain)
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 10, style: .continuous) }
}

extension Notice where Action == EmptyView, Extra == EmptyView {
    init(_ kind: Kind, _ text: String, symbol: String? = nil) {
        self.init(kind: kind, text: text, symbol: symbol, action: { EmptyView() }, extra: { EmptyView() })
    }
}

extension Notice where Extra == EmptyView {
    init(_ kind: Kind, _ text: String, symbol: String? = nil, @ViewBuilder action: @escaping () -> Action) {
        self.init(kind: kind, text: text, symbol: symbol, action: action, extra: { EmptyView() })
    }
}

/// A file being unpacked or added, and why the last one couldn't be used.
struct TransferNotices: View {
    @Bindable var engine: PatchEngine

    var body: some View {
        if let zip = engine.unpacking {
            Notice(.info, "Unpacking \(zip.lastPathComponent)…", symbol: "doc.zipper")
        } else if let error = engine.unpackError {
            Notice(.warning, error) {
                Button("Dismiss") { engine.unpackError = nil }
            }
        }
        if engine.isImporting {
            Notice(.info, engine.isCancelling ? "Cancelling import…" : "Adding \(importingWhat) to the library…", symbol: "arrow.down.circle.fill") {
                Button("Cancel Import", action: engine.cancel).disabled(engine.isCancelling)
            }
        }
    }

    private var importingWhat: String {
        engine.importingDXMT != nil ? "DXMT" : engine.importingDXVK != nil ? "DXVK"
            : engine.importingVulkan != nil ? "the Vulkan build" : "the toolkit"
    }
}

/// The buttons along the bottom of a screen, under a line.
struct Footer<Content: View>: View {
    /// The window's side margin, which the line extends across.
    let margin: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            Divider().padding(.horizontal, -margin)
            HStack(spacing: 10) { content() }
                .padding(.top, 20)
        }
        .padding(.top, 32)
    }
}
