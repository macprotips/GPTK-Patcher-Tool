import AppKit

/// Takes dropped, pasted, opened and chosen files, and works out what each one is.
extension PatchEngine {
    /// Takes files copied in Finder (⌘V) and handles them like a drop.
    @discardableResult
    func pasteFromPasteboard() -> Int {
        let urls = (NSPasteboard.general.readObjects(forClasses: [NSURL.self],
                                                     options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        return receive(urls)
    }

    /// Imports each file in turn, and says so when none can be used.
    @discardableResult
    func receive(_ urls: [URL]) -> Int {
        guard !isBusy, unpacking == nil else { return 0 }
        // One import runs at a time, so the rest wait for it.
        var accepted = 0
        var waiting: [URL] = []
        for url in urls {
            if isBusy || unpacking != nil { waiting.append(url) } else if route(url) { accepted += 1 }
        }
        if !waiting.isEmpty {
            Task { @MainActor in
                while isBusy || unpacking != nil { try? await Task.sleep(for: .milliseconds(200)) }
                receive(waiting)
            }
        }
        if accepted == 0, let name = urls.first?.lastPathComponent {
            unpackError = name.lowercased().hasSuffix(".app")
                ? "NotProton uses the CrossOver it was set up with. To patch another one, go back and choose CrossOver."
                : "\(name) isn't something this app can use."
        }
        return accepted
    }

    /// Sends a file to the component it belongs to.
    @discardableResult
    func route(_ url: URL) -> Bool {
        guard !isRunning, !isCancelling else { return false }
        switch url.pathExtension.lowercased() {
        case "app":
            if forNotProton { return false }
            phase = .idle
            setCrossOver(url)
            return true
        case "dmg":
            guard !isImporting else { return false }
            importToolkit(from: url); return true
        default:
            switch Self.kind(of: url) {
            case .dxmt?:
                guard importingDXMT == nil else { return false }
                importDXMT(from: url)
            case .dxvk?:
                guard importingDXVK == nil else { return false }
                importDXVK(from: url)
            case .moltenVK?:
                guard importingVulkan == nil else { return false }
                importMoltenVK(from: url)
            case .kosmicKrisp?:
                guard importingVulkan == nil else { return false }
                guard KosmicKrispLibrary.isSupported else {
                    vulkanStatus = .failed("KosmicKrisp needs macOS 26 or later.")
                    return true
                }
                importKosmicKrisp(from: url)
            case nil:
                if let reason = Self.refusal(of: url) { unpackError = reason; return true }
                guard url.pathExtension.lowercased() == "zip", unpacking == nil else { return false }
                unpack(url)
            }
            return true
        }
    }

    /// Unpacks a .zip that wraps the real download, as GitHub often packs them, and takes the files
    /// inside. The folder is left for macOS to clear, since an import may still be reading it.
    func unpack(_ url: URL) {
        unpacking = url
        unpackError = nil
        Task.detached(priority: .userInitiated) {
            let result = Result { () -> [URL] in
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("GPTKPatcher-unzip-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Shell.check("/usr/bin/ditto", ["-x", "-k", url.path, folder.path])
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

    /// The toolkit images and component builds in an unpacked folder. A CrossOver is left out,
    /// since it has to be opened once from Applications before it can be patched.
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
                // A build folder is used whole.
                walker.skipDescendants()
            }
        }
        return found
    }

    enum Component { case dxmt, dxvk, moltenVK, kosmicKrisp }

    /// What a file holds. Archives are told apart by their contents, since most are .tar.gz.
    nonisolated static func kind(of url: URL) -> Component? {
        if KosmicKrispLibrary.looksLikeBuild(url) { return .kosmicKrisp }
        if url.pathExtension.lowercased() == "dylib" { return .moltenVK }
        // CrossOver and toolkits hold a d3d11.dll or a MoltenVK too, but are neither.
        guard isArchive(url), let entries = entries(of: url), !entries.contains("d3dmetal.framework/") else { return nil }
        if entries.contains(KosmicKrispLibrary.driverName) { return .kosmicKrisp }
        if entries.contains("libmoltenvk.dylib") { return .moltenVK }
        if entries.contains("winemetal.dll") { return .dxmt }
        if entries.contains("d3d11.dll") { return .dxvk }
        return nil
    }

    nonisolated private static func isArchive(_ url: URL) -> Bool {
        [".tar.gz", ".tgz", ".tar", ".tar.xz", ".zip"].contains(where: url.lastPathComponent.lowercased().hasSuffix)
    }

    /// The paths in an archive, in lower case. Nil when it can't be read.
    nonisolated private static func entries(of archive: URL) -> String? {
        guard let listing = try? Shell.run("/usr/bin/tar", ["-tf", archive.path], timeout: 30), listing.status == 0 else { return nil }
        return listing.stdout.lowercased()
    }

    /// Why an archive can't be used, when there is something better to do with it.
    nonisolated static func refusal(of url: URL) -> String? {
        guard isArchive(url) else { return nil }
        let name = url.lastPathComponent
        guard let entries = entries(of: url) else { return "\(name) is damaged or didn't finish downloading. Download it again." }
        if entries.contains("contents/sharedsupport/crossover/") {
            return "\(name) is a CrossOver download. Unzip it, move CrossOver to Applications and open it once, then choose it here."
        }
        return entries.contains("d3dmetal.framework/") ? "\(name) isn't Apple's disk image. Choose the Game Porting Toolkit .dmg instead." : nil
    }
}
