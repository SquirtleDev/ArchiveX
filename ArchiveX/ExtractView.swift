import SwiftUI
import UIKit

struct ExtractView: View {
    @EnvironmentObject private var library: FileLibrary
    @EnvironmentObject private var preferences: AppPreferences
    @State private var showImporter = false
    @State private var password = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Extract").font(.largeTitle.bold())
                    Text("Choose an archive. ArchiveX will inspect it and show which actions are actually available.")
                        .foregroundStyle(.secondary)
                    OperationProgressView()
                    VStack(alignment: .leading, spacing: 6) {
                        SecureField("Archive password (if encrypted)", text: $password)
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Text("Used for password-protected ZIP (ZipCrypto/AES) and RAR/RAR5, including encrypted split sets. Leave empty for unencrypted archives.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button { showImporter = true } label: {
                        Label("Choose archive", systemImage: "folder.badge.plus")
                            .frame(maxWidth: .infinity).padding()
                    }
                    .buttonStyle(.borderedProminent)

                    if library.analyzedFiles.isEmpty {
                        ContentUnavailableView("No file selected", systemImage: "archivebox", description: Text("Import an archive to see its detected format and available operations."))
                            .padding(.top, 20)
                    } else {
                        if library.analyzedFiles.count > 1 {
                            Button {
                                library.extractBatch(library.analyzedFiles, password: password,
                                                     hapticsEnabled: preferences.hapticsEnabled)
                            } label: {
                                Label("Extract all \(library.analyzedFiles.count) archives",
                                      systemImage: "square.stack.3d.up")
                                    .frame(maxWidth: .infinity).padding()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(library.isBusy)
                            if !library.batchStatus.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(library.batchStatus, id: \.self) { line in
                                        Text(line).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        ForEach(library.analyzedFiles) { file in
                            AnalyzedFileCard(file: file, password: password) {
                                library.extract(file, password: password, hapticsEnabled: preferences.hapticsEnabled,
                                            deleteSourceAfter: preferences.deleteArchiveAfterExtraction
                                                || (!preferences.keepImportsInLibrary
                                                    && !LibraryStore.isInLibrary(file.url)))
                            }
                        }
                    }
                }
                .padding()
            }
            .navigationBarHidden(true)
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

struct AnalyzedFileCard: View {
    @EnvironmentObject private var preferences: AppPreferences
    let file: AnalyzedFile
    var password: String = ""
    let extractAction: () -> Void
    @State private var showPreview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "doc.zipper").font(.title2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.url.lastPathComponent).font(.headline).lineLimit(1)
                    Text("Detected: \(file.detectedFormat) · \(file.confidence)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            Text(file.summary).font(.subheadline)
            if let size = (try? file.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                Text("Size: \(ByteTools.human(Int64(size)))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            SafetyScanRow(url: file.url)
            HStack {
                CapabilityPill(title: "Extract", status: file.extraction)
                CapabilityPill(title: "Compress", status: file.compression)
            }
            if preferences.showFileDetails {
                ForEach(file.notes, id: \.self) { note in
                    Label(note, systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Button { showPreview = true } label: {
                Label("Preview contents", systemImage: "eye")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .sheet(isPresented: $showPreview) {
                ArchivePreviewView(archive: file.url,
                                   password: password.isEmpty ? nil : password)
            }
            Button(action: extractAction) {
                Label(file.extraction == .conditional ? "Try supported extraction" : "Extract files", systemImage: "arrow.down.doc")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled((file.extraction != .available && file.extraction != .conditional) || file.extraction == .inspectOnly)
        }
        .padding(preferences.compactLayout ? 12 : 16)
        .archiveGlass()
    }
}

struct CapabilityPill: View {
    let title: String
    let status: OperationStatus

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(status.color).frame(width: 7, height: 7)
            Text("\(title): \(status.rawValue)")
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(status.color.opacity(0.12), in: Capsule())
    }
}


/// Inline ZIP safety check on the Extract card (scan only, no extraction).
private struct SafetyScanRow: View {
    let url: URL
    @State private var report: ZipSafety.Report?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                Button {
                    do { report = try ZipSafety.scan(url); failed = false }
                    catch { failed = true; report = nil }
                } label: { Label("Safety scan", systemImage: "exclamationmark.shield") }
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                Button { UIPasteboard.general.string = url.lastPathComponent } label: {
                    Label("Copy name", systemImage: "doc.on.clipboard")
                }
            }
            .font(.subheadline)
            .buttonStyle(.borderless)
            if failed {
                Text("Safety scan only supports ZIP-family archives.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let report {
                Text("\(report.entries) entries · \(ByteTools.human(report.uncompressed)) uncompressed · \(String(format: "%.1f", report.ratio))× ratio")
                    .font(.caption).foregroundStyle(.secondary)
                if report.warnings.isEmpty {
                    Label("No warnings.", systemImage: "checkmark.shield")
                        .font(.caption).foregroundStyle(.green)
                }
                ForEach(report.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }
}
