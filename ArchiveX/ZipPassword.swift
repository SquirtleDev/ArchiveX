import Foundation
import CommonCrypto
import zlib

/// Password-protected ZIP extraction: traditional ZipCrypto and WinZip AES
/// (AE-1/AE-2, AES-128/192/256 in CTR mode with PBKDF2-HMAC-SHA1, 1000
/// iterations). Fully streaming: the archive, ciphertext, plaintext and
/// inflated output move through bounded 256 KiB buffers, so peak RAM stays
/// flat regardless of archive or entry size. Each entry is written to a
/// temporary file and only moved into place after size, CRC (except AE-2)
/// and WinZip AES HMAC verification pass.
enum ZipPasswordExtractor {
    private static let chunkSize = 256 * 1024
    private static let maxEntries = 1_000_000

    private struct Entry {
        let name: String
        let flags: UInt16
        let method: UInt16
        let crc: UInt32
        let compressedSize: Int64
        let uncompressedSize: Int64
        let localOffset: Int64
        let modTime: UInt16
        let aesStrength: Int?       // 1 = AES-128, 2 = AES-192, 3 = AES-256
        let aesVersion: UInt16      // 1 = AE-1 (CRC stored), 2 = AE-2
        let aesActualMethod: UInt16
        var isDirectory: Bool { name.hasSuffix("/") }
        var isEncrypted: Bool { flags & 0x0001 != 0 }
    }

