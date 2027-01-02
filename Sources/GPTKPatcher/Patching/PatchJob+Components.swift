import Foundation

extension PatchJob {
    private func staged(_ item: URL) -> URL {
        item.deletingLastPathComponent().appendingPathComponent(".\(item.lastPathComponent).new")
    }

    /// Stage beside the target so the final swap can be atomic.
    private func replace(_ item: URL, skipIfIdentical name: String? = nil, _ make: (URL) throws -> Void) throws {
        let new = staged(item)
        if FileSafety.exists(new) { try fm.removeItem(at: new) }
        defer { try? fm.removeItem(at: new) }
        try make(new)
        if let name, fm.contentsEqual(atPath: new.path, andPath: item.path) {
            log("\(name) is already installed here; leaving it as it is.")
            return
        }
        guard FileSafety.exists(item) else { return try fm.moveItem(at: new, to: item) }
        // Not every disk format can swap.
        if renamex_np(new.path, item.path, UInt32(RENAME_SWAP)) != 0 {
            try fm.removeItem(at: item)
            try fm.moveItem(at: new, to: item)
        }
    }

    func clearUnfinishedFiles(in app: CrossOverBundle) throws {
        let layers = ["lib/dxmt", "lib/dxvk"].map { app.sharedSupport.appendingPathComponent($0) }
        let items = layers + app.moltenVKSlots() + app.kosmicKrispSlots.map(\.switchFile)
        for item in items.flatMap({ [$0, $0.appendingPathExtension("stock")] }) where FileSafety.exists(staged(item)) {
            try FileSafety.requireContained(staged(item), in: app.url)
            try fm.removeItem(at: staged(item))
        }
    }

    // MARK: DXMT and DXVK

    /// Returns the original files kept beside the installed layer.
    func installLayer(_ kind: String, name: String, from build: URL, alreadyIn installed: Bool, fillingFrom1x: Bool = false,
                      in copy: CrossOverBundle, backup: FileBackup) throws -> URL {
        let dir = copy.sharedSupport.appendingPathComponent("lib/" + kind.lowercased())
        let stock = dir.appendingPathExtension("stock")
        let marker = "x86_64-windows/d3d11.dll"
        func isComplete(_ folder: URL) -> Bool { fm.fileExists(atPath: folder.appendingPathComponent(marker).path) }

        try token.checkpoint()
        guard isComplete(build) else {
            throw PatchError.io("The library copy of \(name) is incomplete. Remove it from the \(kind) menu and add it again.")
        }
        guard fm.isDirectory(dir) else {
            throw PatchError.io("This CrossOver has no \(kind) folder. Choose Unchanged for \(kind).")
        }
        try FileSafety.validateLinks(in: build)
        let armFiles = kind == "DXVK" ? request.dxvk?.arm64Files ?? [] : []
        if kind == "DXVK", !armFiles.isEmpty || FileSafety.exists(build.appendingPathComponent(DXVKLibrary.armFolder)),
           !DXVKLibrary.validARMFiles(armFiles, in: build) {
            throw PatchError.io("The ARM64X files in the DXVK library are damaged. Add the DXVK release again.")
        }
        try FileSafety.requireContained(dir, in: copy.url)
        try FileSafety.requireContained(stock, in: copy.url)
        try backup.capture(dir)
        try backup.capture(stock)
        if !FileSafety.exists(stock) {
            try replace(stock) { try fm.copyItem(at: dir, to: $0) }
            log("Kept the stock \(kind) as \(stock.lastPathComponent)")
        }
        try Shell.check("/bin/chmod", ["-R", "u+w", dir.path], token: token)
        log("Copying \(name) files from the library…")
        // Compare the complete result, including stock files restored for omitted architectures.
        try replace(dir, skipIfIdentical: installed ? name : nil) { new in
            try Shell.check("/bin/cp", ["-Rp", build.path, new.path], token: token)
            for manifest in [DXMTLibrary.manifestName, DXVKLibrary.manifestName] {
                try? fm.removeItem(at: new.appendingPathComponent(manifest))
            }
            try Shell.check("/bin/chmod", ["-R", "u+w", new.path], token: token)
            try Quarantine.strip(under: new, token: token)

            if kind == "DXVK", !copy.hasARM64Wine, !armFiles.isEmpty {
                try fm.removeItem(at: new.appendingPathComponent(DXVKLibrary.armFolder))
            }
            // Releases are often Intel only, and CrossOver Preview needs its ARM64 files too.
            for arch in try visibleItems(in: stock) {
                let (source, target) = (stock.appendingPathComponent(arch), new.appendingPathComponent(arch))
                if !FileSafety.exists(target) {
                    try fm.copyItem(at: source, to: target)
                    log("Kept the stock \(arch) \(kind) files; this build does not ship them.")
                } else if fillingFrom1x {
                    for file in try visibleItems(in: source) where !FileSafety.exists(target.appendingPathComponent(file)) {
                        try fm.copyItem(at: source.appendingPathComponent(file), to: target.appendingPathComponent(file))
                        log("Kept the stock \(arch)/\(file); this build does not ship it.")
                    }
                }
            }
            if copy.hasARM64Wine, !armFiles.isEmpty, !DXVKLibrary.validARMFiles(armFiles, in: new) {
                throw PatchError.io("The ARM64X DXVK files could not be verified.")
            }
            guard isComplete(new) else {
                throw PatchError.io("\(name) did not install correctly: \(marker) is missing afterwards.")
            }
        }
        log("\(name) is in place.")
        return stock
    }

