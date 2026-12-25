import SwiftUI

struct CompressView: View {
    @EnvironmentObject private var library: FileLibrary
    @EnvironmentObject private var preferences: AppPreferences
    @State private var showImporter = false
    @State private var archiveName = "ArchiveX-Archive"
    @State private var selectedFormat: CreationFormat = .zip

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Create an archive on your iPhone. Selected files stay on your device.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button { showImporter = true } label: {
                        Label("Select files or folders", systemImage: "plus")
                    }
                    Text(library.selectedFiles.isEmpty ? "No files selected" : "\(library.selectedFiles.count) item(s) selected")
                        .foregroundStyle(.secondary)
                    ForEach(library.selectedFiles, id: \.path) { url in
                        HStack {
                            Image(systemName: "doc").foregroundStyle(.secondary)
                            Text(url.lastPathComponent).lineLimit(1)
                            Spacer()
                            Text(ByteTools.human(Self.fileSize(url)))
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                        .font(.subheadline)
                    }
                    if !library.selectedFiles.isEmpty {
                        LabeledContent("Total input size",
                                       value: ByteTools.human(library.selectedFiles.reduce(Int64(0)) { $0 + Self.fileSize($1) }))
                            .font(.subheadline)
                        Button("Clear selection", role: .destructive) {
                            library.selectedFiles = []
                            library.analyzedFiles = []
                        }
                    }
                } header: { Text("Contents") }

                Section("Presets") {
                    HStack(spacing: 10) {
                        presetButton("Compatible", "ZIP for anything", .zip)
                        presetButton("Smallest", "TAR.ZST", .tzst)
                        presetButton("Fastest", "TAR.LZ4", .tlz4)
                        presetButton("Xbox", "ZAR", .zar)
                    }
                    Button {
                        let stamp = Date().formatted(.dateTime.year().month().day())
                        archiveName = "ArchiveX-\(stamp)"
                    } label: { Label("Name with today's date", systemImage: "calendar") }
                }

                Section("Archive settings") {
                    TextField("Archive name", text: $archiveName)
                        .textInputAutocapitalization(.never)
                    Picker("Format", selection: $selectedFormat) {
                        ForEach(CreationFormat.allCases) { format in
                            Text(format.rawValue).tag(format)
                        }
                    }
                    Text(selectedFormat.isSingleStream
                         ? "\(selectedFormat.rawValue) compresses a single file. For folders or multiple items use a TAR variant."
                         : "Creates a .\(selectedFormat.fileExtension) archive locally on your iPhone.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    OperationProgressView()
                    Button {
                        library.compress(library.selectedFiles, name: archiveName, format: selectedFormat, hapticsEnabled: preferences.hapticsEnabled)
                    } label: {
                        Label("Create \(selectedFormat.rawValue) archive", systemImage: "doc.zipper")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(library.selectedFiles.isEmpty || library.isBusy || archiveName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .navigationTitle("Compress")
        }
        .archiveFileImporter(isPresented: $showImporter, allowsMultiple: true) { library.addImportedFiles($0) }
        .alert("ArchiveX", isPresented: Binding(
            get: { library.statusMessage != nil },
            set: { if !$0 { library.statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { library.statusMessage = nil }
        } message: { Text(library.statusMessage ?? "") }
    }

    private func presetButton(_ title: String, _ subtitle: String, _ format: CreationFormat) -> some View {
        Button {
            selectedFormat = format
        } label: {
            VStack(spacing: 3) {
                Text(title).font(.subheadline.bold())
                Text(subtitle).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(selectedFormat == format ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    private static func fileSize(_ url: URL) -> Int64 {
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey]),
           values.isDirectory != true {
            return Int64(values.fileSize ?? 0)
        }
        // Folder: sum regular files (bounded walk, display only).
        var total: Int64 = 0
        if let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
            for case let child as URL in enumerator {
                let values = try? child.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
            }
        }
        return total
    }
}
