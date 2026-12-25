import Foundation

enum BottleEnv {
    struct Bottle: Identifiable, Hashable, Sendable {
        let name: String
        let conf: URL
        /// Set up by an administrator, so its settings are read-only.
        var managed = false
        var id: String { conf.path }
    }

    static func editableBottles(app: CrossOverBundle? = nil) throws -> [Bottle] {
        try discover(app: app).filter { !$0.managed }
    }

    /// Every bottle CrossOver and CrossOver Preview would find, from the same settings they read.
    static func discover(app: CrossOverBundle? = nil,
                         environment: [String: String] = ProcessInfo.processInfo.environment,
                         home: URL = FileManager.default.homeDirectoryForCurrentUser,
                         preferredDirectory: String? = nil) throws -> [Bottle] {
        let userFolder = home.appendingPathComponent("Library/Application Support/CrossOver")
        var bottlePath = environment["CX_BOTTLE_PATH"]
        var managedPath = environment["CX_MANAGED_BOTTLE_PATH"]
        var configuredPath: String?
        for conf in [app?.globalConfig, userFolder.appendingPathComponent("CrossOver.conf")].compactMap({ $0 }) {
            guard let data = try? Data(contentsOf: conf) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            bottlePath = CXConfig.value(of: "CX_BOTTLE_PATH", inText: text) ?? bottlePath
            managedPath = CXConfig.value(of: "CX_MANAGED_BOTTLE_PATH", inText: text) ?? managedPath
            configuredPath = CXConfig.value(of: "BottlePath", inText: text, sectionName: "[CrossOver]") ?? configuredPath
        }
        // CrossOver's window keeps the location in its preferences. Only the real home has those.
        let preference = preferredDirectory ?? (home == FileManager.default.homeDirectoryForCurrentUser
            ? CFPreferencesCopyAppValue("BottleDir" as CFString, "com.codeweavers.CrossOver" as CFString) as? String : nil)
        let privateRoot = [bottlePath, configuredPath, preference].compactMap { $0 }.first { !$0.isEmpty }
            ?? userFolder.appendingPathComponent("Bottles").path
        let managedRoot = managedPath.flatMap { $0.isEmpty ? nil : $0 } ?? "/Library/Application Support/CrossOver/Bottles"

        var bottles: [Bottle] = []
        var seen = Set<String>()
        // Managed first, so a location in both lists stays read-only.
        for (path, managed) in [(managedRoot, true), (privateRoot, false)] {
            for folder in folders(in: path, app: app, environment: environment, home: home) {
                for name in ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() {
                    let conf = folder.appendingPathComponent(name).appendingPathComponent("cxbottle.conf")
                    guard FileSafety.exists(conf), seen.insert(conf.resolvingSymlinksInPath().path).inserted else { continue }
                    bottles.append(Bottle(name: name, conf: conf, managed: managed))
                }
            }
        }
        return bottles
    }

    /// The folders in a colon-separated search path, with variables expanded as CrossOver does
    /// but without a shell. One that can't be resolved is skipped.
    private static func folders(in searchPath: String, app: CrossOverBundle?, environment: [String: String], home: URL) -> [URL] {
        var path = searchPath.replacingOccurrences(of: "${HOME}", with: home.path)
            .replacingOccurrences(of: "${USER}", with: environment["USER"] ?? NSUserName())
        if let app { path = path.replacingOccurrences(of: "${CX_ROOT}", with: app.sharedSupport.path) }
        return path.split(separator: ":").compactMap { component in
            var root = String(component)
            for (token, value) in [("~", home.path), ("$HOME", home.path), ("$CX_ROOT", app?.sharedSupport.path)] {
                if let value, root == token || root.hasPrefix(token + "/") { root = value + root.dropFirst(token.count) }
            }
            // Longest names first, so $FOO doesn't match inside $FOOBAR.
            for (name, value) in environment.sorted(by: { $0.key.count > $1.key.count }) {
                root = root.replacingOccurrences(of: "${\(name)}", with: value).replacingOccurrences(of: "$" + name, with: value)
            }
            guard root.hasPrefix("/"), !root.contains("$") else { return nil }
            let folder = URL(fileURLWithPath: root)
            return FileSafety.exists(folder) ? folder : nil
        }
    }
}
