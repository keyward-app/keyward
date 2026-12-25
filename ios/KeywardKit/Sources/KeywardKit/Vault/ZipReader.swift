import Compression
import Foundation

public enum ZipError: Error, Equatable {
    case notAZip
    case truncated
    case unsupportedMethod(UInt16)
    case zip64NotSupported
    case encrypted
    case crcMismatch
    case inflatedTooLarge
    case pathTraversal
}

public struct ZipEntry: Sendable, Identifiable {
    public let id: Int
    public let path: String
    public let isDirectory: Bool
    public let compressedSize: UInt32
    public let uncompressedSize: UInt32
    public let method: UInt16
    public let isEncrypted: Bool
    /// Offset of the local file header in the archive.
    let localHeaderOffset: UInt32
}

/// Reads a ZIP archive entirely from memory. Zip64 is refused with a clear error.
/// Only methods 0 (stored) and 8 (deflate) are supported for extraction.
public struct ZipReader: Sendable {
    private static let eocdSig:  UInt32 = 0x06054b50
    private static let cdSig:    UInt32 = 0x02014b50
    private static let localSig: UInt32 = 0x04034b50
    private static let zip64EocdSig: UInt32 = 0x06064b50
    /// Maximum allowed uncompressed size per entry (zip bomb guard).
    public static let maxEntrySize = 256 * 1024 * 1024

    private let data: Data

    public init(data: Data) { self.data = data }

    // MARK: Central directory

    public func entries() throws -> [ZipEntry] {
        let eocd = try findEOCD()
        let cdOffset = eocd.cdOffset
        let cdSize   = eocd.cdSize
        let count    = eocd.count

        guard Int(cdOffset) + Int(cdSize) <= data.count else { throw ZipError.truncated }
        var pos = Int(cdOffset)
        var entries: [ZipEntry] = []
        for i in 0..<Int(count) {
            let entry = try readCDRecord(at: &pos, id: i)
            entries.append(entry)
        }
        return entries
    }

    public func extract(_ entry: ZipEntry) throws -> Data {
        guard !entry.isEncrypted else { throw ZipError.encrypted }
        guard entry.method == 0 || entry.method == 8 else { throw ZipError.unsupportedMethod(entry.method) }
        guard entry.uncompressedSize <= Self.maxEntrySize else { throw ZipError.inflatedTooLarge }

        let pos = Int(entry.localHeaderOffset)
        guard pos + 30 <= data.count else { throw ZipError.truncated }
        guard u32(at: pos) == Self.localSig else { throw ZipError.truncated }
        let nameLen  = Int(u16(at: pos + 26))
        let extraLen = Int(u16(at: pos + 28))
        let dataStart = pos + 30 + nameLen + extraLen
        guard dataStart + Int(entry.compressedSize) <= data.count else { throw ZipError.truncated }

        let compressed = data[dataStart..<(dataStart + Int(entry.compressedSize))]
        let plain: Data
        if entry.method == 0 {
            plain = Data(compressed)
        } else {
            plain = try inflate(compressed, expected: Int(entry.uncompressedSize))
        }
        guard crc32(plain) == u32(at: pos + 14) else { throw ZipError.crcMismatch }
        return plain
    }

    // MARK: Private helpers

    private struct EOCDInfo {
        let count: UInt16
        let cdSize: UInt32
        let cdOffset: UInt32
    }

    private func findEOCD() throws -> EOCDInfo {
        let n = data.count
        guard n >= 22 else { throw ZipError.notAZip }
        // Search backwards; comment is at most 65535 bytes.
        let searchStart = max(0, n - 22 - 65535)
        for i in stride(from: n - 22, through: searchStart, by: -1) {
            guard u32(at: i) == Self.eocdSig else { continue }
            // Check for zip64: a zip64 EOCD locator sits 20 bytes before the EOCD.
            if i >= 20, u32(at: i - 20) == 0x07064b50 { throw ZipError.zip64NotSupported }
            let diskCount  = u16(at: i + 8)
            let count      = u16(at: i + 10)
            let cdSize     = u32(at: i + 12)
            let cdOffset   = u32(at: i + 16)
            if diskCount != count { throw ZipError.zip64NotSupported }
            return EOCDInfo(count: count, cdSize: cdSize, cdOffset: cdOffset)
        }
        throw ZipError.notAZip
    }

    private func readCDRecord(at pos: inout Int, id: Int) throws -> ZipEntry {
        guard pos + 46 <= data.count, u32(at: pos) == Self.cdSig else { throw ZipError.truncated }
        let flags          = u16(at: pos + 8)
        let method         = u16(at: pos + 10)
        let compSize       = u32(at: pos + 20)
        let uncompSize     = u32(at: pos + 24)
        let nameLen        = Int(u16(at: pos + 28))
        let extraLen       = Int(u16(at: pos + 30))
        let commentLen     = Int(u16(at: pos + 32))
        let localOffset    = u32(at: pos + 42)
        guard pos + 46 + nameLen + extraLen + commentLen <= data.count else { throw ZipError.truncated }
        // zip64 marker: either size is 0xFFFFFFFF
        if compSize == 0xFFFFFFFF || uncompSize == 0xFFFFFFFF || localOffset == 0xFFFFFFFF {
            throw ZipError.zip64NotSupported
        }
        let nameData = data[(pos + 46)..<(pos + 46 + nameLen)]
        let path = String(data: nameData, encoding: .utf8) ?? String(data: nameData, encoding: .isoLatin1) ?? ""
        guard !path.split(separator: "/").contains("..") else { throw ZipError.pathTraversal }

        let isDirectory = path.hasSuffix("/")
        let isEncrypted = flags & 0x0001 != 0
        pos += 46 + nameLen + extraLen + commentLen
        return ZipEntry(id: id, path: path, isDirectory: isDirectory,
                        compressedSize: compSize, uncompressedSize: uncompSize,
                        method: method, isEncrypted: isEncrypted, localHeaderOffset: localOffset)
    }

    // MARK: Integer reads

    private func u16(at offset: Int) -> UInt16 {
        guard offset + 2 <= data.count else { return 0 }
        return data.withUnsafeBytes { ptr in
            ptr.loadUnaligned(fromByteOffset: offset, as: UInt16.self).littleEndian
        }
    }

    private func u32(at offset: Int) -> UInt32 {
        guard offset + 4 <= data.count else { return 0 }
        return data.withUnsafeBytes { ptr in
            ptr.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
        }
    }

    // MARK: Decompression

    private func inflate(_ compressed: Data, expected: Int) throws -> Data {
        guard expected <= Self.maxEntrySize else { throw ZipError.inflatedTooLarge }
        if expected == 0 { return Data() }
        guard !compressed.isEmpty else { throw ZipError.truncated }
        // Raw DEFLATE (no zlib header) via Compression framework.
        var out = Data(count: expected)
        let written = compressed.withUnsafeBytes { src in
            out.withUnsafeMutableBytes { dst in
                compression_decode_buffer(
                    dst.bindMemory(to: UInt8.self).baseAddress!, expected,
                    src.bindMemory(to: UInt8.self).baseAddress!, compressed.count,
                    nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expected else { throw ZipError.truncated }
        return out
    }

    // MARK: CRC-32

    private func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                if crc & 1 != 0 { crc = (crc >> 1) ^ 0xEDB88320 } else { crc >>= 1 }
            }
        }
        return crc ^ 0xFFFFFFFF
    }
}
