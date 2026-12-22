import Foundation

/// Shared by the form and the job. The job reads the files again before changing the app.
enum D3DMetalSafety {
    static let framework = "external/D3DMetal.framework/Versions/A/D3DMetal"

    // A directory name alone doesn't prove that the Windows loader can use a DLL.
    // Restrict this check to graphics shims. Apple's ARM emulator helper is itself x64.
    private static func machine(_ url: URL) -> UInt16? {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let dos = try? file.read(upToCount: 64), dos.count == 64, dos.starts(with: [0x4d, 0x5a]) else { return nil }
        let offset = dos[60..<64].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard offset >= 64, (try? file.seek(toOffset: offset)) != nil,
              let pe = try? file.read(upToCount: 24), pe.count == 24, pe.starts(with: [0x50, 0x45, 0, 0]) else { return nil }
        return UInt16(pe[4]) | UInt16(pe[5]) << 8
    }

    struct Downgrade: Equatable, Sendable {
        let installed: String
        let candidate: String

        init?(_ lib: URL, replacing current: URL) {
            guard let installed = D3DMetalInfo.read(inLib: current).version,
                  let candidate = D3DMetalInfo.read(inLib: lib).version else { return nil }
            self.init(installed: installed, candidate: candidate)
        }

        fileprivate init?(installed: String, candidate: String) {
            guard D3DMetalVersion.isOlder(candidate, than: installed) else { return nil }
            self.installed = installed
            self.candidate = candidate
        }
    }

    /// Approval covers only this version pair. Check real files both before the
    /// transaction and again after copying, while rollback is still possible.
    static func replacementIssue(_ lib: URL, replacing current: URL, approved: Downgrade? = nil) -> String? {
        check(lib, replacing: current) { change in
            guard change != approved else { return nil }
            if let change, approved == nil {
                return "Installing GPTK \(change.candidate) over \(change.installed) is a downgrade. Confirm it in the app or pass --allow-downgrade for this command."
            }
            return "The GPTK versions changed after confirmation. Review the selection and try again."
        }
    }

    static func compatibilityIssue(_ lib: URL, replacing current: URL) -> String? {
        check(lib, replacing: current) { _ in nil }
    }

