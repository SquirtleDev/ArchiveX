import SwiftUI
import UIKit

/// Power Tools hub: every tool runs on-device. Torrent/magnet support is
/// inspect-only here — ArchiveX has no torrent peer engine and never claims
/// to download torrents.
struct PowerToolsView: View {
    var body: some View {
        List {
            Section("Text & data") {
                toolLink("Text tools", "textformat", "Count, sort, JSON, Base64, hex, Morse, slug") { TextToolsView() }
                toolLink("Password generator", "key.fill", "Secure random passwords + strength check") { PasswordToolsView() }
                toolLink("QR code generator", "qrcode", "Make a QR code from text or a link") { QRToolsView() }
                toolLink("Converters", "arrow.left.arrow.right", "Bytes, Unix time, UUID, color") { ConverterToolsView() }
            }
            Section("Files & library") {
                toolLink("Checksum manifest", "checkmark.shield", "Create / verify .sha256 manifests") { ChecksumToolsView() }
                toolLink("Duplicate finder", "doc.on.doc", "Find identical files in your Library") { DuplicateToolsView() }
                toolLink("Storage analyzer", "chart.pie", "What is eating your Library space") { StorageToolsView() }
                toolLink("Batch rename", "pencil.and.list.clipboard", "Rename many Library files at once") { BatchRenameView() }
                toolLink("Secure delete", "eraser.fill", "Overwrite then delete an ArchiveX copy") { SecureDeleteView() }
            }
            Section("Archives & media") {
                toolLink("ZIP safety scan", "exclamationmark.shield", "Zip-bomb ratio, traversal names, duplicates") { ZipSafetyView() }
                toolLink("Compare archives", "arrow.triangle.branch", "Diff two ZIP entry lists") { ArchiveCompareView() }
                toolLink("Torrent inspector", "magnet", "Inspect .torrent files — no peer downloading") { TorrentToolsView() }
                toolLink("Image / PDF / media", "photo.on.rectangle.angled", "Info, convert, merge PDFs, extract text") { MediaToolsView() }
                toolLink("Playlist inspector", "list.bullet.rectangle", "Inspect M3U / HLS playlist text offline") { PlaylistToolsView() }
            }
        }
        .navigationTitle("Power Tools")
    }

    private func toolLink<Destination: View>(_ title: String, _ symbol: String, _ subtitle: String,
                                             @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink { destination() } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title3).frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

private struct CopyShareRow: View {
    let text: String
    var body: some View {
        HStack(spacing: 16) {
            Button { UIPasteboard.general.string = text } label: { Label("Copy", systemImage: "doc.on.doc") }
            ShareLink(item: text) { Label("Share", systemImage: "square.and.arrow.up") }
        }
        .buttonStyle(.borderless)
    }
}

private struct ResultText: View {
    let text: String
    var body: some View {
        if !text.isEmpty {
            Section("Result") {
                Text(text).font(.callout.monospaced()).textSelection(.enabled)
                CopyShareRow(text: text)
            }
        }
    }
}

// MARK: - Text tools

struct TextToolsView: View {
    @State private var input = ""
    @State private var output = ""
    @State private var error: String?

