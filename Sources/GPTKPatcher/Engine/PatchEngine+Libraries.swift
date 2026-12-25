import Foundation

/// The builds stored on this Mac: listing, choosing, adding and removing them. Nothing is ever
/// chosen without the user, so a selection whose build has gone falls back to Unchanged.
extension PatchEngine {
    /// Adds a file to its library off the main thread, one at a time, and then selects it.
    private func add<Build: Sendable>(_ url: URL,
                                      importing: ReferenceWritableKeyPath<PatchEngine, URL?>,
                                      status: ReferenceWritableKeyPath<PatchEngine, DropStatus>,
                                      selected: @escaping @MainActor () -> DropStatus,
                                      using importer: @escaping @Sendable (URL, CancellationToken) throws -> Build,
                                      then select: @escaping @MainActor (Build) -> Void) {
        guard !isBusy else { return }
        let token = CancellationToken()
        importToken = token
        isCancelling = false
        self[keyPath: importing] = url
        self[keyPath: status] = .checking("Adding to the library…")
        if case .cancelled = phase { phase = .idle }
        Task.detached(priority: .userInitiated) {
            let result = Result { try importer(url, token) }
            await MainActor.run {
                self.importToken = nil
                self.isCancelling = false
                self[keyPath: importing] = nil
                switch result {
                case .success(let build): select(build)
                case .failure(is CancellationError): self[keyPath: status] = selected()
                case .failure(let error): self[keyPath: status] = .failed(Self.reason(for: error))
                }
            }
        }
    }

    /// Removes a stored build, or says on its row why it couldn't.
    private func remove(_ name: String, status: ReferenceWritableKeyPath<PatchEngine, DropStatus>,
                        using remove: () throws -> Void, then update: () -> Void) {
        guard !isBusy else { return }
        do {
            try remove()
            update()
        } catch { self[keyPath: status] = .failed("Couldn't remove \(name). \(error.localizedDescription)") }
    }

    // MARK: Toolkits

    private var toolkitSelectionStatus: DropStatus { selectedToolkit.map { .ok($0.version) } ?? .empty }

    func refreshToolkits() {
        toolkits = ToolkitLibrary.list(directory: toolkitDirectory)
        selectedToolkit = toolkits.first { $0.version == selectedToolkit?.version }
        if toolkits.isEmpty, case .ok = toolkitStatus { toolkitStatus = .empty }
    }

    func selectToolkit(_ toolkit: Toolkit) {
        guard !isBusy else { return }
        selectedToolkit = toolkit
        toolkitStatus = .ok(toolkit.version)
    }

    func clearToolkit() {
        selectedToolkit = nil
        toolkitStatus = .empty
    }

    func importToolkit(from url: URL) {
        add(url, importing: \.importingImage, status: \.toolkitStatus, selected: { self.toolkitSelectionStatus },
            using: { try ToolkitLibrary.importImage($0, token: $1) { _ in } }) { toolkit in
            self.refreshToolkits()
            self.selectToolkit(self.toolkits.first { $0.version == toolkit.version } ?? toolkit)
        }
    }

    func removeToolkit(_ toolkit: Toolkit) {
        remove(toolkit.displayName, status: \.toolkitStatus, using: { try ToolkitLibrary.remove(toolkit) }) {
            clearToolkit()
            refreshToolkits()
        }
    }

    func dismissToolkitError() {
        guard !isBusy else { return }
        toolkitStatus = toolkitSelectionStatus
    }

    // MARK: DXMT

    private var dxmtSelectionStatus: DropStatus { selectedDXMT.map { .ok($0.version) } ?? .empty }

    func refreshDXMT() {
        dxmtBuilds = DXMTLibrary.list()
        selectedDXMT = dxmtBuilds.first { $0.version == selectedDXMT?.version }
        if dxmtBuilds.isEmpty { dxmtStatus = .empty }
    }

    func selectDXMT(_ build: DXMTBuild) {
        selectedDXMT = build
        dxmtStatus = .ok(build.version)
    }

    func clearDXMT() {
        guard importingDXMT == nil else { return }
        selectedDXMT = nil
        dxmtStatus = .empty
    }

    func importDXMT(from url: URL) {
        add(url, importing: \.importingDXMT, status: \.dxmtStatus, selected: { self.dxmtSelectionStatus },
            using: { try DXMTLibrary.importArchive($0, token: $1) { _ in } }) { build in
            self.refreshDXMT()
            self.selectDXMT(self.dxmtBuilds.first { $0.version == build.version } ?? build)
        }
    }

