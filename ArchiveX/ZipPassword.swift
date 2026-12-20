import Foundation
import CommonCrypto

/// Password-protected ZIP extraction: traditional ZipCrypto and WinZip AES
/// (AE-1/AE-2, AES-128/192/256 in CTR mode with PBKDF2-HMAC-SHA1, 1000
/// iterations). Entries are decrypted in memory, so a single entry is capped
/// at 256 MiB; unencrypted entries in the same archive extract normally.
enum ZipPasswordExtractor {
    private static let maxEntryBytes = 256 * 1024 * 1024

    private struct Entry {
        let name: String
        let flags: UInt16
        let method: UInt16
        let crc: UInt32
        let compressedSize: Int
        let uncompressedSize: Int
        let localOffset: Int
        let modTime: UInt16
        let aesStrength: Int?       // 1 = AES-128, 2 = AES-192, 3 = AES-256
        let aesVersion: UInt16      // 1 = AE-1 (CRC stored), 2 = AE-2
        let aesActualMethod: UInt16
        var isDirectory: Bool { name.hasSuffix("/") }
        var isEncrypted: Bool { flags & 0x0001 != 0 }
    }

    static func extract(_ archive: URL, to destination: URL, password: String,
                        progress: ArchiveProgressHandler? = nil) throws {
        let data = try Data(contentsOf: archive, options: [.mappedIfSafe])
        let entries = try parseCentralDirectory(data)
        let manager = FileManager.default
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        let passwordBytes = Array(password.utf8)

        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            progress?(entries.isEmpty ? 1 : Double(index) / Double(entries.count),
                      "Extracting \(entry.name)")
            if entry.isDirectory {
                let target = try TarArchive.safeDestination(destination, relativePath: entry.name)
                try manager.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            guard entry.compressedSize <= maxEntryBytes, entry.uncompressedSize <= maxEntryBytes else {
                throw ArchiveServiceError.operationFailed(
                    "\(entry.name) is larger than the 256 MiB per-entry limit for password ZIP extraction.")
            }
            let payload = try entryPayload(data, entry: entry)
            let plain: Data
            if entry.isEncrypted {
                if entry.aesStrength != nil {
                    plain = try decryptAES(payload, entry: entry, password: passwordBytes)
                } else {
                    plain = try decryptZipCrypto(payload, entry: entry, password: passwordBytes)
                }
            } else {
                plain = payload
            }
            let method = entry.aesStrength != nil ? entry.aesActualMethod : entry.method
            let content: Data
            switch method {
            case 0:
                content = plain
            case 8:
                guard let inflated = StreamCompression.inflateRaw(plain, expectedSize: entry.uncompressedSize) else {
                    throw ArchiveServiceError.operationFailed("Could not inflate \(entry.name); the archive is damaged.")
                }
                content = inflated
            default:
                throw ArchiveServiceError.operationFailed(
                    "\(entry.name) uses ZIP compression method \(method), which ArchiveX cannot decode.")
            }
            guard content.count == entry.uncompressedSize else {
                throw ArchiveServiceError.operationFailed("Size mismatch extracting \(entry.name).")
            }
            // AE-2 stores CRC 0 and relies on the HMAC checked during decryption.
            if entry.aesVersion != 2, CRC32Accumulator.checksum(content) != entry.crc {
                throw ArchiveServiceError.operationFailed(
                    "CRC mismatch for \(entry.name). The password may be wrong or the archive is damaged.")
            }
            let target = try TarArchive.safeDestination(destination, relativePath: entry.name)
            try manager.createDirectory(at: target.deletingLastPathComponent(),
                                        withIntermediateDirectories: true)
            try content.write(to: target, options: [.atomic])
        }
        progress?(1, "Extracted")
    }

    // MARK: - ZIP structure parsing

