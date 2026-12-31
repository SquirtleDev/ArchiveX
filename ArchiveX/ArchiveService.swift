import Foundation
import ZIPFoundation
import LibArchive

enum ArchiveServiceError: LocalizedError {
    case unsupportedFormat(String)
    case encryptedArchive
    case invalidSelection
    case outputExists
    case operationFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let format):
            return "ArchiveX does not currently have an extraction engine for \(format)."
        case .encryptedArchive:
            return "This archive contains encrypted entries. Enter its password in the Extract tab and try again. Passwords work for ZIP (ZipCrypto/AES) and RAR/RAR5, including split sets."
        case .invalidSelection:
            return "Select at least one file or folder."
        case .outputExists:
            return "An item with that name already exists. Choose another name."
        case .operationFailed(let detail):
            return detail
        }
    }
}

/// Creation formats offered in the Compress tab.
enum CreationFormat: String, CaseIterable, Identifiable {
    case zip = "ZIP"
    case tar = "TAR"
    case tgz = "TAR.GZ"
    case txz = "TAR.XZ"
    case tzst = "TAR.ZST"
    case tlz4 = "TAR.LZ4"
    case tbr = "TAR.BR"
    case gz = "GZ"
    case xz = "XZ"
    case zst = "ZST"
    case lz4 = "LZ4"
    case br = "BR"
    case zar = "ZAR"

    var id: String { rawValue }
    var fileExtension: String {
        switch self {
        case .zip: return "zip"
        case .tar: return "tar"
        case .tgz: return "tar.gz"
        case .txz: return "tar.xz"
        case .tzst: return "tar.zst"
        case .tlz4: return "tar.lz4"
        case .tbr: return "tar.br"
        case .gz: return "gz"
        case .xz: return "xz"
        case .zst: return "zst"
        case .lz4: return "lz4"
        case .br: return "br"
        case .zar: return "zar"
        }
    }
    /// Single-stream formats compress exactly one file.
    var isSingleStream: Bool { [.gz, .xz, .zst, .lz4, .br].contains(self) }
    var streamCodec: StreamCodec? {
        switch self {
        case .tgz, .gz: return .gzip
        case .txz, .xz: return .xz
        case .tzst, .zst: return .zstd
        case .tlz4, .lz4: return .lz4
        case .tbr, .br: return .brotli
        default: return nil
        }
    }
}

struct ArchiveService {
    private let fileManager = FileManager.default

    /// ZIP-container family: all of these are ZIP files with another name and
    /// extract through the same engine.
    static let zipFamilyExtensions: Set<String> = [
        "zip", "jar", "war", "ear", "apk", "ipa", "epub", "cbz", "odt", "ods", "odp",
        "docx", "xlsx", "pptx", "vsix", "nupkg", "whl", "egg", "xpi", "kmz", "xps",
        "oxps", "maff", "cb7", "appx", "msix", "aab", "par", "skp", "3mf", "usdz"
    ]

    // Formats read through the bundled LibArchive build. Recognition in the
    // catalog never implies support; this list is the actual engine routing.
    private let libArchiveExtensions: Set<String> = [
        "7z", "cab", "cpio", "iso", "lha", "lzh", "rar", "rpm", "xiso"
    ]

    /// Compound TAR extensions mapped to their stream codec (nil = plain TAR).
    private static let tarCompounds: [String: StreamCodec?] = [
        "tar": nil, "tgz": .gzip, "tar.gz": .gzip, "txz": .xz, "tar.xz": .xz,
        "tzst": .zstd, "tar.zst": .zstd, "tlz4": .lz4, "tar.lz4": .lz4,
        "tbr": .brotli, "tar.br": .brotli, "cbt": nil
    ]

    func extract(from archiveURL: URL, to destinationURL: URL,
                 password: String? = nil,
                 progress: ArchiveProgressHandler? = nil) throws {
        do {
            try extractInternal(from: archiveURL, to: destinationURL,
                                password: password, progress: progress)
        } catch {
            try? fileManager.removeItem(at: destinationURL)
            throw error
        }
    }

