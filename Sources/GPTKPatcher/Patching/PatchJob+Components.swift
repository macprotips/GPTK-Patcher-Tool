import Foundation

/// Installing DXMT, DXVK, MoltenVK and KosmicKrisp. The first stock copy of anything replaced is
/// kept as `.stock`, and `backup` puts back exactly what was there if a later step fails.
extension PatchJob {
    /// Where an item is made ready before it takes its place.
    private func staged(_ item: URL) -> URL {
        item.deletingLastPathComponent().appendingPathComponent(".\(item.lastPathComponent).new")
    }

    /// Makes an item elsewhere and swaps it in, so a force quit never leaves half of one.
    private func replace(_ item: URL, _ make: (URL) throws -> Void) throws {
        let new = staged(item)
        if FileSafety.exists(new) { try fm.removeItem(at: new) }
        defer { try? fm.removeItem(at: new) }
        try make(new)
        guard FileSafety.exists(item) else { return try fm.moveItem(at: new, to: item) }
        // Not every disk format can swap.
        if renamex_np(new.path, item.path, UInt32(RENAME_SWAP)) != 0 {
            try fm.removeItem(at: item)
            try fm.moveItem(at: new, to: item)
        }
    }

    /// Clears what a force quit left half made.
    func clearUnfinishedFiles(in app: CrossOverBundle) throws {
        let layers = ["lib/dxmt", "lib/dxvk"].map { app.sharedSupport.appendingPathComponent($0) }
        let items = layers + app.moltenVKSlots() + app.kosmicKrispSlots.map(\.switchFile)
        for item in items.flatMap({ [$0, $0.appendingPathExtension("stock")] }) where FileSafety.exists(staged(item)) {
            try FileSafety.requireContained(staged(item), in: app.url)
            try fm.removeItem(at: staged(item))
        }
    }

    // MARK: DXMT and DXVK

    /// Installs a build in `lib/dxmt` or `lib/dxvk`, or leaves it when it is already there. Returns
    /// the stock copy, or nil when this CrossOver has no such folder.
    func installLayer(_ kind: String, name: String, from build: URL, alreadyIn installed: Bool, fillingFrom1x: Bool = false,
                      in copy: CrossOverBundle, backup: FileBackup) throws -> URL? {
        let dir = copy.sharedSupport.appendingPathComponent("lib/" + kind.lowercased())
        let stock = dir.appendingPathExtension("stock")
        let marker = "x86_64-windows/d3d11.dll"
        func isComplete(_ folder: URL) -> Bool { fm.fileExists(atPath: folder.appendingPathComponent(marker).path) }

        // A release can be imported again under the same name, so its files have to match too.
        if installed, FileSafety.exists(stock), isComplete(dir), isComplete(build), holds(build, in: dir) {
            log("\(name) is already installed here; leaving it as it is.")
            return stock
        }
        try token.checkpoint()
        guard isComplete(build) else {
            throw PatchError.io("The library copy of \(name) is incomplete. Remove it from the \(kind) menu and add it again.")
        }
        guard fm.isDirectory(dir) else {
            log("Warning: this CrossOver has no lib/\(kind.lowercased()) folder, so \(kind) was skipped.")
            return nil
        }
        try FileSafety.requireContained(stock, in: copy.url)
        try Shell.check("/bin/chmod", ["-R", "u+w", dir.path], token: token)
        try backup.capture(dir)
        try backup.capture(stock)
        if !FileSafety.exists(stock) {
            try replace(stock) { try fm.copyItem(at: dir, to: $0) }
            log("Kept the stock \(kind) as \(stock.lastPathComponent)")
        }
        log("Copying \(name) files from the library…")
        try replace(dir) { new in
            try Shell.check("/bin/cp", ["-Rp", build.path, new.path], token: token)
            for manifest in [DXMTLibrary.manifestName, DXVKLibrary.manifestName] {
                try? fm.removeItem(at: new.appendingPathComponent(manifest))
            }
            try Shell.check("/bin/chmod", ["-R", "u+w", new.path], token: token)
            try Quarantine.strip(under: new, token: token)

            // Releases are often Intel only, and CrossOver Preview needs its ARM64 files too.
            for arch in visibleItems(in: stock) {
                let (source, target) = (stock.appendingPathComponent(arch), new.appendingPathComponent(arch))
                if !FileSafety.exists(target) {
                    try fm.copyItem(at: source, to: target)
                    log("Kept the stock \(arch) \(kind) files; this build does not ship them.")
                } else if fillingFrom1x {
                    for file in visibleItems(in: source) where !FileSafety.exists(target.appendingPathComponent(file)) {
                        try fm.copyItem(at: source.appendingPathComponent(file), to: target.appendingPathComponent(file))
                        log("Kept the stock \(arch)/\(file); this build does not ship it.")
                    }
                }
            }
            guard isComplete(new) else {
                throw PatchError.io("\(name) did not install correctly: \(marker) is missing afterwards.")
            }
        }
        log("\(name) is in place.")
        return stock
    }

    private func visibleItems(in folder: URL) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    /// Whether every file of a library build is in the folder unchanged.
    private func holds(_ build: URL, in folder: URL) -> Bool {
        ((try? fm.subpathsOfDirectory(atPath: build.path)) ?? []).allSatisfy { path in
            let file = build.appendingPathComponent(path)
            return fm.isDirectory(file) || [DXMTLibrary.manifestName, DXVKLibrary.manifestName].contains(path)
                || fm.contentsEqual(atPath: file.path, andPath: folder.appendingPathComponent(path).path)
        }
    }