    private static func parseCentralDirectory(_ data: Data) throws -> [Entry] {
        // Find End Of Central Directory by scanning backwards for its signature.
        let signature: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
        var eocdOffset: Int?
        if data.count >= 22 {
            var cursor = data.count - 22
            let floor = max(0, data.count - 22 - 65_535)
            while cursor >= floor {
                if Array(data[cursor..<(cursor + 4)]) == signature { eocdOffset = cursor; break }
                cursor -= 1
            }
        }
        guard let eocd = eocdOffset else {
            throw ArchiveServiceError.operationFailed("This file has no ZIP central directory; it may be damaged or a split ZIP part.")
        }
        let count = Int(read16(data, eocd + 10))
        var offset = Int(read32(data, eocd + 16))
        var entries: [Entry] = []
        for _ in 0..<count {
            guard offset + 46 <= data.count, Array(data[offset..<(offset + 4)]) == [0x50, 0x4B, 0x01, 0x02] else {
                throw ArchiveServiceError.operationFailed("ZIP central directory is damaged.")
            }
            let flags = read16(data, offset + 8)
            let method = read16(data, offset + 10)
            let modTime = read16(data, offset + 12)
            let crc = read32(data, offset + 16)
            let compressed = Int(read32(data, offset + 20))
            let uncompressed = Int(read32(data, offset + 24))
            let nameLength = Int(read16(data, offset + 28))
            let extraLength = Int(read16(data, offset + 30))
            let commentLength = Int(read16(data, offset + 32))
            let localOffset = Int(read32(data, offset + 42))
            let nameStart = offset + 46
            guard nameStart + nameLength + extraLength + commentLength <= data.count else {
                throw ArchiveServiceError.operationFailed("ZIP central directory is damaged.")
            }
            let name = String(decoding: data[nameStart..<(nameStart + nameLength)], as: UTF8.self)
            // Scan extra fields for the WinZip AES record (0x9901).
            var aesStrength: Int?
            var aesVersion: UInt16 = 0
            var aesMethod: UInt16 = method
            var extraCursor = nameStart + nameLength
            let extraEnd = extraCursor + extraLength
            while extraCursor + 4 <= extraEnd {
                let fieldID = read16(data, extraCursor)
                let fieldSize = Int(read16(data, extraCursor + 2))
                let fieldStart = extraCursor + 4
                guard fieldStart + fieldSize <= extraEnd else { break }
                if fieldID == 0x9901, fieldSize >= 7 {
                    aesVersion = read16(data, fieldStart)
                    aesStrength = Int(data[fieldStart + 4])
                    aesMethod = read16(data, fieldStart + 5)
                }
                extraCursor = fieldStart + fieldSize
            }
            entries.append(Entry(name: name, flags: flags, method: method, crc: crc,
                                 compressedSize: compressed, uncompressedSize: uncompressed,
                                 localOffset: localOffset, modTime: modTime,
                                 aesStrength: aesStrength, aesVersion: aesVersion,
                                 aesActualMethod: aesMethod))
            offset = nameStart + nameLength + extraLength + commentLength
        }
        return entries
    }

    private static func entryPayload(_ data: Data, entry: Entry) throws -> Data {
        let offset = entry.localOffset
        guard offset + 30 <= data.count, Array(data[offset..<(offset + 4)]) == [0x50, 0x4B, 0x03, 0x04] else {
            throw ArchiveServiceError.operationFailed("ZIP local header for \(entry.name) is damaged.")
        }
        let nameLength = Int(read16(data, offset + 26))
        let extraLength = Int(read16(data, offset + 28))
        let start = offset + 30 + nameLength + extraLength
        guard start + entry.compressedSize <= data.count else {
            throw ArchiveServiceError.operationFailed("ZIP entry \(entry.name) is truncated.")
        }
        return Data(data[start..<(start + entry.compressedSize)])
    }

