import Foundation

/// Read the existing driver and display receipts from versions that could replace it.
enum MoltenVKLibrary {
    static let dylibName = "libMoltenVK.dylib"

    struct KnownBuild {
        let title: String
        let games: String
        let tag: String
    }

    static func known(for name: String) -> KnownBuild? {
        let lower = name.lowercased()
        if lower.contains("doometernal") {
            return KnownBuild(title: "Doom Eternal build", games: "Doom Eternal", tag: "DOOM Eternal")
        }
        if lower.contains("detroit") {
            return KnownBuild(title: "Detroit build", games: "Detroit: Become Human", tag: "Detroit")
        }
        if lower.contains("standard") {
            return KnownBuild(title: "Standard build", games: "Doom (2016) · Wolfenstein II", tag: "DOOM + Wolf")
        }
        return nil
    }

    /// MoltenVK reports its version as a bare "1.4.2" string inside the binary.
    static func version(of dylib: URL) -> String? {
        guard let result = try? Shell.run("/usr/bin/strings", ["-n", "5", dylib.path]), result.status == 0 else { return nil }
        return result.stdout.split(separator: "\n")
            .first { $0.range(of: "^[0-9]+\\.[0-9]+\\.[0-9]+$", options: .regularExpression) != nil }
            .map(String.init)
    }
}
