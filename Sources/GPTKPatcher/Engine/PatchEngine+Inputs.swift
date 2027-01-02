import AppKit

extension PatchEngine {
    @discardableResult
    func pasteFromPasteboard() -> Int {
        let urls = (NSPasteboard.general.readObjects(forClasses: [NSURL.self],
                                                     options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        return receive(urls)
    }

    @discardableResult
    func receive(_ urls: [URL], afterWaiting: Bool = false) -> Int {
        guard !permissionBlocksForm, !isBusy, !isQuittingCrossOver, unpacking == nil else { return 0 }
        if !afterWaiting { unpackError = nil }
        // A file dropped on a result screen starts a new patch.
        switch phase {
        case .done, .failed: reset()
        default: break
        }
        // One import runs at a time, so the rest wait for it.
        var accepted = 0
        var waiting: [URL] = []
        for url in urls {
            if isBusy || unpacking != nil { waiting.append(url) } else if route(url) { accepted += 1 }
        }
        if !waiting.isEmpty {
            Task { @MainActor in
                while isBusy || unpacking != nil { try? await Task.sleep(for: .milliseconds(200)) }
                receive(waiting, afterWaiting: true)
            }
        }
        if accepted == 0, let name = urls.first?.lastPathComponent {
            unpackError = name.lowercased().hasSuffix(".app")
                ? "NotProton uses the CrossOver it was set up with. To patch another one, go back and choose CrossOver."
                : "\(name) isn't something this app can use."
        }
        return accepted
    }

    @discardableResult
    func route(_ url: URL) -> Bool {
        guard !permissionBlocksForm, !isRunning, !isCancelling else { return false }
        switch url.pathExtension.lowercased() {
        case "app":
            if forNotProton { return false }
            if destination == nil { destination = .crossOver }
            phase = .idle
            setCrossOver(url)
            return true
        case "dmg":
            guard !isImporting else { return false }
            importToolkit(from: url)
            return true
        default:
            let file = Self.identify(url)
            switch file.kind {
            case .dxmt?:
                guard importingDXMT == nil else { return false }
                importDXMT(from: url)
            case .dxvk?:
                guard importingDXVK == nil else { return false }
                importDXVK(from: url)
            case .kosmicKrisp?:
                guard importingVulkan == nil else { return false }
                guard KosmicKrispLibrary.isSupported else {
                    vulkanStatus = .failed("KosmicKrisp needs macOS 26 or later.")
                    return true
                }
                let alert = NSAlert()
                alert.messageText = "Check “\(url.lastPathComponent)”?"
                alert.informativeText = "The compatibility check runs this KosmicKrisp driver. Continue only if you trust its source."
                alert.addButton(withTitle: "Check and Import")
                alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
                if alert.runModal() == .alertFirstButtonReturn { importKosmicKrisp(from: url) }
            case nil:
                if let reason = file.refusal {
                    unpackError = reason
                    return true
                }
                guard url.pathExtension.lowercased() == "zip", unpacking == nil else { return false }
                unpack(url)
            }
            return true
        }
    }

    /// Imports may outlive ZIP extraction, so keep the unpacked files in temporary storage.
    func unpack(_ url: URL) {
        unpacking = url
        unpackError = nil
        Task.detached(priority: .userInitiated) {
            let result = Result { () -> [URL] in
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("GPTKPatcher-unzip-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Shell.check("/usr/bin/ditto", ["-x", "-k", url.path, folder.path])
                try FileSafety.validateLinks(in: folder)
                return Self.usableFiles(in: folder)
            }
            await MainActor.run {
                self.unpacking = nil
                switch result {
                case .success(let files) where !files.isEmpty:
                    self.receive(files)
                case .success:
                    self.unpackError = "\(url.lastPathComponent) holds nothing this app can use."
                case .failure:
                    self.unpackError = "\(url.lastPathComponent) could not be unpacked."
                }
            }
        }
    }

    /// Skip bundled CrossOver apps until the user has launched them from Applications.
    nonisolated static func usableFiles(in folder: URL) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [URL] = []
        for case let url as URL in walker {
            if url.pathComponents.contains("__MACOSX") || url.pathExtension.lowercased() == "app" {
                walker.skipDescendants()
                continue
            }
            if url.pathExtension.lowercased() == "dmg" || kind(of: url) != nil {
                found.append(url)
                walker.skipDescendants()
            }
        }
        return found
    }

    enum Component { case dxmt, dxvk, kosmicKrisp }

    nonisolated static func kind(of url: URL) -> Component? { identify(url).kind }
    nonisolated static func refusal(of url: URL) -> String? { identify(url).refusal }

    /// Identify archives by content because several components use the same extensions.
    nonisolated static func identify(_ url: URL) -> (kind: Component?, refusal: String?) {
        if KosmicKrispLibrary.looksLikeBuild(url) { return (.kosmicKrisp, nil) }
        if url.pathExtension.lowercased() == "dylib" {
            return (nil, "Only KosmicKrisp drivers can be added. CrossOver keeps its existing MoltenVK.")
        }
        guard isArchive(url) else { return (nil, nil) }
        let name = url.lastPathComponent
        guard let listing = listing(of: url) else { return (nil, "\(name) is damaged or didn't finish downloading. Download it again.") }
        func holds(_ path: String) -> Bool { listing.range(of: path, options: [.caseInsensitive, .literal]).location != NSNotFound }
        // Check app and toolkit markers before matching individual DLLs.
        if holds("d3dmetal.framework/") || holds("contents/sharedsupport/crossover/") {
            return (nil, holds("contents/sharedsupport/crossover/")
                ? "\(name) is a CrossOver download. Unzip it, move CrossOver to Applications and open it once, then choose it here."
                : "\(name) isn't Apple's disk image. Choose the Game Porting Toolkit .dmg instead.")
        }
        if holds(KosmicKrispLibrary.driverName) { return (.kosmicKrisp, nil) }
        if holds("libmoltenvk.dylib") { return (nil, "CrossOver keeps its existing MoltenVK. Choose a KosmicKrisp build.") }
        if holds("winemetal.dll") { return (.dxmt, nil) }
        return (holds("d3d11.dll") ? .dxvk : nil, nil)
    }

    nonisolated private static func isArchive(_ url: URL) -> Bool {
        [".tar.gz", ".tgz", ".tar", ".tar.xz", ".zip"].contains(where: url.lastPathComponent.lowercased().hasSuffix)
    }

    nonisolated private static func listing(of archive: URL) -> NSString? {
        // Use the ZIP index to avoid scanning the entire archive.
        let zip = archive.pathExtension.lowercased() == "zip"
        guard let result = try? Shell.run(zip ? "/usr/bin/unzip" : "/usr/bin/tar", [zip ? "-Z1" : "-tf", archive.path], timeout: 30),
              result.status == 0 else { return nil }
        return result.stdout as NSString
    }
}