    private static func read16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func read32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
    }

    // MARK: - Traditional ZipCrypto

    private struct ZipCryptoKeys {
        private static let table: [UInt32] = (0..<256).map { index in
            var value = UInt32(index)
            for _ in 0..<8 { value = (value & 1) == 1 ? (value >> 1) ^ 0xEDB8_8320 : value >> 1 }
            return value
        }
        private var key0: UInt32 = 0x1234_5678
        private var key1: UInt32 = 0x2345_6789
        private var key2: UInt32 = 0x3456_7890

        private mutating func update(_ byte: UInt8) {
            key0 = Self.table[Int((key0 ^ UInt32(byte)) & 0xFF)] ^ (key0 >> 8)
            key1 = key1 &+ (key0 & 0xFF)
            key1 = key1 &* 134_775_813 &+ 1
            key2 = Self.table[Int((key2 ^ (key1 >> 24)) & 0xFF)] ^ (key2 >> 8)
        }

        private func magicByte() -> UInt8 {
            let temp = (key2 & 0xFFFF) | 2
            return UInt8(((temp &* (temp ^ 1)) >> 8) & 0xFF)
        }

        mutating func decrypt(_ data: Data) -> Data {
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

    private static func decryptZipCrypto(_ payload: Data, entry: Entry, password: [UInt8]) throws -> Data {
        guard payload.count >= 12 else {
            throw ArchiveServiceError.operationFailed("Encrypted ZIP entry \(entry.name) is truncated.")
        }
        var keys = ZipCryptoKeys(password: password)
        let decrypted = keys.decrypt(payload)
        // Last header byte checks against CRC high byte, or mod-time high byte
        // when bit 3 (data descriptor) is set.
        let checkByte = entry.flags & 0x0008 != 0
            ? UInt8((entry.modTime >> 8) & 0xFF)
            : UInt8((entry.crc >> 24) & 0xFF)
        guard decrypted[11] == checkByte else {
            throw ArchiveServiceError.operationFailed("Wrong password for \(entry.name).")
        }
        return Data(decrypted.dropFirst(12))
    }

    // MARK: - WinZip AES

    private static func decryptAES(_ payload: Data, entry: Entry, password: [UInt8]) throws -> Data {
        guard let strength = entry.aesStrength, (1...3).contains(strength) else {
            throw ArchiveServiceError.operationFailed("Unsupported WinZip AES strength in \(entry.name).")
        }
        let saltLength = [8, 12, 16][strength - 1]
        let keyLength = [16, 24, 32][strength - 1]
        guard payload.count >= saltLength + 2 + 10 else {
            throw ArchiveServiceError.operationFailed("Encrypted ZIP entry \(entry.name) is truncated.")
        }
        let salt = Data(payload[0..<saltLength])
        let verify = Data(payload[saltLength..<(saltLength + 2)])
        let cipher = Data(payload[(saltLength + 2)..<(payload.count - 10)])
        let authCode = Data(payload[(payload.count - 10)...])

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

        // Authenticate the ciphertext with HMAC-SHA1 (first 10 bytes stored).
        var mac = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        macKey.withUnsafeBufferPointer { keyBuffer in
            cipher.withUnsafeBytes { cipherRaw in
                CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA1),
                       keyBuffer.baseAddress, keyLength,
                       cipherRaw.baseAddress, cipher.count, &mac)
            }
        }
        guard Data(mac[0..<10]) == authCode else {
            throw ArchiveServiceError.operationFailed(
                "Authentication failed for \(entry.name); the archive is damaged or the password is wrong.")
        }

        // AES in CTR mode with a little-endian 128-bit counter starting at 1.
        var plain = Data(count: cipher.count)
        var counter = [UInt8](repeating: 0, count: 16)
        var offset = 0
        while offset < cipher.count {
            var carry = 1
            for index in 0..<16 where carry > 0 {
                let sum = Int(counter[index]) + carry
                counter[index] = UInt8(sum & 0xFF)
                carry = sum >> 8
            }
            var keystream = [UInt8](repeating: 0, count: 16)
            var moved = 0
            let status = encryptionKey.withUnsafeBufferPointer { keyBuffer in
                CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyBuffer.baseAddress, keyLength, nil,
                        counter, counter.count,
                        &keystream, keystream.count, &moved)
            }
            guard status == kCCSuccess, moved == 16 else {
                throw ArchiveServiceError.operationFailed("AES decryption failed for \(entry.name).")
            }
            let amount = min(16, cipher.count - offset)
            for index in 0..<amount {
                plain[offset + index] = cipher[offset + index] ^ keystream[index]
            }
            offset += amount
        }
        return plain
    }
}
