// Binary container reader/writer for the native .vecta format and clipboard fragments.
import Compression
import Foundation
import VectaCore

/// Low-level binary container used by `.vecta` documents and clipboard fragments.
///
/// All multi-byte integers are big-endian. Every offset, length, and allocation is checked
/// for overflow and bounds before reading or allocating so hostile input cannot crash or hang.
enum VectaContainer {
    /// 8-byte file signature: ASCII `VECTA` followed by `\r\n` and `0x1A` (EOF).
    static let magic: [UInt8] = [0x56, 0x45, 0x43, 0x54, 0x41, 0x0D, 0x0A, 0x1A]
    static let headerSize = 32
    static let directoryEntrySize = 48
    static let currentMajorVersion: UInt16 = 1
    static let currentMinorVersion: UInt16 = 0
    /// Hard upper bound on any single decompressed chunk (256 MiB) to defeat decompression bombs.
    static let maxExpandedChunkBytes = 256 * 1024 * 1024

    enum Kind: UInt16, Sendable {
        case document = 0
        case fragment = 1
    }

    enum Codec: UInt8, Sendable {
        case raw = 0
        case lzfse = 1
        case lz4 = 2
        case zlib = 3

        var compressionAlgorithm: compression_algorithm? {
            switch self {
            case .raw: nil
            case .lzfse: COMPRESSION_LZFSE
            case .lz4: COMPRESSION_LZ4
            case .zlib: COMPRESSION_ZLIB
            }
        }
    }

    struct Tag: Equatable, Hashable, Sendable {
        let b0, b1, b2, b3: UInt8

        init(_ ascii: StaticString) {
            precondition(ascii.utf8CodeUnitCount == 4)
            let p = ascii.utf8Start
            b0 = p[0]; b1 = p[1]; b2 = p[2]; b3 = p[3]
        }

        init(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) {
            self.b0 = b0; self.b1 = b1; self.b2 = b2; self.b3 = b3
        }

        static let manifest = Tag("MNFT")
        static let fragment = Tag("FRGM")
        static let asset = Tag("ASST")
        static let preview = Tag("PREV")
        static let profile = Tag("ICCP")

        var string: String {
            String(decoding: [b0, b1, b2, b3], as: UTF8.self)
        }
    }

    struct WriteChunk: Sendable {
        var tag: Tag
        var identifier: UInt64
        var payload: Data
        var preferredCodec: Codec

        init(tag: Tag, identifier: UInt64 = 0, payload: Data, preferredCodec: Codec = .raw) {
            self.tag = tag
            self.identifier = identifier
            self.payload = payload
            self.preferredCodec = preferredCodec
        }
    }

    struct DirectoryEntry: Sendable {
        let tag: Tag
        let codecByte: UInt8
        let flags: UInt8
        let identifier: UInt64
        let offset: Int
        let storedLength: Int
        let expandedLength: Int
        let storedCRC32: UInt32
        let expandedCRC32: UInt32
    }

    struct Parsed: Sendable {
        let majorVersion: UInt16
        let minorVersion: UInt16
        let kind: Kind
        let entries: [DirectoryEntry]
        let data: Data

        /// Reads and validates the bytes of `entry`, decompressing if needed.
        func readPayload(_ entry: DirectoryEntry) throws -> Data {
            let start = data.startIndex + entry.offset
            let end = start + entry.storedLength
            let stored = data[start..<end]

            let actualStoredCRC = VectaCRC32.checksum(stored)
            guard actualStoredCRC == entry.storedCRC32 else {
                throw IOError.unreadable("Chunk '\(entry.tag.string)' failed its integrity checksum.")
            }

            guard let codec = Codec(rawValue: entry.codecByte) else {
                throw IOError.unreadable("Chunk '\(entry.tag.string)' uses an unsupported compression codec (\(entry.codecByte)).")
            }

            if codec == .raw {
                guard entry.storedLength == entry.expandedLength else {
                    throw IOError.unreadable("Uncompressed chunk '\(entry.tag.string)' has mismatched sizes.")
                }
                guard entry.storedCRC32 == entry.expandedCRC32 else {
                    throw IOError.unreadable("Uncompressed chunk '\(entry.tag.string)' has inconsistent checksums.")
                }
                return Data(stored)
            }

            guard let algorithm = codec.compressionAlgorithm else {
                throw IOError.unreadable("Unsupported compression codec.")
            }
            guard entry.expandedLength <= maxExpandedChunkBytes else {
                throw IOError.unreadable("Chunk '\(entry.tag.string)' declares an unsupported uncompressed size (\(entry.expandedLength) bytes).")
            }
            let inflated = try VectaContainer.decompress(stored, expectedLength: entry.expandedLength, algorithm: algorithm, tag: entry.tag)
            let actualExpandedCRC = VectaCRC32.checksum(inflated)
            guard actualExpandedCRC == entry.expandedCRC32 else {
                throw IOError.unreadable("Decompressed chunk '\(entry.tag.string)' failed its integrity checksum.")
            }
            return inflated
        }
    }

