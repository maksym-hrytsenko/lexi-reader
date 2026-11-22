import Foundation
import Compression

/// Minimal read-only ZIP reader (stored and deflated entries) for EPUB and .fb2.zip.
/// iOS has no public unzip API and the module may only use system frameworks.
public struct ZipArchive {
    public struct Entry {
        public var path: String
        let method: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    public enum ZipError: Error, Equatable {
        case notAZip
        case unsupportedCompression(UInt16)
        case corrupted(String)
    }

    private let data: Data
    public let entries: [Entry]

    public init(data: Data) throws {
        self.data = data
        self.entries = try Self.readCentralDirectory(data)
    }

    public init(url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    public func entry(_ path: String) -> Entry? {
        entries.first { $0.path == path } ?? entries.first { $0.path.lowercased() == path.lowercased() }
    }

    public func contents(of path: String) throws -> Data {
        guard let entry = entry(path) else { throw ZipError.corrupted("missing entry \(path)") }
        return try contents(of: entry)
    }

    public func contents(of entry: Entry) throws -> Data {
        let base = entry.localHeaderOffset
        guard base + 30 <= data.count, data.u32(base) == 0x04034b50 else {
            throw ZipError.corrupted("bad local header for \(entry.path)")
        }
        let nameLength = Int(data.u16(base + 26))
        let extraLength = Int(data.u16(base + 28))
        let start = base + 30 + nameLength + extraLength
        guard start + entry.compressedSize <= data.count else { throw ZipError.corrupted("truncated \(entry.path)") }
        let compressed = data.subdata(in: start..<(start + entry.compressedSize))
        switch entry.method {
        case 0: return compressed
        case 8: return try Self.inflate(compressed, expectedSize: entry.uncompressedSize)
        default: throw ZipError.unsupportedCompression(entry.method)
        }
    }

    private static func readCentralDirectory(_ data: Data) throws -> [Entry] {
        guard data.count >= 22 else { throw ZipError.notAZip }
        // End of central directory record: last 22 bytes + up to 64 KB of comment.
        var eocd = -1
        let lowest = max(0, data.count - 22 - 65_535)
        var i = data.count - 22
        while i >= lowest {
            if data.u32(i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notAZip }
        let count = Int(data.u16(eocd + 10))
        var offset = Int(data.u32(eocd + 16))
        var entries: [Entry] = []
        for _ in 0..<count {
            guard offset + 46 <= data.count, data.u32(offset) == 0x02014b50 else {
                throw ZipError.corrupted("bad central directory")
            }
            let method = data.u16(offset + 10)
            let compressedSize = Int(data.u32(offset + 20))
            let uncompressedSize = Int(data.u32(offset + 24))
            let nameLength = Int(data.u16(offset + 28))
            let extraLength = Int(data.u16(offset + 30))
            let commentLength = Int(data.u16(offset + 32))
            let localOffset = Int(data.u32(offset + 42))
            let nameData = data.subdata(in: (offset + 46)..<(offset + 46 + nameLength))
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            entries.append(Entry(path: name, method: method, compressedSize: compressedSize,
                                 uncompressedSize: uncompressedSize, localHeaderOffset: localOffset))
            offset += 46 + nameLength + extraLength + commentLength
        }
        return entries
    }

    /// Raw DEFLATE (RFC 1951), which is what `COMPRESSION_ZLIB` decodes.
    static func inflate(_ input: Data, expectedSize: Int) throws -> Data {
        if input.isEmpty { return Data() }
        var capacity = max(expectedSize, input.count * 4, 64)
        while true {
            var output = Data(count: capacity)
            let written = output.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
                input.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
                    compression_decode_buffer(
                        dst.bindMemory(to: UInt8.self).baseAddress!, capacity,
                        src.bindMemory(to: UInt8.self).baseAddress!, input.count,
                        nil, COMPRESSION_ZLIB)
                }
            }
            if written == 0 { throw ZipError.corrupted("inflate failed") }
            if written < capacity || written == expectedSize {
                output.count = written
                return output
            }
            capacity *= 2 // output may have been truncated
        }
    }
}

private extension Data {
    func u16(_ offset: Int) -> UInt16 {
        UInt16(self[startIndex + offset]) | UInt16(self[startIndex + offset + 1]) << 8
    }

    func u32(_ offset: Int) -> UInt32 {
        UInt32(u16(offset)) | UInt32(u16(offset + 2)) << 16
    }
}