    private func extractInternal(from archiveURL: URL, to destinationURL: URL,
                                 password: String?,
                                 progress: ArchiveProgressHandler?) throws {
        let name = archiveURL.lastPathComponent.lowercased()
        let ext = normalizedExtension(for: archiveURL)

        if let note = ContainerInspector.splitRarNote(for: archiveURL),
           name.range(of: #"\.part([2-9]|\d{2,})\.rar$"#, options: .regularExpression) != nil
            || name.range(of: #"\.r\d{2}$"#, options: .regularExpression) != nil {
            throw ArchiveServiceError.operationFailed(note)
        }

        // RAR/RAR5 through the vendored UnRAR engine: encrypted headers/data
        // and split sets (start from part 1, parts in the same folder).
        if ext == "rar" {
            try RarEngine.extract(archiveURL, to: destinationURL,
                                  password: password, progress: progress)
            return
        }
        // Xbox disc images first (dedicated reader), then ISO9660 via LibArchive.
        if ext == "iso" || ext == "xiso", let xboxReader = try? XDVDFSReader(url: archiveURL) {
            try xboxReader.extract(to: destinationURL)
            return
        }
        if ext == "zar" {
            _ = try ZarArchiveService.extract(archiveURL, to: destinationURL)
            return
        }
        // CRX: strip the browser-extension header, extract the ZIP payload.
        if ext == "crx" {
            guard let offset = ContainerInspector.crxZipPayloadOffset(archiveURL) else {
                throw ArchiveServiceError.operationFailed("This CRX header is not a recognized CRX2/CRX3 header.")
            }
            let payload = try copySuffix(of: archiveURL, from: offset, suffix: "zip")
            defer { try? fileManager.removeItem(at: payload) }
            try extractZipFamily(payload, to: destinationURL, password: password, progress: progress)
            return
        }
        // TAR and TAR+stream compounds use the native TAR reader so every
        // codec combination works, including ones LibArchive was built without.
        if let codec = Self.tarCompounds[ext] {
            if let codec {
                let tarFile = temporaryFile(suffix: "tar")
                defer { try? fileManager.removeItem(at: tarFile) }
                try StreamCompression.decompressFile(archiveURL, to: tarFile, codec: codec,
                                                     progress: progress)
                try TarArchive.extract(tarFile, to: destinationURL, progress: progress)
            } else {
                try TarArchive.extract(archiveURL, to: destinationURL, progress: progress)
            }
            return
        }
        // Standalone single-file streams.
        if let codec = StreamCodec(rawValue: ext) {
            try fileManager.createDirectory(at: destinationURL, withIntermediateDirectories: true)
            let base = archiveURL.deletingPathExtension().lastPathComponent
            let outputName = base.isEmpty ? "decompressed" : base
            try StreamCompression.decompressFile(
                archiveURL, to: destinationURL.appendingPathComponent(outputName),
                codec: codec, progress: progress)
            return
        }
        if Self.zipFamilyExtensions.contains(ext) {
            try extractZipFamily(archiveURL, to: destinationURL, password: password, progress: progress)
            return
        }
        if ext == "deb" {
            try extractDeb(archiveURL, to: destinationURL, progress: progress)
            return
        }
        guard libArchiveExtensions.contains(ext) else {
            let inspectorNotes = ContainerInspector.inspect(archiveURL)
            if !inspectorNotes.isEmpty {
                throw ArchiveServiceError.operationFailed(inspectorNotes.joined(separator: "\n"))
            }
            throw ArchiveServiceError.unsupportedFormat(".\(ext)")
        }

        do {
            let reader = ArchiveReader()
            let entries = try reader.entries(at: archiveURL)
            if entries.contains(where: { $0.isDataEncrypted || $0.isMetadataEncrypted }) {
                throw ArchiveServiceError.encryptedArchive
            }
            progress?(-1, "Extracting \(entries.count) item(s)")
            try fileManager.createDirectory(at: destinationURL, withIntermediateDirectories: true)
            try reader.extract(
                archiveURL,
                to: destinationURL,
                options: [.safeWrites],
                permissionMode: .normalized
            )
            try Task.checkCancellation()
            progress?(1, "Extracted")
        } catch let error as ArchiveServiceError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ArchiveServiceError.operationFailed(
                "Extraction failed. The file may be damaged, encrypted, incomplete, or use a variant not supported by the bundled engine. Details: \(error.localizedDescription)")
        }
    }

