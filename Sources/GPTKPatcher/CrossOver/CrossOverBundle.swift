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

    func runningInstances() -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter { app in
            guard !app.isTerminated, let path = app.bundleURL else { return false }
            if path.resolvingSymlinksInPath().standardizedFileURL == url.standardizedFileURL { return true }
            // Match translocated apps by both name and build.
            return path.path.contains("/AppTranslocation/")
                && path.lastPathComponent == url.lastPathComponent
                && (Bundle(url: path)?.infoDictionary?["CFBundleVersion"] as? String) == build
        }
    }

    func requireNotRunning(scan: (URL) -> [BottleEnv.AppProcess]? = BottleEnv.processesUsingApp) throws {
        let active = !runningInstances().isEmpty
        // Processes can disappear between ps and lsof. Retry only an incomplete snapshot.
        let first = scan(url)
        if active { try explainRunning(first ?? []) }
        guard let running = first ?? scan(url) else {
            throw PatchError.io("Couldn't check whether \(url.lastPathComponent) is running, so nothing was changed. Quit it and any games or bottles it opened, then try again.")
        }
        if !running.isEmpty || !runningInstances().isEmpty { try explainRunning(running) }
    }

    /// Programs Wine runs for a bottle itself, not for anything the user opened.
    private static let bottleServices: Set<String> = [
        "services.exe", "plugplay.exe", "svchost.exe", "winedevice.exe", "rpcss.exe",
        "explorer.exe", "conhost.exe", "rundll32.exe", "tabtip.exe",
        "wine", "wineloader", "wineboot.exe", "winewrapper.exe",
    ]

    func explainRunning(_ running: [BottleEnv.AppProcess]) throws {
        let name = url.deletingPathExtension().lastPathComponent
        let programs = running.filter { !Self.bottleServices.contains($0.name.lowercased()) && !BottleEnv.isServer($0.name) }
        if !running.isEmpty, programs.isEmpty {
            // Allow time for Wine services to exit before treating them as orphaned.
            if running.allSatisfy({ $0.seconds > 120 }) {
                throw PatchError.leftoverServices(app: name)
            }
            throw PatchError.stillRunning("A \(name) bottle is still closing in the background. Wait a few seconds, then try again.")
        }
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

    func requireFirstLaunchApproval() throws {
        if try Quarantine.hasPendingApproval(at: url) { throw PatchError.firstLaunchRequired }
    }

    /// "CrossOver 26.3" or, for preview builds whose short version is a date, "CrossOver Preview 27.0.0.40921".
    var displayVersion: String {
        isPreview ? "\(name) \(build)" : "\(name) \(version)"
    }

    var sharedSupport: URL { url.appendingPathComponent("Contents/SharedSupport/CrossOver") }
    var receiptURL: URL { url.appendingPathComponent(PatchedAppRegistry.receiptPath) }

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

    /// CrossOver 26 uses lib64. Preview has a separate driver for each architecture.
    func moltenVKSlots() -> [URL] {
        let fm = FileManager.default
        let candidates = ["lib64", "lib/x86_64", "lib/aarch64", "lib"].map {
            sharedSupport.appendingPathComponent($0).appendingPathComponent(MoltenVKLibrary.dylibName)
        }
        return candidates.filter { fm.fileExists(atPath: $0.path) }
    }

    /// Opening for write without writing checks App Management access.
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

    var installedKosmicKrispArchitectures: Set<String> {
        let fm = FileManager.default
        return Set(kosmicKrispSlots.filter {
            fm.fileExists(atPath: $0.switchFile.path)
                && fm.fileExists(atPath: $0.folder.appendingPathComponent(KosmicKrispLibrary.icdName).path)
                && MachO.architectures(of: $0.folder.appendingPathComponent(KosmicKrispLibrary.driverName)).contains($0.arch)
        }.map(\.arch))
    }

    var hasKosmicKrisp: Bool { !installedKosmicKrispArchitectures.isEmpty }

    func missingLayer(dxmt: Bool, dxvk: Bool) -> String? {
        for (name, selected) in [("DXMT", dxmt), ("DXVK", dxvk)] where selected {
            if !FileManager.default.isDirectory(sharedSupport.appendingPathComponent("lib/" + name.lowercased())) {
                return "This CrossOver has no \(name) folder. Choose Unchanged for \(name)."
            }
        }
        return nil
    }

    func kosmicKrispIssue(_ build: KosmicKrispBuild?) -> String? {
        guard let build else { return nil }
        let slots = Set(kosmicKrispSlots.map(\.arch))
        guard !slots.isEmpty else { return "This CrossOver can't use KosmicKrisp." }
        guard slots.isDisjoint(with: build.architectures) else { return nil }
        return slots.contains("x86_64") ? "This CrossOver needs the x86_64 KosmicKrisp build."
            : "This CrossOver needs the ARM64 KosmicKrisp build."
    }

    // Like installLayer, use the stock folder for architectures missing from a new build.
    func dxvkRequirements(for build: DXVKBuild?, arch: String) -> DXVKRequirements {
        let live = sharedSupport.appendingPathComponent("lib/dxvk")
        let stock = live.appendingPathExtension("stock")
        var folder = (build?.path ?? live).appendingPathComponent(arch)
        if build != nil, !FileSafety.exists(folder) {
            folder = (FileSafety.exists(stock) ? stock : live).appendingPathComponent(arch)
        }
        return DXVKRequirements(folder.appendingPathComponent("d3d11.dll"))
    }

    func dxvkWarning(_ dxvk: DXVKBuild?, driver: KosmicKrispBuild?, removing: Bool,
                     forNotProton: Bool, installedDrivers: Set<String>, installedRunsDXVK2: Bool?) -> String? {
        guard dxvk != nil || driver != nil || removing else { return nil }
        let slots = Set(kosmicKrispSlots.map(\.arch))
        let switchedOff = !forNotProton && driver == nil && !removing && !installedDrivers.isEmpty
            && CXConfig.value(of: KosmicKrispLibrary.switchVariable, in: globalConfig) != "1"
        let drivers = removing || switchedOff ? [] : driver.map { slots.intersection($0.architectures) } ?? installedDrivers
        let supportsFillMode = driver == nil ? installedRunsDXVK2 : driver?.runsDXVK2

        enum Risk { case missingDriver, missingFeature }
        func risk(_ file: DXVKRequirements, in arch: String) -> Risk? {
            guard slots.contains(arch) else { return nil }
            if !drivers.contains(arch) { return file.needsVulkan13 ? .missingDriver : nil }
            return file.needsFillModeNonSolid && supportsFillMode == false ? .missingFeature : nil
        }

        // Both bottle types share i386, but load separate 64-bit libraries.
        let x64 = dxvkRequirements(for: dxvk, arch: "x86_64-windows")
        let x32 = dxvkRequirements(for: dxvk, arch: "i386-windows")
        let intel64 = risk(x64, in: "x86_64")
        let intel32 = risk(x32, in: "x86_64")
        let arm32 = risk(x32, in: "arm64")
        let arm64 = risk(dxvkRequirements(for: dxvk, arch: DXVKLibrary.armFolder), in: "arm64")
        let risks = [intel64, intel32, arm64, arm32].compactMap { $0 }
        guard !risks.isEmpty else { return nil }

        let bits = intel64 == nil && arm64 == nil ? "32-bit " : intel32 == nil && arm32 == nil ? "64-bit " : ""
        let intelOnly = arm32 == nil && arm64 == nil && slots.contains("arm64")
        let armOnly = intel64 == nil && intel32 == nil
        let bottles = intelOnly ? " in Intel bottles" : armOnly ? " in ARM64 bottles" : ""
        let games = "\(bits)DXVK games\(bottles)"
        if risks.allSatisfy({ $0 == .missingDriver }) {
            if switchedOff { return "KosmicKrisp is off by default. \(games) may not start." }
            let arch = drivers.isEmpty ? "" : intelOnly ? "x86_64 " : "ARM64 "
            return "\(games) may not start without \(arch)KosmicKrisp."
        }
        if risks.allSatisfy({ $0 == .missingFeature }) {
            return "\(games) may not start with this KosmicKrisp build."
        }
        return "\(games) may not start with this driver combination."
    }
}