    /// Returns true if `data` begins with the 8-byte `.vecta` container magic.
    static func hasMagic(_ data: Data) -> Bool {
        guard data.count >= magic.count else { return false }
        return data.prefix(magic.count).elementsEqual(magic)
    }

    /// Encodes `chunks` into a complete `.vecta` binary container.
    static func encode(kind: Kind, chunks: [WriteChunk], majorVersion: UInt16 = currentMajorVersion,
                       minorVersion: UInt16 = currentMinorVersion) throws -> Data {
        guard chunks.count <= Int(UInt32.max) else {
            throw IOError.writeFailed("Too many chunks to encode.")
        }

        struct EncodedChunk {
            let tag: Tag
            let codec: Codec
            let identifier: UInt64
            let stored: Data
            let expandedLength: Int
            let storedCRC32: UInt32
            let expandedCRC32: UInt32
        }

        var encoded: [EncodedChunk] = []
        encoded.reserveCapacity(chunks.count)
        var totalPayloadBytes = 0

        for chunk in chunks {
            let expandedCRC = VectaCRC32.checksum(chunk.payload)
            let stored: Data
            let actualCodec: Codec
            let storedCRC: UInt32

            if chunk.preferredCodec != .raw,
               let algorithm = chunk.preferredCodec.compressionAlgorithm,
               let compressed = compress(chunk.payload, algorithm: algorithm) {
                stored = compressed
                actualCodec = chunk.preferredCodec
                storedCRC = VectaCRC32.checksum(compressed)
            } else {
                stored = chunk.payload
                actualCodec = .raw
                storedCRC = expandedCRC
            }

            encoded.append(EncodedChunk(
                tag: chunk.tag,
                codec: actualCodec,
                identifier: chunk.identifier,
                stored: stored,
                expandedLength: chunk.payload.count,
                storedCRC32: storedCRC,
                expandedCRC32: expandedCRC
            ))
            totalPayloadBytes += stored.count
        }

        let directoryOffset = headerSize + totalPayloadBytes
        let totalSize = directoryOffset + encoded.count * directoryEntrySize
        var output = Data()
        output.reserveCapacity(totalSize)

        // Header (bytes 0..<28, then headerCRC32 at 28..<32)
        output.append(contentsOf: magic)
        output.appendBE(majorVersion)
        output.appendBE(minorVersion)
        output.appendBE(kind.rawValue)
        output.appendBE(UInt16(0))
        output.appendBE(UInt64(directoryOffset))
        output.appendBE(UInt32(encoded.count))
        let headerCRC = VectaCRC32.checksum(output)
        output.appendBE(headerCRC)

        // Payloads
        var offsets: [Int] = []
        offsets.reserveCapacity(encoded.count)
        var cursor = headerSize
        for item in encoded {
            offsets.append(cursor)
            output.append(item.stored)
            cursor += item.stored.count
        }

        // Chunk Directory
        for (index, item) in encoded.enumerated() {
            output.append(item.tag.b0)
            output.append(item.tag.b1)
            output.append(item.tag.b2)
            output.append(item.tag.b3)
            output.append(item.codec.rawValue)
            output.append(0) // flags
            output.appendBE(UInt16(0)) // reserved
            output.appendBE(item.identifier)
            output.appendBE(UInt64(offsets[index]))
            output.appendBE(UInt64(item.stored.count))
            output.appendBE(UInt64(item.expandedLength))
            output.appendBE(item.storedCRC32)
            output.appendBE(item.expandedCRC32)
        }

        return output
    }

