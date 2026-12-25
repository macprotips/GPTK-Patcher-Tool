import SwiftUI

/// Passes files dropped on the app icon to the window, and finishes or undoes a patch before quitting.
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

    /// Cancels a running patch first, which puts CrossOver back, and quits once that is done.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let engine = PatchEngine.shared
        guard engine.isBusy || OperationLock.isHeld else { return .terminateNow }
        engine.cancel()
        Task { @MainActor in
            while engine.isBusy || OperationLock.isHeld { try? await Task.sleep(for: .milliseconds(100)) }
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
