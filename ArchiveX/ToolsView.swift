import SwiftUI
import UniformTypeIdentifiers

struct ToolsView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("Power Tools") {
                    NavigationLink {
                        PowerToolsView()
                    } label: {
                        ToolRow(title: "Power Tools hub", subtitle: "Text, QR, passwords, duplicates, checksums, storage, torrent inspector, media and more", symbol: "bolt.fill")
                    }
                }
                Section("Xbox disc tools") {
                    NavigationLink {
                        XboxDiscToolView()
                    } label: {
                        ToolRow(title: "Xbox ISO / XISO extractor", subtitle: "Extract Xbox and Xbox 360 disc files", symbol: "opticaldisc")
                    }
                    NavigationLink {
                        XboxDiscInfoToolView()
                    } label: {
                        ToolRow(title: "Xbox ISO information", subtitle: "Title ID, media ID, version and file list", symbol: "info.circle")
                    }
                }
                Section("ZAR archive") {
                    NavigationLink {
                        ZarToolsView()
                    } label: {
                        ToolRow(title: "ZAR create, extract and verify", subtitle: "Xenia-compatible Zstandard archive workflow", symbol: "shippingbox")
                    }
                }
                Section("File utilities") {
                    NavigationLink { FileIdentifierToolView() } label: {
                        ToolRow(title: "File identifier", subtitle: "Inspect signatures and available actions", symbol: "doc.text.magnifyingglass")
                    }
                    NavigationLink { HashToolView() } label: {
                        ToolRow(title: "Hash checker", subtitle: "CRC32, MD5, SHA-1 and SHA-256", symbol: "number")
                    }
                    NavigationLink { HexViewerToolView() } label: {
                        ToolRow(title: "Hex viewer", subtitle: "View the first 4 KiB of a file", symbol: "chevron.left.forwardslash.chevron.right")
                    }
                    NavigationLink { PatchApplierToolView() } label: {
                        ToolRow(title: "Patch applier", subtitle: "Apply IPS, BPS and UPS patches", symbol: "wrench.and.screwdriver")
                    }
                    NavigationLink { SplitJoinToolView() } label: {
                        ToolRow(title: "Split / join", subtitle: "Create file parts or reassemble them", symbol: "square.split.2x2")
                    }
                    NavigationLink { UnzipToolView() } label: {
                        ToolRow(title: "Unzip", subtitle: "Extract ZIP archives into ArchiveX", symbol: "archivebox")
                    }
                    NavigationLink { ArchiveLibraryToolView() } label: {
                        ToolRow(title: "Saved files library", subtitle: "Browse imported and processed files", symbol: "books.vertical")
                    }
                }
            }
            .navigationTitle("Toolbox")
        }
    }
}

private struct ToolRow: View {
    let title: String
    let subtitle: String
    let symbol: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol).font(.title3).frame(width: 30)
        }
        .padding(.vertical, 4)
    }
}

private enum ToolStorage {
    static func directory(_ name: String) throws -> URL {
        let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
        let folder = documents.appendingPathComponent("ArchiveX", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func uniqueFolder(in parent: URL, name: String) -> URL {
        let safe = name.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let first = parent.appendingPathComponent(safe, isDirectory: true)
        if !FileManager.default.fileExists(atPath: first.path) { return first }
        var index = 2
        while true {
            let candidate = parent.appendingPathComponent("\(safe)-\(index)", isDirectory: true)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            index += 1
        }
    }

    static func uniqueFile(in parent: URL, name: String) -> URL {
        let first = parent.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: first.path) { return first }
        let original = URL(fileURLWithPath: name)
        let stem = original.deletingPathExtension().lastPathComponent
        let ext = original.pathExtension
        var index = 2
        while true {
            let candidateName = ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)"
            let candidate = parent.appendingPathComponent(candidateName)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            index += 1
        }
    }
}

