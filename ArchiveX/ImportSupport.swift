import SwiftUI
import UniformTypeIdentifiers

struct ArchiveFileImporter: ViewModifier {
    @EnvironmentObject private var preferences: AppPreferences
    @Binding var isPresented: Bool
    let allowsMultiple: Bool
    /// Library imports always land in the persistent Library.
    var forceLibrary = false
    let onImport: ([URL]) -> Void
    @State private var errorMessage: String?

    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: $isPresented,
                allowedContentTypes: [.item],
                allowsMultipleSelection: allowsMultiple
            ) { result in
                switch result {
                case .success(let urls):
                    let copied = copyIntoSandbox(urls)
                    if copied.isEmpty {
                        errorMessage = "ArchiveX could not access the selected item. Check that it is available in Files, then try again."
                    } else {
                        if copied.count != urls.count {
                            errorMessage = "Some selected items could not be imported. The items that succeeded are ready to use."
                        }
                        onImport(copied)
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
            .alert("Import issue", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
    }

    // Keep original filenames and relative paths within one import batch. This
    // matters for companion-file formats such as CUE + BIN.
    private func copyIntoSandbox(_ sources: [URL]) -> [URL] {
        guard !sources.isEmpty else { return [] }
        let manager = FileManager.default
        do {
            // Persistent Library when the user keeps imports, otherwise a
            // temporary batch folder that is swept when stale / deleted
            // after extraction. Either way this is the app's own copy; the
            // original in Files is never modified.
            let batchFolder: URL
            if forceLibrary || preferences.keepImportsInLibrary {
                batchFolder = try LibraryStore.libraryDirectory()
            } else {
                batchFolder = try LibraryStore.importsDirectory()
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                try manager.createDirectory(at: batchFolder, withIntermediateDirectories: true)
            }

            var copied: [URL] = []
            for source in sources {
                let accessed = source.startAccessingSecurityScopedResource()
                defer { if accessed { source.stopAccessingSecurityScopedResource() } }

                let destination = uniqueDestination(for: source.lastPathComponent, in: batchFolder)
                var coordinationError: NSError?
                var copyError: Error?
                NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: [], error: &coordinationError) { coordinatedURL in
                    do {
                        try manager.copyItem(at: coordinatedURL, to: destination)
                    } catch {
                        copyError = error
                    }
                }
                if coordinationError == nil && copyError == nil {
                    copied.append(destination)
                }
            }
            return copied
        } catch {
            return []
        }
    }

    private func uniqueDestination(for filename: String, in folder: URL) -> URL {
        let candidate = folder.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }
        let source = URL(fileURLWithPath: filename)
        let base = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension
        var index = 2
        while true {
            let renamed = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            let next = folder.appendingPathComponent(renamed)
            if !FileManager.default.fileExists(atPath: next.path) { return next }
            index += 1
        }
    }
}

extension View {
    func archiveFileImporter(isPresented: Binding<Bool>, allowsMultiple: Bool = false,
                             forceLibrary: Bool = false,
                             onImport: @escaping ([URL]) -> Void) -> some View {
        modifier(ArchiveFileImporter(isPresented: isPresented, allowsMultiple: allowsMultiple,
                                     forceLibrary: forceLibrary, onImport: onImport))
    }
}