    private func extractZipFamily(_ archiveURL: URL, to destinationURL: URL,
                                  password: String?,
                                  progress: ArchiveProgressHandler?) throws {
        let reader = ArchiveReader()
        let listed: (count: Int, encrypted: Bool)
        do {
            let entries = try reader.entries(at: archiveURL)
            listed = (entries.count,
                      entries.contains { $0.isDataEncrypted || $0.isMetadataEncrypted })
        } catch {
            // LibArchive may refuse encrypted ZIPs before listing; if a password
            // was supplied, try the native password extractor directly.
            if let password, !password.isEmpty {
                try ZipPasswordExtractor.extract(archiveURL, to: destinationURL,
                                                 password: password, progress: progress)
                return
            }
            throw ArchiveServiceError.operationFailed(
                "Could not open this ZIP-family file. It may be damaged or encrypted. Details: \(error.localizedDescription)")
        }
        if listed.encrypted {
            guard let password, !password.isEmpty else {
                throw ArchiveServiceError.encryptedArchive
            }
            try ZipPasswordExtractor.extract(archiveURL, to: destinationURL,
                                             password: password, progress: progress)
            return
        }
        progress?(-1, "Extracting \(listed.count) item(s)")
        try fileManager.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        try reader.extract(archiveURL, to: destinationURL,
                           options: [.safeWrites], permissionMode: .normalized)
        try Task.checkCancellation()
        progress?(1, "Extracted")
    }

