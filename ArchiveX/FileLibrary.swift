import Foundation
import SwiftUI
import UIKit

/// Outcome of a background archive operation. A plain `Result<URL, String>` does not
/// compile because `String` does not conform to `Error`.
private enum OperationOutcome: Sendable {
    case success(URL)
    case failure(String)
}

@MainActor
final class FileLibrary: ObservableObject {
    @Published var selectedFiles: [URL] = []
    @Published var analyzedFiles: [AnalyzedFile] = []
    @Published var recentItems: [ProcessedItem] = []
    @Published var statusMessage: String?
    @Published var isBusy = false
    /// 0...1, or -1 when the current operation cannot report a fraction.
    @Published var progressFraction: Double = -1
    @Published var progressLabel: String = ""

    private var currentTask: Task<Void, Never>?
    private var zipProgress: Progress?

    func addImportedFiles(_ urls: [URL]) {
        selectedFiles = urls
        analyzedFiles = urls.map { FileAnalyzer.analyze($0) }
    }

    func cancelCurrentOperation() {
        zipProgress?.cancel()
        currentTask?.cancel()
        progressLabel = "Cancelling…"
    }

    private func progressHandler() -> ArchiveProgressHandler {
        { [weak self] fraction, label in
            Task { @MainActor in
                self?.progressFraction = fraction
                self?.progressLabel = label
            }
        }
    }

    func extract(_ file: AnalyzedFile, password: String? = nil, hapticsEnabled: Bool = true) {
        guard file.extraction == .available || file.extraction == .conditional else {
            statusMessage = file.notes.joined(separator: "\n")
            return
        }
        guard !isBusy else { return }
        isBusy = true
        progressFraction = -1
        progressLabel = "Extracting \(file.url.lastPathComponent)"
        let handler = progressHandler()
        let trimmedPassword = password?.isEmpty == true ? nil : password

        currentTask = Task {
            let result = await Self.performExtract(file: file, password: trimmedPassword, handler: handler)
            isBusy = false
            progressFraction = -1
            progressLabel = ""
            currentTask = nil
            switch result {
            case .success(let output):
                recentItems.insert(.init(name: file.url.lastPathComponent, action: "Extracted \(file.detectedFormat)", date: .now, location: output), at: 0)
                statusMessage = "Extraction completed. The extracted folder is saved in ArchiveX and can be shared from Recent activity."
                if hapticsEnabled { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            case .failure(let message):
                statusMessage = message
                if hapticsEnabled { UINotificationFeedbackGenerator().notificationOccurred(.error) }
            }
        }
    }

    func compress(_ urls: [URL], name: String, format: CreationFormat = .zip,
                  hapticsEnabled: Bool = true) {
        guard !isBusy else { return }
        isBusy = true
        progressFraction = -1
        progressLabel = "Creating \(format.rawValue) archive"
        let handler = progressHandler()
        let progress = Progress(totalUnitCount: 100)
        zipProgress = progress

        currentTask = Task {
            let result = await Self.performCompress(urls: urls, name: name, format: format,
                                                    handler: handler, zipProgress: progress)
            isBusy = false
            progressFraction = -1
            progressLabel = ""
            currentTask = nil
            zipProgress = nil
            switch result {
            case .success(let output):
                recentItems.insert(.init(name: output.lastPathComponent, action: "Created \(format.rawValue)", date: .now, location: output), at: 0)
                statusMessage = "\(format.rawValue) archive created and saved in ArchiveX. Share it from Recent activity."
                if hapticsEnabled { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            case .failure(let message):
                statusMessage = message
                if hapticsEnabled { UINotificationFeedbackGenerator().notificationOccurred(.error) }
            }
        }
    }

    // Nonisolated async performers run off the main actor on the cooperative
    // pool, and cancellation of the parent task propagates into
    // Task.checkCancellation() calls inside the archive engines.
    private nonisolated static func performExtract(file: AnalyzedFile, password: String?,
                                                   handler: @escaping ArchiveProgressHandler) async -> OperationOutcome {
        do {
            let manager = FileManager.default
            let documents = try manager.url(for: .documentDirectory, in: .userDomainMask,
                                            appropriateFor: nil, create: true)
            let root = documents.appendingPathComponent("ArchiveX", isDirectory: true)
                .appendingPathComponent("Extracted", isDirectory: true)
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            let safeBase = file.url.deletingPathExtension().lastPathComponent
            let output = root.appendingPathComponent("\(safeBase)-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try ArchiveService().extract(from: file.url, to: output,
                                         password: password, progress: handler)
            return .success(output)
        } catch is CancellationError {
            return .failure("Extraction cancelled.")
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private nonisolated static func performCompress(urls: [URL], name: String, format: CreationFormat,
                                                    handler: @escaping ArchiveProgressHandler,
                                                    zipProgress: Progress) async -> OperationOutcome {
        do {
            let manager = FileManager.default
            let documents = try manager.url(for: .documentDirectory, in: .userDomainMask,
                                            appropriateFor: nil, create: true)
            let outputDirectory = documents.appendingPathComponent("ArchiveX", isDirectory: true)
                .appendingPathComponent("Created", isDirectory: true)
            let output = try ArchiveService().create(from: urls, format: format,
                                                     named: name, in: outputDirectory,
                                                     progress: handler, zipProgress: zipProgress)
            return .success(output)
        } catch is CancellationError {
            return .failure("Archive creation cancelled.")
        } catch {
            return .failure(error.localizedDescription)
        }
    }
}

/// Shared progress + cancel row shown while an operation runs.
struct OperationProgressView: View {
    @EnvironmentObject private var library: FileLibrary

    var body: some View {
        if library.isBusy {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(library.progressLabel.isEmpty ? "Working…" : library.progressLabel)
                        .font(.subheadline)
                    Spacer()
                    Button("Cancel", role: .destructive) {
                        library.cancelCurrentOperation()
                    }
                }
                if library.progressFraction >= 0 {
                    ProgressView(value: min(1, max(0, library.progressFraction)))
                } else {
                    ProgressView()
                }
            }
            .padding()
            .archiveGlass()
        }
    }
}
