import AppKit

/// Steam overwrites launch options on exit. Only edit them while it is closed.
enum Steam {
    struct Game: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
    }

    static var root: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Steam")
    }

    static let bundleIdentifier = "com.valvesoftware.steam"

    static var running: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
    }

    /// Every installed game, by name.
    static func games(root: URL = root) -> [Game] {
        let fm = FileManager.default
        let folders = (try? String(contentsOf: root.appendingPathComponent("config/libraryfolders.vdf"), encoding: .utf8))
            .map { VDF.values(of: "path", in: $0) } ?? []
        var found: [Game] = []
        for library in Set(folders + [root.path]).sorted() {
            let apps = URL(fileURLWithPath: library).appendingPathComponent("steamapps")
            for file in (try? fm.contentsOfDirectory(atPath: apps.path)) ?? [] where file.hasPrefix("appmanifest_") {
                guard let manifest = try? String(contentsOf: apps.appendingPathComponent(file), encoding: .utf8),
                      let id = VDF.values(of: "appid", in: manifest).first,
                      let name = VDF.values(of: "name", in: manifest).first,
                      // Steam's shared files, listed like a game.
                      !name.hasPrefix("Steamworks Common"),
                      !found.contains(where: { $0.id == id }) else { continue }
                found.append(Game(id: id, name: name))
            }
        }
        return found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The signed-in account's settings: the one Steam wrote most recently.
    static func localConfig(root: URL = root) -> URL? {
        let fm = FileManager.default
        let userdata = root.appendingPathComponent("userdata")
        return ((try? fm.contentsOfDirectory(atPath: userdata.path)) ?? [])
            .map { userdata.appendingPathComponent($0).appendingPathComponent("config/localconfig.vdf") }
            .compactMap { url in
                (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date).map { (url, $0) }
            }
            .max { $0.1 < $1.1 }?.0
    }

    /// Each game's launch options, empty where it has none.
    static func launchOptions(for games: [Game], config: URL? = localConfig()) -> [String: String] {
        guard let config, let text = try? String(contentsOf: config, encoding: .utf8) else { return [:] }
        let found = VDF.launchOptions(in: text)
        return Dictionary(uniqueKeysWithValues: games.map { ($0.id, found[$0.id] ?? "") })
    }

    typealias Edit = (app: String, edit: (String) -> String)

    /// The settings file with the edits made, without writing it.
    private static func applying(_ edits: [Edit], config: URL?) throws -> (file: URL, before: String, after: String) {
        guard let config,
              let info = try? config.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink != true,
              let text = try? String(contentsOf: config, encoding: .utf8) else {
            throw PatchError.io("Steam's settings could not be read. Open Steam and sign in once, then try again.")
        }
        guard let edited = VDF.editingLaunchOptions(edits, in: text) else {
            throw PatchError.io("Steam's settings are not laid out as expected, so nothing was changed.")
        }
        return (config, text, edited)
    }

    /// Checks the edits can be made, before Steam is asked to quit for them.
    static func validate(_ edits: [Edit], config: URL? = localConfig()) throws {
        _ = try applying(edits, config: config)
    }

    static func editLaunchOptions(_ edits: [Edit], config: URL? = localConfig(),
                                  steamIsRunning: Bool = !running.isEmpty, backupURL: URL? = nil) throws {
        guard !steamIsRunning else { throw PatchError.io("Quit Steam first. It overwrites launch options changed while it is open.") }
        let lock = try OperationLock()
        defer { lock.unlock() }
        let (file, before, after) = try applying(edits, config: config)
        guard after != before else { return }
        let backup = backupURL ?? file.appendingPathExtension("gptkpatcher.bak")
        let original = Data(before.utf8)
        guard try Data(contentsOf: file) == original else {
            throw PatchError.io("Steam’s settings changed. Reopen the game settings and try again.")
        }
        if backupURL == nil {
            try original.write(to: backup, options: .atomic)
        } else {
            try original.write(to: backup, options: .withoutOverwriting)
        }
        try after.write(to: file, atomically: true, encoding: .utf8)
    }
}
