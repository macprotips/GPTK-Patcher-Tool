import Foundation

enum MachO {
    /// Read supported 64-bit slices without requiring Xcode's lipo.
    static func architectures(of file: URL) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4096), header.count >= 8 else { return [] }

        func word(at offset: Int) -> UInt32 {
            header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).bigEndian }
        }

        func architecture(_ cpu: UInt32) -> String? {
            switch cpu {
            case 0x0100_0007: return "x86_64"
            case 0x0100_000c: return "arm64"
            default: return nil
            }
        }

        let magic = word(at: 0)
        switch magic {
        case 0xcafe_babe, 0xcafe_babf:
            // Universal binaries use a big-endian table with 32- or 64-bit file offsets.
            let count = Int(word(at: 4))
            let stride = magic == 0xcafe_babe ? 20 : 32
            guard (1..<32).contains(count), header.count >= 8 + count * stride else { return [] }
            return (0..<count).compactMap { architecture(word(at: 8 + $0 * stride)) }
        case 0xcffa_edfe:
            return architecture(word(at: 4).byteSwapped).map { [$0] } ?? []
        case 0xfeed_facf:
            return architecture(word(at: 4)).map { [$0] } ?? []
        default:
            return []
        }
    }
}
