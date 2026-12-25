import Foundation

/// Whether a toolkit can replace the one in a CrossOver without taking away something it needs.
/// The window checks first, and the patch checks the files again.
enum D3DMetalSafety {
    static let framework = "external/D3DMetal.framework/Versions/A/D3DMetal"

    /// A move to an older GPTK, which has to be confirmed. Approval covers only this pair of versions.
    struct Downgrade: Equatable, Sendable {
        let installed: String
        let candidate: String

        init?(_ lib: URL, replacing current: URL) {
            guard let installed = D3DMetalInfo.read(inLib: current).version,
                  let candidate = D3DMetalInfo.read(inLib: lib).version else { return nil }
            self.init(installed: installed, candidate: candidate)
        }

        fileprivate init?(installed: String, candidate: String) {
            guard D3DMetalVersion.isOlder(candidate, than: installed) else { return nil }
            self.installed = installed
            self.candidate = candidate
        }
    }

    /// Why this toolkit can't go in, including a downgrade that wasn't approved.
    static func replacementIssue(_ lib: URL, replacing current: URL, approved: Downgrade? = nil) -> String? {
        check(lib, replacing: current) { change in
            guard change != approved else { return nil }
            if let change, approved == nil {
                return "Installing GPTK \(change.candidate) over \(change.installed) is a downgrade. Confirm it in the app or pass --allow-downgrade for this command."
            }
            return "The GPTK versions changed after confirmation. Review the selection and try again."
        }
    }

    /// The same, leaving downgrades to be confirmed separately.
    static func compatibilityIssue(_ lib: URL, replacing current: URL) -> String? {
        check(lib, replacing: current) { _ in nil }
    }

    /// What the CrossOver needs from a toolkit, worked out from the files it has.
    private struct Needs {
        let current: URL
        /// The original toolkit. An earlier patch may already have removed something.
        let stock: URL
        var architectures: Set<String>
        /// Only runs Intel bottles, so ARM64 files a toolkit once added are not needed.
        let intelOnly: Bool
        /// Runs Intel and ARM64 bottles with separate translators, as CrossOver Preview does now.
        let dual: Bool

        init(_ current: URL) {
            let fm = FileManager.default
            let lib = current.deletingLastPathComponent()
            let wine = lib.deletingLastPathComponent().appendingPathComponent("lib/wine")
            let stock = lib.appendingPathComponent("apple_gptk.stock")
            let stockArchitectures = D3DMetalSafety.architectures(of: stock, framework)
            let armFolders = ["aarch64-unix", "aarch64-windows"]
            func hasARM(_ folder: URL) -> Bool { armFolders.contains { FileSafety.exists(folder.appendingPathComponent($0)) } }
            let hasTranslator = FileSafety.exists(wine.deletingLastPathComponent().appendingPathComponent("apple_crossarchitecture"))

            // CrossOver 25 and 26.
            let isRelease = lib.lastPathComponent == "lib64" && stockArchitectures == ["x86_64"] && !hasTranslator
                && !hasARM(stock.appendingPathComponent("wine"))
            // The Intel-only Preview, which can share a build number with the one that has both. DXMT
            // releases add ARM64 files, so this looks at the DXMT CrossOver came with.
            let dxmt = [lib.appendingPathComponent("dxmt.stock"), lib.appendingPathComponent("dxmt")]
            let isIntelPreview = lib.lastPathComponent == "lib" && fm.isDirectory(lib.appendingPathComponent("x86_64"))
                && !FileSafety.exists(lib.appendingPathComponent("aarch64"))
                && !hasARM(FileSafety.exists(dxmt[0]) ? dxmt[0] : dxmt[1])
                && fm.isDirectory(lib.appendingPathComponent("apple_gptk3"))
            let hasIntelWine = fm.fileExists(atPath: wine.appendingPathComponent("x86_64-unix/wine").path) && !hasARM(wine)

            self.current = current
            self.stock = stock
            intelOnly = hasIntelWine && (isRelease || isIntelPreview)
            dual = hasTranslator && fm.isDirectory(wine.appendingPathComponent("aarch64-unix"))
            architectures = intelOnly ? ["x86_64"]
                : D3DMetalSafety.architectures(of: current, framework).union(stockArchitectures)
            if dual { architectures.insert("arm64") }
        }
    }

    private static func check(_ lib: URL, replacing current: URL, approval: (Downgrade?) -> String?) -> String? {
        let info = D3DMetalInfo.read(inLib: lib)
        guard let installed = D3DMetalInfo.read(inLib: current).version,
              let candidate = info.version, D3DMetalVersion.compare(candidate, to: installed) != nil else {
            return "The installed or selected D3DMetal version cannot be verified. Use a fresh CrossOver and import a complete toolkit before replacing it."
        }
        if let issue = Toolkit.compatibilityIssue(version: candidate, minimumOS: info.minimumOS) { return issue }
        let supplied = architectures(of: lib, framework)
        guard !architectures(of: current, framework).isEmpty, supplied.contains("x86_64") else {
            return "The D3DMetal binary cannot be verified. Import a complete toolkit before patching."
        }
        let needs = Needs(current)
        let missing = needs.architectures.subtracting(supplied)
        if !missing.isEmpty {
            return "This toolkit would remove \(missing.sorted().joined(separator: ", ")) D3DMetal support from CrossOver. Choose Unchanged or a toolkit supporting those architectures."
        }
        return missingIntelFile(lib, needs) ?? damagedLibrary(lib) ?? missingARMFile(lib, needs) ?? loaderIssue(lib, needs)
            ?? approval(Downgrade(installed: installed, candidate: candidate))
    }

