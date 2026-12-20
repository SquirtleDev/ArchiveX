import Foundation

/// Header/metadata inspection for container formats ArchiveX does not extract:
/// WIM, SquashFS, DMG, VHDX, QCOW2, VMDK, CHD, NSP, XCI and PKG. No keys are
/// used and protected content is never decrypted; NSP/XCI partition tables are
/// listed by name and size only.
enum ContainerInspector {
    static func inspect(_ url: URL) -> [String] {
        let ext = url.pathExtension.lowercased()
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        func bytes(_ offset: UInt64, _ count: Int) -> [UInt8]? {
            do {
                try handle.seek(toOffset: offset)
                guard let data = try handle.read(upToCount: count), data.count == count else { return nil }
                return Array(data)
            } catch { return nil }
        }
        func le16(_ b: [UInt8], _ o: Int) -> Int { Int(b[o]) | (Int(b[o + 1]) << 8) }
        func le32(_ b: [UInt8], _ o: Int) -> UInt32 {
            UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
        }
        func le64(_ b: [UInt8], _ o: Int) -> UInt64 {
            var value: UInt64 = 0
            for index in 0..<8 { value |= UInt64(b[o + index]) << UInt64(index * 8) }
            return value
        }
        func be32(_ b: [UInt8], _ o: Int) -> UInt32 {
            (UInt32(b[o]) << 24) | (UInt32(b[o + 1]) << 16) | (UInt32(b[o + 2]) << 8) | UInt32(b[o + 3])
        }
        func be64(_ b: [UInt8], _ o: Int) -> UInt64 {
            var value: UInt64 = 0
            for index in 0..<8 { value = (value << 8) | UInt64(b[o + index]) }
            return value
        }
        func sizeText(_ bytes: UInt64) -> String {
            ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
        }

        switch ext {
        case "wim", "swm", "esd":
            guard let head = bytes(0, 208), Array(head[0..<8]) == Array("MSWIM\0\0\0".utf8) else { return [] }
            let imageCount = le32(head, 44)
            let chunkSize = le32(head, 8)
            let flags = le32(head, 16)
            var notes = ["WIM image: \(imageCount) image(s), chunk size \(chunkSize) bytes."]
            if flags & 0x0002_0000 != 0 { notes.append("Compression: LZX.") }
            if flags & 0x0004_0000 != 0 { notes.append("Compression: XPRESS.") }
            if flags & 0x0008_0000 != 0 { notes.append("Compression: LZMS (solid/ESD).") }
            if flags & 0x0000_0002 != 0 { notes.append("This is one part of a spanned WIM set; all .swm parts are required.") }
            notes.append("WIM extraction needs a wimlib-class engine and is inspect-only in ArchiveX.")
            return notes

        case "squashfs", "sfs":
            guard let head = bytes(0, 96) else { return [] }
            let magic = le32(head, 0)
            guard magic == 0x7371_7368 || magic == 0x6873_7173 else { return [] }
            let inodes = le32(head, 4)
            let blockSize = le32(head, 12)
            let fragments = le32(head, 16)
            let compressionID = le16(head, 20)
            let major = le16(head, 28)
            let minor = le16(head, 30)
            let used = le64(head, 40)
            let compressors = [1: "gzip", 2: "LZMA", 3: "LZO", 4: "XZ", 5: "LZ4", 6: "Zstandard"]
            return [
                "SquashFS \(major).\(minor): \(inodes) inode(s), \(fragments) fragment(s), block size \(blockSize) bytes.",
                "Filesystem compression: \(compressors[compressionID] ?? "unknown (\(compressionID))"). Image size used: \(sizeText(used)).",
                "SquashFS extraction needs a filesystem-image engine and is inspect-only in ArchiveX."
            ]

        case "dmg":
            guard let end = try? handle.seekToEnd(), end >= 512,
                  let footer = bytes(end - 512, 512),
                  Array(footer[0..<4]) == Array("koly".utf8) else { return [] }
            let dataForkLength = be64(footer, 40)
            let xmlOffset = be64(footer, 216)
            let xmlLength = be64(footer, 224)
            var notes = ["Apple UDIF disk image (koly trailer present). Data fork: \(sizeText(dataForkLength))."]
            if xmlLength > 0, xmlLength < 16 * 1024 * 1024,
               let xml = bytes(xmlOffset, Int(xmlLength)),
               let text = String(bytes: xml, encoding: .utf8) {
                if text.contains("UDZO") { notes.append("Block compression includes UDZO (zlib).") }
                if text.contains("UDBZ") { notes.append("Block compression includes UDBZ (bzip2).") }
                if text.contains("ULFO") { notes.append("Block compression includes ULFO (LZFSE).") }
                if text.contains("ULMO") { notes.append("Block compression includes ULMO (LZMA).") }
                let blockCount = text.components(separatedBy: "<key>Attributes</key>").count - 1
                if blockCount > 0 { notes.append("Partition/block entries in plist: \(blockCount).") }
            }
            notes.append("DMG extraction needs a UDIF + HFS+/APFS reader and is inspect-only in ArchiveX.")
            return notes

        case "vhdx":
            guard let head = bytes(0, 64), Array(head[0..<8]) == Array("vhdxfile".utf8) else { return [] }
            let creatorBytes = Array(head[8..<64])
            var creatorScalars: [UInt16] = []
            var byteIndex = 0
            while byteIndex + 1 < creatorBytes.count {
                let unit = UInt16(creatorBytes[byteIndex]) | (UInt16(creatorBytes[byteIndex + 1]) << 8)
                if unit == 0 { break }
                creatorScalars.append(unit)
                byteIndex += 2
            }
            let creator = String(decoding: creatorScalars, as: UTF16.self)
            var notes = ["VHDX virtual disk image."]
            if !creator.isEmpty { notes.append("Creator: \(creator)") }
            notes.append("VHDX partition/filesystem extraction is inspect-only in ArchiveX.")
            return notes

        case "qcow2":
            guard let head = bytes(0, 104), Array(head[0..<4]) == [0x51, 0x46, 0x49, 0xFB] else { return [] }
            let version = be32(head, 4)
            let virtualSize = be64(head, 24)
            let cryptMethod = be32(head, 32)
            var notes = ["QCOW2 version \(version) virtual disk, virtual size \(sizeText(virtualSize))."]
            if cryptMethod == 1 { notes.append("Legacy AES encryption is enabled.") }
            if cryptMethod == 2 { notes.append("LUKS encryption is enabled.") }
            notes.append("QCOW2 extraction needs a QEMU block-layer engine and is inspect-only in ArchiveX.")
            return notes

        case "vmdk":
            if let head = bytes(0, 512), Array(head[0..<4]) == Array("KDMV".utf8) {
                let version = le32(head, 4)
                let capacitySectors = le64(head, 40)
                let grainSectors = le64(head, 48)
                return [
                    "VMDK sparse extent, version \(version), capacity \(sizeText(capacitySectors * 512)), grain \(grainSectors) sector(s).",
                    "VMDK partition/filesystem extraction is inspect-only in ArchiveX."
                ]
            }
            if let head = bytes(0, 4096), let text = String(bytes: head, encoding: .utf8),
               text.contains("# Disk DescriptorFile") {
                var notes = ["VMDK text descriptor (extent files are referenced separately and must accompany it)."]
                for line in text.split(separator: "\n") where line.hasPrefix("RW ") || line.hasPrefix("RDONLY ") {
                    notes.append("Extent: \(line)")
                }
                return notes
            }
            return []

        case "chd":
            guard let head = bytes(0, 124), Array(head[0..<8]) == Array("MComprHD".utf8) else { return [] }
            let headerLength = be32(head, 8)
            let version = be32(head, 12)
            var notes = ["MAME CHD version \(version), header \(headerLength) bytes."]
            if version >= 5 {
                let logicalSize = be64(head, 32)
                let unitBytes = be32(head, 92)
                notes.append("Logical size \(sizeText(logicalSize)), unit \(unitBytes) bytes.")
            }
            notes.append("CHD extraction needs a dedicated CHD engine and is inspect-only in ArchiveX.")
            return notes

        case "nsp":
            return pfs0Notes(bytes: bytes, title: "NSP (PFS0 partition table)")
        case "xci":
            guard let head = bytes(0x100, 0x200), Array(head[0..<4]) == Array("HEAD".utf8) else {
                return ["No XCI HEAD signature at offset 0x100; this may not be a cartridge image or may use a trimmed layout."]
            }
            let cartSize = UInt64(le32(head, 0x10)) * 0x200
            var notes = ["XCI cartridge image, declared size \(sizeText(cartSize))."]
            let hfs0Offset = le64(head, 0x30)
            if hfs0Offset > 0 {
                notes += hfs0Notes(bytes: bytes, offset: hfs0Offset)
            }
            notes.append("XCI content extraction is inspect-only; ArchiveX provides no keys and does not decrypt protected content.")
            return notes

        case "pkg":
            guard let head = bytes(0, 64) else { return [] }
            if Array(head[0..<4]) == [0x7F, 0x43, 0x4E, 0x54] {  // PS4 \x7FCNT
                let entryCount = be32(head, 16)
                let bodySize = be64(head, 32)
                return [
                    "PlayStation 4 PKG (CNT): \(entryCount) table entr(ies), body \(sizeText(bodySize)).",
                    "PKG extraction is inspect-only; ArchiveX does not decrypt protected content."
                ]
            }
            if Array(head[0..<4]) == [0x7F, 0x50, 0x4B, 0x47] {  // PS3 \x7FPKG
                let type = be32(head, 4)
                return [
                    "PlayStation 3 PKG, type \(type == 1 ? "retail" : type == 2 ? "debug" : "\(type)").",
                    "PKG extraction is inspect-only; ArchiveX does not decrypt protected content."
                ]
            }
            return ["No recognized PlayStation PKG signature (PS3 \\u{7F}PKG or PS4 \\u{7F}CNT)."]

        default:
            return []
        }
    }

