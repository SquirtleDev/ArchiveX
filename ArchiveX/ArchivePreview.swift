import Foundation
import LibArchive
import PDFKit
import SwiftUI
import UIKit

/// Preview entries inside an archive without extracting the whole thing.
/// Entry data is capped so a huge member cannot blow up memory; larger
/// entries tell the user to extract instead.
enum ArchivePreview {
    static let maxPreviewBytes: Int64 = 64 * 1024 * 1024

    struct Entry: Identifiable, Sendable {
        let name: String
        let size: Int64
        let isDirectory: Bool
        let isEncrypted: Bool
        var id: String { name }
        var kind: Kind { Kind(name: name) }
    }

    enum Kind: Sendable {
        case image, text, pdf, other
        init(name: String) {
            switch (name as NSString).pathExtension.lowercased() {
            case "png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "bmp", "tiff", "tif":
                self = .image
            case "txt", "md", "json", "xml", "csv", "log", "swift", "py", "js", "ts",
                 "html", "css", "yml", "yaml", "toml", "ini", "sh", "c", "cpp", "h":
                self = .text
            case "pdf":
                self = .pdf
            default:
                self = .other
            }
        }
        var symbol: String {
            switch self {
            case .image: return "photo"
            case .text: return "doc.text"
            case .pdf: return "doc.richtext"
            case .other: return "doc"
            }
        }
    }

    static func isRar(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "rar"
    }

    static func entries(in archive: URL, password: String?) throws -> [Entry] {
        if isRar(archive) {
            return try RarEngine.list(archive, password: password).map {
                Entry(name: $0.name, size: $0.size, isDirectory: $0.isDirectory,
                      isEncrypted: $0.isEncrypted)
            }
        }
        return try ArchiveReader().entries(at: archive).map {
            Entry(name: $0.path, size: $0.size, isDirectory: $0.fileType == .directory,
                  isEncrypted: $0.isDataEncrypted || $0.isMetadataEncrypted)
        }
    }

    /// Materialize one entry into a temp file for display.
    static func materialize(_ entry: Entry, in archive: URL, password: String?) throws -> URL {
        guard !entry.isDirectory else {
            throw ArchiveServiceError.operationFailed("Folders cannot be previewed.")
        }
        guard entry.size <= maxPreviewBytes else {
            throw ArchiveServiceError.operationFailed(
                "\(entry.name) is \(ByteTools.human(entry.size)). Preview is capped at \(ByteTools.human(maxPreviewBytes)) to protect memory; extract the archive to open it.")
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArchiveX-Preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeName = (entry.name as NSString).lastPathComponent
        let dest = dir.appendingPathComponent(safeName.isEmpty ? "preview" : safeName)
        if isRar(archive) {
            try RarEngine.extractEntry(archive, entryName: entry.name, to: dest, password: password)
        } else {
            if entry.isEncrypted {
                throw ArchiveServiceError.operationFailed(
                    "Encrypted entry preview is supported for RAR. For this format, extract with the password first.")
            }
            let data = try ArchiveReader().data(forEntryPath: entry.name, in: archive)
            try data.write(to: dest, options: .atomic)
        }
        return dest
    }
}

struct ArchivePreviewView: View {
    let archive: URL
    let password: String?
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [ArchivePreview.Entry] = []
    @State private var error: String?
    @State private var loading = true
    @State private var selected: PreviewItem?

    struct PreviewItem: Identifiable {
        let entry: ArchivePreview.Entry
        let fileURL: URL
        var id: String { entry.name }
    }

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    ProgressView("Reading archive…")
                } else if let error {
                    ContentUnavailableView("Cannot preview", systemImage: "eye.slash",
                                           description: Text(error))
                } else if entries.isEmpty {
                    ContentUnavailableView("Empty archive", systemImage: "archivebox")
                } else {
                    List(entries) { entry in
                        Button { open(entry) } label: {
                            HStack {
                                Image(systemName: entry.isDirectory ? "folder" : entry.kind.symbol)
                                VStack(alignment: .leading) {
                                    Text(entry.name).lineLimit(1)
                                    Text(entry.isDirectory ? "Folder"
                                         : "\(ByteTools.human(entry.size))\(entry.isEncrypted ? " · encrypted" : "")")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if !entry.isDirectory {
                                    Image(systemName: "chevron.right")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .disabled(entry.isDirectory)
                    }
                }
            }
            .navigationTitle(archive.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $selected) { item in
                EntryPreviewView(item: item)
            }
            .task {
                let archive = archive
                let password = password
                do {
                    entries = try await Task.detached {
                        try ArchivePreview.entries(in: archive, password: password)
                    }.value
                } catch {
                    self.error = error.localizedDescription
                }
                loading = false
            }
        }
    }

    private func open(_ entry: ArchivePreview.Entry) {
        let archive = archive
        let password = password
        Task {
            do {
                let file = try await Task.detached {
                    try ArchivePreview.materialize(entry, in: archive, password: password)
                }.value
                selected = PreviewItem(entry: entry, fileURL: file)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct EntryPreviewView: View {
    let item: ArchivePreviewView.PreviewItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch item.entry.kind {
                case .image:
                    if let image = UIImage(contentsOfFile: item.fileURL.path) {
                        ScrollView([.vertical, .horizontal]) {
                            Image(uiImage: image).resizable().scaledToFit()
                        }
                    } else {
                        ContentUnavailableView("Cannot display image", systemImage: "photo")
                    }
                case .text:
                    ScrollView {
                        Text((try? String(contentsOf: item.fileURL, encoding: .utf8))
                             ?? "Not readable as UTF-8 text.")
                            .font(.system(.body, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                case .pdf:
                    PDFPreview(url: item.fileURL)
                case .other:
                    ContentUnavailableView(
                        "No preview for this type", systemImage: "doc",
                        description: Text("Extract the archive to open \(item.entry.name)."))
                }
            }
            .navigationTitle((item.entry.name as NSString).lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: item.fileURL)
                }
            }
        }
    }
}

private struct PDFPreview: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(url: url)
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) {}
}
