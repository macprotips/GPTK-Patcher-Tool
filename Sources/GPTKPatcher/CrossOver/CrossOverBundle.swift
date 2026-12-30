import AppKit

struct CrossOverBundle: Sendable {
    let url: URL
    let identifier: String
    let name: String
    let version: String
    let build: String
    let isPreview: Bool
    let hasARM64Wine: Bool

    init(url: URL) throws {
        let fm = FileManager.default
        // The real bundle, since duplicating a link would only make another link.
        let url = url.resolvingSymlinksInPath()
        guard fm.fileExists(atPath: url.path) else {
            throw PatchError.io("“\(url.lastPathComponent)” could not be found. It may have been moved, renamed or deleted.")
        }
        guard url.pathExtension.lowercased() == "app", fm.isDirectory(url) else {
            throw PatchError.notCrossOver("expected an .app bundle")
        }
        let infoURL = url.appendingPathComponent("Contents/Info.plist")
        try FileSafety.requireContained(infoURL, in: url)
        guard let info = NSDictionary(contentsOf: infoURL) as? [String: Any] else {
            throw PatchError.notCrossOver("no readable Contents/Info.plist")
        }
        let identifier = (info["CFBundleIdentifier"] as? String) ?? ""
        guard identifier.caseInsensitiveCompare("com.codeweavers.CrossOver") == .orderedSame else {
            throw PatchError.notCrossOver("bundle identifier is \(identifier.isEmpty ? "missing" : identifier)")
        }
        guard fm.isDirectory(url.appendingPathComponent("Contents/SharedSupport/CrossOver")) else {
            throw PatchError.notCrossOver("Contents/SharedSupport/CrossOver is missing")
        }
        self.url = url
        self.identifier = identifier
        let name = (info["CFBundleName"] as? String) ?? url.deletingPathExtension().lastPathComponent
        guard FileSafety.isSafeComponent(name) else { throw PatchError.notCrossOver("invalid app name") }
        self.name = name
        self.version = (info["CFBundleShortVersionString"] as? String) ?? "?"
        self.build = (info["CFBundleVersion"] as? String) ?? "?"
        self.isPreview = name.localizedCaseInsensitiveContains("preview")
        let shared = url.appendingPathComponent("Contents/SharedSupport/CrossOver")
        try FileSafety.requireContained(shared, in: url)
        self.hasARM64Wine = fm.isDirectory(shared.appendingPathComponent("lib/wine/aarch64-unix"))
    }

    /// A finished patch by this app: its receipt and, when it changed GPTK, the original kept beside it.
    var hasPatchBackup: Bool {
        guard let data = try? Data(contentsOf: receiptURL),
              let receipt = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (receipt["tool"] as? String)?.hasPrefix("GPTKPatcher ") == true else { return false }
        guard receipt["gptkD3DMetalVersion"] is String else { return true }
        return (try? gptkDirectory()).map { FileManager.default.isDirectory($0.appendingPathExtension("stock")) } == true
    }

    func executableURL() throws -> URL {
        let info = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        guard let plist = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
              let name = plist["CFBundleExecutable"] as? String, FileSafety.isSafeComponent(name) else {
            throw PatchError.notCrossOver("invalid main executable")
        }
        let executable = url.appendingPathComponent("Contents/MacOS").appendingPathComponent(name).resolvingSymlinksInPath()
        try FileSafety.requireContained(executable, in: url)
        return executable
    }