    static func extract(_ archive: URL, to destination: URL, password: String,
                        progress: ArchiveProgressHandler? = nil) throws {
        let handle = try FileHandle(forReadingFrom: archive)
        defer { try? handle.close() }
        let fileSize = Int64(try handle.seekToEnd())
        let entries = try parseCentralDirectory(handle, fileSize: fileSize)
        let manager = FileManager.default
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        let passwordBytes = Array(password.utf8)
        let totalBytes = max(1, entries.reduce(Int64(0)) { $0 + $1.compressedSize })
        var processedBytes: Int64 = 0

        for entry in entries {
            try Task.checkCancellation()
            progress?(Double(processedBytes) / Double(totalBytes), "Extracting \(entry.name)")
            if entry.isDirectory {
                let target = try TarArchive.safeDestination(destination, relativePath: entry.name)
                try manager.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            try extractEntry(entry, from: handle, fileSize: fileSize,
                             destination: destination, password: passwordBytes)
            processedBytes += entry.compressedSize
        }
        progress?(1, "Extracted")
    }

    // MARK: - Entry extraction (streaming)

    private static func extractEntry(_ entry: Entry, from handle: FileHandle, fileSize: Int64,
                                     destination: URL, password: [UInt8]) throws {
        let manager = FileManager.default
        // Local header: fixed 30 bytes, then name + extra, then payload.
        let local = try readExact(handle, at: entry.localOffset, count: 30, fileSize: fileSize)
        guard Array(local[0..<4]) == [0x50, 0x4B, 0x03, 0x04] else {
            throw ArchiveServiceError.operationFailed("ZIP local header for \(entry.name) is damaged.")
        }
        let nameLength = Int64(read16(local, 26))
        let extraLength = Int64(read16(local, 28))
        var cursor = entry.localOffset + 30 + nameLength + extraLength
        guard cursor + entry.compressedSize <= fileSize else {
            throw ArchiveServiceError.operationFailed("ZIP entry \(entry.name) is truncated.")
        }
        try handle.seek(toOffset: UInt64(cursor))

        let target = try TarArchive.safeDestination(destination, relativePath: entry.name)
        try manager.createDirectory(at: target.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
        let temporary = target.deletingLastPathComponent()
            .appendingPathComponent(".ArchiveX-\(UUID().uuidString).tmp")
        guard manager.createFile(atPath: temporary.path, contents: nil) else {
            throw ArchiveServiceError.outputExists
        }
        do {
            let output = try FileHandle(forWritingTo: temporary)
            let method = entry.aesStrength != nil ? entry.aesActualMethod : entry.method
            let writer = try EntryWriter(output: output, method: method, entryName: entry.name)

            func readPayload(_ count: Int64) throws -> Data {
                guard count > 0 else { return Data() }
                guard let data = try handle.read(upToCount: Int(count)), Int64(data.count) == count else {
                    throw ArchiveServiceError.operationFailed("ZIP entry \(entry.name) is truncated.")
                }
                cursor += count
                return data
            }
            // Stream `length` payload bytes through `transform` into the writer.
            func stream(_ length: Int64, transform: (Data) throws -> Data) throws {
                var remaining = length
                while remaining > 0 {
                    try Task.checkCancellation()
                    let amount = min(Int64(chunkSize), remaining)
                    let chunk = try autoreleasepool { try transform(readPayload(amount)) }
                    if !chunk.isEmpty { try writer.consume(chunk) }
                    remaining -= amount
                }
            }

            if !entry.isEncrypted {
                try stream(entry.compressedSize) { $0 }
            } else if let strength = entry.aesStrength {
                try decryptAESStream(entry, strength: strength, password: password,
                                     readPayload: readPayload, stream: stream)
            } else {
                let keys = ZipCryptoKeys(password: password)
                let header = keys.decrypt(try readPayload(12))
                let checkByte = entry.flags & 0x0008 != 0
                    ? UInt8((entry.modTime >> 8) & 0xFF)
                    : UInt8((entry.crc >> 24) & 0xFF)
                guard header.count == 12, header[11] == checkByte else {
                    throw ArchiveServiceError.operationFailed("Wrong password for \(entry.name).")
                }
                try stream(entry.compressedSize - 12) { keys.decrypt($0) }
            }

            try writer.finish()
            try output.synchronize()
            try output.close()
            guard writer.written == entry.uncompressedSize else {
                throw ArchiveServiceError.operationFailed("Size mismatch extracting \(entry.name).")
            }
            // AE-2 stores CRC 0 and relies on the HMAC checked during decryption.
            if entry.aesVersion != 2, writer.crc.finalize() != entry.crc {
                throw ArchiveServiceError.operationFailed(
                    "CRC mismatch for \(entry.name). The password may be wrong or the archive is damaged.")
            }
            if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
            try manager.moveItem(at: temporary, to: target)
        } catch {
            try? manager.removeItem(at: temporary)
            throw error
        }
    }

    private static func decryptAESStream(
        _ entry: Entry, strength: Int, password: [UInt8],
        readPayload: (Int64) throws -> Data,
        stream: (Int64, (Data) throws -> Data) throws -> Void
    ) throws {
        guard (1...3).contains(strength) else {
            throw ArchiveServiceError.operationFailed("Unsupported WinZip AES strength in \(entry.name).")
        }
        let saltLength = [8, 12, 16][strength - 1]
        let keyLength = [16, 24, 32][strength - 1]
        let cipherLength = entry.compressedSize - Int64(saltLength) - 2 - 10
        guard cipherLength >= 0 else {
            throw ArchiveServiceError.operationFailed("Encrypted ZIP entry \(entry.name) is truncated.")
        }
        let salt = try readPayload(Int64(saltLength))
        let verify = try readPayload(2)

        var derived = [UInt8](repeating: 0, count: 2 * keyLength + 2)
        let derivation = password.withUnsafeBufferPointer { passwordBuffer in
            salt.withUnsafeBytes { saltRaw in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBuffer.baseAddress?.withMemoryRebound(to: Int8.self, capacity: password.count) { $0 },
                    password.count,
                    saltRaw.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                    1000,
                    &derived, derived.count)
            }
        }
        guard derivation == kCCSuccess else {
            throw ArchiveServiceError.operationFailed("Key derivation failed for \(entry.name).")
        }
        guard Data(derived[(2 * keyLength)...]) == verify else {
            throw ArchiveServiceError.operationFailed("Wrong password for \(entry.name).")
        }
        let encryptionKey = Array(derived[0..<keyLength])
        let macKey = Array(derived[keyLength..<(2 * keyLength)])

        // Incremental HMAC-SHA1 over the ciphertext as it streams past.
        var hmac = CCHmacContext()
        macKey.withUnsafeBufferPointer { keyBuffer in
            CCHmacInit(&hmac, CCHmacAlgorithm(kCCHmacAlgSHA1), keyBuffer.baseAddress, keyLength)
        }
        let ctr = AESCTR(key: encryptionKey)
        try stream(cipherLength) { cipherChunk in
            cipherChunk.withUnsafeBytes { raw in
                CCHmacUpdate(&hmac, raw.baseAddress, cipherChunk.count)
            }
            return try ctr.decrypt(cipherChunk, entryName: entry.name)
        }
        var mac = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        CCHmacFinal(&hmac, &mac)
        let authCode = try readPayload(10)
        guard Data(mac[0..<10]) == authCode else {
            throw ArchiveServiceError.operationFailed(
                "Authentication failed for \(entry.name); the archive is damaged or the password is wrong.")
        }
    }

    /// Writes decrypted bytes to the entry file, inflating raw DEFLATE when
    /// needed, tracking CRC and size incrementally. Bounded buffers only.
    private final class EntryWriter {
        private let output: FileHandle
        private let method: UInt16
        private let entryName: String
        private var inflateStream = z_stream()
        private var inflateStarted = false
        private var inflateEnded = false
        private(set) var written: Int64 = 0
        private(set) var crc = CRC32Accumulator()

        init(output: FileHandle, method: UInt16, entryName: String) throws {
            self.output = output
            self.method = method
            self.entryName = entryName
            guard method == 0 || method == 8 else {
                throw ArchiveServiceError.operationFailed(
                    "\(entryName) uses ZIP compression method \(method), which ArchiveX cannot decode.")
            }
            if method == 8 {
                guard inflateInit2_(&inflateStream, -MAX_WBITS, ZLIB_VERSION,
                                    Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                    throw ArchiveServiceError.operationFailed("Could not start the inflater for \(entryName).")
                }
                inflateStarted = true
            }
        }

        deinit { if inflateStarted { inflateEnd(&inflateStream) } }

        func consume(_ chunk: Data) throws {
            if method == 0 {
                try write(chunk)
                return
            }
            var outBuffer = [UInt8](repeating: 0, count: chunkSize)
            try chunk.withUnsafeBytes { raw in
                inflateStream.next_in = UnsafeMutablePointer<Bytef>(
                    mutating: raw.baseAddress?.assumingMemoryBound(to: Bytef.self))
                inflateStream.avail_in = uInt(chunk.count)
                repeat {
                    let produced: Int = try outBuffer.withUnsafeMutableBytes { outRaw in
                        inflateStream.next_out = outRaw.baseAddress?.assumingMemoryBound(to: Bytef.self)
                        inflateStream.avail_out = uInt(chunkSize)
                        let result = inflate(&inflateStream, Z_NO_FLUSH)
                        guard result == Z_OK || result == Z_STREAM_END else {
                            throw ArchiveServiceError.operationFailed(
                                "Could not inflate \(entryName); the archive is damaged.")
                        }
                        if result == Z_STREAM_END { inflateEnded = true }
                        return chunkSize - Int(inflateStream.avail_out)
                    }
                    if produced > 0 { try write(Data(outBuffer[0..<produced])) }
                } while inflateStream.avail_out == 0 && !inflateEnded
            }
        }

        func finish() throws {
            if method == 8, !inflateEnded {
                // One last call with no input flushes a stream that ended
                // exactly on a chunk boundary.
                var outBuffer = [UInt8](repeating: 0, count: chunkSize)
                inflateStream.next_in = nil
                inflateStream.avail_in = 0
                let produced: Int = outBuffer.withUnsafeMutableBytes { outRaw in
                    inflateStream.next_out = outRaw.baseAddress?.assumingMemoryBound(to: Bytef.self)
                    inflateStream.avail_out = uInt(chunkSize)
                    let result = inflate(&inflateStream, Z_FINISH)
                    if result == Z_STREAM_END { inflateEnded = true }
                    return chunkSize - Int(inflateStream.avail_out)
                }
                if produced > 0 { try write(Data(outBuffer[0..<produced])) }
                guard inflateEnded else {
                    throw ArchiveServiceError.operationFailed(
                        "Could not inflate \(entryName); the archive is damaged or truncated.")
                }
            }
        }

        private func write(_ data: Data) throws {
            crc.update(data)
            written += Int64(data.count)
            try output.write(contentsOf: data)
        }
    }

    // MARK: - ZIP structure parsing (seek-based, bounded reads)

    private static func readExact(_ handle: FileHandle, at offset: Int64, count: Int,
                                  fileSize: Int64) throws -> Data {
        guard offset >= 0, offset + Int64(count) <= fileSize else {
            throw ArchiveServiceError.operationFailed("ZIP structure is truncated.")
        }
        try handle.seek(toOffset: UInt64(offset))
        guard let data = try handle.read(upToCount: count), data.count == count else {
            throw ArchiveServiceError.operationFailed("ZIP structure is truncated.")
        }
        return data
    }

    private static func parseCentralDirectory(_ handle: FileHandle, fileSize: Int64) throws -> [Entry] {
        // End Of Central Directory lives in the last 22 + 65535 bytes.
        let tailCount = Int(min(fileSize, 22 + 65_535))
        guard tailCount >= 22 else {
            throw ArchiveServiceError.operationFailed("This file has no ZIP central directory; it may be damaged or a split ZIP part.")
        }
        let tail = try readExact(handle, at: fileSize - Int64(tailCount), count: tailCount, fileSize: fileSize)
        let signature: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
        var eocdInTail: Int?
        var cursor = tailCount - 22
        while cursor >= 0 {
            if Array(tail[cursor..<(cursor + 4)]) == signature { eocdInTail = cursor; break }
            cursor -= 1
        }
        guard let eocd = eocdInTail else {
            throw ArchiveServiceError.operationFailed("This file has no ZIP central directory; it may be damaged or a split ZIP part.")
        }
        let count = Int(read16(tail, eocd + 10))
        guard count <= maxEntries else {
            throw ArchiveServiceError.operationFailed("ZIP central directory lists an implausible number of entries.")
        }
        var offset = Int64(read32(tail, eocd + 16))
        var entries: [Entry] = []
        entries.reserveCapacity(count)
        for _ in 0..<count {
            let fixed = try readExact(handle, at: offset, count: 46, fileSize: fileSize)
            guard Array(fixed[0..<4]) == [0x50, 0x4B, 0x01, 0x02] else {
                throw ArchiveServiceError.operationFailed("ZIP central directory is damaged.")
            }
            let flags = read16(fixed, 8)
            let method = read16(fixed, 10)
            let modTime = read16(fixed, 12)
            let crc = read32(fixed, 16)
            let compressed = Int64(read32(fixed, 20))
            let uncompressed = Int64(read32(fixed, 24))
            let nameLength = Int(read16(fixed, 28))
            let extraLength = Int(read16(fixed, 30))
            let commentLength = Int(read16(fixed, 32))
            let localOffset = Int64(read32(fixed, 42))
            let variable = try readExact(handle, at: offset + 46,
                                         count: nameLength + extraLength + commentLength,
                                         fileSize: fileSize)
            let name = String(decoding: variable[0..<nameLength], as: UTF8.self)
            var aesStrength: Int?
            var aesVersion: UInt16 = 0
            var aesMethod: UInt16 = method
            var extraCursor = nameLength
            let extraEnd = nameLength + extraLength
            while extraCursor + 4 <= extraEnd {
                let fieldID = read16(variable, extraCursor)
                let fieldSize = Int(read16(variable, extraCursor + 2))
                let fieldStart = extraCursor + 4
                guard fieldStart + fieldSize <= extraEnd else { break }
                if fieldID == 0x9901, fieldSize >= 7 {
                    aesVersion = read16(variable, fieldStart)
                    aesStrength = Int(variable[fieldStart + 4])
                    aesMethod = read16(variable, fieldStart + 5)
                }
                extraCursor = fieldStart + fieldSize
            }
            entries.append(Entry(name: name, flags: flags, method: method, crc: crc,
                                 compressedSize: compressed, uncompressedSize: uncompressed,
                                 localOffset: localOffset, modTime: modTime,
                                 aesStrength: aesStrength, aesVersion: aesVersion,
                                 aesActualMethod: aesMethod))
            offset += 46 + Int64(nameLength + extraLength + commentLength)
        }
        return entries
    }

    private static func read16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func read32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
    }

