import XCTest
@testable import GPTKPatcher

extension StabilityTests {
    func testFileBackupRestoresContentsPermissionsAndAbsentFiles() throws {
        let existing = try write("old", "existing")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: existing.path)
        let new = root.appendingPathComponent("new")
        let backup = try FileBackup()
        try backup.capture(existing)
        try backup.capture(new)
        try Data("new".utf8).write(to: existing)
        try Data().write(to: new)
        XCTAssertTrue(backup.restore().isEmpty)
        XCTAssertEqual(try String(contentsOf: existing), "old")
        XCTAssertTrue(fm.isExecutableFile(atPath: existing.path))
        XCTAssertFalse(fm.fileExists(atPath: new.path))
    }

    func testQuarantineRemovalIsCheckedAndCanBeRolledBack() throws {
        let child = try write("payload", "bundle/file")
        let bundle = child.deletingLastPathComponent()
        try quarantine(bundle)
        try quarantine(child)
        let backup = try FileBackup()
        XCTAssertEqual(try Quarantine.strip(under: bundle, backup: backup), 2)
        XCTAssertTrue(backup.restore().isEmpty)
        XCTAssertGreaterThan(getxattr(bundle.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW), 0)
        XCTAssertThrowsError(try Quarantine.strip(under: root.appendingPathComponent("missing")))
    }

    func testOperationLockRejectsConcurrentMutationAndUnlocks() throws {
        let lock = try OperationLock(directory: root)
        XCTAssertThrowsError(try OperationLock(directory: root))
        lock.unlock()
        XCTAssertNoThrow(try OperationLock(directory: root))
    }

    func testAChildInheritingOutputDoesNotHoldTheCommandOpen() throws {
        let start = Date()
        let result = try Shell.run("/bin/sh", ["-c", "sleep 2 & printf done"], timeout: 5)
        XCTAssertEqual(result.stdout, "done")
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
    }

    func testProcessTimeoutStopsTheChild() throws {
        let start = Date()
        XCTAssertThrowsError(try Shell.run("/bin/sleep", ["20"], timeout: 0.1))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testProcessCancellationPropagates() throws {
        let token = CancellationToken()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { token.cancel() }
        XCTAssertThrowsError(try Shell.check("/bin/sleep", ["20"], token: token)) { XCTAssertTrue($0 is CancellationError) }
    }

    func testMachORejectsIncompleteSliceTablesAnd32BitHeaders() throws {
        let file = root.appendingPathComponent("library")
        for (format, stride) in [(UInt8(0xbe), 20), (UInt8(0xbf), 32)] {
            var data = Data([0xca, 0xfe, 0xba, format, 0, 0, 0, 2])
            for cpu in [UInt8(7), UInt8(12)] {
                data.append(contentsOf: [1, 0, 0, cpu])
                data.append(Data(count: stride - 4))
            }
            try data.write(to: file)
            XCTAssertEqual(MachO.architectures(of: file), ["x86_64", "arm64"])
            try data.dropLast().write(to: file)
            XCTAssertTrue(MachO.architectures(of: file).isEmpty)
        }
        try Data([0xce, 0xfa, 0xed, 0xfe, 7, 0, 0, 1]).write(to: file)
        XCTAssertTrue(MachO.architectures(of: file).isEmpty)
    }

    func testImportLinksMustSurviveRelocationAndStayInTheBuild() throws {
        let file = try write("valid", "build/driver")
        let folder = file.deletingLastPathComponent()
        let link = folder.appendingPathComponent("alias")
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "driver")
        XCTAssertNoThrow(try FileSafety.validateLinks(in: folder))
        _ = try write("outside", "outside")
        for target in ["../outside", "missing", file.path] {
            try fm.removeItem(at: link)
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: target)
            XCTAssertThrowsError(try FileSafety.validateLinks(in: folder))
        }
    }

    func testFailedLibraryReplacementPreservesPreviousBuild() throws {
        let file = try write("previous", "library/dxvk/d3d11.dll")
        let library = root.appendingPathComponent("library")
        XCTAssertThrowsError(try BuildLibrary.store(root.appendingPathComponent("missing"), as: "dxvk", in: library))
        XCTAssertEqual(try Data(contentsOf: file), Data("previous".utf8))
    }
}
