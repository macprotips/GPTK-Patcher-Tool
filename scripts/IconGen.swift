import SwiftUI
import AppKit

/// Draws the app icon from scripts/icon-source.png: the artwork clipped to Apple's icon shape,
/// which occupies the middle 824pt of the 1024pt grid.
private struct IconView: View {
    let art: NSImage
    private let plate: CGFloat = 824

    var body: some View {
        // Drawn slightly larger than the plate so the source's own rounded edge is cut away.
        Image(nsImage: art)
            .resizable()
            .interpolation(.high)
            .frame(width: plate * 1.03, height: plate * 1.03)
            .frame(width: plate, height: plate)
            .clipShape(RoundedRectangle(cornerRadius: plate * 0.2247, style: .continuous))
            .frame(width: 1024, height: 1024)
    }
}

@MainActor
private func writePNG(_ art: NSImage, size: CGFloat, to url: URL) throws {
    let renderer = ImageRenderer(content: IconView(art: art))
    renderer.scale = size / 1024
    guard let cg = renderer.cgImage else { throw Failure("could not render \(Int(size))px") }
    let rep = NSBitmapImageRep(cgImage: cg)
    rep.size = NSSize(width: size, height: size)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw Failure("could not encode \(Int(size))px")
    }
    try data.write(to: url)
}

private struct Failure: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

@main
@MainActor
struct IconGen {
    static func main() throws {
        let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset")
        try? FileManager.default.removeItem(at: out)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("icon-source.png")
        guard let art = NSImage(contentsOf: source) else { throw Failure("could not read \(source.path)") }
        // The set macOS expects: each point size at 1x and 2x.
        for points in [16, 32, 128, 256, 512] {
            try writePNG(art, size: CGFloat(points), to: out.appendingPathComponent("icon_\(points)x\(points).png"))
            try writePNG(art, size: CGFloat(points * 2), to: out.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
        }
        print(out.path)
    }
}