    /// Parses and validates the header and chunk directory of a `.vecta` binary container.
    /// Does not decode chunk payloads; callers decode known chunks and skip unknown ones.
    static func parse(_ data: Data, expectedKind: Kind) throws -> Parsed {
        guard data.count >= headerSize else {
            throw IOError.unreadable("The file is truncated (smaller than the Vecta header).")
        }
        guard hasMagic(data) else {
            throw IOError.unreadable("The file does not start with a Vecta header.")
        }

        let headerPrefix = data[data.startIndex..<(data.startIndex + 28)]
        let declaredHeaderCRC = readBE(UInt32.self, from: data, at: 28)
        let actualHeaderCRC = VectaCRC32.checksum(headerPrefix)
        guard declaredHeaderCRC == actualHeaderCRC else {
            throw IOError.unreadable("The Vecta file header is corrupted (checksum mismatch).")
        }

        let majorVersion = readBE(UInt16.self, from: data, at: 8)
        let minorVersion = readBE(UInt16.self, from: data, at: 10)
        if majorVersion > currentMajorVersion {
            throw IOError.newerVersion(Int(majorVersion))
        }
        guard majorVersion >= 1 else {
            throw IOError.unreadable("Invalid Vecta format version 0.")
        }

        let rawKind = readBE(UInt16.self, from: data, at: 12)
        guard let kind = Kind(rawValue: rawKind) else {
            throw IOError.unreadable("Unknown Vecta container kind (\(rawKind)).")
        }
        guard kind == expectedKind else {
            let description = expectedKind == .document ? "a clipboard fragment, not a Vecta document" : "a Vecta document, not clipboard artwork"
            throw IOError.unreadable("The data is \(description).")
        }

        let rawDirectoryOffset = readBE(UInt64.self, from: data, at: 16)
        let rawChunkCount = readBE(UInt32.self, from: data, at: 24)

        guard let directoryOffset = Int(exactly: rawDirectoryOffset),
              directoryOffset >= headerSize,
              directoryOffset <= data.count else {
            throw IOError.unreadable("The Vecta chunk directory offset is out of range.")
        }

        let chunkCount = Int(rawChunkCount)
        let (directoryBytes, overflow) = chunkCount.multipliedReportingOverflow(by: directoryEntrySize)
        guard !overflow, directoryBytes == data.count - directoryOffset else {
            throw IOError.unreadable("The Vecta chunk directory size is invalid or truncated.")
        }

        var entries: [DirectoryEntry] = []
        entries.reserveCapacity(chunkCount)

        for i in 0..<chunkCount {
            let base = directoryOffset + i * directoryEntrySize
            let tag = Tag(
                data[data.startIndex + base],
                data[data.startIndex + base + 1],
                data[data.startIndex + base + 2],
                data[data.startIndex + base + 3]
            )
            let codecByte = data[data.startIndex + base + 4]
            let flags = data[data.startIndex + base + 5]
            let identifier = readBE(UInt64.self, from: data, at: base + 8)
            let rawOffset = readBE(UInt64.self, from: data, at: base + 16)
            let rawStored = readBE(UInt64.self, from: data, at: base + 24)
            let rawExpanded = readBE(UInt64.self, from: data, at: base + 32)
            let storedCRC = readBE(UInt32.self, from: data, at: base + 40)
            let expandedCRC = readBE(UInt32.self, from: data, at: base + 44)

            guard let offset = Int(exactly: rawOffset),
                  let storedLength = Int(exactly: rawStored),
                  let expandedLength = Int(exactly: rawExpanded),
                  offset >= headerSize,
                  storedLength >= 0,
                  expandedLength >= 0 else {
                throw IOError.unreadable("Chunk '\(tag.string)' has invalid offset or length.")
            }

            let (endOffset, endOverflow) = offset.addingReportingOverflow(storedLength)
            guard !endOverflow, endOffset <= directoryOffset else {
                throw IOError.unreadable("Chunk '\(tag.string)' extends past the payload area.")
            }

            entries.append(DirectoryEntry(
                tag: tag,
                codecByte: codecByte,
                flags: flags,
                identifier: identifier,
                offset: offset,
                storedLength: storedLength,
                expandedLength: expandedLength,
                storedCRC32: storedCRC,
                expandedCRC32: expandedCRC
            ))
        }

        return Parsed(
            majorVersion: majorVersion,
            minorVersion: minorVersion,
            kind: kind,
            entries: entries,
            data: data
        )
    }

