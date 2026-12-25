import AppKit
import CryptoKit

/// NotProton runs Windows Steam games in the macOS Steam client, out of a runner it copies from
/// a CrossOver app. What matters here, from its source:
///
/// - A build is recognised by the SHA-256 of `lib/wine/x86_64-unix/wine`. Patching leaves that
///   file and ntdll.dll alone, so a patched CrossOver is still a supported build.
/// - Set-up copies the whole SharedSupport/CrossOver folder into the runner, then patches the
///   loader and ntdll.dll there. Only Reinstall copies it again, so `update` carries a later
///   patch across.
/// - One row per build: of several same-build apps in /Applications or ~/Applications the first
///   in its order wins and the rest cannot be picked (NotProtonNot/NotProton#279).
/// - CrossOver.conf and cxbottle.conf are never read, so settings written there do not apply.
enum NotProton {
    static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/notproton")
    }

    static func hasSupportFolder(at directory: URL = supportDirectory) -> Bool {
        FileManager.default.isDirectory(directory)
    }

    /// The app itself, or the folder it leaves once it has been run.
    static var isInstalled: Bool { appURL != nil || hasSupportFolder() }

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
        locatedApp ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }

    /// Where NotProton looks for CrossOver without being told.
    static var searchRoots: [URL] {
        [URL(fileURLWithPath: "/Applications"),
         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
    }

    /// The file NotProton fingerprints to tell builds apart.
    static func loaderHash(ofApp app: URL) -> String? {
        sha256(of: app.appendingPathComponent(sharedSupport).appendingPathComponent(loader))
    }

    private static let sharedSupport = "Contents/SharedSupport/CrossOver"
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

    /// Every CrossOver NotProton lists, in its order: added by hand, then Preview, then by name.
    /// The first of each build is the one it uses.
    static func discovered(in roots: [URL] = searchRoots, manual: [URL] = manualCrossOvers) -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        for root in roots {
            let entries = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            for entry in entries where entry.pathExtension == "app"
                && entry.deletingPathExtension().lastPathComponent.hasPrefix("CrossOver")
                && fm.isDirectory(entry.appendingPathComponent(sharedSupport + "/lib/wine")) {
                found.append(entry.resolvingSymlinksInPath())
            }
        }
        let byHand = Set(manual.filter { fm.isDirectory($0.appendingPathComponent(sharedSupport + "/lib/wine")) }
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

    /// The builds NotProton holds a runner for, as it names them (`27.0.0.41073`,
    /// `27.0.0.41073-fex`). A name with a `+` is assembled from another and is left out.
    static func linkedBuilds(in directory: URL = runnersDirectory) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name in
            guard name.hasPrefix("crossover-"), !name.contains("+") else { return nil }
            return String(name.dropFirst("crossover-".count))
        }.sorted()
    }

    /// NotProton's copies of this CrossOver: the runners whose loader, as it was before
    /// NotProton patched it, is the app's. The ARM64 Preview shares a version number with the
    /// regular one, so the number alone cannot tell them apart.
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

    /// The copies of a runner NotProton builds for games that use a plugin, as `crossover-<build>+…`.
    static func variants(of runner: URL) -> [URL] {
        let build = runner.deletingLastPathComponent()
        let folder = build.deletingLastPathComponent()
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix(build.lastPathComponent + "+") }.sorted()
            .map { folder.appendingPathComponent($0) }
    }

    /// The CrossOver apps NotProton has a runner for: the first of each build in its own order,
    /// which is the one it copies from.
    static func linkedApps(in roots: [URL] = searchRoots, manual: [URL] = manualCrossOvers,
                           runners directory: URL = runnersDirectory) -> [URL] {
        var seen: Set<String> = []
        return discovered(in: roots, manual: manual).filter { app in
            guard let hash = loaderHash(ofApp: app), seen.insert(hash).inserted else { return false }
            return !runners(for: app, in: directory).isEmpty
        }
    }

    /// True while a game or Wine tool runs from this runner, a plugin's copy of it or a game
    /// launcher, as NotProton checks before it removes one. Unknown counts as running.
    static func isRunning(from runner: URL) -> Bool {
        guard let result = try? Shell.run("/bin/ps", ["-axww", "-o", "comm="]), result.status == 0 else { return true }
        let build = runner.deletingLastPathComponent()
        let support = build.deletingLastPathComponent().deletingLastPathComponent()
        let prefixes = [build.path + "/", build.path + "+", support.appendingPathComponent("launchers").path + "/"]
        return result.stdout.split(separator: "\n").contains { line in
            prefixes.contains { line.trimmingCharacters(in: .whitespaces).hasPrefix($0) }
        }
    }

    /// A linked runner can be ahead of its source app. Never infer permission
    /// to replace that version from approval for a different installation.
    private static func toolkitTargets(for app: CrossOverBundle, in directory: URL) -> [URL] {
        guard let current = try? app.gptkDirectory() else { return [] }
        let parent = current.deletingLastPathComponent().lastPathComponent
        return runners(for: app.url, in: directory).map {
            $0.appendingPathComponent(parent + "/apple_gptk")
        }.filter(FileSafety.exists)
    }

    static func downgrades(_ lib: URL, for app: CrossOverBundle, in directory: URL = runnersDirectory) -> [URL: D3DMetalSafety.Downgrade] {
        var changes: [URL: D3DMetalSafety.Downgrade] = [:]
        for target in toolkitTargets(for: app, in: directory) {
            changes[target.standardizedFileURL] = D3DMetalSafety.Downgrade(lib, replacing: target)
        }
        return changes
    }

    static func checkToolkit(_ lib: URL, for app: CrossOverBundle, in directory: URL = runnersDirectory,
                             approved: [URL: D3DMetalSafety.Downgrade]) throws {
        for target in toolkitTargets(for: app, in: directory) {
            if let issue = D3DMetalSafety.replacementIssue(lib, replacing: target, approved: approved[target.standardizedFileURL]) {
                throw PatchError.io("NotProton’s copy was left unchanged. " + issue)
            }
        }
    }

    /// What `update` would refuse, checked before the app itself is changed, so a patch does not
    /// leave the app and NotProton's copy out of step. A game can still start in between.
    static func requireReady(for app: CrossOverBundle, in directory: URL = runnersDirectory,
                             isRunning: (URL) -> Bool = NotProton.isRunning) throws {
        let runners = runners(for: app.url, in: directory)
        guard !runners.isEmpty else { return }
        let lock = open(directory.deletingLastPathComponent().deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            if lock >= 0 { close(lock) }
            throw PatchError.io("NotProton is changing its files. Wait for it to finish, then try again.")
        }
        flock(lock, LOCK_UN)
        close(lock)
        guard !runners.contains(where: isRunning) else {
            throw PatchError.io("A game is still running through NotProton. Quit it, then try again.")
        }
    }

    /// Copies what a patch put in `app` into NotProton's copies of it, leaving what NotProton
    /// patched there alone. Runs under NotProton's installation lock and is refused while a game
    /// is running. Every file is copied before any is swapped, and a failed swap puts back the
    /// ones already made. False when NotProton has no copy.
    static func update(from app: URL, in directory: URL = runnersDirectory,
                       approved: [URL: D3DMetalSafety.Downgrade] = [:],
                       isRunning: (URL) -> Bool = NotProton.isRunning) throws -> Bool {
        let fm = FileManager.default
        let source = app.appendingPathComponent(sharedSupport)
        guard let receipt = PatchReceipt.read(source.appendingPathComponent(PatchedAppRegistry.receiptName)) else { return false }

        // The lock NotProton takes for set-up and Reinstall: the folder its own sits in.
        let lock = open(directory.deletingLastPathComponent().deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            if lock >= 0 { close(lock) }
            throw PatchError.io("NotProton is changing its files. Wait for it to finish, then try again.")
        }
        defer { flock(lock, LOCK_UN); close(lock) }

        // Looked up under the lock, so a runner NotProton was removing is not written to.
        let runners = runners(for: app, in: directory)
        guard !runners.isEmpty else { return false }
        let busy = PatchError.io("A game is still running through NotProton. Quit it, then try again.")
        guard !runners.contains(where: isRunning) else { throw busy }

        let prefix = sharedSupport + "/"
        var paths = [receipt.gptkDirectory, receipt.stockBackup, receipt.dxmtStock, receipt.dxvkStock].compactMap { $0 }
        if receipt.dxmtStock != nil { paths.append(prefix + "lib/dxmt") }
        if receipt.dxvkStock != nil { paths.append(prefix + "lib/dxvk") }
        for slot in receipt.moltenVKSlots ?? [] { paths += [slot, slot + ".stock"] }
        let items = paths.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
            + kosmicKrispItems + [PatchedAppRegistry.receiptName]

        // A nil staged copy takes the target out: KosmicKrisp once the app no longer has it, and
        // plugin copies, which NotProton builds again from the updated runner at the next launch.
        struct Swap { let staged: URL?; let target, old: URL }
        var swaps: [Swap] = []
        defer { swaps.forEach { if let staged = $0.staged { try? fm.removeItem(at: staged) } } }
        for runner in runners {
            // Only what this app put there is taken out again.
            let hadKosmicKrisp = PatchReceipt.read(runner.appendingPathComponent(PatchedAppRegistry.receiptName))?.kosmicKrispBuild != nil
            for item in items {
                let target = runner.appendingPathComponent(item)
                try FileSafety.requireContained(target, in: runner)
                let folder = target.deletingLastPathComponent()
                if item == "lib/apple_gptk" || item == "lib64/apple_gptk" {
                    let replacement = source.appendingPathComponent(item)
                    try FileSafety.requireContained(replacement, in: source)
                    try GPTKSource.validateLib(replacement)
                    guard fm.isDirectory(folder) else {
                        throw PatchError.io("NotProton’s toolkit folder does not match this CrossOver. Reinstall the runner in NotProton.")
                    }
                    if FileSafety.exists(target), let issue = D3DMetalSafety.replacementIssue(replacement, replacing: target, approved: approved[target.standardizedFileURL]) {
                        throw PatchError.io("NotProton’s copy was left unchanged. " + issue)
                    }
                }
                let old = folder.appendingPathComponent(".\(target.lastPathComponent).old")
                guard FileSafety.exists(source.appendingPathComponent(item)) else {
                    if kosmicKrispItems.contains(item), hadKosmicKrisp, FileSafety.exists(target) {
                        swaps.append(Swap(staged: nil, target: target, old: old))
                    }
                    continue
                }
                // Only what the runner already has room for: no folder is created in it.
                guard fm.isDirectory(folder) else { continue }
                let staged = folder.appendingPathComponent(".\(target.lastPathComponent).new")
                try? fm.removeItem(at: staged)
                swaps.append(Swap(staged: staged, target: target, old: old))
                try fm.copyItem(at: source.appendingPathComponent(item), to: staged)
                if item == "lib/apple_gptk" || item == "lib64/apple_gptk" {
                    try GPTKSource.validateLib(staged)
                    if FileSafety.exists(target), let issue = D3DMetalSafety.replacementIssue(staged, replacing: target, approved: approved[target.standardizedFileURL]) {
                        throw PatchError.io("NotProton’s copy was left unchanged. " + issue)
                    }
                }
                // As NotProton does to what it copies.
                for marker in ["com.apple.quarantine", "com.apple.provenance"] {
                    _ = try? Shell.run("/usr/bin/xattr", ["-r", "-d", marker, staged.path])
                }
            }
            // The name NotProton gives one it is removing, so it clears any left behind.
            for variant in variants(of: runner) {
                swaps.append(Swap(staged: nil, target: variant, old: variant.deletingLastPathComponent()
                    .appendingPathComponent(".\(variant.lastPathComponent).removing")))
            }
        }
        // Asked again, since copying takes a while and a game may have started.
        guard !runners.contains(where: isRunning) else { throw busy }

        var made: [Swap] = []
        do {
            for swap in swaps {
                try? fm.removeItem(at: swap.old)
                if FileSafety.exists(swap.target) { try fm.moveItem(at: swap.target, to: swap.old) }
                made.append(swap)
                if let staged = swap.staged { try fm.moveItem(at: staged, to: swap.target) }
            }
        } catch {
            for swap in made.reversed() {
                try? fm.removeItem(at: swap.target)
                if FileSafety.exists(swap.old) { try? fm.moveItem(at: swap.old, to: swap.target) }
            }
            throw error
        }
        swaps.forEach { try? fm.removeItem(at: $0.old) }
        return true
    }

    /// Where KosmicKrisp lives, relative to the runner. Not in the receipt's paths, since a
    /// removal has to reach the runner too.
    static let kosmicKrispItems = ["lib/wine/x86_64-unix/libMoltenVK.dylib", "lib/wine/aarch64-unix/libMoltenVK.dylib",
                                   "lib64/kosmickrisp", "lib/x86_64/kosmickrisp", "lib/aarch64/kosmickrisp"]

    /// True when one of NotProton's copies of `app` does not carry the patch the app has.
    static func isBehind(_ app: URL, runners: [URL]) -> Bool {
        guard let patch = try? Data(contentsOf: app.appendingPathComponent(PatchedAppRegistry.receiptPath)) else { return false }
        let copies = runners + runners.flatMap(variants).map { $0.appendingPathComponent("CrossOver") }
        return copies.contains { (try? Data(contentsOf: $0.appendingPathComponent(PatchedAppRegistry.receiptName))) != patch }
    }

    /// Whether the D3DMetal games will run reads a variable, such as D3DM_MAX_FPS: NotProton's
    /// copy when it has one, otherwise the app. D3DMetal 3 reads neither the cap nor D3DM_MTL4.
    static func reads(_ variable: String, app: URL, runners: [URL]) -> Bool {
        let root = runners.first ?? app.appendingPathComponent(sharedSupport)
        return ["lib64", "lib"].contains { reads(variable, toolkit: root.appendingPathComponent("\($0)/apple_gptk")) }
    }

    /// Whether the D3DMetal in a toolkit folder reads a variable.
    static func reads(_ variable: String, toolkit folder: URL) -> Bool {
        let binary = folder.appendingPathComponent("external/D3DMetal.framework/Versions/A/D3DMetal")
        return (try? Data(contentsOf: binary, options: .mappedIfSafe))?.range(of: Data(variable.utf8)) != nil
    }
}