private struct XboxDiscToolView: View {
    @EnvironmentObject private var preferences: AppPreferences
    @State private var showImporter = false
    @State private var selected: [URL] = []
    @State private var skipSystemUpdate = true
    @State private var isWorking = false
    @State private var status = "Select an Xbox or Xbox 360 XISO, or a ZIP containing one or more disc images."
    @State private var outputs: [URL] = []
    @State private var zarOutput: URL?
    @State private var progressText = ""
    @State private var archiveName = ""

    private var canMakeZar: Bool {
        selected.count == 1 && ["iso", "xiso"].contains(selected.first?.pathExtension.lowercased() ?? "")
    }

    var body: some View {
        Form {
            Section("Input") {
                Button { showImporter = true } label: { Label("Choose ISO / ZIP", systemImage: "folder.badge.plus") }
                if selected.isEmpty {
                    Text("No disc image selected").foregroundStyle(.secondary)
                } else {
                    ForEach(selected, id: \.path) { url in
                        Label(url.lastPathComponent, systemImage: "opticaldisc")
                            .lineLimit(1)
                    }
                }
                Toggle("Skip $SystemUpdate folder", isOn: $skipSystemUpdate)
            }
            Section("Actions") {
                Button {
                    extractXboxImages()
                } label: {
                    Label(isWorking ? "Working…" : "Extract disc files", systemImage: "arrow.down.doc")
                }
                .disabled(selected.isEmpty || isWorking)

                TextField("ZAR archive name", text: $archiveName)
                Button {
                    convertToZar()
                } label: {
                    Label("Convert Xbox ISO to ZAR", systemImage: "shippingbox")
                }
                .disabled(!canMakeZar || isWorking)
                Text("ZAR conversion is available for one selected Xbox ISO/XISO at a time. ZIP-wrapped images can be extracted first.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if isWorking { ProgressView() }
            if !progressText.isEmpty { Section("Progress") { Text(progressText).font(.caption).textSelection(.enabled) } }
            Section("Result") {
                Text(status).font(.subheadline)
                ForEach(outputs, id: \.path) { url in
                    HStack {
                        Label(url.lastPathComponent, systemImage: "folder")
                            .lineLimit(1)
                        Spacer()
                        ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                    }
                }
                if let zarOutput {
                    ShareLink(item: zarOutput) {
                        Label("Share \(zarOutput.lastPathComponent)", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .navigationTitle("Xbox Disc Tools")
        .archiveFileImporter(isPresented: $showImporter, allowsMultiple: true) { selected = $0; outputs = []; zarOutput = nil }
    }

    private func extractXboxImages() {
        guard !isWorking else { return }
        isWorking = true
        status = "Extracting selected Xbox disc image(s)…"
        progressText = "Validating XDVDFS volumes."
        let sources = selected
        let skip = skipSystemUpdate
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let output = try ToolStorage.directory("Extracted")
                    return try ArchiveService().extractXboxImages(from: sources, to: output, skipSystemUpdate: skip) { path, current, total in
                        DispatchQueue.main.async { progressText = "\(path) · \(current)/\(total) files" }
                    }
                }.value
                outputs = result
                status = "Extracted \(result.count) Xbox disc image(s)."
            } catch {
                status = error.localizedDescription
            }
            isWorking = false
        }
    }

    private func convertToZar() {
        guard canMakeZar, let source = selected.first else { return }
        isWorking = true
        status = "Creating ZAR archive…"
        let name = archiveName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? source.deletingPathExtension().lastPathComponent : archiveName
        let level = preferences.zarCompressionLevel
        let skip = skipSystemUpdate
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let output = try ToolStorage.directory("Created")
                    return try ZarArchiveService.create(fromXboxImage: source, named: name,
                                                        compressionLevel: level, skipSystemUpdate: skip,
                                                        in: output) { path, completed, total in
                        DispatchQueue.main.async {
                            progressText = "\(path) · \(ByteCountFormatter.string(fromByteCount: Int64(completed), countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file))"
                        }
                    }
                }.value
                zarOutput = result
                status = "ZAR archive created and integrity-checked."
            } catch {
                status = error.localizedDescription
            }
            isWorking = false
        }
    }
}

private struct XboxDiscInfoToolView: View {
    @State private var showImporter = false
    @State private var selected: URL?
    @State private var info: XboxDiscInfo?
    @State private var status = "Choose an Xbox XISO to inspect its volume and directory."
    @State private var isWorking = false