    // MARK: - Traditional ZipCrypto (streaming state)

    private final class ZipCryptoKeys {
        private static let table: [UInt32] = (0..<256).map { index in
            var value = UInt32(index)
            for _ in 0..<8 { value = (value & 1) == 1 ? (value >> 1) ^ 0xEDB8_8320 : value >> 1 }
            return value
        }
        private var key0: UInt32 = 0x1234_5678
        private var key1: UInt32 = 0x2345_6789
        private var key2: UInt32 = 0x3456_7890

        private func update(_ byte: UInt8) {
            key0 = Self.table[Int((key0 ^ UInt32(byte)) & 0xFF)] ^ (key0 >> 8)
            key1 = key1 &+ (key0 & 0xFF)
            key1 = key1 &* 134_775_813 &+ 1
            key2 = Self.table[Int((key2 ^ (key1 >> 24)) & 0xFF)] ^ (key2 >> 8)
        }

        private func magicByte() -> UInt8 {
            let temp = (key2 & 0xFFFF) | 2
            return UInt8(((temp &* (temp ^ 1)) >> 8) & 0xFF)
        }

        func decrypt(_ data: Data) -> Data {
            var output = Data(count: data.count)
            for index in 0..<data.count {
                let plain = data[index] ^ magicByte()
                update(plain)
                output[index] = plain
            }
            return output
        }

