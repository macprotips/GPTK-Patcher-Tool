import Foundation

/// D3DMetal's `D3DM_MTL4` switch. Leaving it out means the toolkit's default, so off has to be
/// written as "0".
enum Metal4Mode: String, CaseIterable, Identifiable {
    case automatic, on, off
    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return "Default"
        case .on: return "On"
        case .off: return "Off"
        }
    }

    /// The value to store, or nil to remove the line.
    var storedValue: String? {
        switch self {
        case .automatic: return nil
        case .on: return "1"
        case .off: return "0"
        }
    }

    static func from(stored: String?) -> Metal4Mode {
        guard let stored else { return .automatic }
        return (Int(stored.trimmingCharacters(in: .whitespaces)) ?? 0) != 0 ? .on : .off
    }

    static let defaultDescription = "Default lets the toolkit decide. GPTK 4 beta 4 uses Metal 4 by default on macOS 27 or later."
}

/// DXMT's options, kept in one variable: `d3d11.preferredMaxFrameRate=60;dxgi.forceSDR=True`.
enum DXMTConfig {
    static let frameRateKey = "d3d11.preferredMaxFrameRate"

    private static func entries(_ value: String?) -> [String] {
        (value ?? "").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func key(of entry: String) -> String {
        String(entry.prefix(while: { $0 != "=" })).trimmingCharacters(in: .whitespaces)
    }

    /// Every option except the frame limiter, so anything else set here survives a change.
    static func otherOptions(in value: String?) -> [String] {
        entries(value).filter { key(of: $0).caseInsensitiveCompare(frameRateKey) != .orderedSame }
    }

    static func frameRate(in value: String?) -> Int? {
        entries(value).first { key(of: $0).caseInsensitiveCompare(frameRateKey) == .orderedSame }
            .flatMap { Int($0.drop(while: { $0 != "=" }).dropFirst().trimmingCharacters(in: .whitespaces)) }
    }

    /// 0 is DXMT's own default and means no limit.
    static func string(keeping others: [String], frameRate: Int) -> String {
        (others + ["\(frameRateKey)=\(frameRate)"]).joined(separator: ";")
    }
}

/// The settings a patch writes, app-wide or for a bottle.
struct GraphicsSettings: Sendable, Equatable {
    var fpsCap: Int? = nil
    var metalHUD = false
    /// What the installed MoltenVK build's games need. Empty when none was installed.
    var moltenVK: [String: String] = [:]
    var storeInCopy = true

    /// Every key this can write, with nil for one that wasn't asked for.
    var assignments: [(key: String, value: String?)] {
        [("D3DM_MAX_FPS", fpsCap.map(String.init)),
         ("MTL_HUD_ENABLED", metalHUD ? "1" : nil)]
            + MoltenVKLibrary.allSettings.keys.sorted().map { ($0, moltenVK[$0]) }
    }

    var summary: String {
        let choices = assignments.compactMap { key, value in value.map { "\(key)=\($0)" } }
        return choices.isEmpty ? "unchanged" : choices.joined(separator: ", ")
    }

    func describe(_ changes: [String]) -> String {
        changes.isEmpty ? "already set" : changes.joined(separator: ", ")
    }

    /// Writes the settings to one config file and returns the keys that changed. Anything not set
    /// here is left as it is. A bottle that sets a cap repeats the app-wide DXMT options, since DXMT
    /// reads one string.
    func apply(to conf: URL, inheriting defaults: URL? = nil) throws -> [String] {
        // Removes what the last MoltenVK build's games needed, unless it was edited by hand.
        let stale = moltenVK.isEmpty ? [:] : MoltenVKLibrary.allSettings.filter {
            moltenVK[$0.key] == nil && CXConfig.value(of: $0.key, in: conf) == $0.value
        }
        var list = assignments.filter { $0.value != nil || stale[$0.key] != nil }
        // DXMT has its own cap, so both are set.
        if let fpsCap {
            let own = DXMTConfig.otherOptions(in: CXConfig.value(of: "DXMT_CONFIG", in: conf))
            let keys = Set(own.map(DXMTConfig.key(of:)))
            let inherited = defaults.map { DXMTConfig.otherOptions(in: CXConfig.value(of: "DXMT_CONFIG", in: $0)) } ?? []
            list.append(("DXMT_CONFIG", DXMTConfig.string(keeping: inherited.filter { !keys.contains(DXMTConfig.key(of: $0)) } + own, frameRate: fpsCap)))
        }
        return try CXConfig.apply(list, to: conf)
    }
}

/// The settings in the options popover, as one config file has them.
struct GraphicsOptions: Equatable, Sendable {
    var fpsEnabled = false
    var fpsValue = 60
    var hud = false
    var metal4 = Metal4Mode.automatic
    /// Other DXMT options set in this file, kept through every change and a reset.
    var dxmtOptions: [String] = []
    /// The same from the app-wide file. DXMT reads one string, so a bottle that sets a cap has to
    /// repeat these or lose them.
    var inheritedDXMTOptions: [String] = []

    static func load(from conf: URL, inheriting defaults: URL? = nil) -> GraphicsOptions {
        func effective(_ key: String) -> String? {
            if let own = CXConfig.rawValue(of: key, in: conf) { return own == CXConfig.undefined ? nil : own }
            return defaults.flatMap { CXConfig.value(of: key, in: $0) }
        }
        let dxmt = effective("DXMT_CONFIG")
        let cap = effective("D3DM_MAX_FPS").flatMap(Int.init) ?? DXMTConfig.frameRate(in: dxmt) ?? 0
        let own = DXMTConfig.otherOptions(in: CXConfig.value(of: "DXMT_CONFIG", in: conf))
        let ownKeys = Set(own.map(DXMTConfig.key(of:)))
        let inherited = defaults.map { DXMTConfig.otherOptions(in: CXConfig.value(of: "DXMT_CONFIG", in: $0)) } ?? []
        return GraphicsOptions(fpsEnabled: cap > 0, fpsValue: cap > 0 ? cap : 60,
                               hud: effective("MTL_HUD_ENABLED") == "1",
                               metal4: Metal4Mode.from(stored: CXConfig.value(of: "D3DM_MTL4", in: conf)),
                               dxmtOptions: own,
                               inheritedDXMTOptions: inherited.filter { !ownKeys.contains(DXMTConfig.key(of: $0)) })
    }

    func changes(from saved: GraphicsOptions) -> [(String, String?)] {
        var result: [(String, String?)] = []
        if fpsEnabled != saved.fpsEnabled || (fpsEnabled && fpsValue != saved.fpsValue) {
            // D3DMetal reads the first and DXMT the second.
            result.append(("D3DM_MAX_FPS", fpsEnabled ? String(fpsValue) : "0"))
            result.append(("DXMT_CONFIG", DXMTConfig.string(keeping: inheritedDXMTOptions + dxmtOptions,
                                                            frameRate: fpsEnabled ? fpsValue : 0)))
        }
        if hud != saved.hud { result.append(("MTL_HUD_ENABLED", hud ? "1" : "0")) }
        if metal4 != saved.metal4 { result.append(("D3DM_MTL4", metal4.storedValue)) }
        return result
    }

    /// Removes every setting this app writes, but keeps DXMT options someone set by hand.
    func reset() -> [(String, String?)] {
        AppSettings.keys.map { key in
            key == "DXMT_CONFIG" && !dxmtOptions.isEmpty ? (key, dxmtOptions.joined(separator: ";")) : (key, nil)
        }
    }
}