    var body: some View {
        List {
            Section("Input") {
                Button { showImporter = true } label: { Label("Choose Xbox ISO", systemImage: "folder.badge.plus") }
                if let selected { Text(selected.lastPathComponent).lineLimit(1) }
                Button("Inspect image") { inspect() }
                    .disabled(selected == nil || isWorking)
            }
            if isWorking { ProgressView() }
            if let info {
                Section("Disc information") {
                    LabeledContent("Layout", value: info.layout)
                    LabeledContent("Partition offset", value: String(format: "0x%llX", info.partitionOffset))
                    LabeledContent("Title ID", value: info.titleID ?? "Not found in default.xex")
                    LabeledContent("Media ID", value: info.mediaID ?? "Not found in default.xex")
                    LabeledContent("XEX version", value: info.version ?? "Not found in default.xex")
                    LabeledContent("Files", value: "\(info.fileCount)")
                    LabeledContent("Folders", value: "\(info.directoryCount)")
                    LabeledContent("File data", value: ByteCountFormatter.string(fromByteCount: Int64(info.totalFileBytes), countStyle: .file))
                }
                Section("Disc contents") {
                    ForEach(info.entries) { entry in
                        HStack(spacing: 8) {
                            Image(systemName: entry.isDirectory ? "folder" : "doc")
                                .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary)
                            Text(entry.path).lineLimit(1)
                            Spacer(minLength: 4)
                            if !entry.isDirectory {
                                Text(ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .font(.subheadline)
                    }
                }
            } else {
                Section("Result") { Text(status).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Xbox ISO Information")
        .archiveFileImporter(isPresented: $showImporter) { selected = $0.first; info = nil }
    }

    private func inspect() {
        guard let selected else { return }
        isWorking = true
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) { try XDVDFSReader(url: selected).inspect() }.value
                info = result
                status = "Disc inspection completed."
            } catch { status = error.localizedDescription }
            isWorking = false
        }
    }
}

private struct ZarToolsView: View {
    @EnvironmentObject private var preferences: AppPreferences
    @State private var showPackImporter = false
    @State private var showReadImporter = false
    @State private var packSources: [URL] = []
    @State private var archiveURL: URL?
    @State private var archiveName = "ArchiveX"
    @State private var isWorking = false
    @State private var status = "Create a ZAR archive from files/folders, or select an existing ZAR to verify or extract."
    @State private var info: ZarArchiveInfo?
    @State private var output: URL?

    var body: some View {
        Form {
            Section("Create ZAR") {
                Button { showPackImporter = true } label: { Label("Choose files or folders", systemImage: "folder.badge.plus") }
                ForEach(packSources, id: \.path) { url in Text(url.lastPathComponent).lineLimit(1) }
                TextField("Archive name", text: $archiveName)
                HStack {
                    Text("Compression level")
                    Spacer()
                    Text("\(preferences.zarCompressionLevel)").monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(value: Binding(get: { Double(preferences.zarCompressionLevel) },
                                       set: { preferences.zarCompressionLevel = Int($0.rounded()) }), in: 1...19, step: 1)
                Button { createArchive() } label: {
                    Label(isWorking ? "Working…" : "Create ZAR", systemImage: "shippingbox")
                }
                .disabled(packSources.isEmpty || isWorking)
            }
            Section("Open existing ZAR") {
                Button { showReadImporter = true } label: { Label("Choose .zar archive", systemImage: "folder.badge.plus") }
                if let archiveURL { Text(archiveURL.lastPathComponent).lineLimit(1) }
                Button("Verify archive") { verifyArchive() }
                    .disabled(archiveURL == nil || isWorking)
                Button("Extract archive") { extractArchive() }
                    .disabled(archiveURL == nil || isWorking)
            }
            if isWorking { ProgressView() }
            Section("Result") {
                Text(status).font(.subheadline)
                if let info {
                    LabeledContent("Files", value: "\(info.fileCount)")
                    LabeledContent("Folders", value: "\(info.directoryCount)")
                    LabeledContent("Archive size", value: ByteCountFormatter.string(fromByteCount: Int64(info.compressedSize), countStyle: .file))
                    LabeledContent("Data size", value: ByteCountFormatter.string(fromByteCount: Int64(info.uncompressedSize), countStyle: .file))
                    ForEach(info.entries.prefix(200)) { entry in
                        Label(entry.path, systemImage: entry.isDirectory ? "folder" : "doc")
                            .font(.caption).lineLimit(1)
                    }
                    if info.entries.count > 200 { Text("Showing first 200 of \(info.entries.count) entries.").font(.caption).foregroundStyle(.secondary) }
                }
                if let output { ShareLink(item: output) { Label("Share \(output.lastPathComponent)", systemImage: "square.and.arrow.up") } }
            }
        }
        .navigationTitle("ZAR Archive")
        .archiveFileImporter(isPresented: $showPackImporter, allowsMultiple: true) { packSources = $0; output = nil; info = nil }
        .archiveFileImporter(isPresented: $showReadImporter) { archiveURL = $0.first; info = nil; output = nil }
    }

    private func createArchive() {
        guard !packSources.isEmpty else { return }
        isWorking = true
        let inputs = packSources
        let name = archiveName
        let level = preferences.zarCompressionLevel
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try ZarArchiveService.create(from: inputs, named: name, compressionLevel: level, in: ToolStorage.directory("Created"))
                }.value
                output = result
                info = try ZarArchiveReader(url: result).info()
                status = "ZAR created and opened successfully."
            } catch { status = error.localizedDescription }
            isWorking = false
        }
    }