    var body: some View {
        Form {
            Section("Input") {
                TextEditor(text: $input).frame(minHeight: 120)
                let s = TextTools.stats(input)
                Text("\(s.characters) characters · \(s.words) words · \(s.lines) lines · \(s.bytes) bytes")
                    .font(.caption).foregroundStyle(.secondary)
                Button { input = UIPasteboard.general.string ?? input } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
            }
            Section("Transform") {
                transformButton("Sort lines") { TextTools.sortLines(input) }
                transformButton("Remove duplicate lines") { TextTools.dedupeLines(input) }
                transformButton("Reverse lines") { TextTools.reverseLines(input) }
                transformButton("Trim each line") { TextTools.trimLines(input) }
                transformButton("Pretty JSON") { try TextTools.prettyJSON(input) }
                transformButton("Minify JSON") { try TextTools.minifyJSON(input) }
                transformButton("Base64 encode") { TextTools.base64Encode(input) }
                transformButton("Base64 decode") { try TextTools.base64Decode(input) }
                transformButton("Hex encode") { TextTools.hexEncode(input) }
                transformButton("Hex decode") { try TextTools.hexDecode(input) }
                transformButton("URL encode") { TextTools.urlEncode(input) }
                transformButton("URL decode") { TextTools.urlDecode(input) }
                transformButton("ROT13") { TextTools.rot13(input) }
                transformButton("Morse encode") { TextTools.morseEncode(input) }
                transformButton("Morse decode") { TextTools.morseDecode(input) }
                transformButton("Slugify") { TextTools.slugify(input) }
            }
            ResultText(text: output)
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle("Text tools")
    }

    private func transformButton(_ title: String, _ work: @escaping () throws -> String) -> some View {
        Button(title) {
            do { output = try work(); error = nil }
            catch { self.error = error.localizedDescription }
        }
        .disabled(input.isEmpty)
    }
}

// MARK: - Password

struct PasswordToolsView: View {
    @State private var length = 20.0
    @State private var symbols = true
    @State private var generated = ""
    @State private var check = ""

