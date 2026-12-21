import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Document picker that always copies selected files into the app
/// (`asCopy: true`) instead of opening them in place. Opening in place can
/// leave the picker unresponsive when the user taps Open; a copy always
/// lands in the app sandbox, then ArchiveX copies it into Documents/Inbox
/// and imports from there. Imported files are viewable in the Inbox folder
/// in the app's data folder (Files > On My iPhone > ArchiveX > Inbox).
private struct CopyingDocumentPicker: UIViewControllerRepresentable {
    let allowsMultiple: Bool
    let onPick: ([URL]) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = allowsMultiple
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let parent: CopyingDocumentPicker
        init(_ parent: CopyingDocumentPicker) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            parent.onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.onCancel()
        }
    }
}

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
            .sheet(isPresented: $isPresented) {
                CopyingDocumentPicker(allowsMultiple: allowsMultiple) { urls in
                    isPresented = false
                    let imported = importViaInbox(urls)
                    if imported.isEmpty {
                        errorMessage = "ArchiveX could not access the selected item. Check that it is available in Files, then try again."
                    } else {
                        if imported.count != urls.count {
                            errorMessage = "Some selected items could not be imported. The items that succeeded are ready to use."
                        }
                        onImport(imported)
                    }
                } onCancel: {
                    isPresented = false
                }
                .ignoresSafeArea()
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

    // Copy every selected file into Documents/Inbox first (viewable in the
    // Files app), then import from that Inbox copy: into the persistent
    // Library when the user keeps imports, otherwise the Inbox copy itself
    // is the working copy (swept when stale / deleted after extraction if
    // that setting is on). The original in Files is never modified.
    // Original filenames are kept within one import batch, which matters
    // for companion-file formats such as CUE + BIN.
    private func importViaInbox(_ sources: [URL]) -> [URL] {
        guard !sources.isEmpty else { return [] }
        let manager = FileManager.default
        do {
            let inbox = try LibraryStore.inboxDirectory()
            let keepInLibrary = forceLibrary || preferences.keepImportsInLibrary
            let library = keepInLibrary ? try LibraryStore.libraryDirectory() : nil

            var imported: [URL] = []
            for source in sources {
                let accessed = source.startAccessingSecurityScopedResource()
                defer { if accessed { source.stopAccessingSecurityScopedResource() } }

                let inboxCopy = uniqueDestination(for: source.lastPathComponent, in: inbox)
                var coordinationError: NSError?
                var copyError: Error?
                NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: [], error: &coordinationError) { coordinatedURL in
                    do {
                        try manager.copyItem(at: coordinatedURL, to: inboxCopy)
                    } catch {
                        copyError = error
                    }
                }
                guard coordinationError == nil, copyError == nil else { continue }

                if let library {
                    let destination = uniqueDestination(for: inboxCopy.lastPathComponent, in: library)
                    do {
                        try manager.copyItem(at: inboxCopy, to: destination)
                        imported.append(destination)
                    } catch {
                        // Library copy failed; the Inbox copy is still usable.
                        imported.append(inboxCopy)
                    }
                } else {
                    imported.append(inboxCopy)
                }
            }
            return imported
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