    // MARK: MoltenVK

    /// The slots already holding this build, or nil. Names can repeat, so the files are compared too.
    private func installedMoltenVK(_ build: MoltenVKBuild, in copy: CrossOverBundle, receipt: PatchReceipt?) -> [String]? {
        guard let name = receipt?.moltenVKBuild, name == build.name,
              let slots = receipt?.moltenVKSlots, !slots.isEmpty else { return nil }
        let live = Set(copy.moltenVKSlots().map { $0.path })
        for relative in slots {
            let slot = copy.url.appendingPathComponent(relative)
            guard FileSafety.contains(slot, in: copy.url), live.contains(slot.path),
                  FileSafety.exists(slot.appendingPathExtension("stock")),
                  fm.contentsEqual(atPath: slot.path, andPath: build.dylib.path) else { return nil }
        }
        return slots
    }

    /// Replaces each libMoltenVK.dylib whose architectures the build has, unless it is already in.
    /// Returns the slots holding it, relative to the app.
    func installMoltenVK(_ build: MoltenVKBuild, in copy: CrossOverBundle, receipt: PatchReceipt?,
                         backup: FileBackup) throws -> [String] {
        if let kept = installedMoltenVK(build, in: copy, receipt: receipt) {
            log("MoltenVK \u{201C}\(build.name)\u{201D} is already installed here; leaving it as it is.")
            return kept
        }
        try token.checkpoint()
        guard MoltenVKLibrary.isValid(build.path) else {
            throw PatchError.io("The library copy of the MoltenVK build \u{201C}\(build.name)\u{201D} is incomplete. Remove it from the Vulkan menu and add it again.")
        }
        let slots = copy.moltenVKSlots()
        guard !slots.isEmpty else {
            log("Warning: this CrossOver has no libMoltenVK.dylib, so MoltenVK was skipped.")
            return []
        }
        let supplied = Set(MoltenVKLibrary.architectures(of: build.dylib))
        var relative: [String] = []

        for slot in slots {
            try token.checkpoint()
            let stock = slot.appendingPathExtension("stock")
            try FileSafety.requireContained(stock, in: copy.url)
            let needed = MoltenVKLibrary.architectures(of: FileSafety.exists(stock) ? stock : slot)
            guard !needed.isEmpty, Set(needed).isSubset(of: supplied) else {
                log("Skipped \(slot.deletingLastPathComponent().lastPathComponent)/libMoltenVK.dylib. Required architectures: \(needed.joined(separator: ", ")). Available: \(supplied.sorted().joined(separator: ", ")).")
                // An earlier build doesn't stay behind in this one's place.
                if FileSafety.exists(stock) {
                    try backup.capture(slot)
                    try replace(slot) { try fm.copyItem(at: stock, to: $0) }
                }
                continue
            }
            try backup.capture(slot)
            try backup.capture(stock)
            if !FileSafety.exists(stock) {
                try replace(stock) { try fm.copyItem(at: slot, to: $0) }
                log("Kept the stock \(slot.lastPathComponent) in \(slot.deletingLastPathComponent().lastPathComponent)/ as \(stock.lastPathComponent)")
            }
            try replace(slot) {
                try fm.copyItem(at: build.dylib, to: $0)
                try Shell.check("/bin/chmod", ["755", $0.path], token: token)
            }
            guard Set(needed).isSubset(of: Set(MoltenVKLibrary.architectures(of: slot))) else {
                throw PatchError.io("The installed MoltenVK is missing a required architecture.")
            }
            relative.append(copy.relativePath(slot))
            log("Installed MoltenVK \u{201C}\(build.name)\u{201D} into \(slot.deletingLastPathComponent().lastPathComponent)/")
        }

        guard !relative.isEmpty else {
            throw PatchError.io("This MoltenVK build doesn't work with this CrossOver. Choose another one.")
        }
        return relative
    }

    // MARK: KosmicKrisp

    /// For each kind of bottle, puts the driver and its loader beside MoltenVK, and the switch where
    /// Wine looks first. MoltenVK itself is not touched.
    func installKosmicKrisp(_ build: KosmicKrispBuild, in copy: CrossOverBundle, backup: FileBackup) throws {
        try token.checkpoint()
        guard KosmicKrispLibrary.isValid(build.path) else {
            throw PatchError.io("The library copy of \(build.displayName) is incomplete. Remove it from the Vulkan menu and add it again.")
        }
        guard let support = request.kosmicKrispSupport,
              fm.fileExists(atPath: support.appendingPathComponent(KosmicKrispLibrary.loaderName).path),
              fm.fileExists(atPath: support.appendingPathComponent(MoltenVKLibrary.dylibName).path) else {
            throw PatchError.io("This copy of GPTK Patcher Tool is missing its Vulkan loader. Download the app again.")
        }
        log("Copying \(build.displayName) from the library…")
        for slot in copy.kosmicKrispSlots {
            let (folder, switchFile) = (slot.folder, slot.switchFile)
            // The switch goes first and comes back last, so games never load an unfinished driver.
            for item in [switchFile, folder] {
                try FileSafety.requireContained(item, in: copy.url)
                try backup.capture(item)
                if FileSafety.exists(item) { try fm.removeItem(at: item) }
            }
            // Bottles this build has no driver for stay on MoltenVK.
            guard let source = build.folder(for: slot.arch) else {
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