    private func visibleItems(in folder: URL) throws -> [String] {
        try fm.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }.sorted()
    }

    // MARK: KosmicKrisp

    /// Wine looks for the switch first. Keep the existing MoltenVK as the fallback.
    func installKosmicKrisp(_ build: KosmicKrispBuild, in copy: CrossOverBundle, backup: FileBackup) throws {
        try token.checkpoint()
        guard KosmicKrispLibrary.isValid(build.path) else {
            throw PatchError.io("The library copy of \(build.displayName) is incomplete. Remove it from the Vulkan menu and add it again.")
        }
        try FileSafety.validateLinks(in: build.path)
        guard let support = request.kosmicKrispSupport,
              fm.fileExists(atPath: support.appendingPathComponent(KosmicKrispLibrary.loaderName).path),
              fm.fileExists(atPath: support.appendingPathComponent(MoltenVKLibrary.dylibName).path) else {
            throw PatchError.io("This copy of GPTK Patcher Tool is missing its Vulkan loader. Download the app again.")
        }
        log("Copying \(build.displayName) from the library…")
        for slot in copy.kosmicKrispSlots {
            let (folder, switchFile) = (slot.folder, slot.switchFile)
            let source = build.folder(for: slot.arch)
            if build.architectures.contains(slot.arch) && source == nil {
                throw PatchError.io("The \(slot.arch) KosmicKrisp driver is missing. Import it again.")
            }
            // The switch goes first and comes back last, so games never load an unfinished driver.
            for item in [switchFile, folder] {
                try FileSafety.requireContained(item, in: copy.url)
                try backup.capture(item)
                if FileSafety.exists(item) { try fm.removeItem(at: item) }
            }
            // Bottles this build has no driver for stay on MoltenVK.
            guard let source else {
                log("This build has no \(slot.arch) driver; those bottles keep MoltenVK.")
                continue
            }
            try Shell.check("/bin/cp", ["-Rp", source.path + "/", folder.path], token: token)
            for extra in [KosmicKrispLibrary.manifestName, "x86_64", "arm64"] {
                try? fm.removeItem(at: folder.appendingPathComponent(extra))
            }
            // The app's own loader, in place of any the build brought.
            let loader = folder.appendingPathComponent(KosmicKrispLibrary.loaderName)
            try? fm.removeItem(at: loader)
            try fm.copyItem(at: support.appendingPathComponent(KosmicKrispLibrary.loaderName), to: loader)
            try KosmicKrispLibrary.driverDescription(for: folder).write(to: folder.appendingPathComponent(KosmicKrispLibrary.icdName))
            try Shell.check("/bin/chmod", ["-R", "u+w", folder.path], token: token)
            try Quarantine.strip(under: folder, token: token)
            try replace(switchFile) {
                try fm.copyItem(at: support.appendingPathComponent(MoltenVKLibrary.dylibName), to: $0)
                try Quarantine.strip(under: $0, token: token)
            }
        }
        let expected = Set(copy.kosmicKrispSlots.map(\.arch)).intersection(build.architectures)
        guard !expected.isEmpty, copy.installedKosmicKrispArchitectures == expected else {
            throw PatchError.io("Couldn’t verify the installed KosmicKrisp drivers.")
        }
        log("\(build.displayName) is in place beside MoltenVK.")
    }

    func removeKosmicKrisp(from copy: CrossOverBundle, backup: FileBackup) throws {
        for item in copy.kosmicKrispSlots.flatMap({ [$0.switchFile, $0.folder] }) where FileSafety.exists(item) {
            try FileSafety.requireContained(item, in: copy.url)
            try backup.capture(item)
            try fm.removeItem(at: item)
        }
        log("Removed KosmicKrisp; MoltenVK is the Vulkan driver again.")
    }
}