    private func verifyArchive() {
        guard let archiveURL else { return }
        isWorking = true
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) { try ZarArchiveService.verify(archiveURL) }.value
                info = result
                status = "Integrity check passed. Zstandard data blocks were decompressed successfully."
            } catch { status = error.localizedDescription }
            isWorking = false
        }
    }

    private func extractArchive() {
        guard let archiveURL else { return }
        isWorking = true
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let parent = try ToolStorage.directory("Extracted")
                    let destination = ToolStorage.uniqueFolder(in: parent, name: archiveURL.deletingPathExtension().lastPathComponent)
                    let info = try ZarArchiveService.extract(archiveURL, to: destination)
                    return (destination, info)
                }.value
                output = result.0
                info = result.1
                status = "ZAR archive verified and extracted."
            } catch { status = error.localizedDescription }
            isWorking = false
        }
    }
}

private struct FileIdentifierToolView: View {
    @State private var showImporter = false
    @State private var analyzed: AnalyzedFile?

    var body: some View {
        Form {
            Section("Input") {
                Button { showImporter = true } label: { Label("Choose a file", systemImage: "folder.badge.plus") }
                if let analyzed { Text(analyzed.url.lastPathComponent).lineLimit(1) }
            }
            if let analyzed {
                Section("Detected format") {
                    LabeledContent("Format", value: analyzed.detectedFormat)
                    LabeledContent("Confidence", value: analyzed.confidence)
                    LabeledContent("Extraction", value: analyzed.extraction.rawValue)
                    LabeledContent("Compression", value: analyzed.compression.rawValue)
                    Text(analyzed.summary).font(.subheadline)
                }
                Section("Analysis") {
                    ForEach(analyzed.notes, id: \.self) { Text($0).font(.caption) }
                }
            }
        }
        .navigationTitle("File Identifier")
        .archiveFileImporter(isPresented: $showImporter) { urls in analyzed = urls.first.map(FileAnalyzer.analyze) }
    }
}

private struct HashToolView: View {
    @State private var showFirstImporter = false
    @State private var showSecondImporter = false
    @State private var firstURL: URL?
    @State private var secondURL: URL?
    @State private var firstHash: FileHashResults?
    @State private var secondHash: FileHashResults?
    @State private var isWorking = false
    @State private var status = "Choose one file to calculate hashes, or choose a second file to compare them."

