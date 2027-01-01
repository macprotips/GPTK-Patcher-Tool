import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            PatchEngine.shared.receive(urls)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Wait for patch rollback or pending Steam edits before quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let engine = PatchEngine.shared
        var working: Bool { engine.isBusy || engine.launchOptionsBusy || OperationLock.isHeld }
        guard working else { return .terminateNow }
        engine.cancel()
        Task { @MainActor in
            while working { try? await Task.sleep(for: .milliseconds(100)) }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct GPTKPatcherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        if CommandLine.arguments.contains("--cli") {
            CommandLineTool.runAndExit()
        }
        // Shows a window and takes focus even when launched as a bare executable.
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        Window("GPTK Patcher Tool", id: "main") {
            ContentView()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .help) {
                Link("GPTK Patcher Tool Help", destination: URL(string: "https://github.com/macprotips/GPTK-Patcher-Tool#readme")!)
            }
        }
    }
}
