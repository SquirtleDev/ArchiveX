import SwiftUI

/// Persistent in-app Library: files kept in Documents/ArchiveX/Library.
/// They survive relaunch, are visible in the Files app under ArchiveX, and
/// count toward the app's storage until deleted here.
struct LibraryView: View {
    @EnvironmentObject private var library: FileLibrary
    @EnvironmentObject private var preferences: AppPreferences
    @State private var showImporter = false
    @State private var password = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Label("Library storage", systemImage: "internaldrive")
                        Spacer()
                        Text(ByteCountFormatter.string(
                            fromByteCount: library.libraryTotalBytes, countStyle: .file))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    Text(preferences.keepImportsInLibrary
                         ? "Imported files are kept here until you delete them."
                         : "Imports are temporary and removed after extraction. Files you add here stay until you delete them.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button { showImporter = true } label: {
                        Label("Add files to Library", systemImage: "plus.circle")
                    }
                    OperationProgressView()
                    SecureField("Archive password (if encrypted)", text: $password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section("Files (\(library.libraryItems.count))") {
                    if library.libraryItems.isEmpty {
                        ContentUnavailableView(
                            "Library is empty", systemImage: "books.vertical",
                            description: Text("Add archives or files to keep them inside ArchiveX."))
                    }
                    ForEach(library.libraryItems) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.name).font(.headline).lineLimit(1)
                            Text("\(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)) · \(item.modified.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                            HStack(spacing: 16) {
                                Button {
                                    let analyzed = FileAnalyzer.analyze(item.url)
                                    library.extract(
                                        analyzed, password: password,
                                        hapticsEnabled: preferences.hapticsEnabled,
                                        deleteSourceAfter: preferences.deleteArchiveAfterExtraction)
                                } label: { Label("Extract", systemImage: "archivebox") }
                                    .disabled(library.isBusy)
                                ShareLink(item: item.url) {
                                    Label("Share", systemImage: "square.and.arrow.up")
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    library.deleteLibraryItem(item)
                                } label: { Label("Delete", systemImage: "trash") }
                            }
                            .font(.subheadline)
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 4)
                    }
                    .onDelete { offsets in
                        for index in offsets { library.deleteLibraryItem(library.libraryItems[index]) }
                    }
                }
            }
            .navigationTitle("Library")
            .onAppear { library.refreshLibrary() }
            .refreshable { library.refreshLibrary() }
        }
        .archiveFileImporter(isPresented: $showImporter, allowsMultiple: true, forceLibrary: true) { _ in
            library.refreshLibrary()
        }
        .alert("ArchiveX", isPresented: Binding(
            get: { library.statusMessage != nil },
            set: { if !$0 { library.statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { library.statusMessage = nil }
        } message: { Text(library.statusMessage ?? "") }
    }
}