    private static func check(_ lib: URL, replacing current: URL, approval: (Downgrade?) -> String?) -> String? {
        let info = D3DMetalInfo.read(inLib: lib)
        guard let installed = D3DMetalInfo.read(inLib: current).version,
              let candidate = info.version, D3DMetalVersion.compare(candidate, to: installed) != nil else {
            return "The installed or selected D3DMetal version cannot be verified. Use a fresh CrossOver and import a complete toolkit before replacing it."
        }
        if let issue = Toolkit.compatibilityIssue(version: candidate, minimumOS: info.minimumOS) { return issue }
        var required = Set(MoltenVKLibrary.architectures(of: current.appendingPathComponent(framework)))
        let supplied = Set(MoltenVKLibrary.architectures(of: lib.appendingPathComponent(framework)))
        guard !required.isEmpty, supplied.contains("x86_64") else {
            return "The D3DMetal binary cannot be verified. Import a complete toolkit before patching."
        }
        // An earlier in-place patch may already have dropped an architecture. The
        // original bundle still describes the requirements of this CrossOver build.
        let stock = current.deletingLastPathComponent().appendingPathComponent("apple_gptk.stock")
        let stockArch = Set(MoltenVKLibrary.architectures(of: stock.appendingPathComponent(framework)))
        required.formUnion(stockArch)
        // A universal toolkit can add unused ARM files to an Intel-only 25/26
        // installation. Only relax that requirement with positive stock evidence.
        let parent = current.deletingLastPathComponent()
        let wine = parent.deletingLastPathComponent().appendingPathComponent("lib/wine")
        let fm = FileManager.default
        let separateTranslator = FileSafety.exists(wine.deletingLastPathComponent().appendingPathComponent("apple_crossarchitecture"))
        let armFolders = ["aarch64-unix", "aarch64-windows"]
        let intelWine = fm.fileExists(atPath: wine.appendingPathComponent("x86_64-unix/wine").path)
            && !armFolders.contains { FileSafety.exists(wine.appendingPathComponent($0)) }
        let classic = parent.lastPathComponent == "lib64" && stockArch == ["x86_64"] && !separateTranslator
            && !armFolders.contains { FileSafety.exists(stock.appendingPathComponent("wine/" + $0)) }
        // The Intel-only and dual Wine Previews can have identical build numbers
        // and identical universal toolkits. Check the other architecture slots.
        // A newer DXMT release adds ARM files to any CrossOver, so ask what it came with.
        let dxmt = FileSafety.exists(parent.appendingPathComponent("dxmt.stock")) ? "dxmt.stock/" : "dxmt/"
        let intelPreview = parent.lastPathComponent == "lib"
            && fm.isDirectory(parent.appendingPathComponent("x86_64"))
            && !FileSafety.exists(parent.appendingPathComponent("aarch64"))
            && !armFolders.contains { FileSafety.exists(parent.appendingPathComponent(dxmt + $0)) }
            && fm.isDirectory(parent.appendingPathComponent("apple_gptk3"))
        let intelOnly = intelWine && (classic || intelPreview)
        if intelOnly { required = ["x86_64"] }
        // Earlier ARM Previews used an Intel-only GPTK. A separate Apple translator
        // plus ARM Wine identifies the newer dual-backend layout, even after a bad patch.
        let dual = separateTranslator && fm.isDirectory(wine.appendingPathComponent("aarch64-unix"))
        if dual { required.insert("arm64") }
        let missing = required.subtracting(supplied)
        if !missing.isEmpty {
            return "This toolkit would remove \(missing.sorted().joined(separator: ", ")) D3DMetal support from CrossOver. Choose Unchanged or a toolkit supporting those architectures."
        }
        // GPTK 4 retires some GPTK 3 extras (e.g. atidxx64). Check the core Intel pairings.
        for (folder, ext) in [("x86_64-windows", "dll"), ("x86_64-unix", "so")] {
            for name in ["d3d11", "d3d12", "d3d12core", "dxgi"] {
                let path = "wine/\(folder)/\(name).\(ext)"
                // GPTK 4 added d3d12core. A 26.x app whose original toolkit
                // did not use it can still run older, complete toolkits.
                let base = intelOnly && name == "d3d12core" && FileSafety.exists(stock) ? [stock] : [stock, current]
                if base.contains(where: { FileSafety.exists($0.appendingPathComponent(path)) }),
                   !fm.fileExists(atPath: lib.appendingPathComponent(path).path) || fm.isDirectory(lib.appendingPathComponent(path)) {
                    return "This toolkit lacks \(path). Import a complete compatible toolkit."
                }
            }
        }
        for (folder, cpu) in [("x86_64-windows", UInt16(0x8664)), ("aarch64-windows", UInt16(0xaa64))] {
            for name in ["d3d10", "d3d11", "d3d12", "d3d12core", "dxgi", "nvapi64", "nvngx", "nvngx-on-metalfx"] {
                let path = "wine/\(folder)/\(name).dll"
                let file = lib.appendingPathComponent(path)
                if FileSafety.exists(file), machine(file) != cpu {
                    return "The Windows DLL at \(path) is damaged or has the wrong architecture. Import a complete compatible toolkit."
                }
            }
        }
        for (folder, cpu) in [("x86_64-unix", "x86_64"), ("aarch64-unix", "arm64")] {
            for name in ["d3d10", "d3d11", "d3d12", "d3d12core", "dxgi", "nvapi64", "nvngx", "nvngx-on-metalfx"] {
                let path = "wine/\(folder)/\(name).so"
                let file = lib.appendingPathComponent(path)
                if FileSafety.exists(file), !MoltenVKLibrary.architectures(of: file).contains(cpu) {
                    return "The Wine library at \(path) is damaged or lacks \(cpu). Import a complete compatible toolkit."
                }
            }
        }
        // Preview 27 added ARM Wine shims. Preserve that support as well as the Mach-O slices.
        for sub in ["wine/aarch64-windows", "wine/aarch64-unix"] where !intelOnly {
            var files = Set<String>()
            if dual {
                let ext = sub.hasSuffix("windows") ? "dll" : "so"
                files.formUnion(["d3d11", "d3d12", "d3d12core", "dxgi"].map { "\($0).\(ext)" })
            }
            for base in [current, stock] where fm.isDirectory(base.appendingPathComponent(sub)) {
                guard let names = try? fm.contentsOfDirectory(atPath: base.appendingPathComponent(sub).path) else {
                    return "CrossOver's ARM64 toolkit files cannot be read. Use a fresh CrossOver download."
                }
                // CrossArchitecture is separate in Preview. An imported toolkit can
                // also carry an unused translator and a second name for the NGX shim.
                for name in names where !dual || !name.hasPrefix("libcrossarchitecture.") {
                    files.insert(name.replacingOccurrences(of: "nvngx-on-metalfx.", with: "nvngx."))
                }
            }
            for name in files.sorted() where name.hasSuffix(".dll") || name.hasSuffix(".so") {
                let aliasSource = name.replacingOccurrences(of: "nvngx.", with: "nvngx-on-metalfx.")
                let paths = [name, aliasSource].map { lib.appendingPathComponent(sub).appendingPathComponent($0) }
                if !paths.contains(where: { fm.fileExists(atPath: $0.path) && !fm.isDirectory($0) }) {
                    return "This toolkit lacks \(sub)/\(name), which this CrossOver needs. Choose Unchanged or import a complete compatible toolkit."
                }
            }
        }
        let loader = "external/libd3dshared.dylib"
        if [current, stock, lib].contains(where: { FileSafety.exists($0.appendingPathComponent(loader)) }),
           !required.isSubset(of: Set(MoltenVKLibrary.architectures(of: lib.appendingPathComponent(loader)))) {
            return "The toolkit's D3DMetal loader is missing or lacks architectures required by this CrossOver. Import a complete compatible toolkit."
        }
        return approval(Downgrade(installed: installed, candidate: candidate))
    }
}

