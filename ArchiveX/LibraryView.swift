import SwiftUI

/// Persistent in-app Library: files kept in Documents/ArchiveX/Library.
/// They survive relaunch, are visible in the Files app under ArchiveX, and
/// count toward the app's storage until deleted here. Search, sort,
/// category filter, favorites, rename and duplicate-copy live here;
/// extraction/sharing behavior is unchanged.
struct LibraryView: View {
    @EnvironmentObject private var library: FileLibrary
    @EnvironmentObject private var preferences: AppPreferences
    @State private var showImporter = false
    @State private var password = ""
    @State private var searchText = ""
    @State private var sortOrder = "Newest"
    @State private var category = "All"
    @State private var favoritesOnly = false
    @State private var favorites: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: "libraryFavorites") ?? [])
    @State private var renaming: LibraryStore.Item?
    @State private var renameText = ""
    @State private var status: String?

    private var visibleItems: [LibraryStore.Item] {
        var items = library.libraryItems.filter { item in
            (searchText.isEmpty || item.name.localizedCaseInsensitiveContains(searchText)) &&
            (category == "All" ||
             StorageAnalyzer.category(forExtension: item.url.pathExtension) == category) &&
            (!favoritesOnly || favorites.contains(item.url.path))
        }
        switch sortOrder {
        case "Oldest": items.sort { $0.modified < $1.modified }
        case "Name A–Z": items.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case "Name Z–A": items.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedDescending }
        case "Largest": items.sort { $0.size > $1.size }
        case "Smallest": items.sort { $0.size < $1.size }
        case "Favorites first":
            items.sort {
                let a = favorites.contains($0.url.path), b = favorites.contains($1.url.path)
                return a == b ? $0.modified > $1.modified : a
            }
        default: items.sort { $0.modified > $1.modified }
        }
        return items
    }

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

                Section("Organize") {
                    Picker("Sort", selection: $sortOrder) {
                        ForEach(["Newest", "Oldest", "Name A–Z", "Name Z–A",
                                 "Largest", "Smallest", "Favorites first"], id: \.self) { Text($0) }
                    }
                    Picker("Category", selection: $category) {
                        ForEach(["All", "Archives", "Disc images", "Media", "Documents",
                                 "Images", "Apps & packages", "Code & data",
                                 "Games & ROMs", "Other"], id: \.self) { Text($0) }
                    }
                    Toggle("Favorites only", isOn: $favoritesOnly)
                    NavigationLink { StorageToolsView() } label: {
                        Label("Storage analyzer", systemImage: "chart.pie")
                    }
                    NavigationLink { DuplicateToolsView() } label: {
                        Label("Find duplicates", systemImage: "doc.on.doc")
                    }
                    NavigationLink { BatchRenameView() } label: {
                        Label("Batch rename", systemImage: "pencil.and.list.clipboard")
                    }
                }

                Section("Files (\(visibleItems.count) of \(library.libraryItems.count))") {
                    if visibleItems.isEmpty {
                        ContentUnavailableView(
                            library.libraryItems.isEmpty ? "Library is empty" : "Nothing matches",
                            systemImage: "books.vertical",
                            description: Text(library.libraryItems.isEmpty
                                ? "Add archives or files to keep them inside ArchiveX."
                                : "Try a different search or filter."))
                    }
                    ForEach(visibleItems) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Button { toggleFavorite(item) } label: {
                                    Image(systemName: favorites.contains(item.url.path) ? "star.fill" : "star")
                                        .foregroundStyle(favorites.contains(item.url.path) ? .yellow : .secondary)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Favorite")
                                Text(item.name).font(.headline).lineLimit(1)
                            }
                            Text("\(StorageAnalyzer.category(forExtension: item.url.pathExtension)) · \(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)) · \(item.modified.formatted(date: .abbreviated, time: .shortened))")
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
                                Menu {
                                    Button {
                                        renaming = item
                                        renameText = item.url.deletingPathExtension().lastPathComponent
                                    } label: { Label("Rename", systemImage: "pencil") }
                                    Button { duplicate(item) } label: {
                                        Label("Duplicate", systemImage: "doc.on.doc")
                                    }
                                    Button {
                                        UIPasteboard.general.string = item.name
                                    } label: { Label("Copy name", systemImage: "doc.on.clipboard") }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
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
                        for index in offsets { library.deleteLibraryItem(visibleItems[index]) }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search Library")
            .navigationTitle("Library")
            .onAppear { library.refreshLibrary() }
            .refreshable { library.refreshLibrary() }
        }
        .archiveFileImporter(isPresented: $showImporter, allowsMultiple: true, forceLibrary: true) { _ in
            library.refreshLibrary()
        }
        .alert("Rename file", isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") { applyRename() }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: {
            Text("The extension is kept. ArchiveX never overwrites another file.")
        }
        .alert("ArchiveX", isPresented: Binding(
            get: { library.statusMessage != nil || status != nil },
            set: { if !$0 { library.statusMessage = nil; status = nil } }
        )) {
            Button("OK", role: .cancel) { library.statusMessage = nil; status = nil }
        } message: { Text(library.statusMessage ?? status ?? "") }
    }

    private func toggleFavorite(_ item: LibraryStore.Item) {
        if favorites.contains(item.url.path) {
            favorites.remove(item.url.path)
        } else {
            favorites.insert(item.url.path)
        }
        UserDefaults.standard.set(Array(favorites), forKey: "libraryFavorites")
    }

    private func applyRename() {
        guard let item = renaming else { return }
        renaming = nil
        let base = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { return }
        let ext = item.url.pathExtension
        let newName = ext.isEmpty ? base : "\(base).\(ext)"
        let destination = item.url.deletingLastPathComponent().appendingPathComponent(newName)
        guard destination.path != item.url.path else { return }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            status = "A file named \(newName) already exists."
            return
        }
        do {
            try FileManager.default.moveItem(at: item.url, to: destination)
            if favorites.remove(item.url.path) != nil {
                favorites.insert(destination.path)
                UserDefaults.standard.set(Array(favorites), forKey: "libraryFavorites")
            }
            library.refreshLibrary()
        } catch {
            status = error.localizedDescription
        }
    }

    private func duplicate(_ item: LibraryStore.Item) {
        let ext = item.url.pathExtension
        let base = item.url.deletingPathExtension().lastPathComponent
        var index = 2
        var destination: URL
        repeat {
            let name = ext.isEmpty ? "\(base) copy \(index)" : "\(base) copy \(index).\(ext)"
            destination = item.url.deletingLastPathComponent().appendingPathComponent(name)
            index += 1
        } while FileManager.default.fileExists(atPath: destination.path)
        do {
            try FileManager.default.copyItem(at: item.url, to: destination)
            library.refreshLibrary()
        } catch {
            status = error.localizedDescription
        }
    }
}