    /// This CrossOver's own app processes.
    func runningInstances() -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter { app in
            guard !app.isTerminated, let path = app.bundleURL else { return false }
            if path.resolvingSymlinksInPath().standardizedFileURL == url.standardizedFileURL { return true }
            // macOS runs a never-opened download from a hidden copy at a random path, which is only
            // this app when its name and build both match.
            return path.path.contains("/AppTranslocation/")
                && path.lastPathComponent == url.lastPathComponent
                && (Bundle(url: path)?.infoDictionary?["CFBundleVersion"] as? String) == build
        }
    }

    func requireNotRunning() throws {
        let active = !runningInstances().isEmpty
        guard let running = BottleEnv.processesUsingApp(url) else {
            if active { try explainRunning([]) }
            throw PatchError.io("Couldn't check whether \(url.lastPathComponent) is running, so nothing was changed. Quit it and any games or bottles it opened, then try again.")
        }
        if active || !running.isEmpty { try explainRunning(running) }
    }

    /// Programs Wine runs for a bottle itself, not for anything the user opened.
    private static let bottleServices: Set<String> = [
        "services.exe", "plugplay.exe", "svchost.exe", "winedevice.exe", "rpcss.exe",
        "explorer.exe", "conhost.exe", "rundll32.exe", "tabtip.exe",
        "wine", "wineloader", "wineboot.exe", "winewrapper.exe",
    ]

    /// Throws the reason a patch has to wait, from what is still running from this app.
    func explainRunning(_ running: [BottleEnv.AppProcess]) throws {
        let name = url.deletingPathExtension().lastPathComponent
        let programs = running.filter { !Self.bottleServices.contains($0.name.lowercased()) && !BottleEnv.isServer($0.name) }
        if !running.isEmpty, programs.isEmpty {
            // Services close a few seconds after the last program. Ones still there minutes later
            // lost their wineserver and never will.
            if running.allSatisfy({ $0.seconds > 120 }) {
                throw PatchError.leftoverServices(app: name)
            }
            throw PatchError.stillRunning("A \(name) bottle is still closing in the background. Wait a few seconds, then try again.")
        }
        // Named, since what holds the app is often a program a bottle left behind.
        let names = Array(Set(programs.map(\.name))).sorted()
        let list = names.isEmpty ? "" : " Still running: " + names.prefix(4).joined(separator: ", ")
            + (names.count > 4 ? ", and \(names.count - 4) more." : ".")
        throw PatchError.stillRunning("Quit \(name) and any games or bottles it opened, then try again.\(list)")
    }

    /// Capture clients before their server exits. Steam can start new helpers while closing.
    func quitEverything() throws {
        var session = BottleEnv.Session()
        var quiet = false
        for pass in 0...5 {
            guard let running = BottleEnv.processesUsingApp(url, session: &session) else {
                throw PatchError.io("Couldn't check which Wine processes belong to \(url.lastPathComponent). Close its games and try again.")
            }
            let apps = runningInstances()
            if running.isEmpty && apps.isEmpty {
                if quiet { return }
                quiet = true
            } else {
                quiet = false
                let targets = Set(running.compactMap(\.identity))
                if targets.isEmpty || pass >= 4 { try explainRunning(running) }
                for app in apps where targets.contains(where: { $0.pid == app.processIdentifier && $0.current }) {
                    app.terminate()
                }
                if !apps.isEmpty { Thread.sleep(forTimeInterval: 1) }
                BottleEnv.end(targets)
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    /// Checked when it is chosen and again just before patching.
    func requireFirstLaunchApproval() throws {
        if try Quarantine.hasPendingApproval(at: url) { throw PatchError.firstLaunchRequired }
    }

    /// "CrossOver 26.3" or, for preview builds whose short version is a date, "CrossOver Preview 27.0.0.40921".
    var displayVersion: String {
        isPreview ? "\(name) \(build)" : "\(name) \(version)"
    }

    var sharedSupport: URL { url.appendingPathComponent("Contents/SharedSupport/CrossOver") }
    var receiptURL: URL { url.appendingPathComponent(PatchedAppRegistry.receiptPath) }

    /// A file's path from the app's folder, as the receipt records it.
    func relativePath(_ file: URL) -> String { String(file.path.dropFirst(url.path.count + 1)) }

    /// App-wide config. Its `[EnvironmentVariables]` are applied to every bottle this app launches.
    var globalConfig: URL { sharedSupport.appendingPathComponent("etc/CrossOver.conf") }

    /// CrossOver 25/26 keep GPTK in `lib64/apple_gptk`; CrossOver Preview 27 uses `lib/apple_gptk`.
    func gptkDirectory() throws -> URL {
        let fm = FileManager.default
        let candidates = ["lib64", "lib"].map { sharedSupport.appendingPathComponent($0 + "/apple_gptk") }
            .filter { fm.isDirectory($0) }
        if candidates.count > 1 {
            throw PatchError.io("This CrossOver has two GPTK folders, in lib64 and lib, so it isn't clear which one it uses. Download CrossOver again.")
        }
        if let candidate = candidates.first {
            try FileSafety.requireContained(candidate, in: url)
            return candidate
        }
        throw PatchError.unsupportedLayout("neither lib64/apple_gptk nor lib/apple_gptk exists in \(sharedSupport.path). This CrossOver build has no D3DMetal support to replace.")
    }

    /// Every libMoltenVK.dylib in the app. CrossOver 26 has one in `lib64`, and CrossOver Preview
    /// one per architecture in `lib/x86_64` and `lib/aarch64`.
    func moltenVKSlots() -> [URL] {
        let fm = FileManager.default
        let candidates = ["lib64", "lib/x86_64", "lib/aarch64", "lib"].map {
            sharedSupport.appendingPathComponent($0).appendingPathComponent(MoltenVKLibrary.dylibName)
        }
        return candidates.filter { fm.fileExists(atPath: $0.path) }
    }

    /// False when macOS refuses changes to this app until App Management is allowed. Opening a file
    /// for writing is enough to find out, and changes nothing.
    var allowsChanges: Bool {
        let descriptor = open(url.appendingPathComponent("Contents/Info.plist").path, O_WRONLY)
        guard descriptor >= 0 else { return errno != EPERM }
        close(descriptor)
        return true
    }

    var installedD3DMetalVersion: String? {
        guard let dir = try? gptkDirectory() else { return nil }
        return D3DMetalInfo.read(inLib: dir).version
    }

    /// The DXMT in the app, from a tag like `v0.72-25-gf35d839` in its DLL.
    var installedDXMTVersion: String? { dxmtVersion(in: "lib/dxmt") }

    /// The DXMT CrossOver came with, whatever a patch has put in since.
    var stockDXMTVersion: String? { dxmtVersion(in: "lib/dxmt.stock") ?? installedDXMTVersion }

    private func dxmtVersion(in folder: String) -> String? {
        tag(#"\x00v(\d+\.\d+(?:\.\d+)?(?:-\d+-g[0-9a-f]+)?)\x00"#, in: folder)
    }

    /// The DXVK in the app: CrossOver's own is tagged `cxaddon-1.10.3-…`, and releases `v2.7.1`.
    var installedDXVKVersion: String? {
        tag(#"\x00(?:cxaddon-|v)(\d+\.\d+(?:\.\d+)?)[-0-9A-Za-z.]*\x00"#, in: "lib/dxvk")
    }

    /// The first match of a pattern's group in a folder's 64-bit d3d11.dll.
    private func tag(_ pattern: String, in folder: String) -> String? {
        let dll = sharedSupport.appendingPathComponent(folder + "/x86_64-windows/d3d11.dll")
        guard let data = try? Data(contentsOf: dll, options: .mappedIfSafe) else { return nil }
        let text = String(decoding: data, as: Unicode.ASCII.self)
        guard let match = try? NSRegularExpression(pattern: pattern).firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private var dxvkDLL: URL { sharedSupport.appendingPathComponent("lib/dxvk/x86_64-windows/d3d11.dll") }

    /// Has DXVK 2.x or later, which only runs on KosmicKrisp.
    var hasDXVK2: Bool { FileManager.default.fileExists(atPath: dxvkDLL.path) && !DXVKLibrary.isVersion1(dxvkDLL) }
    var dxvkNeedsFillModeNonSolid: Bool { DXVKLibrary.needsFillModeNonSolid(dxvkDLL) }

    // MARK: KosmicKrisp

    /// Where KosmicKrisp goes for one kind of bottle.
    struct KosmicKrispSlot {
        let arch: String
        /// Where Wine looks for its Vulkan driver first.
        let switchFile: URL
        /// Beside CrossOver's MoltenVK.
        let folder: URL
    }

    /// Intel and ARM64 bottles each have a slot in CrossOver Preview. CrossOver 26 has only Intel.
    var kosmicKrispSlots: [KosmicKrispSlot] {
        let fm = FileManager.default
        func slot(_ arch: String, _ unix: String, _ lib: String) -> KosmicKrispSlot? {
            let wine = sharedSupport.appendingPathComponent("lib/wine/\(unix)-unix")
            let folder = sharedSupport.appendingPathComponent(lib)
            guard fm.isDirectory(wine), fm.fileExists(atPath: folder.appendingPathComponent(MoltenVKLibrary.dylibName).path) else { return nil }
            return KosmicKrispSlot(arch: arch, switchFile: wine.appendingPathComponent(MoltenVKLibrary.dylibName),
                                   folder: folder.appendingPathComponent("kosmickrisp"))
        }
        if let intel = slot("x86_64", "x86_64", "lib64") { return [intel] }
        return [slot("x86_64", "x86_64", "lib/x86_64"), slot("arm64", "aarch64", "lib/aarch64")].compactMap { $0 }
    }

    /// Why KosmicKrisp, or this build of it, can't go in.
    func kosmicKrispIssue(_ build: KosmicKrispBuild? = nil) -> String? {
        guard kosmicKrispSlots.contains(where: { $0.arch == "x86_64" }) else {
            return "KosmicKrisp doesn't work with this CrossOver. Choose MoltenVK or leave Vulkan unchanged."
        }
        if let build, !build.architectures.contains("x86_64") {
            return "This KosmicKrisp build is for ARM64 bottles only. Add its x86_64 build too."
        }
        return nil
    }

    var hasKosmicKrisp: Bool {
        kosmicKrispSlots.contains {
            FileManager.default.fileExists(atPath: $0.switchFile.path)
                && FileManager.default.fileExists(atPath: $0.folder.appendingPathComponent(KosmicKrispLibrary.icdName).path)
        }
    }
}
