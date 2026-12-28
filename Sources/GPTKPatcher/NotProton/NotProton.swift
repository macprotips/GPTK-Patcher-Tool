import AppKit
import CryptoKit

/// NotProton runs Windows Steam games in the Mac's Steam, from a runner: its own copy of a CrossOver
/// app, made once per build and replaced only by Reinstall. It doesn't read CrossOver's settings.
enum NotProton {
    static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/notproton")
    }

    /// Its support folder doesn't count, since that stays behind when the app is deleted.
    static var isInstalled: Bool { appURL != nil }

    static let bundleIdentifier = "com.notproton.NotProton"
    private static let locatedKey = "notProtonAppPath"

    /// A NotProton the user pointed at, for a copy Launch Services has not indexed.
    static var locatedApp: URL? {
        guard let path = UserDefaults.standard.string(forKey: locatedKey),
              FileManager.default.isDirectory(URL(fileURLWithPath: path)) else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// Remembers it. False when the app is not NotProton.
    static func locate(_ app: URL) -> Bool {
        guard Bundle(url: app)?.bundleIdentifier == bundleIdentifier else { return false }
        UserDefaults.standard.set(app.path, forKey: locatedKey)
        return true
    }

    static var appURL: URL? {
        locatedApp ?? NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleIdentifier)
            .first { !$0.pathComponents.contains(".Trash") }
    }

    /// Where NotProton looks for CrossOver without being told.
    static var searchRoots: [URL] {
        [URL(fileURLWithPath: "/Applications"),
         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
    }

    /// The hash NotProton tells builds apart by. Patching doesn't change it.
    static func loaderHash(ofApp app: URL) -> String? {
        sha256(of: app.appendingPathComponent(sharedSupport).appendingPathComponent(loader))
    }

    static let sharedSupport = "Contents/SharedSupport/CrossOver"
    private static let loader = "lib/wine/x86_64-unix/wine"

    private static func sha256(of file: URL) -> String? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// CrossOvers the user added to NotProton by hand, from outside those folders.
    static var manualCrossOvers: [URL] {
        (UserDefaults(suiteName: bundleIdentifier)?.stringArray(forKey: "manualCrossOverPaths") ?? [])
            .map { URL(fileURLWithPath: $0) }
    }

    /// A CrossOver with its Wine files. A half-deleted one can still have those but no Info.plist.
    private static func isUsable(_ app: URL) -> Bool {
        FileManager.default.isDirectory(app.appendingPathComponent(sharedSupport + "/lib/wine"))
            && FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/Info.plist").path)
    }

    /// Every CrossOver NotProton can use, in its order: added by hand, then Preview, then by name. It
    /// uses the first of each build.
    static func discovered(in roots: [URL] = searchRoots, manual: [URL] = manualCrossOvers) -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        for root in roots {
            let entries = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            for entry in entries where entry.pathExtension == "app"
                && entry.deletingPathExtension().lastPathComponent.hasPrefix("CrossOver")
                && isUsable(entry) {
                found.append(entry.resolvingSymlinksInPath())
            }
        }
        let byHand = Set(manual.filter(isUsable)
            .map { $0.resolvingSymlinksInPath() }).subtracting(found)
        found += byHand
        func name(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent }
        func isPreview(_ url: URL) -> Bool { name(url).localizedCaseInsensitiveContains("Preview") }
        return found.sorted { a, b in
            if byHand.contains(a) != byHand.contains(b) { return byHand.contains(a) }
            if isPreview(a) != isPreview(b) { return isPreview(a) }
            if name(a) != name(b) { return name(a) < name(b) }
            return a.path < b.path
        }
    }

    static var runnersDirectory: URL {
        supportDirectory.appendingPathComponent("runners")
    }

    /// The builds NotProton has a runner for, such as `27.0.0.41073-fex`. Names with a `+` are
    /// copies of another runner and are left out.
    static func linkedBuilds(in directory: URL = runnersDirectory) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name in
            guard name.hasPrefix("crossover-"), !name.contains("+") else { return nil }
            return String(name.dropFirst("crossover-".count))
        }.sorted()
    }

    /// The CrossOver versions NotProton was set up with, such as `26.3`.
    static func linkedVersions(in directory: URL = runnersDirectory) -> [String] {
        Set(linkedBuilds(in: directory).map { $0.split(separator: ".").prefix(2).joined(separator: ".") }).sorted()
    }

    /// NotProton's copies of this CrossOver, matched by the loader as it was before NotProton
    /// changed it, since different Previews can share a version number.
    static func runners(for app: URL, in directory: URL = runnersDirectory) -> [URL] {
        guard let hash = loaderHash(ofApp: app) else { return [] }
        return linkedBuilds(in: directory)
            .map { directory.appendingPathComponent("crossover-\($0)/CrossOver") }
            .filter { root in
                let patched = root.appendingPathComponent(loader)
                let original = patched.appendingPathExtension("notproton-orig")
                return sha256(of: FileSafety.exists(original) ? original : patched) == hash
            }
    }

    /// The copies NotProton makes of a runner for games with plugins, named `crossover-<build>+…`.
    static func variants(of runner: URL) -> [URL] {
        let build = runner.deletingLastPathComponent()
        let folder = build.deletingLastPathComponent()
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix(build.lastPathComponent + "+") }.sorted()
            .map { folder.appendingPathComponent($0) }
    }

    /// The CrossOver apps NotProton copied its runners from.
    static func linkedApps(in roots: [URL] = searchRoots, manual: [URL] = manualCrossOvers,
                           runners directory: URL = runnersDirectory) -> [URL] {
        var seen: Set<String> = []
        return discovered(in: roots, manual: manual).filter { app in
            guard let hash = loaderHash(ofApp: app), seen.insert(hash).inserted else { return false }
            return !runners(for: app, in: directory).isEmpty
        }
    }

    /// True when one of NotProton's copies of `app` does not carry the patch the app has.
    static func isBehind(_ app: URL, runners: [URL]) -> Bool {
        guard let patch = try? Data(contentsOf: app.appendingPathComponent(PatchedAppRegistry.receiptPath)) else { return false }
        let copies = runners + runners.flatMap(variants).map { $0.appendingPathComponent("CrossOver") }
        return copies.contains { (try? Data(contentsOf: $0.appendingPathComponent(PatchedAppRegistry.receiptName))) != patch }
    }

    /// Whether the D3DMetal games will use reads a variable, such as D3DM_MAX_FPS. Checks NotProton's
    /// copy when there is one. D3DMetal 3 has neither the frame rate cap nor the Metal 4 switch.
    static func reads(_ variable: String, app: URL, runners: [URL]) -> Bool {
        let root = runners.first ?? app.appendingPathComponent(sharedSupport)
        return ["lib64", "lib"].contains { reads(variable, toolkit: root.appendingPathComponent("\($0)/apple_gptk")) }
    }

    static func reads(_ variable: String, toolkit folder: URL) -> Bool {
        let binary = folder.appendingPathComponent("external/D3DMetal.framework/Versions/A/D3DMetal")
        return (try? Data(contentsOf: binary, options: .mappedIfSafe))?.range(of: Data(variable.utf8)) != nil
    }
}
