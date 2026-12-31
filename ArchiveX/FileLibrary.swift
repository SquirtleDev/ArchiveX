import Foundation
import SwiftUI
import UIKit
import UserNotifications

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
    private var memoryPressureSource: DispatchSourceMemoryPressure?

    /// Files kept in the persistent Library (Documents/ArchiveX/Library).
    @Published var libraryItems: [LibraryStore.Item] = []
    var libraryTotalBytes: Int64 { libraryItems.reduce(0) { $0 + $1.size } }

    init() {
        recentItems = Self.loadRecentItems()
        // Reclaim stale temporary imports/temp files; Library is never swept.
        DispatchQueue.global(qos: .utility).async { LibraryStore.sweepTemporaryFiles() }
        refreshLibrary()
        // Engines stream through bounded buffers, but if iOS still reports
        // critical memory pressure mid-operation, cancel cleanly (partial
        // output is removed) instead of being jetsammed.
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self, self.isBusy else { return }
            if source.data.contains(.critical) {
                self.statusMessage = "Cancelled: iOS reported critical memory pressure. Partial output was removed."
                self.cancelCurrentOperation()
            }
        }
        source.resume()
        memoryPressureSource = source
    }

    // Recent activity persists across launches (name/action/date/path only).
    private static let recentKey = "recentActivityV1"

    private static func loadRecentItems() -> [ProcessedItem] {
        guard let data = UserDefaults.standard.data(forKey: recentKey),
              let rows = try? JSONDecoder().decode([[String: String]].self, from: data) else { return [] }
        return rows.compactMap { row in
            guard let name = row["name"], let action = row["action"],
                  let path = row["path"], let stamp = row["date"],
                  let seconds = Double(stamp) else { return nil }
            return ProcessedItem(name: name, action: action,
                                 date: Date(timeIntervalSince1970: seconds),
                                 location: URL(fileURLWithPath: path))
        }
    }

    func recordRecent(_ item: ProcessedItem) {
        recentItems.insert(item, at: 0)
        recentItems = Array(recentItems.prefix(30))
        let rows = recentItems.map {
            ["name": $0.name, "action": $0.action, "path": $0.location.path,
             "date": String($0.date.timeIntervalSince1970)]
        }
        if let data = try? JSONEncoder().encode(rows) {
            UserDefaults.standard.set(data, forKey: Self.recentKey)
        }
    }

    func clearRecentItems() {
        recentItems = []
        UserDefaults.standard.removeObject(forKey: Self.recentKey)
    }

    func refreshLibrary() {
        if let directory = try? LibraryStore.libraryDirectory() {
            libraryItems = LibraryStore.items(in: directory)
        }
    }

    func deleteLibraryItem(_ item: LibraryStore.Item) {
        try? FileManager.default.removeItem(at: item.url)
        selectedFiles.removeAll { $0 == item.url }
        analyzedFiles.removeAll { $0.url == item.url }
        refreshLibrary()
    }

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

    /// - Parameter deleteSourceAfter: when true, the app's own copy of the
    ///   archive (Library or temporary import, never the Files original) is
    ///   deleted immediately after extraction succeeds and output verifies.
    func extract(_ file: AnalyzedFile, password: String? = nil, hapticsEnabled: Bool = true,
                 deleteSourceAfter: Bool = false) {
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
                recordRecent(.init(name: file.url.lastPathComponent, action: "Extracted \(file.detectedFormat)", date: .now, location: output))
                var message = "Extraction completed. The extracted folder is saved in ArchiveX and can be shared from Recent activity."
                if deleteSourceAfter,
                   LibraryStore.deleteArchiveAfterVerifiedExtraction(file.url, output: output) {
                    message += " The archive copy in ArchiveX was deleted to save space."
                    selectedFiles.removeAll { $0 == file.url }
                    analyzedFiles.removeAll { $0.url == file.url }
                }
                refreshLibrary()
                statusMessage = message
                if hapticsEnabled { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            case .failure(let message):
                statusMessage = message
                if hapticsEnabled { UINotificationFeedbackGenerator().notificationOccurred(.error) }
            }
        }
    }

    /// Batch extract: queue every selected archive, extract sequentially,
    /// keep going in the background while iOS allows, notify on completion.
    /// One failure does not stop the queue; results are summarized.
    @Published var batchStatus: [String] = []

    func extractBatch(_ files: [AnalyzedFile], password: String? = nil,
                      hapticsEnabled: Bool = true) {
        let queue = files.filter { $0.extraction == .available || $0.extraction == .conditional }
        guard !queue.isEmpty, !isBusy else {
            if queue.isEmpty { statusMessage = "No extractable archives in the selection." }
            return
        }
        isBusy = true
        batchStatus = queue.map { "Queued: \($0.url.lastPathComponent)" }
        progressFraction = 0
        let trimmedPassword = password?.isEmpty == true ? nil : password
        let handler = progressHandler()

        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound]) { _, _ in }
        var backgroundTask = UIBackgroundTaskIdentifier.invalid
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "ArchiveX batch extract") {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }

        currentTask = Task {
            var succeeded = 0
            var failures: [String] = []
            for (index, file) in queue.enumerated() {
                if Task.isCancelled { break }
                batchStatus[index] = "Extracting: \(file.url.lastPathComponent)"
                progressLabel = "Batch \(index + 1)/\(queue.count): \(file.url.lastPathComponent)"
                progressFraction = Double(index) / Double(queue.count)
                let result = await Self.performExtract(file: file, password: trimmedPassword,
                                                       handler: handler)
                switch result {
                case .success(let output):
                    succeeded += 1
                    batchStatus[index] = "Done: \(file.url.lastPathComponent)"
                    recordRecent(.init(name: file.url.lastPathComponent,
                                       action: "Batch extracted \(file.detectedFormat)",
                                       date: .now, location: output))
                case .failure(let message):
                    failures.append("\(file.url.lastPathComponent): \(message)")
                    batchStatus[index] = "Failed: \(file.url.lastPathComponent)"
                }
            }
            isBusy = false
            progressFraction = -1
            progressLabel = ""
            currentTask = nil
            refreshLibrary()
            let summary = "Batch extract finished: \(succeeded)/\(queue.count) succeeded."
                + (failures.isEmpty ? "" : "\n" + failures.joined(separator: "\n"))
            statusMessage = summary
            let content = UNMutableNotificationContent()
            content.title = "ArchiveX batch extract"
            content.body = "\(succeeded)/\(queue.count) archives extracted."
            content.sound = .default
            let request = UNNotificationRequest(identifier: "archivex-batch-\(UUID().uuidString)",
                                                content: content, trigger: nil)
            try? await UNUserNotificationCenter.current().add(request)
            if hapticsEnabled {
                UINotificationFeedbackGenerator()
                    .notificationOccurred(failures.isEmpty ? .success : .warning)
            }
            if backgroundTask != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTask)
                backgroundTask = .invalid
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
                recordRecent(.init(name: output.lastPathComponent, action: "Created \(format.rawValue)", date: .now, location: output))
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
