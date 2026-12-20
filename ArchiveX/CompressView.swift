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
                } header: { Text("Contents") }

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
}