    /// Debian package: unpack the outer ar container, then recursively extract
    /// the nested control.tar.* and data.tar.* members when present.
    private func extractDeb(_ archiveURL: URL, to destinationURL: URL,
                            progress: ArchiveProgressHandler?) throws {
        let reader = ArchiveReader()
        let entries = try reader.entries(at: archiveURL)
        progress?(-1, "Unpacking Debian package")
        try fileManager.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        try reader.extract(archiveURL, to: destinationURL,
                           options: [.safeWrites], permissionMode: .normalized)
        _ = entries
        // Recursively extract nested tar members into sibling folders.
        let members = (try? fileManager.contentsOfDirectory(at: destinationURL,
                                                            includingPropertiesForKeys: nil)) ?? []
        for member in members {
            let memberName = member.lastPathComponent.lowercased()
            let isNestedTar = Self.tarCompounds.keys.contains { memberName.hasSuffix("." + $0) }
                || memberName.hasPrefix("data.tar") || memberName.hasPrefix("control.tar")
            guard isNestedTar else { continue }
            let folderName = member.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: ".tar", with: "")
            let folder = destinationURL.appendingPathComponent(folderName, isDirectory: true)
            do {
                try extractInternal(from: member, to: folder, password: nil, progress: progress)
            } catch {
                // A nested member using an unsupported codec (e.g. .tar.bz2)
                // stays as-is; the outer package still extracted successfully.
                try? fileManager.removeItem(at: folder)
            }
        }
        progress?(1, "Extracted")
    }

    private func temporaryFile(suffix: String) -> URL {
        fileManager.temporaryDirectory
            .appendingPathComponent("ArchiveX-\(UUID().uuidString).\(suffix)")
    }

    private func copySuffix(of url: URL, from offset: Int, suffix: String) throws -> URL {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        try input.seek(toOffset: UInt64(offset))
        let output = temporaryFile(suffix: suffix)
        guard fileManager.createFile(atPath: output.path, contents: nil) else {
            throw ArchiveServiceError.outputExists
        }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            try handle.write(contentsOf: chunk)
        }
        return output
    }

    /// Extract one or more Xbox XISO images. ZIP files are opened in a temporary
    /// staging folder and their contained .iso/.xiso files are processed without
    /// changing the imported source archive.
    func extractXboxImages(from sources: [URL], to outputDirectory: URL,
                           skipSystemUpdate: Bool = false,
                           progress: ((String, Int, Int) -> Void)? = nil) throws -> [URL] {
        guard !sources.isEmpty else { throw ArchiveServiceError.invalidSelection }
        try fileManager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        var outputs: [URL] = []

        do {
            for source in sources {
                let ext = normalizedExtension(for: source)
                var candidates: [URL] = []
                var staging: URL?
                if ext == "zip" {
                    let temporary = fileManager.temporaryDirectory.appendingPathComponent("ArchiveX-XISO-\(UUID().uuidString)", isDirectory: true)
                    staging = temporary
                    do {
                        try fileManager.createDirectory(at: temporary, withIntermediateDirectories: true)
                        try ArchiveReader().extract(source, to: temporary, options: [.safeWrites], permissionMode: .normalized)
                    } catch {
                        try? fileManager.removeItem(at: temporary)
                        throw ArchiveServiceError.operationFailed("Could not open the ZIP containing the disc image: \(error.localizedDescription)")
                    }
                    candidates = try regularFiles(under: temporary).filter {
                        ["iso", "xiso"].contains($0.pathExtension.lowercased())
                    }
                } else if ext == "iso" || ext == "xiso" {
                    candidates = [source]
                } else {
                    throw ArchiveServiceError.unsupportedFormat(".\(ext)")
                }
                defer { if let staging { try? fileManager.removeItem(at: staging) } }

                let recognized = candidates.filter { XDVDFSReader.recognizes($0) }
                guard !recognized.isEmpty else {
                    throw ArchiveServiceError.operationFailed("No Xbox XDVDFS/XISO image was found in \(source.lastPathComponent). Standard ISO9660 images are not Xbox game-disc images.")
                }

                for (index, image) in recognized.enumerated() {
                    let base = image.deletingPathExtension().lastPathComponent
                    let safeBase = base.replacingOccurrences(of: "/", with: "_")
                        .replacingOccurrences(of: "\\", with: "_")
                        .replacingOccurrences(of: ":", with: "_")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let safeName = ["", ".", ".."].contains(safeBase) ? "Xbox Disc" : safeBase
                    let folderName = recognized.count == 1 ? safeName : "\(safeName)-\(index + 1)"
                    let destination = uniqueDirectory(outputDirectory.appendingPathComponent(folderName, isDirectory: true))
                    do {
                        let reader = try XDVDFSReader(url: image)
                        try reader.extract(to: destination, skipSystemUpdate: skipSystemUpdate) { current, total, path in
                            progress?(image.lastPathComponent + " — " + path, current, total)
                        }
                        outputs.append(destination)
                    } catch {
                        try? fileManager.removeItem(at: destination)
                        throw error
                    }
                }
            }
        } catch {
            for output in outputs { try? fileManager.removeItem(at: output) }
            throw error
        }
        return outputs
    }

    private func regularFiles(under root: URL) throws -> [URL] {
        guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: []) else {
            return []
        }
        var urls: [URL] = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey])
            if values.isRegularFile == true { urls.append(url) }
        }
        return urls
    }

    private func uniqueDirectory(_ proposed: URL) -> URL {
        guard fileManager.fileExists(atPath: proposed.path) else { return proposed }
        var index = 2
        while true {
            let candidate = proposed.deletingLastPathComponent().appendingPathComponent("\(proposed.lastPathComponent)-\(index)", isDirectory: true)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            index += 1
        }
    }


    // MARK: - Creation

    func create(from inputURLs: [URL], format: CreationFormat, named name: String,
                in outputDirectory: URL,
                progress: ArchiveProgressHandler? = nil,
                zipProgress: Progress? = nil) throws -> URL {
        guard !inputURLs.isEmpty else { throw ArchiveServiceError.invalidSelection }
        let safeName = try validatedArchiveName(name)
        try fileManager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let suffix = "." + format.fileExtension
        // "data.tar" + TAR.GZ is "data.tar.gz", not "data.tar.tar.gz".
        let baseName = format.fileExtension.hasPrefix("tar.")
            && safeName.lowercased().hasSuffix(".tar")
            ? String(safeName.dropLast(4)) : safeName
        let outputName = baseName.lowercased().hasSuffix(suffix) ? baseName : baseName + suffix
        let output = outputDirectory.appendingPathComponent(outputName)
        guard !fileManager.fileExists(atPath: output.path) else { throw ArchiveServiceError.outputExists }

        do {
            switch format {
            case .zip:
                try createZIPStreaming(from: inputURLs, to: output,
                                       progress: progress, zipProgress: zipProgress)
            case .zar:
                _ = try ZarArchiveService.create(from: inputURLs, named: safeName,
                                                 compressionLevel: 3, in: outputDirectory)
            case .tar:
                try TarArchive.create(from: inputURLs, to: output, progress: progress)
            case .tgz, .txz, .tzst, .tlz4, .tbr:
                guard let codec = format.streamCodec else {
                    throw ArchiveServiceError.operationFailed("No codec for \(format.rawValue).")
                }
                let tarFile = temporaryFile(suffix: "tar")
                defer { try? fileManager.removeItem(at: tarFile) }
                try TarArchive.create(from: inputURLs, to: tarFile, progress: progress)
                try StreamCompression.compressFile(tarFile, to: output, codec: codec, progress: progress)
            case .gz, .xz, .zst, .lz4, .br:
                guard inputURLs.count == 1 else {
                    throw ArchiveServiceError.operationFailed(
                        "\(format.rawValue) compresses a single file. Select one file, or use a TAR variant for multiple items.")
                }
                let source = inputURLs[0]
                let values = try source.resourceValues(forKeys: [.isRegularFileKey])
                guard values.isRegularFile == true else {
                    throw ArchiveServiceError.operationFailed(
                        "\(format.rawValue) compresses a single file, not a folder. Use a TAR variant for folders.")
                }
                guard let codec = format.streamCodec else {
                    throw ArchiveServiceError.operationFailed("No codec for \(format.rawValue).")
                }
                try StreamCompression.compressFile(source, to: output, codec: codec, progress: progress)
            }
        } catch {
            try? fileManager.removeItem(at: output)
            throw error
        }
        progress?(1, "Created \(output.lastPathComponent)")
        return output
    }

    func createZIP(from inputURLs: [URL], named name: String, in outputDirectory: URL) throws -> URL {
        try create(from: inputURLs, format: .zip, named: name, in: outputDirectory)
    }

    /// Streaming ZIP creation: entries are added directly from their source
    /// locations with ZIPFoundation (no temp staging copy), reporting progress
    /// and honoring cancellation through the supplied Progress object.
    private func createZIPStreaming(from inputURLs: [URL], to output: URL,
                                    progress: ArchiveProgressHandler?,
                                    zipProgress: Progress?) throws {
        var seenTopLevel = Set<String>()
        for source in inputURLs {
            guard seenTopLevel.insert(source.lastPathComponent).inserted else {
                throw ArchiveServiceError.operationFailed("Two selected items have the same name. Rename one and try again.")
            }
        }
        let archive = try Archive(url: output, accessMode: .create)
        var entries: [(path: String, url: URL)] = []
        for source in inputURLs {
            try collectZipEntries(source, archivePath: source.lastPathComponent, into: &entries)
        }
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            if zipProgress?.isCancelled == true { throw CancellationError() }
            progress?(entries.isEmpty ? 1 : Double(index) / Double(entries.count),
                      "Adding \(entry.path)")
            try archive.addEntry(with: entry.path, fileURL: entry.url,
                                 compressionMethod: .deflate, progress: zipProgress)
        }
        // Verify the produced archive can be reopened before exposing it.
        _ = try ArchiveReader().entries(at: output)
    }

    private func collectZipEntries(_ url: URL, archivePath: String,
                                   into entries: inout [(path: String, url: URL)]) throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
        if values.isDirectory == true {
            entries.append((archivePath, url))
            let children = try fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            for child in children {
                try collectZipEntries(child, archivePath: archivePath + "/" + child.lastPathComponent,
                                      into: &entries)
            }
        } else if values.isRegularFile == true {
            entries.append((archivePath, url))
        } else {
            throw ArchiveServiceError.operationFailed("ZIP creation supports regular files and folders; \(url.lastPathComponent) is neither.")
        }
    }

    private func validatedArchiveName(_ name: String) throws -> String {
        let safeName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !safeName.isEmpty else { throw ArchiveServiceError.operationFailed("Enter an archive name.") }
        guard !safeName.contains("/") && !safeName.contains("\\") else {
            throw ArchiveServiceError.operationFailed("The archive name cannot contain path separators.")
        }
        return safeName
    }

    func normalizedExtension(for url: URL) -> String {
        let name = url.lastPathComponent.lowercased()
        for compound in ["tar.gz", "tar.xz", "tar.zst", "tar.lz4", "tar.br", "tar.bz2"] {
            if name.hasSuffix("." + compound) { return compound }
        }
        return url.pathExtension.lowercased()
    }
}
