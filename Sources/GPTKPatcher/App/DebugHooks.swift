import AppKit

/// Environment variables that set the window up for testing, in debug builds only.
enum DebugHooks {
    @MainActor
    static func apply(to engine: PatchEngine) {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        if let appearance = env["GPTKPATCHER_APPEARANCE"] {
            NSApp.appearance = NSAppearance(named: appearance == "light" ? .aqua : .darkAqua)
        }
        if let path = env["GPTKPATCHER_CROSSOVER"] { engine.setCrossOver(URL(fileURLWithPath: path)) }
        if env["GPTKPATCHER_PASTE"] == "1" { engine.pasteFromPasteboard() }
        if let path = env["GPTKPATCHER_OUTPUT"] { engine.useTemporaryOutputFolder(URL(fileURLWithPath: path)) }
        if let path = env["GPTKPATCHER_DMG"] {
            engine.importToolkit(from: URL(fileURLWithPath: path))
            if env["GPTKPATCHER_AUTOPATCH"] == "1" {
                Task { @MainActor in
                    let deadline = Date().addingTimeInterval(120)
                    while !engine.isReady, Date() < deadline { try? await Task.sleep(for: .milliseconds(100)) }
                    if engine.isReady { engine.patch() }
                }
            }
        }
        #endif
    }
}