    var body: some View {
        Form {
            Section("File to hash") {
                Button { showFirstImporter = true } label: { Label("Choose first file", systemImage: "folder.badge.plus") }
                if let firstURL { Text(firstURL.lastPathComponent).lineLimit(1) }
                Button("Calculate hashes") { calculate() }.disabled(firstURL == nil || isWorking)
            }
            Section("Optional comparison") {
                Button { showSecondImporter = true } label: { Label("Choose comparison file", systemImage: "doc.badge.plus") }
                if let secondURL { Text(secondURL.lastPathComponent).lineLimit(1) }
            }
            if isWorking { ProgressView() }
            if let firstHash { hashSection(title: "First file", value: firstHash) }
            if let secondHash { hashSection(title: "Comparison file", value: secondHash) }
            if let firstHash, let secondHash {
                Section("Comparison") {
                    LabeledContent("Same size", value: firstHash.fileSize == secondHash.fileSize ? "Yes" : "No")
                    LabeledContent("CRC32", value: firstHash.crc32 == secondHash.crc32 ? "Match" : "Different")
                    LabeledContent("MD5", value: firstHash.md5 == secondHash.md5 ? "Match" : "Different")
                    LabeledContent("SHA-1", value: firstHash.sha1 == secondHash.sha1 ? "Match" : "Different")
                    LabeledContent("SHA-256", value: firstHash.sha256 == secondHash.sha256 ? "Match" : "Different")
                }
            }
            Section { Text(status).font(.caption).foregroundStyle(.secondary) }
        }
        .navigationTitle("Hash Checker")
        .archiveFileImporter(isPresented: $showFirstImporter) { firstURL = $0.first; firstHash = nil }
        .archiveFileImporter(isPresented: $showSecondImporter) { secondURL = $0.first; secondHash = nil }
    }

    @ViewBuilder private func hashSection(title: String, value: FileHashResults) -> some View {
        Section(title) {
            LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: Int64(value.fileSize), countStyle: .file))
            hashRow("CRC32", value.crc32)
            hashRow("MD5", value.md5)
            hashRow("SHA-1", value.sha1)
            hashRow("SHA-256", value.sha256)
        }
    }

    private func hashRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
        }
        .padding(.vertical, 3)
    }

    private func calculate() {
        guard let firstURL else { return }
        isWorking = true
        let second = secondURL
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let first = try FileHashService.calculate(firstURL)
                    let comparison = try second.map(FileHashService.calculate)
                    return (first, comparison)
                }.value
                firstHash = result.0
                secondHash = result.1
                status = "Hashes calculated. Matching SHA-256 values indicate identical file contents with an extremely high degree of confidence."
            } catch { status = error.localizedDescription }
            isWorking = false
        }
    }
}

private struct HexViewerToolView: View {
    @State private var showImporter = false
    @State private var selected: URL?
    @State private var dump = ""
    @State private var status = "Choose a file to view its first 4 KiB in hexadecimal."