    func removeDXMT(_ build: DXMTBuild) {
        remove(build.displayName, status: \.dxmtStatus, using: { try DXMTLibrary.remove(build) }) {
            clearDXMT()
            refreshDXMT()
        }
    }

    func dismissDXMTError() { dxmtStatus = dxmtSelectionStatus }

    // MARK: DXVK

    private var dxvkSelectionStatus: DropStatus { selectedDXVK.map { .ok($0.name) } ?? .empty }

    func refreshDXVK() {
        dxvkBuilds = DXVKLibrary.list()
        selectedDXVK = dxvkBuilds.first { $0.name == selectedDXVK?.name }
        if dxvkBuilds.isEmpty { dxvkStatus = .empty }
    }

    func selectDXVK(_ build: DXVKBuild) {
        selectedDXVK = build
        dxvkStatus = .ok(build.name)
    }

    func clearDXVK() {
        guard importingDXVK == nil else { return }
        selectedDXVK = nil
        dxvkStatus = .empty
    }

    func importDXVK(from url: URL) {
        add(url, importing: \.importingDXVK, status: \.dxvkStatus, selected: { self.dxvkSelectionStatus },
            using: { try DXVKLibrary.importArchive($0, token: $1) { _ in } }) { build in
            self.refreshDXVK()
            self.selectDXVK(self.dxvkBuilds.first { $0.name == build.name } ?? build)
        }
    }

    func removeDXVK(_ build: DXVKBuild) {
        remove(build.displayName, status: \.dxvkStatus, using: { try DXVKLibrary.remove(build) }) {
            clearDXVK()
            refreshDXVK()
        }
    }

    func dismissDXVKError() { dxvkStatus = dxvkSelectionStatus }

    // MARK: Vulkan drivers

    private var vulkanSelectionStatus: DropStatus {
        (selectedMoltenVK?.name ?? selectedKosmicKrisp?.name).map { .ok($0) } ?? .empty
    }

    func refreshMoltenVK() {
        moltenVKBuilds = MoltenVKLibrary.all()
        selectedMoltenVK = moltenVKBuilds.first { $0.name == selectedMoltenVK?.name }
    }

    func refreshKosmicKrisp() {
        kosmicKrispBuilds = KosmicKrispLibrary.isSupported ? KosmicKrispLibrary.list() : []
        selectedKosmicKrisp = kosmicKrispBuilds.first { $0.name == selectedKosmicKrisp?.name }
    }

    func selectMoltenVK(_ build: MoltenVKBuild) {
        selectedMoltenVK = build
        selectedKosmicKrisp = nil
        vulkanStatus = .ok(build.name)
    }

    func selectKosmicKrisp(_ build: KosmicKrispBuild) {
        selectedKosmicKrisp = build
        selectedMoltenVK = nil
        vulkanStatus = .ok(build.name)
    }

    func clearVulkan() {
        guard importingVulkan == nil else { return }
        selectedMoltenVK = nil
        selectedKosmicKrisp = nil
        vulkanStatus = .empty
    }

    func importMoltenVK(from url: URL) {
        add(url, importing: \.importingVulkan, status: \.vulkanStatus, selected: { self.vulkanSelectionStatus },
            using: { try MoltenVKLibrary.importBuild($0, token: $1) { _ in } }) { build in
            self.refreshMoltenVK()
            self.selectMoltenVK(self.moltenVKBuilds.first { $0.name == build.name } ?? build)
        }
    }

    func importKosmicKrisp(from url: URL) {
        add(url, importing: \.importingVulkan, status: \.vulkanStatus, selected: { self.vulkanSelectionStatus },
            using: { try KosmicKrispLibrary.importBuild($0, token: $1) { _ in } }) { build in
            self.refreshKosmicKrisp()
            self.selectKosmicKrisp(self.kosmicKrispBuilds.first { $0.name == build.name } ?? build)
        }
    }

    func removeMoltenVK(_ build: MoltenVKBuild) {
        remove(build.displayName, status: \.vulkanStatus, using: { try MoltenVKLibrary.remove(build) }) {
            clearVulkan()
            refreshMoltenVK()
        }
    }

    func removeKosmicKrisp(_ build: KosmicKrispBuild) {
        remove(build.displayName, status: \.vulkanStatus, using: { try KosmicKrispLibrary.remove(build) }) {
            clearVulkan()
            refreshKosmicKrisp()
        }
    }

    func dismissVulkanError() { vulkanStatus = vulkanSelectionStatus }
}
