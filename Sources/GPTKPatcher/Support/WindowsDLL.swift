import Foundation

enum WindowsDLL {
    /// The processor type in a Windows DLL's header, or nil when it isn't one.
    static func machine(_ url: URL) -> UInt16? {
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