    var body: some View {
        Form {
            Section("Input") {
                Button { showImporter = true } label: { Label("Choose file", systemImage: "folder.badge.plus") }
                if let selected { Text(selected.lastPathComponent).lineLimit(1) }
                Button("Read hex") { load() }.disabled(selected == nil)
            }
            Section("Hex dump") {
                if dump.isEmpty { Text(status).foregroundStyle(.secondary) }
                else {
                    ScrollView([.horizontal, .vertical]) {
                        Text(dump)
                            .font(.system(size: 11, weight: .regular, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 260)
                }
            }
        }
        .navigationTitle("Hex Viewer")
        .archiveFileImporter(isPresented: $showImporter) { selected = $0.first; dump = "" }
    }

    private func load() {
        guard let selected else { return }
        do {
            dump = try HexDumpService.makeDump(for: selected)
            status = "First 4 KiB displayed."
        } catch { status = error.localizedDescription }
    }
}

private struct PatchApplierToolView: View {
    @State private var showSourceImporter = false
    @State private var showPatchImporter = false
    @State private var sourceURL: URL?
    @State private var patchURL: URL?
    @State private var isWorking = false
    @State private var output: URL?
    @State private var status = "Choose the original file and its IPS, BPS or UPS patch."

    var body: some View {
        Form {
            Section("Original file") {
                Button { showSourceImporter = true } label: { Label("Choose original", systemImage: "doc") }
                if let sourceURL { Text(sourceURL.lastPathComponent).lineLimit(1) }
            }
            Section("Patch file") {
                Button { showPatchImporter = true } label: { Label("Choose patch", systemImage: "doc.badge.plus") }
                if let patchURL { Text(patchURL.lastPathComponent).lineLimit(1) }
            }
            Section {
                Button { apply() } label: {
                    Label(isWorking ? "Applying…" : "Apply patch", systemImage: "wrench.and.screwdriver")
                }
                .disabled(sourceURL == nil || patchURL == nil || isWorking)
                Text("Patch application checks the patch format and embedded checksums before saving a separate output file. Inputs are not overwritten.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Result") {
                Text(status).font(.subheadline)
                if let output { ShareLink(item: output) { Label("Share patched file", systemImage: "square.and.arrow.up") } }
            }
        }
        .navigationTitle("Patch Applier")
        .archiveFileImporter(isPresented: $showSourceImporter) { sourceURL = $0.first; output = nil }
        .archiveFileImporter(isPresented: $showPatchImporter) { patchURL = $0.first; output = nil }
    }

    private func apply() {
        guard let sourceURL, let patchURL else { return }
        isWorking = true
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let directory = try ToolStorage.directory("Tools")
                    let base = sourceURL.deletingPathExtension().lastPathComponent + "-patched"
                    let ext = sourceURL.pathExtension
                    let name = ext.isEmpty ? base : base + "." + ext
                    return try FilePatchService.apply(patchURL: patchURL, sourceURL: sourceURL,
                                                      outputURL: ToolStorage.uniqueFile(in: directory, name: name))
                }.value
                output = result
                status = "Patch applied. The original source file remains unchanged."
            } catch { status = error.localizedDescription }
            isWorking = false
        }
    }
}

private struct SplitJoinToolView: View {
    @State private var showSplitImporter = false
    @State private var showJoinImporter = false
    @State private var splitSource: URL?
    @State private var joinParts: [URL] = []
    @State private var chunkSize = 100
    @State private var isWorking = false
    @State private var outputs: [URL] = []
    @State private var status = "Split one file into numbered segments or join a complete .partNNNN set."

    var body: some View {
        Form {
            Section("Split file") {
                Button { showSplitImporter = true } label: { Label("Choose file to split", systemImage: "doc") }
                if let splitSource { Text(splitSource.lastPathComponent).lineLimit(1) }
                Stepper("Part size: \(chunkSize) MiB", value: $chunkSize, in: 1...2_048, step: 1)
                Button("Split file") { split() }.disabled(splitSource == nil || isWorking)
            }
            Section("Join parts") {
                Button { showJoinImporter = true } label: { Label("Choose all parts", systemImage: "square.stack.3d.up") }
                Text("Selected: \(joinParts.count)").foregroundStyle(.secondary)
                Button("Join parts") { join() }.disabled(joinParts.isEmpty || isWorking)
            }
            if isWorking { ProgressView() }
            Section("Result") {
                Text(status).font(.subheadline)
                ForEach(outputs, id: \.path) { url in
                    ShareLink(item: url) { Label(url.lastPathComponent, systemImage: "square.and.arrow.up") }
                }
            }
        }
        .navigationTitle("Split / Join")
        .archiveFileImporter(isPresented: $showSplitImporter) { splitSource = $0.first; outputs = [] }
        .archiveFileImporter(isPresented: $showJoinImporter, allowsMultiple: true) { joinParts = $0; outputs = [] }
    }

