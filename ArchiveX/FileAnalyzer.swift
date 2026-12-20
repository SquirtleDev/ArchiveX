import Foundation

struct FileAnalyzer {
    static func analyze(_ url: URL) -> AnalyzedFile {
        let filename = url.lastPathComponent.lowercased()
        let compounds = [".tar.gz", ".tar.xz", ".tar.zst", ".tar.lz4", ".tar.br", ".tar.bz2"]
        let compound = compounds.first { filename.hasSuffix($0) }
        let ext = compound ?? (filename.hasSuffix(".tgz") ? ".tgz" :
            (url.pathExtension.lowercased() == "xiso" ? ".iso" : "." + url.pathExtension.lowercased()))
        let extensionCapability = FormatCatalog.capability(for: ext)
        let zarRecognized = ext == ".zar" && ZarArchiveReader.recognizes(url)
        let headerFormat = zarRecognized ? ".zar" : identifyHeader(url)
        let zipFamily = ArchiveService.zipFamilyExtensions.contains(String(ext.dropFirst()))
        let tarStream: [String: String] = [".tgz": ".gz", ".tar.gz": ".gz", ".tar.xz": ".xz",
                                           ".tar.zst": ".zst", ".tar.lz4": ".lz4"]
        let compatibleContainerSignature = (zipFamily && headerFormat == ".zip")
            || tarStream[ext] == headerFormat
            || (ext == ".cb7" && (headerFormat == ".7z" || headerFormat == ".zip"))
            || (ext == ".cbt" && headerFormat == ".tar")
            || (ext == ".crx" && headerFormat == ".crx")
        let detected = (compatibleContainerSignature ? ext : headerFormat) ?? ext
        let zarCapability = FormatCapability(ext: ".zar", extraction: .available, compression: .available,
                                              notes: "ZAR archives are integrity-checked and extracted locally using the bundled Zstandard engine.")
        let resolved = FormatCatalog.capability(for: detected) ?? (zarRecognized ? zarCapability : extensionCapability)
        var notes: [String] = []

        if let headerFormat, headerFormat.caseInsensitiveCompare(ext) != .orderedSame, !compatibleContainerSignature {
            notes.append("The file signature indicates \(headerFormat), but the filename ends in \(ext). The signature takes priority.")
        }
        if let resolved {
            notes.append(resolved.notes)
        } else {
            notes.append("This extension is not in ArchiveX's supported format catalog.")
        }
        if headerFormat == nil {
            notes.append("No recognized signature was found. The extension is only a hint and does not prove the file is valid.")
        }
        if ext == ".cue" {
            notes.append(contentsOf: cueCompanionNotes(for: url))
        }
        notes.append(contentsOf: ContainerInspector.inspect(url))
        if let splitNote = ContainerInspector.splitRarNote(for: url) {
            notes.append(splitNote)
        }
        if let values = fileSizeDescription(url) {
            notes.append("File size: \(values)")
        }

        let extraction = resolved?.extraction ?? .unavailable
        let compression = resolved?.compression ?? .unavailable
        let summary: String
        switch extraction {
        case .available:
            summary = "ArchiveX has an extraction engine for this format. The actual file is still checked when extraction starts."
        case .conditional:
            summary = "This format has limited or variant-dependent support. ArchiveX will not promise extraction until the file passes its checks."
        case .inspectOnly:
            summary = "ArchiveX can identify or inspect this file type, but it cannot extract it as an archive."
        case .planned:
            summary = "The format is listed, but its required processing engine is not integrated in this build."
        case .unavailable:
            summary = "ArchiveX cannot currently perform a supported extraction operation on this file."
        }

        return AnalyzedFile(
            url: url,
            detectedFormat: detected,
            confidence: headerFormat == nil ? "Extension hint only" : (compatibleContainerSignature ? "Container signature recognized" : "Signature recognized"),
            summary: summary,
            extraction: extraction,
            compression: compression,
            notes: notes
        )
    }

