import SwiftUI
import UniformTypeIdentifiers

/// The first screen: patch CrossOver, or the CrossOver NotProton uses. NotProton is greyed out until
/// it is found or located.
struct ChoiceView: View {
    @Bindable var engine: PatchEngine

    var body: some View {
        VStack(spacing: 32) {
            VStack(spacing: 6) {
                Text("GPTK Patcher Tool")
                    .font(.title2.weight(.semibold))
                Text("What are you patching?")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 16) {
                ForEach(Destination.allCases) { place in
                    tile(place)
                }
            }
            .frame(maxWidth: 620)

            // Files can be dropped here too.
            VStack(spacing: 8) {
                if let error = engine.notProtonLocateError { Notice(.warning, error) }
                TransferNotices(engine: engine)
            }
            .frame(maxWidth: 620)
        }
        .frame(maxWidth: .infinity)
        // Makes up for the title bar, so the question is centred in the window.
        .padding(.top, 2)
        .padding(.bottom, 30)
    }

    /// Locate sits apart at the bottom, so both squares line up with or without it.
    @ViewBuilder private func tile(_ place: Destination) -> some View {
        let available = place == .crossOver || engine.notProtonInstalled
        if available {
            Button { engine.destination = place } label: { rows(place, available: true) }
                .buttonStyle(ChoiceTileStyle())
                .accessibilityElement(children: .combine)
        } else {
            // Not a button: the only thing to press in it is Locate.
            rows(place, available: false)
                .modifier(BoxChrome(cornerRadius: 12))
        }
    }

    private func rows(_ place: Destination, available: Bool) -> some View {
        VStack(spacing: 0) {
            Image(systemName: place.symbol)
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(available ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .frame(height: 44)
                .padding(.bottom, 14)
            Text(place.title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(available ? .primary : .secondary)
                .padding(.bottom, 4)
            Text(available ? place.subtitle : "Not found on this Mac")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if !available {
                Button("Locate NotProton…", action: locate)
                    .controlSize(.small)
                    .help("Choose NotProton.app if this app did not find it")
                    .padding(.bottom, 18)
            }
        }
        .frame(height: 188)
        .contentShape(Rectangle())
    }

    private func locate() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = "Choose NotProton.app"
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        engine.locateNotProton(url)
    }
}

/// The square behind a choice, in accent under the pointer.
private struct ChoiceTileStyle: ButtonStyle {
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(BoxChrome(targeted: hovering || configuration.isPressed, cornerRadius: 12))
            // Sinks a little while held, like a pressed button.
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .brightness(configuration.isPressed ? -0.03 : 0)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}