    // MARK: - Compression

    static func compress(_ input: Data, algorithm: compression_algorithm) -> Data? {
        guard input.count > 16 else { return nil }
        var output = Data(count: input.count - 1)
        let written = output.withUnsafeMutableBytes { dst in
            input.withUnsafeBytes { src in
                compression_encode_buffer(
                    dst.bindMemory(to: UInt8.self).baseAddress!, dst.count,
                    src.bindMemory(to: UInt8.self).baseAddress!, src.count,
                    nil, algorithm
                )
            }
        }
        guard written > 0, written < input.count else { return nil }
        output.count = written
        return output
    }

    static func decompress(_ input: Data, expectedLength: Int, algorithm: compression_algorithm, tag: Tag) throws -> Data {
        if expectedLength == 0 {
            guard input.isEmpty else {
                throw IOError.unreadable("Compressed chunk '\(tag.string)' declares zero length but has data.")
            }
            return Data()
        }
        guard !input.isEmpty else {
            throw IOError.unreadable("Compressed chunk '\(tag.string)' is empty.")
        }
        // Allocate one extra byte so an oversized stream is detected instead of silently truncated.
        var output = Data(count: expectedLength + 1)
        let written = output.withUnsafeMutableBytes { dst in
            input.withUnsafeBytes { src in
                compression_decode_buffer(
                    dst.bindMemory(to: UInt8.self).baseAddress!, dst.count,
                    src.bindMemory(to: UInt8.self).baseAddress!, src.count,
                    nil, algorithm
                )
            }
        }
        guard written == expectedLength else {
            throw IOError.unreadable("Compressed chunk '\(tag.string)' could not be decompressed cleanly.")
        }
        output.count = written
        return output
    }

    // MARK: - Big-endian helpers

    private static func readBE<T: FixedWidthInteger>(_ type: T.Type, from data: Data, at offset: Int) -> T {
        data.withUnsafeBytes { raw in
            T(bigEndian: raw.loadUnaligned(fromByteOffset: offset, as: T.self))
        }
    }
}

private extension Data {
    mutating func appendBE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}

/// Fast IEEE 802.3 CRC32 (slicing-by-4) using no external dependencies.
enum VectaCRC32 {
    private static let tables: ([UInt32], [UInt32], [UInt32], [UInt32]) = {
        var t0 = [UInt32](repeating: 0, count: 256)
        var t1 = [UInt32](repeating: 0, count: 256)
        var t2 = [UInt32](repeating: 0, count: 256)
        var t3 = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            t0[i] = c
        }
        for i in 0..<256 {
            t1[i] = (t0[i] >> 8) ^ t0[Int(t0[i] & 0xFF)]
            t2[i] = (t1[i] >> 8) ^ t0[Int(t1[i] & 0xFF)]
            t3[i] = (t2[i] >> 8) ^ t0[Int(t2[i] & 0xFF)]
        }
        return (t0, t1, t2, t3)
    }()

    static func checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            let count = raw.count
            let (t0, t1, t2, t3) = tables
            var crc: UInt32 = 0xFFFF_FFFF
            var i = 0
            t0.withUnsafeBufferPointer { p0 in
                t1.withUnsafeBufferPointer { p1 in
                    t2.withUnsafeBufferPointer { p2 in
                        t3.withUnsafeBufferPointer { p3 in
                            while i + 4 <= count {
                                let b0 = UInt32(base[i])
                                let b1 = UInt32(base[i + 1])
                                let b2 = UInt32(base[i + 2])
                                let b3 = UInt32(base[i + 3])
                                let word = crc ^ (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24))
                                crc = p3[Int(word & 0xFF)]
                                    ^ p2[Int((word >> 8) & 0xFF)]
                                    ^ p1[Int((word >> 16) & 0xFF)]
                                    ^ p0[Int((word >> 24) & 0xFF)]
                                i += 4
                            }
                            while i < count {
                                crc = p0[Int((crc ^ UInt32(base[i])) & 0xFF)] ^ (crc >> 8)
                                i += 1
                            }
                        }
                    }
                }
            }
            return ~crc
        }
    }
}