    /// NSP files are PFS0 containers: magic, entry count, string-table size,
    /// then 24-byte entries (offset, size, name offset, reserved).
    private static func pfs0Notes(bytes: (UInt64, Int) -> [UInt8]?, title: String) -> [String] {
        guard let head = bytes(0, 16), Array(head[0..<4]) == Array("PFS0".utf8) else { return [] }
        func le32(_ b: [UInt8], _ o: Int) -> UInt32 {
            UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
        }
        func le64(_ b: [UInt8], _ o: Int) -> UInt64 {
            var value: UInt64 = 0
            for index in 0..<8 { value |= UInt64(b[o + index]) << UInt64(index * 8) }
            return value
        }
        let count = Int(le32(head, 4))
        let stringTableSize = Int(le32(head, 8))
        guard count >= 0, count < 10_000 else { return ["\(title): implausible entry count."] }
        let headerSize = 16 + count * 24 + stringTableSize
        guard let table = bytes(0, headerSize) else { return ["\(title): truncated partition table."] }
        let stringBase = 16 + count * 24
        var notes = ["\(title): \(count) file(s) listed (names/sizes only, nothing decrypted)."]
        for index in 0..<min(count, 50) {
            let entryOffset = 16 + index * 24
            let size = le64(table, entryOffset + 8)
            let nameOffset = Int(le32(table, entryOffset + 16))
            var name = "(unnamed)"
            if stringBase + nameOffset < table.count {
                name = String(decoding: table[(stringBase + nameOffset)...].prefix { $0 != 0 }, as: UTF8.self)
            }
            notes.append("\(name) — \(ByteCountFormatter.string(fromByteCount: Int64(clamping: size), countStyle: .file))")
        }
        if count > 50 { notes.append("…and \(count - 50) more.") }
        notes.append("NSP extraction is inspect-only; ArchiveX provides no keys and does not decrypt protected content.")
        return notes
    }

