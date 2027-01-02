import Foundation

/// Stored in the patched app. Keep legacy fields when updating an existing receipt.
struct PatchReceipt: Codable {
    var tool: String
    var date: Date
    var sourceCrossOver: String
    var sourceCrossOverVersion: String
    var stockD3DMetalVersion: String?
    var toolkitSource: String?
    var toolkitPath: String?
    var gptkD3DMetalVersion: String?
    var gptkDirectory: String?
    var stockBackup: String?
    var dlssAliases: [String] = []
    var dxmtVersion: String?
    var dxmtStock: String?
    var moltenVKBuild: String?
    var moltenVKVersion: String?
    var moltenVKSlots: [String]?
    var dxvkBuild: String?
    var dxvkStock: String?
    var dxvkARM64Files: [String]?
    var kosmicKrispBuild: String?
    var kosmicKrispArchitectures: [String]?
    /// Whether that build runs upstream DXVK 2.x. Nil when unknown.
    var kosmicKrispRunsDXVK2: Bool?
    var environment: [String: String]

    func write(to file: URL) throws { try JSONFile.write(self, to: file) }
    static func read(_ file: URL) -> PatchReceipt? { JSONFile.read(from: file) }

    var componentSummary: String {
        Self.components(
            gptk: gptkD3DMetalVersion, dxmt: dxmtVersion,
            dxvk: dxvkBuild.map(DXVKLibrary.displayName(for:)),
            kosmicKrisp: kosmicKrispBuild.map(KosmicKrispLibrary.displayName(for:)),
            moltenVKBuild: moltenVKBuild, moltenVKVersion: moltenVKVersion
        )
    }

    static func components(gptk: String?, dxmt: String?, dxvk: String? = nil,
                           kosmicKrisp: String? = nil, moltenVKBuild: String? = nil,
                           moltenVKVersion: String? = nil) -> String {
        var parts: [String] = []
        if let gptk { parts.append("GPTK \(gptk)") }
        if let dxmt { parts.append("DXMT \(dxmt)") }
        if let dxvk { parts.append(dxvk) }
        if moltenVKBuild != nil {
            let version = moltenVKVersion ?? ""
            parts.append(version.isEmpty ? "MoltenVK" : "MoltenVK \(version)")
        }
        if let kosmicKrisp { parts.append(kosmicKrisp) }
        if let moltenVKBuild, let legacy = MoltenVKLibrary.known(for: moltenVKBuild) {
            parts.append(legacy.tag.replacingOccurrences(of: "/", with: " "))
        }
        return parts.isEmpty ? "patched" : parts.joined(separator: ", ")
    }
}