        init(password: [UInt8]) {
            for byte in password { update(byte) }
        }
    }

    // MARK: - WinZip AES CTR (streaming state, little-endian counter from 1)

    private final class AESCTR {
        let key: [UInt8]
        private var counter = [UInt8](repeating: 0, count: 16)
        private var keystream = [UInt8](repeating: 0, count: 16)
        private var keystreamOffset = 16  // forces a fresh block first

        init(key: [UInt8]) { self.key = key }

        func decrypt(_ chunk: Data, entryName: String) throws -> Data {
            var plain = Data(count: chunk.count)
            var index = 0
            while index < chunk.count {
                if keystreamOffset >= 16 {
                    var carry = 1
                    for position in 0..<16 where carry > 0 {
                        let sum = Int(counter[position]) + carry
                        counter[position] = UInt8(sum & 0xFF)
                        carry = sum >> 8
                    }
                    var moved = 0
                    let status = key.withUnsafeBufferPointer { keyBuffer in
                        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                                CCOptions(kCCOptionECBMode),
                                keyBuffer.baseAddress, key.count, nil,
                                counter, counter.count,
                                &keystream, keystream.count, &moved)
                    }
                    guard status == kCCSuccess, moved == 16 else {
                        throw ArchiveServiceError.operationFailed("AES decryption failed for \(entryName).")
                    }
                    keystreamOffset = 0
                }
                let amount = min(16 - keystreamOffset, chunk.count - index)
                for step in 0..<amount {
                    plain[index + step] = chunk[index + step] ^ keystream[keystreamOffset + step]
                }
                keystreamOffset += amount
                index += amount
            }
            return plain
        }
    }
}