    private static func hfs0Notes(bytes: (UInt64, Int) -> [UInt8]?, offset: UInt64) -> [String] {
        guard let head = bytes(offset, 16), Array(head[0..<4]) == Array("HFS0".utf8) else {
            return ["Root HFS0 partition table not found at the declared offset."]
        }
        func le32(_ b: [UInt8], _ o: Int) -> UInt32 {
            UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
        }
        func le64(_ b: [UInt8], _ o: Int) -> UInt64 {
            var value: UInt64 = 0
            for index in 0..<8 { value |= UInt64(b[o + index]) << UInt64(index * 8) }
            return value
        }
        let count = Int(le32(head, 4))
        let stringTableSize = Int(le32(head, 8))
        guard count >= 0, count < 10_000 else { return ["HFS0: implausible entry count."] }
        let headerSize = 16 + count * 64 + stringTableSize
        guard let table = bytes(offset, headerSize) else { return ["HFS0: truncated partition table."] }
        let stringBase = 16 + count * 64
        var notes = ["Root HFS0 partitions: \(count)."]
        for index in 0..<min(count, 50) {
            let entryOffset = 16 + index * 64
            let size = le64(table, entryOffset + 8)
            let nameOffset = Int(le32(table, entryOffset + 16))
            var name = "(unnamed)"
            if stringBase + nameOffset < table.count {
                name = String(decoding: table[(stringBase + nameOffset)...].prefix { $0 != 0 }, as: UTF8.self)
            }
            notes.append("\(name) — \(ByteCountFormatter.string(fromByteCount: Int64(clamping: size), countStyle: .file))")
        }
        return notes
    }

    /// Split / multi-volume RAR part detection with user-facing guidance.
    static func splitRarNote(for url: URL) -> String? {
        let name = url.lastPathComponent.lowercased()
        if let range = name.range(of: #"\.part(\d+)\.rar$"#, options: .regularExpression) {
            let digits = name[range].filter(\.isNumber)
            let part = Int(digits) ?? 0
            if part > 1 {
                return "This is part \(part) of a split RAR set. Import part 1 (.part1.rar) with every other part in the same folder; extraction starts from part 1 only."
            }
            return "This is part 1 of a split RAR set. Every other part must be in the same imported folder for extraction to complete."
        }
        if name.range(of: #"\.r\d{2}$"#, options: .regularExpression) != nil {
            return "This is a continuation volume of an old-style split RAR set (.rar, .r00, .r01…). Import the first .rar volume with all continuations in the same folder."
        }
        return nil
    }

    /// Byte offset where the ZIP payload starts inside a CRX file, or nil when
    /// the header is not a recognized CRX2/CRX3 header.
    static func crxZipPayloadOffset(_ url: URL) -> Int? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let headData = try? handle.read(upToCount: 16), headData.count == 16 else { return nil }
        let head = Array(headData)
        guard Array(head[0..<4]) == Array("Cr24".utf8) else { return nil }
        func le32(_ o: Int) -> Int {
            Int(head[o]) | (Int(head[o + 1]) << 8) | (Int(head[o + 2]) << 16) | (Int(head[o + 3]) << 24)
        }
        let version = le32(4)
        switch version {
        case 2:
            // public key length + signature length follow the 16-byte header.
            return 16 + le32(8) + le32(12)
        case 3:
            // protobuf header length follows the 12-byte header.
            return 12 + le32(8)
        default:
            return nil
        }
    }
}