    private func split() {
        guard let splitSource else { return }
        isWorking = true
        Task {
            do {
                // Read SwiftUI state and resolve the destination on the main actor
                // before entering the detached background task.
                let chunkSizeMiB = chunkSize
                let outputDirectory = try ToolStorage.directory("Tools")
                let result = try await Task.detached(priority: .userInitiated) {
                    try SplitJoinService.split(splitSource, chunkSizeMiB: chunkSizeMiB, into: outputDirectory)
                }.value
                outputs = result
                status = "Created \(result.count) part(s). Keep all parts together to reassemble the original file."
            } catch { status = error.localizedDescription }
            isWorking = false
        }
    }

    private func join() {
        isWorking = true
        let parts = joinParts
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    guard let first = parts.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).first else {
                        throw FileToolsError.invalidInput("Select a complete set of split parts.")
                    }
                    let baseName = first.deletingPathExtension().lastPathComponent
                    let output = ToolStorage.uniqueFile(in: try ToolStorage.directory("Tools"), name: baseName)
                    return try SplitJoinService.join(parts, to: output)
                }.value
                outputs = [result]
                status = "Parts joined into one file."
            } catch { status = error.localizedDescription }
            isWorking = false
        }
    }
}

private struct UnzipToolView: View {
    @State private var showImporter = false
    @State private var archiveURL: URL?
    @State private var isWorking = false
    @State private var output: URL?
    @State private var status = "Choose a ZIP archive to extract it locally."

    var body: some View {
        Form {
            Section("ZIP archive") {
                Button { showImporter = true } label: { Label("Choose ZIP", systemImage: "folder.badge.plus") }
                if let archiveURL { Text(archiveURL.lastPathComponent).lineLimit(1) }
                Button("Extract ZIP") { extract() }.disabled(archiveURL == nil || isWorking)
            }
            if isWorking { ProgressView() }
            Section("Result") {
                Text(status).font(.subheadline)
                if let output { ShareLink(item: output) { Label("Share extracted folder", systemImage: "square.and.arrow.up") } }
            }
        }
        .navigationTitle("Unzip")
        .archiveFileImporter(isPresented: $showImporter) { archiveURL = $0.first; output = nil }
    }

    private func extract() {
        guard let archiveURL else { return }
        isWorking = true
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let root = try ToolStorage.directory("Extracted")
                    let destination = ToolStorage.uniqueFolder(in: root, name: archiveURL.deletingPathExtension().lastPathComponent)
                    try ArchiveService().extract(from: archiveURL, to: destination)
                    return destination
                }.value
                output = result
                status = "ZIP extracted successfully."
            } catch { status = error.localizedDescription }
            isWorking = false
        }
    }
}

private struct ArchiveLibraryToolView: View {
    @State private var items: [URL] = []
    @State private var status = "The library lists imported source files and ArchiveX outputs stored on this device."

    var body: some View {
        List {
            Section {
                Button { refresh() } label: { Label("Refresh library", systemImage: "arrow.clockwise") }
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            Section("Saved files") {
                if items.isEmpty {
                    ContentUnavailableView("No saved files found", systemImage: "books.vertical", description: Text("Imported files and processed outputs appear here."))
                } else {
                    ForEach(items, id: \.path) { url in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(url.lastPathComponent).lineLimit(1)
                                Text(url.deletingLastPathComponent().lastPathComponent)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                        }
                    }
                }
            }
        }
        .navigationTitle("Saved Files")
        .onAppear(perform: refresh)
    }

    private func refresh() {
        let manager = FileManager.default
        var roots: [URL] = []
        if let support = try? manager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true) {
            roots.append(support.appendingPathComponent("ArchiveX/Imports", isDirectory: true))
        }
        if let documents = try? manager.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true) {
            roots.append(documents.appendingPathComponent("ArchiveX", isDirectory: true))
        }
        var found: [(URL, Date)] = []
        for root in roots where manager.fileExists(atPath: root.path) {
            if let enumerator = manager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                for case let url as URL in enumerator {
                    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]), values.isRegularFile == true else { continue }
                    found.append((url, values.contentModificationDate ?? .distantPast))
                }
            }
        }
        items = found.sorted { $0.1 > $1.1 }.prefix(500).map(\.0)
        status = "\(items.count) file(s) found."
    }
}