    private static func identifyHeader(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        func bytes(at offset: UInt64, count: Int) -> [UInt8]? {
            do {
                try handle.seek(toOffset: offset)
                guard let data = try handle.read(upToCount: count), data.count == count else { return nil }
                return Array(data)
            } catch { return nil }
        }

        guard let head = bytes(at: 0, count: 16) else { return nil }
        if head.starts(with: [0x50, 0x4B, 0x03, 0x04]) || head.starts(with: [0x50, 0x4B, 0x05, 0x06]) || head.starts(with: [0x50, 0x4B, 0x07, 0x08]) { return ".zip" }
        if head.starts(with: [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { return ".7z" }
        if head.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07]) { return ".rar" }
        if head.starts(with: [0x1F, 0x8B]) { return ".gz" }
        if head.starts(with: [0x42, 0x5A, 0x68]) { return ".bz2" }
        if head.starts(with: [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) { return ".xz" }
        if head.starts(with: [0x28, 0xB5, 0x2F, 0xFD]) { return ".zst" }
        if head.starts(with: [0x4D, 0x53, 0x43, 0x46]) { return ".cab" }
        if head.starts(with: [0x4D, 0x53, 0x57, 0x49, 0x4D, 0x00, 0x00, 0x00]) { return ".wim" }
        if head.starts(with: [0x51, 0x46, 0x49, 0xFB]) { return ".qcow2" }
        if head.starts(with: Array("KDMV".utf8)) { return ".vmdk" }
        if head.starts(with: Array("XVDP".utf8)) { return ".xvd" }
        if head.starts(with: Array("MComprHD".utf8)) { return ".chd" }
        if head.starts(with: Array("Cr24".utf8)) { return ".crx" }
        if head.starts(with: [0x04, 0x22, 0x4D, 0x18]) { return ".lz4" }
        if head.starts(with: Array("PFS0".utf8)) { return ".nsp" }
        if head.starts(with: [0x7F, 0x43, 0x4E, 0x54]) || head.starts(with: [0x7F, 0x50, 0x4B, 0x47]) { return ".pkg" }
        if head.starts(with: Array("XEX2".utf8)) { return ".xex" }
        if head.starts(with: [0x21, 0x3C, 0x61, 0x72, 0x63, 0x68, 0x3E, 0x0A]) { return ".deb" }
        if head.starts(with: [0xED, 0xAB, 0xEE, 0xDB]) { return ".rpm" }
        if head.starts(with: [0x73, 0x71, 0x73, 0x68]) || head.starts(with: [0x68, 0x73, 0x71, 0x73]) { return ".squashfs" }
        if head.starts(with: [0x76, 0x68, 0x64, 0x78, 0x66, 0x69, 0x6C, 0x65]) { return ".vhdx" }
        if let tar = bytes(at: 257, count: 5), String(bytes: tar, encoding: .ascii) == "ustar" { return ".tar" }

        // UDIF disk images store the 'koly' trailer in the final 512-byte block.
        if let end = try? handle.seekToEnd(), end >= 512,
           let footer = bytes(at: end - 512, count: 4), String(bytes: footer, encoding: .ascii) == "koly" {
            return ".dmg"
        }

        // Xbox XDVDFS/XISO uses its own volume descriptor, not ISO9660's PVD.
        // Probe known raw/rebuilt and retail partition locations before ISO9660.
        if XDVDFSReader.recognizes(url) { return ".iso" }

        // ISO9660 Primary Volume Descriptor signature at sector 16 + byte 1.
        if let iso = bytes(at: 16 * 2048 + 1, count: 5), String(bytes: iso, encoding: .ascii) == "CD001" { return ".iso" }
        return nil
    }

    private static func cueCompanionNotes(for url: URL) -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return ["CUE contents could not be read as UTF-8 text."]
        }
        let references: [String] = text.split(whereSeparator: \.isNewline).compactMap { rawLine in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.uppercased().hasPrefix("FILE ") else { return nil }
            let value = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), let end = value.dropFirst().firstIndex(of: "\"") {
                return String(value[value.index(after: value.startIndex)..<end])
            }
            return value.split(whereSeparator: \.isWhitespace).first.map(String.init)
        }
        guard !references.isEmpty else { return ["No FILE track references were found in this CUE sheet."] }
        let missing = references.compactMap { name in
            let companion = URL(fileURLWithPath: name, relativeTo: url.deletingLastPathComponent()).standardizedFileURL
            return FileManager.default.fileExists(atPath: companion.path) ? nil : "Missing companion track file: \(name)"
        }
        return missing.isEmpty ? ["All referenced CUE track files are present in the imported folder."] : missing
    }

    private static func fileSizeDescription(_ url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize else { return nil }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(size))
    }
}
