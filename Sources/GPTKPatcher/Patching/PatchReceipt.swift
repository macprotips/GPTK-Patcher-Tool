import Foundation

/// What this app put in a CrossOver, saved inside it.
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
    var kosmicKrispBuild: String?
    /// Whether that build runs upstream DXVK 2.x. Nil when unknown.
    var kosmicKrispRunsDXVK2: Bool?
    var environment: [String: String]

    func write(to file: URL) throws { try JSONFile.write(self, to: file) }
    static func read(_ file: URL) -> PatchReceipt? { JSONFile.read(from: file) }
}

extension PatchJob {
    /// Everything a patched app carries, which is what a duplicate is named after.
    static func nameComponent(for receipt: PatchReceipt) -> String {
        components(gptk: receipt.gptkD3DMetalVersion, dxmt: receipt.dxmtVersion,
                   moltenVK: receipt.moltenVKBuild.map { _ in receipt.moltenVKVersion },
                   dxvk: receipt.dxvkBuild.map(DXVKLibrary.displayName(for:)),
                   kosmicKrisp: receipt.kosmicKrispBuild.map(KosmicKrispLibrary.displayName(for:)),
                   games: games(moltenVKBuild: receipt.moltenVKBuild))
    }

    /// The games a known MoltenVK build is for.
    static func games(moltenVKBuild: String?) -> [String] {
        [moltenVKBuild.flatMap { MoltenVKLibrary.known(for: $0)?.tag }].compactMap { $0 }
    }

    static func components(gptk: String?, dxmt: String?, moltenVK: String??, dxvk: String? = nil,
                           kosmicKrisp: String? = nil, games: [String] = []) -> String {
        var parts: [String] = []
        if let gptk { parts.append("GPTK \(gptk)") }
        if let dxmt { parts.append("DXMT \(dxmt)") }
        if let dxvk { parts.append(dxvk) }
        if let moltenVK {
            // By version, since a build's own name is just a file name.
            parts.append(moltenVK.flatMap { $0.isEmpty ? nil : "MoltenVK \($0)" } ?? "MoltenVK")
        }
        if let kosmicKrisp { parts.append(kosmicKrisp) }
        // This becomes a file name, so no slashes.
        parts += games.map { $0.replacingOccurrences(of: "/", with: " ") }
        return parts.isEmpty ? "patched" : parts.joined(separator: ", ")
    }
}
