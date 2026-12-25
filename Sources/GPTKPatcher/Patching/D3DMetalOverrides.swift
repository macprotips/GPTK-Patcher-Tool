import Foundation

/// Settings that make a bottle or game load D3DMetal from its own path, so a patch wouldn't reach it.
enum D3DMetalOverrides {
    static let key = "D3DMETAL_FRAMEWORK_PATH"
    /// Set to 3, it loads CrossOver's own copy of D3DMetal 3.
    static let versionKey = "CX_GRAPHICS_BACKEND_VERSION"

    struct Entry: Identifiable, Sendable, Hashable {
        let label: String
        let value: String
        let bottle: BottleEnv.Bottle?
        let config: URL?
        var steamAppID: String? = nil
        var versionSelection = false
        /// Part of what the user reviewed, so a bottle that changes type is asked about again.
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

    /// Why a custom framework may not load in this bottle, or in the other type it could become.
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

    /// Every setting that would load a D3DMetal other than the app's.
    static func scan(app: CrossOverBundle, bottles: [BottleEnv.Bottle]? = nil, forNotProton: Bool = false,
                     environment: [String: String] = ProcessInfo.processInfo.environment,
                     home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> [Entry] {
        var result: [Entry] = []
        var seen = Set<String>()
        var configs: [(String, URL, BottleEnv.Bottle?)] = []
        if forNotProton {
            // NotProton takes variables from Steam and never reads CrossOver's settings.
            if let config = Steam.localConfig(root: home.appendingPathComponent("Library/Application Support/Steam")) {
                let text = String(decoding: (try? Data(contentsOf: config)) ?? Data(), as: UTF8.self)
                for (id, options) in VDF.launchOptions(in: text).sorted(by: { $0.key < $1.key }) {
                    if let value = steamValue(in: options) {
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
            // As bytes, since CrossOver doesn't need valid UTF-8 either.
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

    private static func steamValue(in options: String) -> String? {
        LaunchOptions.value(of: "NOTPROTON_ENV_" + key, in: options) ?? LaunchOptions.value(of: key, in: options)
    }

    /// Removes a setting, if it is still what the user reviewed. Returns the copy kept of the file.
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
            guard steamValue(in: options) == entry.value else { throw changed }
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