    var body: some View {
        Form {
            Section("Generate") {
                HStack {
                    Text("Length")
                    Slider(value: $length, in: 8...64, step: 1)
                    Text("\(Int(length))").monospacedDigit()
                }
                Toggle("Include symbols", isOn: $symbols)
                Button {
                    generated = PasswordTools.generate(length: Int(length), symbols: symbols)
                } label: { Label("Generate password", systemImage: "key.fill") }
                if !generated.isEmpty {
                    Text(generated).font(.callout.monospaced()).textSelection(.enabled)
                    let s = PasswordTools.strength(generated)
                    Text("Strength: \(s.label) · ~\(Int(s.entropyBits)) bits entropy")
                        .font(.caption).foregroundStyle(.secondary)
                    CopyShareRow(text: generated)
                }
            }
            Section("Check a password") {
                SecureField("Password to check (stays on device)", text: $check)
                if !check.isEmpty {
                    let s = PasswordTools.strength(check)
                    ProgressView(value: Double(s.score), total: 4)
                    Text("\(s.label) · ~\(Int(s.entropyBits)) bits entropy. Length beats cleverness.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Passwords")
    }
}

// MARK: - QR

struct QRToolsView: View {
    @State private var text = ""
    @State private var image: UIImage?

    var body: some View {
        Form {
            Section("Content") {
                TextField("Text or link", text: $text, axis: .vertical)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button { image = MediaTools.qrCodeImage(text: text) } label: {
                    Label("Make QR code", systemImage: "qrcode")
                }
                .disabled(text.isEmpty)
            }
            if let image {
                Section {
                    Image(uiImage: image)
                        .interpolation(.none).resizable().scaledToFit()
                        .frame(maxWidth: 280).frame(maxWidth: .infinity)
                    ShareLink(item: Image(uiImage: image),
                              preview: SharePreview("ArchiveX QR code", image: Image(uiImage: image))) {
                        Label("Share QR code", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .navigationTitle("QR generator")
    }
}

// MARK: - Converters

struct ConverterToolsView: View {
    @State private var bytesText = "1048576"
    @State private var sizeText = "1.5 GB"
    @State private var unixText = "\(Int(Date().timeIntervalSince1970))"
    @State private var hexText = "#3A7BD5"
    @State private var uuid = UUID().uuidString

    var body: some View {
        Form {
            Section("Bytes") {
                TextField("Bytes", text: $bytesText).keyboardType(.numberPad)
                if let value = Int64(bytesText) {
                    LabeledContent("Human size", value: ByteTools.human(value))
                }
                TextField("Size like 1.5 GB", text: $sizeText)
                if let parsed = ByteTools.parseSize(sizeText) {
                    LabeledContent("Bytes", value: "\(parsed)")
                }
            }
            Section("Unix time") {
                TextField("Seconds since 1970", text: $unixText).keyboardType(.numbersAndPunctuation)
                if let value = Double(unixText) {
                    LabeledContent("Date", value: TimeTools.unixToDateString(value))
                }
                LabeledContent("Now", value: "\(TimeTools.dateToUnix(Date()))")
            }
            Section("UUID") {
                Text(uuid).font(.callout.monospaced()).textSelection(.enabled)
                HStack(spacing: 16) {
                    Button("New UUID") { uuid = UUID().uuidString }
                    Button("Copy") { UIPasteboard.general.string = uuid }
                }
                .buttonStyle(.borderless)
            }
            Section("Color") {
                TextField("#RRGGBB", text: $hexText).textInputAutocapitalization(.never)
                if let rgb = Self.rgb(fromHex: hexText) {
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color(red: rgb.0, green: rgb.1, blue: rgb.2))
                            .frame(width: 44, height: 44)
                        Text("RGB \(Int(rgb.0 * 255)), \(Int(rgb.1 * 255)), \(Int(rgb.2 * 255))")
                    }
                }
            }
        }
        .navigationTitle("Converters")
    }

    private static func rgb(fromHex hex: String) -> (Double, Double, Double)? {
        var value = hex.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let number = UInt64(value, radix: 16) else { return nil }
        return (Double((number >> 16) & 0xFF) / 255,
                Double((number >> 8) & 0xFF) / 255,
                Double(number & 0xFF) / 255)
    }
}

// MARK: - Checksums

struct ChecksumToolsView: View {
    @State private var showImporter = false
    @State private var manifest = ""
    @State private var status = ""
    @EnvironmentObject private var library: FileLibrary

    var body: some View {
        Form {
            Section("Create") {
                Text("Pick files; ArchiveX streams a SHA-256 for each and writes a standard manifest you can verify anywhere.")
                    .font(.caption).foregroundStyle(.secondary)
                Button { showImporter = true } label: { Label("Choose files", systemImage: "folder.badge.plus") }
                Button {
                    Task.detached(priority: .userInitiated) {
                        let urls = await MainActor.run { library.libraryItems.map(\.url) }
                        let text = (try? ChecksumManifest.make(for: urls)) ?? ""
                        await MainActor.run { manifest = text; status = urls.isEmpty ? "Library is empty." : "Manifest for \(urls.count) Library file(s)." }
                    }
                } label: { Label("Manifest for whole Library", systemImage: "books.vertical") }
            }
            Section("Manifest") {
                TextEditor(text: $manifest).frame(minHeight: 140).font(.caption.monospaced())
                if !manifest.isEmpty { CopyShareRow(text: manifest) }
                Button {
                    let dir = (try? LibraryStore.libraryDirectory()) ?? FileManager.default.temporaryDirectory
                    let results = ChecksumManifest.verify(manifest: manifest, in: dir)
                    status = results.isEmpty ? "No entries parsed."
                        : results.map { "\($0.ok ? "OK" : "FAIL")  \($0.name) — \($0.detail)" }.joined(separator: "\n")
                } label: { Label("Verify against Library", systemImage: "checkmark.shield") }
                .disabled(manifest.isEmpty)
            }
            if !status.isEmpty {
                Section("Status") { Text(status).font(.caption.monospaced()).textSelection(.enabled) }
            }
        }
        .navigationTitle("Checksum manifest")
        .archiveFileImporter(isPresented: $showImporter, allowsMultiple: true) { urls in
            Task.detached(priority: .userInitiated) {
                let text = (try? ChecksumManifest.make(for: urls)) ?? ""
                await MainActor.run { manifest = text; status = "Manifest for \(urls.count) file(s)." }
            }
        }
    }
}

// MARK: - Duplicates / storage / rename / secure delete

struct DuplicateToolsView: View {
    @EnvironmentObject private var library: FileLibrary
    @State private var groups: [DuplicateFinder.Group] = []
    @State private var scanned = false
    @State private var working = false

    var body: some View {
        List {
            Section {
                Button {
                    working = true
                    let urls = library.libraryItems.map(\.url)
                    Task.detached(priority: .userInitiated) {
                        let found = DuplicateFinder.find(in: urls)
                        await MainActor.run { groups = found; scanned = true; working = false }
                    }
                } label: {
                    Label(working ? "Scanning…" : "Scan Library for duplicates", systemImage: "doc.on.doc")
                }
                .disabled(working)
                if scanned && groups.isEmpty {
                    Text("No duplicates found.").foregroundStyle(.secondary)
                }
                if !groups.isEmpty {
                    let wasted = groups.reduce(Int64(0)) { $0 + $1.size * Int64($1.files.count - 1) }
                    Text("\(groups.count) duplicate set(s) · \(ByteTools.human(wasted)) reclaimable")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                Section("\(ByteTools.human(group.size)) × \(group.files.count)") {
                    ForEach(group.files, id: \.path) { url in
                        HStack {
                            Text(url.lastPathComponent).lineLimit(1)
                            Spacer()
                            Button(role: .destructive) {
                                if let item = library.libraryItems.first(where: { $0.url == url }) {
                                    library.deleteLibraryItem(item)
                                }
                                groups = groups.map { g in
                                    DuplicateFinder.Group(size: g.size, hash: g.hash,
                                                          files: g.files.filter { $0 != url })
                                }.filter { $0.files.count > 1 }
                            } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
        .navigationTitle("Duplicate finder")
    }
}

struct StorageToolsView: View {
    @EnvironmentObject private var library: FileLibrary

    var body: some View {
        List {
            Section("Library total") {
                LabeledContent("Files", value: "\(library.libraryItems.count)")
                LabeledContent("Size", value: ByteTools.human(library.libraryTotalBytes))
            }
            Section("By category") {
                ForEach(StorageAnalyzer.byCategory(library.libraryItems), id: \.name) { bucket in
                    bucketRow(bucket)
                }
            }
            Section("By extension") {
                ForEach(StorageAnalyzer.byExtension(library.libraryItems).prefix(15), id: \.name) { bucket in
                    bucketRow(bucket)
                }
            }
            Section("Largest files") {
                ForEach(library.libraryItems.sorted { $0.size > $1.size }.prefix(10)) { item in
                    HStack {
                        Text(item.name).lineLimit(1)
                        Spacer()
                        Text(ByteTools.human(item.size)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
        }
        .navigationTitle("Storage analyzer")
        .onAppear { library.refreshLibrary() }
    }

    private func bucketRow(_ bucket: StorageAnalyzer.Bucket) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(bucket.name)
                Spacer()
                Text("\(ByteTools.human(bucket.bytes)) · \(bucket.count)")
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            if library.libraryTotalBytes > 0 {
                ProgressView(value: Double(bucket.bytes), total: Double(library.libraryTotalBytes))
            }
        }
    }
}

struct BatchRenameView: View {
    @EnvironmentObject private var library: FileLibrary
    @State private var prefix = ""
    @State private var suffix = ""
    @State private var find = ""
    @State private var replace = ""
    @State private var numbered = false
    @State private var status = ""

    private var plan: [BatchRename.Plan] {
        BatchRename.plan(files: library.libraryItems.map(\.url), prefix: prefix, suffix: suffix,
                         find: find, replace: replace, numbered: numbered, start: 1)
    }

    var body: some View {
        Form {
            Section("Rules") {
                TextField("Prefix", text: $prefix)
                TextField("Suffix (before extension)", text: $suffix)
                TextField("Find", text: $find)
                TextField("Replace with", text: $replace)
                Toggle("Add numbering (001, 002…)", isOn: $numbered)
            }
            Section("Preview (\(plan.count))") {
                if plan.isEmpty { Text("No Library files, or no change.").foregroundStyle(.secondary) }
                ForEach(Array(plan.prefix(30).enumerated()), id: \.offset) { _, entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.source.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Text("→ \(entry.newName)").font(.callout).lineLimit(1)
                    }
                }
            }
            Section {
                Button {
                    do {
                        let renamed = try BatchRename.apply(plan)
                        status = "Renamed \(renamed.count) file(s)."
                        library.refreshLibrary()
                    } catch {
                        status = error.localizedDescription
                    }
                } label: { Label("Apply rename", systemImage: "pencil") }
                .disabled(plan.isEmpty)
                if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Batch rename")
    }
}

struct SecureDeleteView: View {
    @EnvironmentObject private var library: FileLibrary
    @State private var pending: LibraryStore.Item?
    @State private var status = ""

    var body: some View {
        List {
            Section {
                Text("Overwrites the ArchiveX copy once with random data, then deletes it. Flash storage may keep old blocks, so this is best-effort — not a forensic guarantee. Originals in Files are never touched.")
                    .font(.caption).foregroundStyle(.secondary)
                if !status.isEmpty { Text(status).font(.caption) }
            }
            Section("Library files") {
                ForEach(library.libraryItems) { item in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(item.name).lineLimit(1)
                            Text(ByteTools.human(item.size)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) { pending = item } label: {
                            Label("Shred", systemImage: "eraser.fill")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
        .navigationTitle("Secure delete")
        .confirmationDialog("Shred \(pending?.name ?? "")?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            Button("Overwrite & delete", role: .destructive) {
                guard let item = pending else { return }
                pending = nil
                Task.detached(priority: .userInitiated) {
                    do {
                        try SecureDelete.overwriteAndDelete(item.url)
                        await MainActor.run { status = "Shredded \(item.name)."; library.refreshLibrary() }
                    } catch {
                        await MainActor.run { status = error.localizedDescription }
                    }
                }
            }
            Button("Cancel", role: .cancel) { pending = nil }
        }
    }
}

// MARK: - ZIP safety / compare

struct ZipSafetyView: View {
    @State private var showImporter = false
    @State private var report: ZipSafety.Report?
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                Button { showImporter = true } label: { Label("Choose a ZIP-family archive", systemImage: "folder.badge.plus") }
                Text("Checks entry count, compression ratio (zip-bomb smell), path traversal names, duplicates and executable payloads. Nothing is extracted.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
            if let report {
                Section("Report") {
                    LabeledContent("Entries", value: "\(report.entries)")
                    LabeledContent("Compressed", value: ByteTools.human(report.compressed))
                    LabeledContent("Uncompressed", value: ByteTools.human(report.uncompressed))
                    LabeledContent("Ratio", value: String(format: "%.1f×", report.ratio))
                }
                Section("Warnings") {
                    if report.warnings.isEmpty {
                        Label("No warnings.", systemImage: "checkmark.shield").foregroundStyle(.green)
                    }
                    ForEach(report.warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
                Section("Entries (first 100)") {
                    ForEach(report.names.prefix(100), id: \.self) { Text($0).font(.caption.monospaced()).lineLimit(1) }
                }
            }
        }
        .navigationTitle("ZIP safety scan")
        .archiveFileImporter(isPresented: $showImporter) { urls in
            guard let url = urls.first else { return }
            do { report = try ZipSafety.scan(url); error = nil }
            catch { self.error = error.localizedDescription; report = nil }
        }
    }
}

struct ArchiveCompareView: View {
    @State private var showFirst = false
    @State private var showSecond = false
    @State private var first: [String] = []
    @State private var second: [String] = []
    @State private var firstName = ""
    @State private var secondName = ""
    @State private var error: String?

    var body: some View {
        Form {
            Section("Archives") {
                Button { showFirst = true } label: {
                    Label(firstName.isEmpty ? "Choose first ZIP" : firstName, systemImage: "1.circle")
                }
                Button { showSecond = true } label: {
                    Label(secondName.isEmpty ? "Choose second ZIP" : secondName, systemImage: "2.circle")
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            if !first.isEmpty && !second.isEmpty {
                let diff = ArchiveCompare.diff(a: first, b: second)
                Section("Summary") {
                    LabeledContent("Common entries", value: "\(diff.common)")
                    LabeledContent("Only in first", value: "\(diff.onlyA.count)")
                    LabeledContent("Only in second", value: "\(diff.onlyB.count)")
                }
                if !diff.onlyA.isEmpty {
                    Section("Only in first") {
                        ForEach(diff.onlyA.prefix(100), id: \.self) { Text($0).font(.caption.monospaced()).lineLimit(1) }
                    }
                }
                if !diff.onlyB.isEmpty {
                    Section("Only in second") {
                        ForEach(diff.onlyB.prefix(100), id: \.self) { Text($0).font(.caption.monospaced()).lineLimit(1) }
                    }
                }
            }
        }
        .navigationTitle("Compare archives")
        .archiveFileImporter(isPresented: $showFirst) { urls in
            guard let url = urls.first else { return }
            do { first = try ArchiveCompare.zipEntryNames(url); firstName = url.lastPathComponent; error = nil }
            catch { self.error = error.localizedDescription }
        }
        .archiveFileImporter(isPresented: $showSecond) { urls in
            guard let url = urls.first else { return }
            do { second = try ArchiveCompare.zipEntryNames(url); secondName = url.lastPathComponent; error = nil }
            catch { self.error = error.localizedDescription }
        }
    }
}

// MARK: - Torrent / media / playlist

struct TorrentToolsView: View {
    @State private var showImporter = false
    @State private var info: TorrentInfo?
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                Button { showImporter = true } label: { Label("Choose a .torrent file", systemImage: "folder.badge.plus") }
                Text("Inspect only: ArchiveX reads torrent metadata and can copy a magnet link. It does not join swarms or download torrent content — the peer engine is not integrated.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
            if let info {
                Section("Torrent") {
                    LabeledContent("Name", value: info.name)
                    LabeledContent("Total size", value: ByteTools.human(info.totalBytes))
                    LabeledContent("Pieces", value: "\(info.pieceCount) × \(ByteTools.human(info.pieceLength))")
                    LabeledContent("Private", value: info.isPrivate ? "Yes" : "No")
                    if let createdBy = info.createdBy { LabeledContent("Created by", value: createdBy) }
                    if let comment = info.comment { LabeledContent("Comment", value: comment) }
                    Text("Info hash: \(info.infoHashHex)").font(.caption.monospaced()).textSelection(.enabled)
                    CopyShareRow(text: TorrentInspector.magnetLink(for: info))
                }
                if !info.trackers.isEmpty {
                    Section("Trackers") {
                        ForEach(info.trackers, id: \.self) { Text($0).font(.caption.monospaced()).lineLimit(1) }
                    }
                }
                Section("Files (\(info.files.count))") {
                    ForEach(Array(info.files.prefix(200).enumerated()), id: \.offset) { _, file in
                        HStack {
                            Text(file.path).font(.caption).lineLimit(1)
                            Spacer()
                            Text(ByteTools.human(file.bytes)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Torrent inspector")
        .archiveFileImporter(isPresented: $showImporter) { urls in
            guard let url = urls.first else { return }
            do { info = try TorrentInspector.parse(file: url); error = nil }
            catch { self.error = error.localizedDescription; info = nil }
        }
    }
}

struct MediaToolsView: View {
    @State private var showImporter = false
    @State private var showMergeImporter = false
    @State private var lines: [String] = []
    @State private var output: URL?
    @State private var pdfText = ""
    @State private var quality = 0.85
    @State private var maxDimension = 2048.0
    @State private var current: URL?

    var body: some View {
        Form {
            Section("Inspect") {
                Button { showImporter = true } label: { Label("Choose image / PDF / media", systemImage: "folder.badge.plus") }
                ForEach(lines, id: \.self) { Text($0).font(.callout) }
            }
            Section("Convert image to JPEG") {
                HStack { Text("Quality"); Slider(value: $quality, in: 0.1...1); Text("\(Int(quality * 100))%").monospacedDigit() }
                HStack { Text("Max size"); Slider(value: $maxDimension, in: 256...4096, step: 256); Text("\(Int(maxDimension))px").monospacedDigit() }
                Button {
                    guard let current else { return }
                    do {
                        output = try MediaTools.convertImage(current, toJPEGQuality: quality,
                                                             maxDimension: Int(maxDimension))
                        lines = ["Converted: \(output?.lastPathComponent ?? "")"]
                    } catch { lines = [error.localizedDescription] }
                } label: { Label("Convert to JPEG", systemImage: "photo") }
                .disabled(current == nil)
            }
            Section("PDF") {
                Button { showMergeImporter = true } label: { Label("Merge PDFs…", systemImage: "doc.on.doc") }
                Button {
                    guard let current else { return }
                    pdfText = MediaTools.pdfText(current, maxPages: 20) ?? "No extractable text (scanned PDFs need OCR, not integrated)."
                } label: { Label("Extract text from chosen PDF", systemImage: "text.viewfinder") }
                .disabled(current == nil)
                if !pdfText.isEmpty {
                    Text(pdfText).font(.caption).textSelection(.enabled)
                    CopyShareRow(text: pdfText)
                }
            }
            if let output {
                Section("Output") {
                    ShareLink(item: output) { Label("Share \(output.lastPathComponent)", systemImage: "square.and.arrow.up") }
                }
            }
        }
        .navigationTitle("Image / PDF / media")
        .archiveFileImporter(isPresented: $showImporter) { urls in
            guard let url = urls.first else { return }
            current = url
            output = nil
            pdfText = ""
            var found: [String] = ["File: \(url.lastPathComponent)"]
            if let image = MediaTools.imageInfo(url) {
                found.append("Image: \(image.width)×\(image.height) · \(image.format) · \(ByteTools.human(image.bytes))")
            }
            if let pdf = MediaTools.pdfInfo(url) {
                found.append("PDF: \(pdf.pages) page(s)\(pdf.title.map { " · \($0)" } ?? "") · \(ByteTools.human(pdf.bytes))")
            }
            lines = found
            Task {
                if let media = await MediaTools.mediaInfo(url) {
                    let duration = String(format: "%.1f", media.durationSeconds)
                    lines.append("Media: \(duration)s · \(media.width)×\(media.height) · video \(media.hasVideo ? "yes" : "no") · audio \(media.hasAudio ? "yes" : "no")")
                }
            }
        }
        .archiveFileImporter(isPresented: $showMergeImporter, allowsMultiple: true) { urls in
            do {
                output = try MediaTools.mergePDFs(urls)
                lines = ["Merged \(urls.count) PDF(s)."]
            } catch { lines = [error.localizedDescription] }
        }
    }
}

struct PlaylistToolsView: View {
    @State private var text = ""

    var body: some View {
        Form {
            Section("Playlist text") {
                TextEditor(text: $text).frame(minHeight: 160).font(.caption.monospaced())
                Button { text = UIPasteboard.general.string ?? text } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
            }
            if !text.isEmpty {
                let info = MediaTools.playlistInfo(text)
                Section("Inspection") {
                    LabeledContent("Segments / entries", value: "\(info.segments)")
                    LabeledContent("Total duration", value: String(format: "%.1f s", info.totalDuration))
                    LabeledContent("Encrypted", value: info.isEncrypted ? "Yes — ArchiveX refuses encrypted HLS" : "No")
                    ForEach(info.variants, id: \.self) { variant in
                        Text(variant).font(.caption.monospaced()).lineLimit(2)
                    }
                }
            }
        }
        .navigationTitle("Playlist inspector")
    }
}
