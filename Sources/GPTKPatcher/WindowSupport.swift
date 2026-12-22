import SwiftUI

/// Fit the page to the current display. The scroll view handles any remaining height.
struct WindowConfigurator: NSViewRepresentable {
    let contentHeight: CGFloat
    let width: CGFloat

    func makeNSView(context: Context) -> SizingView { SizingView() }

    func updateNSView(_ view: SizingView, context: Context) {
        view.pageSize = NSSize(width: width, height: contentHeight)
        view.scheduleFit()
    }

    final class SizingView: NSView {
        var pageSize = NSSize.zero
        private var checking = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didChangeScreenNotification, object: nil)
            center.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
            guard let window else { return }
            center.addObserver(self, selector: #selector(screenChanged(_:)), name: NSWindow.didChangeScreenNotification, object: window)
            center.addObserver(self, selector: #selector(screenChanged(_:)), name: NSApplication.didChangeScreenParametersNotification, object: nil)
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.window else { return }
                window.isMovableByWindowBackground = true
                window.titlebarAppearsTransparent = true
                window.styleMask.remove(.resizable)
                window.standardWindowButton(.zoomButton)?.isEnabled = false
                self?.fit()
            }
        }

        @objc private func screenChanged(_ notification: Notification) { scheduleFit() }

        func scheduleFit() {
            guard pageSize.height > 0 else { return }
            DispatchQueue.main.async { [weak self] in self?.fit() }
            // Check again once any section animation has settled.
            guard !checking else { return }
            checking = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.checking = false
                self?.fit()
            }
        }

        private func fit() {
            guard let window, pageSize.height > 0, let visible = window.screen?.visibleFrame else { return }
            let titleBar = window.frame.height - window.contentLayoutRect.height
            var frame = window.frame
            frame.size = NSSize(width: pageSize.width, height: min(ceil(pageSize.height + titleBar), visible.height))
            // Grow downwards until the bottom reaches the Dock, then move the window up.
            frame.origin.y = max(visible.minY, min(window.frame.maxY, visible.maxY) - frame.height)
            guard frame != window.frame else { return }
            window.setFrame(frame, display: true, animate: false)
        }
    }
}

/// Answers the Edit ▸ Paste command (⌘V) for the window when no text field has focus, so files
/// copied in Finder can be pasted straight into the patcher.
struct PasteCatcher: NSViewRepresentable {
    let onPaste: () -> Void

    func makeNSView(context: Context) -> PasteView {
        let view = PasteView()
        view.onPaste = onPaste
        DispatchQueue.main.async { view.window?.initialFirstResponder = view; view.window?.makeFirstResponder(view) }
        return view
    }
    func updateNSView(_ nsView: PasteView, context: Context) { nsView.onPaste = onPaste }

    final class PasteView: NSView {
        var onPaste: () -> Void = {}
        override var acceptsFirstResponder: Bool { true }
        @objc func paste(_ sender: Any?) { onPaste() }
        override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
        override func responds(to aSelector: Selector!) -> Bool {
            if aSelector == #selector(paste(_:)) {
                return NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            }
            return super.responds(to: aSelector)
        }
    }
}

/// Environment-variable hooks for screenshots and testing. They do nothing unless set.
///   GPTKPATCHER_CROSSOVER=<path>  GPTKPATCHER_DMG=<path>  GPTKPATCHER_OUTPUT=<folder>
///   GPTKPATCHER_PASTE=1  GPTKPATCHER_AUTOPATCH=1  GPTKPATCHER_OPEN_SETTINGS=1  GPTKPATCHER_SKIP_NOTICE=1
///   GPTKPATCHER_APPEARANCE=light|dark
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