enum D3DMetalOverrides {
    static let key = "D3DMETAL_FRAMEWORK_PATH"

    static let versionKey = "CX_GRAPHICS_BACKEND_VERSION"

    struct Entry: Identifiable, Sendable, Hashable {
        let label: String
        let value: String
        let bottle: BottleEnv.Bottle?
        let config: URL?
        var steamAppID: String? = nil
        var versionSelection = false
        // Include the bottle type and path check in the review identity. Switching
        // architecture invalidates a previous decision to keep an override.
        var wineArch: String?
        var compatibilityWarning: String?
        var id: String {
            (versionSelection ? "version:" : "path:") + (steamAppID.map { "steam-" + $0 } ?? config?.path ?? "environment")
        }
        var canKeep: Bool { compatibilityWarning == nil && !versionSelection && !value.isEmpty && (bottle != nil || steamAppID != nil) }

        func blocksPatch(keeping reviewed: Set<Entry>) -> Bool {
            !versionSelection && !(canKeep && reviewed.contains(self))
        }
    }

    private static func pathWarning(_ value: String, wineArch: String?, canSwitch: Bool) -> String? {
        guard canSwitch || wineArch == "arm64" else { return nil }
        let unknown = "Cannot verify this custom framework for both bottle types. Check the path or leave GPTK unchanged."
        guard value.hasPrefix("/") else { return unknown }
        let file = URL(fileURLWithPath: value).resolvingSymlinksInPath()
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return unknown }
        let slices = Set(MoltenVKLibrary.architectures(of: file))
        guard !slices.isEmpty else { return unknown }
        if !slices.contains("arm64") {
            return "This path points to an Intel-only framework. D3DMetal can fail when this bottle uses ARM64. Remove the override to use the bundled framework."
        }
        if !slices.contains("x86_64") {
            return "This path points to an ARM-only framework. D3DMetal can fail when this bottle uses Intel. Remove the override to use the bundled framework."
        }
        return nil
    }

    static func scan(app: CrossOverBundle, bottles: [BottleEnv.Bottle]? = nil, forNotProton: Bool = false,
                     environment: [String: String] = ProcessInfo.processInfo.environment,
                     home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> [Entry] {
        var result: [Entry] = []
        var seen = Set<String>()
        var configs: [(String, URL, BottleEnv.Bottle?)] = []
        if forNotProton {
            // NotProton bypasses CrossOver's configuration and takes variables from Steam.
            if let config = Steam.localConfig(root: home.appendingPathComponent("Library/Application Support/Steam")) {
                let text = String(decoding: (try? Data(contentsOf: config)) ?? Data(), as: UTF8.self)
                for (id, options) in VDF.launchOptions(in: text).sorted(by: { $0.key < $1.key }) {
                    if let value = LaunchOptions.value(of: "NOTPROTON_ENV_" + key, in: options)
                        ?? LaunchOptions.value(of: key, in: options) {
                        result.append(Entry(label: "Steam game \(id)", value: value, bottle: nil, config: config, steamAppID: id))
                    }
                }
            }
        } else {
            configs.append(("App defaults", app.globalConfig, nil))
            if let bottles {
                configs += bottles.map { ("Bottle: " + $0.name, $0.conf, $0) }
            } else {
                let userFolder = home.appendingPathComponent("Library/Application Support/CrossOver")
                let userConfig = userFolder.appendingPathComponent("CrossOver.conf")
                if FileSafety.exists(userConfig) { configs.append(("CrossOver user defaults", userConfig, nil)) }
                configs += try BottleEnv.discover(app: app, environment: environment, home: home).map {
                    ("Bottle: " + $0.name, $0.conf, $0)
                }
            }
        }
        let hasLegacy = !forNotProton && (try? app.gptkDirectory()).map {
            FileManager.default.isDirectory($0.deletingLastPathComponent().appendingPathComponent("apple_gptk3"))
        } == true
        for (label, conf, bottle) in configs {
            guard seen.insert(conf.path).inserted else { continue }
            // Read as bytes, like CrossOver. A file nobody can read can't load an override either.
            guard let data = try? Data(contentsOf: conf) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            if let value = CXConfig.value(of: key, inText: text) {
                let arch = bottle == nil ? nil : CXConfig.value(of: "WineArch", inText: text, sectionName: "[Bottle]")?.lowercased()
                let warning = pathWarning(value, wineArch: arch, canSwitch: app.hasARM64Wine)
                result.append(Entry(label: label, value: value, bottle: bottle, config: conf,
                                    wineArch: arch, compatibilityWarning: warning))
            }
            if hasLegacy, CXConfig.value(of: versionKey, inText: text) == "3" {
                result.append(Entry(label: label, value: "3", bottle: bottle, config: conf, versionSelection: true))
            }
        }
        if hasLegacy, environment[versionKey] == "3" {
            result.append(Entry(label: "Launch environment", value: "3", bottle: nil, config: nil, versionSelection: true))
        }
        if !forNotProton, let value = environment[key] {
            result.append(Entry(label: "Launch environment", value: value, bottle: nil, config: nil))
        }
        return result
    }

    static func reset(_ entry: Entry, app: CrossOverBundle) throws -> URL? {
        guard !entry.versionSelection, entry.bottle?.managed != true else {
            throw PatchError.io("This setting is read-only. Review it in CrossOver.")
        }
        guard let config = entry.config else {
            throw PatchError.io("Remove \(key) from the custom launch environment, then reopen GPTK Patcher.")
        }
        guard try config.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
              try config.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw PatchError.io("The configuration is a link or special file. Review its target before changing it.")
        }
        let changed = PatchError.io("The override changed since it was displayed. Refresh and review it again.")
        if let id = entry.steamAppID {
            let options = VDF.launchOptions(for: id, in: try String(contentsOf: config, encoding: .utf8)) ?? ""
            let value = LaunchOptions.value(of: "NOTPROTON_ENV_" + key, in: options)
                ?? LaunchOptions.value(of: key, in: options)
            guard value == entry.value else { throw changed }
            let snapshot = config.appendingPathExtension("gptkpatcher-\(UUID().uuidString).bak")
            try Steam.editLaunchOptions([(id, { options in
                LaunchOptions.setting(key, to: nil, in: LaunchOptions.setting("NOTPROTON_ENV_" + key, to: nil, in: options))
            })], config: config, backupURL: snapshot)
            return snapshot
        }
        guard CXConfig.value(of: key, in: config) == entry.value else { throw changed }
        if let bottle = entry.bottle, BottleEnv.runningBottle(for: bottle) != nil {
            throw PatchError.io("Quit the \(bottle.name) bottle before changing its framework. Running games keep the framework they already loaded.")
        }
        if entry.bottle == nil, entry.config != app.globalConfig,
           try BottleEnv.discover(app: app).contains(where: { BottleEnv.runningBottle(for: $0) != nil }) {
            throw PatchError.io("Quit running CrossOver bottles before changing the user-wide framework setting.")
        }
        return try AppSettings.apply([(key, nil)], to: app,
            bottleConfig: entry.config == app.globalConfig ? nil : entry.config, keepSnapshot: true, expectedFrameworkPath: entry.value)
    }
}
