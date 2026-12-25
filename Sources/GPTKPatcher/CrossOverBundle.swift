import AppKit

struct CrossOverBundle: Sendable {
    let url: URL
    let identifier: String
    let name: String
    let version: String
    let build: String
    /// CodeWeavers' pre-release builds ("CrossOver Preview") ship ARM64 Wine next to x86_64.
    let isPreview: Bool
    let hasARM64Wine: Bool

    init(url: URL) throws {
        let fm = FileManager.default
        // Work on the real bundle: through an alias or symlink, a "copy" would be a link to the original.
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

    var hasPatchBackup: Bool {
        guard let directory = try? gptkDirectory(),
              FileManager.default.isDirectory(directory.appendingPathExtension("stock")),
              let data = try? Data(contentsOf: url.appendingPathComponent(PatchedAppRegistry.receiptPath)),
              let receipt = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (receipt["tool"] as? String)?.hasPrefix("GPTKPatcher ") == true
            && receipt["gptkD3DMetalVersion"] is String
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
            // A never-opened download runs from a hidden translocated copy, whose path is a random
            // one and never matches. Such a copy is this app only if its build matches too:
            // matching on the file name alone refuses to patch whenever any CrossOver of that name
            // is running, including an unrelated one.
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
            // A bottle keeps its services for a few seconds after the last program quits. Ones
            // still there minutes later lost their wineserver and stay until they are quit.
            if running.allSatisfy({ $0.seconds > 120 }) {
                throw PatchError.leftoverServices(app: name)
            }
            throw PatchError.stillRunning("A \(name) bottle is still closing in the background. Wait a few seconds, then try again.")
        }
        // Naming them matters: "quit CrossOver" is no help when what is holding the app is a
        // program left behind by a bottle.
        let names = Array(Set(programs.map(\.name))).sorted()
        let list = names.isEmpty ? "" : " Still running: " + names.prefix(4).joined(separator: ", ")
            + (names.count > 4 ? ", and \(names.count - 4) more." : ".")
        throw PatchError.stillRunning("Quit \(name) and any games or bottles it opened, then try again.\(list)")
    }

    /// Ends everything running from this CrossOver: each bottle the way CrossOver's own Quit does,
    /// then CrossOver itself, then any program still holding files inside it. Blocks.
    func quitEverything() {
        for bottle in BottleEnv.runningBottles(startedFrom: url) { try? BottleEnv.quit(bottle) }
        let apps = runningInstances()
        apps.forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, apps.contains(where: { kill($0.processIdentifier, 0) == 0 }) { Thread.sleep(forTimeInterval: 0.25) }
        BottleEnv.end(apps.map(\.processIdentifier).filter { kill($0, 0) == 0 } + (BottleEnv.processesUsingApp(url) ?? []).map(\.pid))
    }

    /// Used when selecting a source and again immediately before patching. Never launches it.
    func requireFirstLaunchApproval() throws {
        if try Quarantine.hasPendingApproval(at: url) { throw PatchError.firstLaunchRequired }
    }

    /// "CrossOver 26.3" or, for preview builds whose short version is a date, "CrossOver Preview 27.0.0.40921".
    var displayVersion: String {
        isPreview ? "\(name) \(build)" : "\(name) \(version)"
    }

    var sharedSupport: URL { url.appendingPathComponent("Contents/SharedSupport/CrossOver") }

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

    /// Every libMoltenVK.dylib the build ships. CrossOver 26 keeps one in `lib64`; CrossOver
    /// Preview keeps a thin copy per architecture under `lib/x86_64` and `lib/aarch64`.
    func moltenVKSlots() -> [URL] {
        let fm = FileManager.default
        let candidates = ["lib64", "lib/x86_64", "lib/aarch64", "lib"].map {
            sharedSupport.appendingPathComponent($0).appendingPathComponent(MoltenVKLibrary.dylibName)
        }
        return candidates.filter { fm.fileExists(atPath: $0.path) }
    }

    /// False when macOS refuses changes to this app because App Management has not been allowed.
    /// Opening a file for writing and closing it changes nothing, and is enough to be refused.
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

    /// The release DXMT was built from, which it carries as a tag like `v0.72-25-gf35d839`.
    var installedDXMTVersion: String? { dxmtVersion(in: "lib/dxmt") }

    /// The DXMT CrossOver came with, whatever a patch has put in since.
    var stockDXMTVersion: String? { dxmtVersion(in: "lib/dxmt.stock") ?? installedDXMTVersion }

    private func dxmtVersion(in folder: String) -> String? {
        let dll = sharedSupport.appendingPathComponent(folder + "/x86_64-windows/d3d11.dll")
        guard let data = try? Data(contentsOf: dll, options: .mappedIfSafe) else { return nil }
        let text = String(decoding: data, as: Unicode.ASCII.self)
        let tag = try? NSRegularExpression(pattern: #"\x00v(\d+\.\d+(?:\.\d+)?(?:-\d+-g[0-9a-f]+)?)\x00"#)
        guard let match = tag?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// The DXVK in `lib/dxvk`: CrossOver's own is tagged `cxaddon-1.10.3-…`, releases `v2.7.1`.
    var installedDXVKVersion: String? {
        let dll = sharedSupport.appendingPathComponent("lib/dxvk/x86_64-windows/d3d11.dll")
        guard let data = try? Data(contentsOf: dll, options: .mappedIfSafe) else { return nil }
        let text = String(decoding: data, as: Unicode.ASCII.self)
        let tag = try? NSRegularExpression(pattern: #"\x00(?:cxaddon-|v)(\d+\.\d+(?:\.\d+)?)[-0-9A-Za-z.]*\x00"#)
        guard let match = tag?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// `lib/dxvk` holds DXVK 2.x or later, which only runs on KosmicKrisp.
    var hasDXVK2: Bool {
        let dll = sharedSupport.appendingPathComponent("lib/dxvk/x86_64-windows/d3d11.dll")
        return FileManager.default.fileExists(atPath: dll.path) && !DXVKLibrary.isVersion1(dll)
    }
    var dxvkNeedsFillModeNonSolid: Bool {
        DXVKLibrary.needsFillModeNonSolid(sharedSupport.appendingPathComponent("lib/dxvk/x86_64-windows/d3d11.dll"))
    }

    /// One per kind of bottle: `switchFile` is where Wine looks for its Vulkan driver first, and
    /// `folder`, beside CrossOver's MoltenVK, holds KosmicKrisp. CrossOver 26 has only the Intel one.
    struct KosmicKrispSlot { let arch: String; let switchFile, folder: URL }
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
