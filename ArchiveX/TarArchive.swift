import Foundation

/// Pure-Swift ustar TAR writer and reader. Long paths use GNU 'L' longname
/// entries on write; the reader understands ustar prefixes, GNU longname/
/// longlink entries and pax `path=` records. Extraction rejects absolute and
/// parent-escaping paths and never creates device nodes or hard links.
enum TarArchive {
    private static let blockSize = 512

    // MARK: - Writing

    static func create(from sources: [URL], to destination: URL,
                       progress: ArchiveProgressHandler? = nil) throws {
        let manager = FileManager.default
        guard manager.createFile(atPath: destination.path, contents: nil) else {
            throw ArchiveServiceError.outputExists
        }
        do {
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }

            var files: [(url: URL, archivePath: String, isDirectory: Bool, size: Int64)] = []
            var seenTopLevel = Set<String>()
            for source in sources {
                let name = source.lastPathComponent
                guard seenTopLevel.insert(name).inserted else {
                    throw ArchiveServiceError.operationFailed("Two selected items have the same name. Rename one and try again.")
                }
                try collect(source, archivePath: name, into: &files)
            }
            let totalBytes = max(1, files.reduce(Int64(0)) { $0 + $1.size })
            var writtenBytes: Int64 = 0

            for entry in files {
                try Task.checkCancellation()
                let attributes = try manager.attributesOfItem(atPath: entry.url.path)
                let modDate = (attributes[.modificationDate] as? Date) ?? Date()
                let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
                    ?? (entry.isDirectory ? 0o755 : 0o644)
                let path = entry.isDirectory && !entry.archivePath.hasSuffix("/")
                    ? entry.archivePath + "/" : entry.archivePath
                try writeHeader(to: output, path: path, size: entry.isDirectory ? 0 : entry.size,
                                modDate: modDate, permissions: permissions,
                                typeFlag: entry.isDirectory ? UInt8(ascii: "5") : UInt8(ascii: "0"))
                if !entry.isDirectory {
                    let input = try FileHandle(forReadingFrom: entry.url)
                    defer { try? input.close() }
                    var remaining = entry.size
                    while remaining > 0 {
                        try Task.checkCancellation()
                        let amount = Int(min(Int64(1 << 20), remaining))
                        guard let data = try input.read(upToCount: amount), !data.isEmpty else {
                            throw ArchiveServiceError.operationFailed("Could not read \(entry.archivePath) while creating the TAR archive.")
                        }
                        try output.write(contentsOf: data)
                        remaining -= Int64(data.count)
                        writtenBytes += Int64(data.count)
                        progress?(Double(writtenBytes) / Double(totalBytes), "Writing TAR")
                    }
                    let padding = (blockSize - Int(entry.size % Int64(blockSize))) % blockSize
                    if padding > 0 { try output.write(contentsOf: Data(count: padding)) }
                }
            }
            // Two zero blocks terminate a TAR archive; pad to a 10 KiB record.
            try output.write(contentsOf: Data(count: blockSize * 2))
            try output.synchronize()
            progress?(1, "TAR created")
        } catch {
            try? manager.removeItem(at: destination)
            throw error
        }
    }

    private static func collect(_ url: URL, archivePath: String,
                                into files: inout [(url: URL, archivePath: String, isDirectory: Bool, size: Int64)]) throws {
        let manager = FileManager.default
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey])
        if values.isDirectory == true {
            files.append((url, archivePath, true, 0))
            let children = try manager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            for child in children {
                try collect(child, archivePath: archivePath + "/" + child.lastPathComponent, into: &files)
            }
        } else if values.isRegularFile == true {
            files.append((url, archivePath, false, Int64(values.fileSize ?? 0)))
        } else {
            throw ArchiveServiceError.operationFailed("TAR creation supports regular files and folders; \(url.lastPathComponent) is neither.")
        }
    }

    private static func writeHeader(to output: FileHandle, path: String, size: Int64,
                                    modDate: Date, permissions: Int, typeFlag: UInt8) throws {
        let pathBytes = Array(path.utf8)
        if pathBytes.count > 100 {
            // GNU longname entry carrying the real path.
            let longData = Data(pathBytes + [0])
            try writeRawHeader(to: output, name: "././@LongLink", size: Int64(longData.count),
                               modDate: modDate, permissions: 0o644, typeFlag: UInt8(ascii: "L"))
            try output.write(contentsOf: longData)
            let padding = (blockSize - longData.count % blockSize) % blockSize
            if padding > 0 { try output.write(contentsOf: Data(count: padding)) }
            try writeRawHeader(to: output, name: String(path.prefix(100)), size: size,
                               modDate: modDate, permissions: permissions, typeFlag: typeFlag)
        } else {
            try writeRawHeader(to: output, name: path, size: size,
                               modDate: modDate, permissions: permissions, typeFlag: typeFlag)
        }
    }

    private static func writeRawHeader(to output: FileHandle, name: String, size: Int64,
                                       modDate: Date, permissions: Int, typeFlag: UInt8) throws {
        var header = [UInt8](repeating: 0, count: blockSize)
        func put(_ string: String, at offset: Int, length: Int) {
            let bytes = Array(string.utf8.prefix(length))
            header.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
        }
        func putOctal(_ value: Int64, at offset: Int, length: Int) {
            // Numeric fields are zero-padded octal, NUL/space terminated.
            let text = String(value, radix: 8)
            let padded = String(repeating: "0", count: max(0, length - 1 - text.count)) + text
            put(padded, at: offset, length: length - 1)
            header[offset + length - 1] = 0
        }
        put(name, at: 0, length: 100)
        putOctal(Int64(permissions & 0o7777), at: 100, length: 8)
        putOctal(0, at: 108, length: 8)   // uid
        putOctal(0, at: 116, length: 8)   // gid
        putOctal(size, at: 124, length: 12)
        putOctal(Int64(modDate.timeIntervalSince1970), at: 136, length: 12)
        for index in 148..<156 { header[index] = 0x20 }  // checksum field = spaces while summing
        header[156] = typeFlag
        put("ustar", at: 257, length: 6)
        put("00", at: 263, length: 2)
        let checksum = header.reduce(0) { $0 + Int($1) }
        let checksumText = String(checksum, radix: 8)
        let padded = String(repeating: "0", count: max(0, 6 - checksumText.count)) + checksumText
        put(padded, at: 148, length: 6)
        header[154] = 0
        header[155] = 0x20
        try output.write(contentsOf: Data(header))
    }

    // MARK: - Reading / extraction

    static func extract(_ archive: URL, to destination: URL,
                        progress: ArchiveProgressHandler? = nil) throws {
        let manager = FileManager.default
        let total = (try? archive.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let input = try FileHandle(forReadingFrom: archive)
        defer { try? input.close() }
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)

        var offset: Int64 = 0
        var pendingLongName: String?
        var pendingPaxPath: String?
        while true {
            try Task.checkCancellation()
            guard let header = try readExact(input, count: blockSize), header.count == blockSize else { break }
            offset += Int64(blockSize)
            if header.allSatisfy({ $0 == 0 }) { break }
            guard verifyChecksum(header) else {
                throw ArchiveServiceError.operationFailed("TAR header checksum mismatch; the archive is damaged or not a TAR file.")
            }
            let name = stringField(header, 0, 100)
            let prefix = stringField(header, 345, 155)
            let size = octalField(header, 124, 12)
            let typeFlag = header[156]
            let paddedSize = ((size + Int64(blockSize) - 1) / Int64(blockSize)) * Int64(blockSize)

            func readPayload() throws -> Data {
                guard size <= 64 * 1024 * 1024 else {
                    throw ArchiveServiceError.operationFailed("A TAR metadata entry is unreasonably large.")
                }
                let data = try readExact(input, count: Int(paddedSize)) ?? Data()
                offset += paddedSize
                return Data(data.prefix(Int(size)))
            }
            func skipPayload() throws {
                try input.seek(toOffset: UInt64(offset + paddedSize))
                offset += paddedSize
            }

            switch typeFlag {
            case UInt8(ascii: "L"):  // GNU longname
                let data = try readPayload()
                pendingLongName = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
                continue
            case UInt8(ascii: "x"), UInt8(ascii: "g"):  // pax extended header
                let data = try readPayload()
                if typeFlag == UInt8(ascii: "x") {
                    pendingPaxPath = parsePaxPath(data) ?? pendingPaxPath
                }
                continue
            case UInt8(ascii: "5"):  // directory
                let path = pendingPaxPath ?? pendingLongName ?? (prefix.isEmpty ? name : prefix + "/" + name)
                pendingLongName = nil; pendingPaxPath = nil
                let target = try safeDestination(destination, relativePath: path)
                try manager.createDirectory(at: target, withIntermediateDirectories: true)
                try skipPayload()
            case UInt8(ascii: "0"), 0:  // regular file
                let path = pendingPaxPath ?? pendingLongName ?? (prefix.isEmpty ? name : prefix + "/" + name)
                pendingLongName = nil; pendingPaxPath = nil
                let target = try safeDestination(destination, relativePath: path)
                try manager.createDirectory(at: target.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
                guard manager.createFile(atPath: target.path, contents: nil) else {
                    throw ArchiveServiceError.operationFailed("Could not create \(path) during TAR extraction.")
                }
                let out = try FileHandle(forWritingTo: target)
                var remaining = size
                while remaining > 0 {
                    try Task.checkCancellation()
                    let amount = Int(min(Int64(1 << 20), remaining))
                    guard let data = try input.read(upToCount: amount), !data.isEmpty else {
                        try? out.close()
                        throw ArchiveServiceError.operationFailed("TAR archive is truncated inside \(path).")
                    }
                    try out.write(contentsOf: data)
                    remaining -= Int64(data.count)
                    offset += Int64(data.count)
                    if total > 0 { progress?(min(1, Double(offset) / Double(total)), "Extracting TAR") }
                }
                try out.synchronize()
                try out.close()
                let padding = paddedSize - size
                if padding > 0 {
                    try input.seek(toOffset: UInt64(offset + padding))
                    offset += padding
                }
            default:
                // Symlinks, hard links, devices, fifos: skipped, never created.
                pendingLongName = nil; pendingPaxPath = nil
                try skipPayload()
            }
        }
        progress?(1, "TAR extracted")
    }

    private static func readExact(_ handle: FileHandle, count: Int) throws -> Data? {
        var data = Data()
        while data.count < count {
            guard let chunk = try handle.read(upToCount: count - data.count), !chunk.isEmpty else {
                return data.isEmpty ? nil : data
            }
            data.append(chunk)
        }
        return data
    }

    private static func stringField(_ header: Data, _ offset: Int, _ length: Int) -> String {
        let slice = header[offset..<(offset + length)]
        return String(decoding: slice.prefix { $0 != 0 }, as: UTF8.self)
    }

    private static func octalField(_ header: Data, _ offset: Int, _ length: Int) -> Int64 {
        let slice = Array(header[offset..<(offset + length)])
        // GNU base-256 encoding for very large values.
        if let first = slice.first, first & 0x80 != 0 {
            var value: Int64 = Int64(first & 0x7F)
            for byte in slice.dropFirst() { value = (value << 8) | Int64(byte) }
            return value
        }
        let text = String(decoding: slice, as: UTF8.self)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))
        return Int64(text, radix: 8) ?? 0
    }

    private static func verifyChecksum(_ header: Data) -> Bool {
        let stored = octalField(header, 148, 8)
        var sum: Int64 = 0
        for (index, byte) in header.enumerated() {
            sum += Int64((148..<156).contains(index) ? 0x20 : byte)
        }
        return sum == stored
    }

    private static func parsePaxPath(_ data: Data) -> String? {
        // Records are "<length> key=value\n".
        var cursor = 0
        let bytes = [UInt8](data)
        while cursor < bytes.count {
            var space = cursor
            while space < bytes.count && bytes[space] != 0x20 { space += 1 }
            guard space < bytes.count,
                  let length = Int(String(decoding: bytes[cursor..<space], as: UTF8.self)),
                  length > 0, cursor + length <= bytes.count else { return nil }
            let record = String(decoding: bytes[(space + 1)..<(cursor + length)], as: UTF8.self)
                .trimmingCharacters(in: .newlines)
            if record.hasPrefix("path=") { return String(record.dropFirst(5)) }
            cursor += length
        }
        return nil
    }

    static func safeDestination(_ root: URL, relativePath: String) throws -> URL {
        var path = relativePath.replacingOccurrences(of: "\\", with: "/")
        while path.hasPrefix("/") { path.removeFirst() }
        let components = path.split(separator: "/").map(String.init)
            .filter { $0 != "." && !$0.isEmpty }
        guard !components.isEmpty, !components.contains("..") else {
            throw ArchiveServiceError.operationFailed("Archive contains an unsafe path: \(relativePath)")
        }
        var target = root
        for component in components { target.appendPathComponent(component) }
        let rootPath = root.standardizedFileURL.path
        guard target.standardizedFileURL.path.hasPrefix(rootPath + "/") else {
            throw ArchiveServiceError.operationFailed("Archive contains an unsafe path: \(relativePath)")
        }
        return target
    }
}