    /// The main Direct3D files. GPTK 4 dropped some extras GPTK 3 had, so only these are required.
    private static let core = ["d3d11", "d3d12", "d3d12core", "dxgi"]

    private static func missingIntelFile(_ lib: URL, _ needs: Needs) -> String? {
        for (folder, ext) in [("x86_64-windows", "dll"), ("x86_64-unix", "so")] {
            for name in core {
                let path = "wine/\(folder)/\(name).\(ext)"
                // GPTK 4 added d3d12core. CrossOver 26 runs older toolkits without it.
                let base = needs.intelOnly && name == "d3d12core" && FileSafety.exists(needs.stock) ? [needs.stock] : [needs.stock, needs.current]
                if base.contains(where: { FileSafety.exists($0.appendingPathComponent(path)) }),
                   !isFile(lib.appendingPathComponent(path)) {
                    return "This toolkit lacks \(path). Import a complete compatible toolkit."
                }
            }
        }
        return nil
    }

    private static func damagedLibrary(_ lib: URL) -> String? {
        let names = ["d3d10", "d3d11", "d3d12", "d3d12core", "dxgi", "nvapi64", "nvngx", "nvngx-on-metalfx"]
        for (folder, cpu) in [("x86_64-windows", UInt16(0x8664)), ("aarch64-windows", UInt16(0xaa64))] {
            for name in names {
                let path = "wine/\(folder)/\(name).dll"
                let file = lib.appendingPathComponent(path)
                if FileSafety.exists(file), machine(file) != cpu {
                    return "The Windows DLL at \(path) is damaged or has the wrong architecture. Import a complete compatible toolkit."
                }
            }
        }
        for (folder, cpu) in [("x86_64-unix", "x86_64"), ("aarch64-unix", "arm64")] {
            for name in names {
                let path = "wine/\(folder)/\(name).so"
                if FileSafety.exists(lib.appendingPathComponent(path)), !architectures(of: lib, path).contains(cpu) {
                    return "The Wine library at \(path) is damaged or lacks \(cpu). Import a complete compatible toolkit."
                }
            }
        }
        return nil
    }

    private static func missingARMFile(_ lib: URL, _ needs: Needs) -> String? {
        guard !needs.intelOnly else { return nil }
        let fm = FileManager.default
        for (sub, ext) in [("wine/aarch64-windows", "dll"), ("wine/aarch64-unix", "so")] {
            var files = Set(needs.dual ? core.map { "\($0).\(ext)" } : [])
            for base in [needs.current, needs.stock] where fm.isDirectory(base.appendingPathComponent(sub)) {
                guard let names = try? fm.contentsOfDirectory(atPath: base.appendingPathComponent(sub).path) else {
                    return "CrossOver's ARM64 toolkit files cannot be read. Use a fresh CrossOver download."
                }
                // CrossOver Preview has its own translator, so one in a toolkit isn't needed.
                for name in names where !needs.dual || !name.hasPrefix("libcrossarchitecture.") {
                    files.insert(name.replacingOccurrences(of: "nvngx-on-metalfx.", with: "nvngx."))
                }
            }
            for name in files.sorted() where name.hasSuffix(".dll") || name.hasSuffix(".so") {
                // The DLSS library counts under either of its names.
                let names = [name, name.replacingOccurrences(of: "nvngx.", with: "nvngx-on-metalfx.")]
                if !names.contains(where: { isFile(lib.appendingPathComponent(sub + "/" + $0)) }) {
                    return "This toolkit lacks \(sub)/\(name), which this CrossOver needs. Choose Unchanged or import a complete compatible toolkit."
                }
            }
        }
        return nil
    }

    private static func loaderIssue(_ lib: URL, _ needs: Needs) -> String? {
        let loader = "external/libd3dshared.dylib"
        guard [needs.current, needs.stock, lib].contains(where: { FileSafety.exists($0.appendingPathComponent(loader)) }),
              !needs.architectures.isSubset(of: architectures(of: lib, loader)) else { return nil }
        return "The toolkit's D3DMetal loader is missing or lacks architectures required by this CrossOver. Import a complete compatible toolkit."
    }

    private static func architectures(of folder: URL, _ file: String) -> Set<String> {
        Set(MoltenVKLibrary.architectures(of: folder.appendingPathComponent(file)))
    }

    private static func isFile(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path) && !FileManager.default.isDirectory(url)
    }

    /// The processor type in a Windows DLL's header, or nil when it isn't one.
    private static func machine(_ url: URL) -> UInt16? {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let dos = try? file.read(upToCount: 64), dos.count == 64, dos.starts(with: [0x4d, 0x5a]) else { return nil }
        let offset = dos[60..<64].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard offset >= 64, (try? file.seek(toOffset: offset)) != nil,
              let pe = try? file.read(upToCount: 24), pe.count == 24, pe.starts(with: [0x50, 0x45, 0, 0]) else { return nil }
        return UInt16(pe[4]) | UInt16(pe[5]) << 8
    }
}
