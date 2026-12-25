import Foundation

/// A CrossOver that this app has patched, found by its receipt file.
struct PatchedApp: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String
    let gptkVersion: String
    /// Everything the patch put in, as in the app's name: "GPTK 4.0b3, DXVK 3.1.1".
    var carries = ""
    let patchedAt: Date?
    /// The app no longer has the toolkit its receipt records, as after a CrossOver update.
    var patchReplaced = false

    var id: String { url.path }
    var globalConfig: URL { url.appendingPathComponent("Contents/SharedSupport/CrossOver/etc/CrossOver.conf") }
    var folderDescription: String {
        url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}

/// Finds patched apps in the usual folders and remembers any elsewhere.
enum PatchedAppRegistry {
    private static let key = "patchedApps"
    /// Apps the user removed from the list, which would otherwise be found again.
    private static let hiddenKey = "hiddenPatchedApps"
    static let receiptName = "gptkpatcher-receipt.json"
    static let receiptPath = "Contents/SharedSupport/CrossOver/" + receiptName

    static func remember(_ url: URL) {
        var paths = UserDefaults.standard.stringArray(forKey: key) ?? []
        let path = url.standardizedFileURL.path
        paths.removeAll { $0 == path }
        paths.insert(path, at: 0)
        UserDefaults.standard.set(paths, forKey: key)
        var hidden = UserDefaults.standard.stringArray(forKey: hiddenKey) ?? []
        hidden.removeAll { $0 == path }
        UserDefaults.standard.set(hidden, forKey: hiddenKey)
    }

    static func forget(_ url: URL) {
        let path = url.standardizedFileURL.path
        var paths = UserDefaults.standard.stringArray(forKey: key) ?? []
        paths.removeAll { $0 == path }
        UserDefaults.standard.set(paths, forKey: key)
        var hidden = UserDefaults.standard.stringArray(forKey: hiddenKey) ?? []
        if !hidden.contains(path) { hidden.append(path) }
        UserDefaults.standard.set(hidden, forKey: hiddenKey)
    }

    static func load() -> [PatchedApp] {
        let fm = FileManager.default
        var candidates: [URL] = (UserDefaults.standard.stringArray(forKey: key) ?? []).map { URL(fileURLWithPath: $0) }
        let home = fm.homeDirectoryForCurrentUser
        for folder in [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")] {
            let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names where name.hasSuffix(".app") && name.localizedCaseInsensitiveContains("crossover") {
                candidates.append(folder.appendingPathComponent(name))
            }
        }
        let hidden = Set(UserDefaults.standard.stringArray(forKey: hiddenKey) ?? [])
        var seen = Set<String>()
        var apps: [PatchedApp] = []
        var unavailable: [String] = []
        for url in candidates {
            let path = url.standardizedFileURL.path
            guard !seen.contains(path), !hidden.contains(path) else { continue }
            seen.insert(path)
            if let app = read(url) {
                apps.append(app)
            } else if !fm.fileExists(atPath: url.deletingLastPathComponent().path) {
                unavailable.append(path)   // its volume isn't mounted; keep remembering it
            }
        }
        UserDefaults.standard.set(apps.map(\.url.path) + unavailable, forKey: key)
        return apps
    }

    /// What a patched app carries, from its receipt.
    static func components(at url: URL) -> [(name: String, detail: String)] {
        guard let data = try? Data(contentsOf: url.appendingPathComponent(receiptPath)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var found: [(String, String)] = []
        if let recorded = json["gptkD3DMetalVersion"] as? String {
            let installed = (try? CrossOverBundle(url: url))?.installedD3DMetalVersion
            found.append(("Game Porting Toolkit", installed ?? recorded))
        }
        if let version = json["dxmtVersion"] as? String { found.append(("DXMT", version)) }
        if let build = json["moltenVKBuild"] as? String {
            let known = MoltenVKLibrary.known(for: build)
            let version = json["moltenVKVersion"] as? String
            let parts = [known?.title ?? build, known?.games, version.map { "MoltenVK \($0)" }].compactMap { $0 }
            found.append(("MoltenVK", parts.joined(separator: " · ")))
        }
        if let build = json["dxvkBuild"] as? String { found.append(("DXVK", DXVKLibrary.displayName(for: build))) }
        if let build = json["kosmicKrispBuild"] as? String { found.append(("KosmicKrisp", KosmicKrispLibrary.displayName(for: build))) }
        return found
    }

    static func read(_ url: URL) -> PatchedApp? {
        let receipt = url.appendingPathComponent(receiptPath)
        guard let data = try? Data(contentsOf: receipt),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let bundle = try? CrossOverBundle(url: url) else { return nil }
        let recorded = json["gptkD3DMetalVersion"] as? String
        let installed = bundle.installedD3DMetalVersion
        let version = installed ?? recorded ?? "?"
        let date = (json["date"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        let replaced = recorded != nil && installed != nil && recorded != installed
        let carries = replaced ? "Bundled D3DMetal \(version)"
            : PatchReceipt.read(receipt).map(PatchJob.nameComponent(for:)) ?? "GPTK \(version)"
        return PatchedApp(url: url, name: bundle.name, gptkVersion: version, carries: carries, patchedAt: date,
                          patchReplaced: replaced)
    }
}
