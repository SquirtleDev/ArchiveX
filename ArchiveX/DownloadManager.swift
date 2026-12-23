import Foundation
import UserNotifications

/// Prism-style download manager (opt-in, user-entered URLs only).
///
/// Engine design: a file is split into fixed-size chunks. Each chunk is one
/// HTTP Range request running as a background `URLSessionDownloadTask`, up to
/// the user's connection limit (1...32) at once. Completed chunks are kept on
/// disk, so pause/resume/retry and app relaunch only re-request missing
/// chunks; in-flight chunks are the only progress lost on pause. Because the
/// tasks live on a background session, downloads continue while ArchiveX is
/// backgrounded or terminated and relaunched by the system. Assembly streams
/// chunks through a 256 KiB buffer (bounded RAM) into Documents/Inbox, then
/// copies into the Library when that setting is on.
///
/// Servers without Range support or a known length fall back to a single
/// background download task. Direct media files download as files; unencrypted
/// HLS (.m3u8) playlists are fetched segment by segment and concatenated.
/// Magnet links and .torrent files are parsed and saved, but the torrent
/// peer engine is not integrated yet (honest unsupported state, never faked).
enum DownloadState: String, Codable {
    case queued, probing, downloading, paused, assembling
    case completed, failed, cancelled, unsupported
}

enum DownloadKind: String, Codable {
    case file, hls, magnet, torrent
}

struct DownloadItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var urlString: String
    var fileName: String
    var kind: DownloadKind = .file
    var state: DownloadState = .queued
    var totalBytes: Int64?
    var downloadedBytes: Int64 = 0
    var chunkSize: Int64 = 8 * 1024 * 1024
    var completedChunks: [Int] = []
    var supportsRanges = false
    var errorMessage: String?
    var completedPath: String?
    var createdAt = Date()
    /// HLS resume point: segments already appended to the partial file.
    var completedSegments = 0

    var progress: Double {
        guard let totalBytes, totalBytes > 0 else { return state == .completed ? 1 : 0 }
        return min(1, Double(downloadedBytes) / Double(totalBytes))
    }

    var chunkCount: Int {
        guard let totalBytes, totalBytes > 0, chunkSize > 0 else { return 0 }
        return Int((totalBytes + chunkSize - 1) / chunkSize)
    }

    func chunkRange(_ index: Int) -> (start: Int64, end: Int64) {
        let start = Int64(index) * chunkSize
        let end = min(start + chunkSize, totalBytes ?? start) - 1
        return (start, max(start, end))
    }
}

enum DownloadPlanner {
    /// Pure chunk plan, unit-tested. Chunk size targets roughly four chunks
    /// per connection, clamped to 1...16 MiB.
    static func chunkSize(totalBytes: Int64, connections: Int) -> Int64 {
        let mib: Int64 = 1024 * 1024
        guard totalBytes > 0 else { return 8 * mib }
        let target = totalBytes / Int64(max(1, connections) * 4)
        let clamped = min(16 * mib, max(mib, target))
        return max(mib, (clamped / mib) * mib)
    }

    static func sanitizeFileName(_ raw: String) -> String {
        let cleaned = raw.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "download" : cleaned
    }

    /// Returns (display name, info hash) for a magnet link, nil otherwise.
    static func parseMagnet(_ string: String) -> (name: String, hash: String)? {
        guard string.lowercased().hasPrefix("magnet:?"),
              let components = URLComponents(string: string) else { return nil }
        let items = components.queryItems ?? []
        let hash = items.first { $0.name == "xt" }?.value?
            .replacingOccurrences(of: "urn:btih:", with: "") ?? ""
        let name = items.first { $0.name == "dn" }?.value ?? "Magnet link"
        return (sanitizeFileName(name), hash)
    }
}

final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var items: [DownloadItem] = []
    @Published private(set) var speedByID: [UUID: Double] = [:]

    private var session: URLSession!
    private var inFlight: [String: Int64] = [:]          // task key -> bytes received
    private var chunkAttempts: [String: Int] = [:]
    private var lastSpeedSample: [UUID: (bytes: Int64, date: Date)] = [:]
    private var hlsTasks: [UUID: Task<Void, Never>] = [:]
    private let defaults = UserDefaults.standard

    var connections: Int {
        min(32, max(1, defaults.object(forKey: "downloadConnections") as? Int ?? 8))
    }

    private override init() {
        super.init()
        let config = URLSessionConfiguration.background(
            withIdentifier: "com.archivex.downloads")
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.allowsCellularAccess =
            defaults.object(forKey: "downloadCellular") as? Bool ?? false
        config.httpMaximumConnectionsPerHost = 32
        config.timeoutIntervalForRequest = 60
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        loadItems()
        // Reattach to tasks the system kept running while we were gone.
        session.getAllTasks { [weak self] tasks in
            DispatchQueue.main.async {
                guard let self else { return }
                for task in tasks {
                    if let key = task.taskDescription {
                        self.inFlight[key] = task.countOfBytesReceived
                    }
                }
                for item in self.items where item.state == .downloading {
                    self.schedule(item.id)
                }
            }
        }
    }

    // MARK: - Public actions

    func add(urlString raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let magnet = DownloadPlanner.parseMagnet(trimmed) {
            var item = DownloadItem(urlString: trimmed, fileName: magnet.name, kind: .magnet)
            item.state = .unsupported
            item.errorMessage = "Magnet saved (hash \(magnet.hash.prefix(12))…). Torrent peer engine is not integrated yet — this is a later phase, nothing is downloading."
            items.insert(item, at: 0)
            persist()
            return
        }

        guard let url = URL(string: trimmed),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            var item = DownloadItem(urlString: trimmed, fileName: "Invalid link")
            item.state = .failed
            item.errorMessage = "Enter an http(s) file link, a direct media/HLS link, or a magnet link."
            items.insert(item, at: 0)
            persist()
            return
        }

        let host = url.host?.lowercased() ?? ""
        let pageHosts = ["youtube.com", "www.youtube.com", "youtu.be", "vimeo.com",
                         "tiktok.com", "www.tiktok.com", "instagram.com", "www.instagram.com"]
        var name = DownloadPlanner.sanitizeFileName(
            url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent)
        if name == "download" || !name.contains(".") {
            name = "download-\(Int(Date().timeIntervalSince1970))"
        }
        let ext = url.pathExtension.lowercased()
        var item = DownloadItem(urlString: trimmed, fileName: name)
        if pageHosts.contains(host) {
            item.state = .unsupported
            item.errorMessage = "Video page links can't be grabbed directly. Paste a direct media file (.mp4/.mp3/.m4a) or an unencrypted HLS (.m3u8) link you have the rights to download."
            items.insert(item, at: 0)
            persist()
            return
        }
        if ext == "m3u8" {
            item.kind = .hls
            if !name.lowercased().hasSuffix(".ts") {
                item.fileName = (name as NSString).deletingPathExtension + ".ts"
            }
        } else if ext == "torrent" {
            item.kind = .torrent
        }
        items.insert(item, at: 0)
        persist()
        start(item.id)
    }

    func start(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].errorMessage = nil
        if items[index].kind == .hls {
            items[index].state = .downloading
            persist()
            startHLS(id)
            return
        }
        if items[index].totalBytes != nil && items[index].supportsRanges {
            items[index].state = .downloading
            persist()
            schedule(id)
        } else {
            items[index].state = .probing
            persist()
            probe(id)
        }
    }

    func pause(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].state = .paused
        speedByID[id] = nil
        persist()
        hlsTasks[id]?.cancel()
        hlsTasks[id] = nil
        session.getAllTasks { tasks in
            for task in tasks where task.taskDescription?.hasPrefix(id.uuidString) == true {
                task.cancel()
            }
        }
        inFlight = inFlight.filter { !$0.key.hasPrefix(id.uuidString) }
        refreshDownloadedBytes(id)
    }

    func cancel(_ id: UUID) {
        pause(id)
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].state = .cancelled
        items[index].completedChunks = []
        items[index].downloadedBytes = 0
        items[index].completedSegments = 0
        try? FileManager.default.removeItem(at: chunkDirectory(id))
        persist()
    }

    func retry(_ id: UUID) { start(id) }

    func delete(_ id: UUID) {
        pause(id)
        try? FileManager.default.removeItem(at: chunkDirectory(id))
        items.removeAll { $0.id == id }
        speedByID[id] = nil
        persist()
    }

    func etaSeconds(for item: DownloadItem) -> Double? {
        guard let total = item.totalBytes, let speed = speedByID[item.id], speed > 0,
              item.state == .downloading else { return nil }
        return Double(max(0, total - item.downloadedBytes)) / speed
    }

    // MARK: - Probing

    private func probe(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }),
              let url = URL(string: item.urlString) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.setValue("ArchiveX", forHTTPHeaderField: "User-Agent")
        let probeSession = URLSession(configuration: .ephemeral)
        probeSession.dataTask(with: request) { [weak self] _, response, _ in
            let http = response as? HTTPURLResponse
            let length = http?.expectedContentLength ?? -1
            let ranges = (http?.value(forHTTPHeaderField: "Accept-Ranges") ?? "")
                .lowercased().contains("bytes")
            DispatchQueue.main.async {
                guard let self,
                      let index = self.items.firstIndex(where: { $0.id == id }),
                      self.items[index].state == .probing else { return }
                if let http, (200...299).contains(http.statusCode), length > 0, ranges {
                    self.items[index].totalBytes = length
                    self.items[index].supportsRanges = true
                    self.items[index].chunkSize = DownloadPlanner.chunkSize(
                        totalBytes: length, connections: self.connections)
                    if let suggested = http.suggestedFilename, !suggested.isEmpty,
                       self.items[index].fileName.hasPrefix("download-") {
                        self.items[index].fileName =
                            DownloadPlanner.sanitizeFileName(suggested)
                    }
                    self.items[index].state = .downloading
                    self.persist()
                    self.schedule(id)
                } else {
                    // No ranges / unknown length: single background task.
                    self.items[index].supportsRanges = false
                    if length > 0 { self.items[index].totalBytes = length }
                    self.items[index].state = .downloading
                    self.persist()
                    self.startWholeFile(id)
                }
            }
        }.resume()
    }

    // MARK: - Chunk scheduling

    private func schedule(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }),
              item.state == .downloading, item.supportsRanges,
              let url = URL(string: item.urlString) else { return }
        let active = inFlight.keys.filter { $0.hasPrefix(id.uuidString) }.count
        var slots = connections - active
        guard slots > 0 else { return }
        let done = Set(item.completedChunks)
        for chunk in 0..<item.chunkCount where slots > 0 {
            let key = "\(id.uuidString)|\(chunk)"
            if done.contains(chunk) || inFlight[key] != nil { continue }
            let range = item.chunkRange(chunk)
            var request = URLRequest(url: url)
            request.setValue("bytes=\(range.start)-\(range.end)",
                             forHTTPHeaderField: "Range")
            request.setValue("ArchiveX", forHTTPHeaderField: "User-Agent")
            let task = session.downloadTask(with: request)
            task.taskDescription = key
            inFlight[key] = 0
            task.resume()
            slots -= 1
        }
        if item.completedChunks.count == item.chunkCount && item.chunkCount > 0 {
            assemble(id)
        }
    }

    private func startWholeFile(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }),
              let url = URL(string: item.urlString) else { return }
        let key = "\(id.uuidString)|-1"
        if inFlight[key] != nil { return }
        var request = URLRequest(url: url)
        request.setValue("ArchiveX", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: request)
        task.taskDescription = key
        inFlight[key] = 0
        task.resume()
    }

    // MARK: - Assembly / import

    private func assemble(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].state != .assembling else { return }
        items[index].state = .assembling
        speedByID[id] = nil
        persist()
        let item = items[index]
        DispatchQueue.global(qos: .utility).async { [weak self] in
            do {
                let inbox = try LibraryStore.inboxDirectory()
                let destination = Self.uniqueDestination(
                    in: inbox, name: item.fileName)
                let manager = FileManager.default
                manager.createFile(atPath: destination.path, contents: nil)
                let output = try FileHandle(forWritingTo: destination)
                var written: Int64 = 0
                for chunk in 0..<item.chunkCount {
                    let part = self?.chunkURL(id, chunk)
                        ?? URL(fileURLWithPath: "/nonexistent")
                    let input = try FileHandle(forReadingFrom: part)
                    while let data = try input.read(upToCount: 256 * 1024),
                          !data.isEmpty {
                        try output.write(contentsOf: data)
                        written += Int64(data.count)
                    }
                    try input.close()
                }
                try output.close()
                if let total = item.totalBytes, written != total {
                    try? manager.removeItem(at: destination)
                    throw NSError(domain: "ArchiveXDownload", code: 1, userInfo: [
                        NSLocalizedDescriptionKey:
                            "Assembled size \(written) does not match expected \(total)."])
                }
                let libraryCopy = self?.copyToLibraryIfEnabled(destination)
                DispatchQueue.main.async {
                    self?.finish(id, fileAt: libraryCopy ?? destination,
                                 totalBytes: written)
                }
            } catch {
                DispatchQueue.main.async { self?.fail(id, error) }
            }
        }
    }

    private func copyToLibraryIfEnabled(_ file: URL) -> URL? {
        guard defaults.object(forKey: "downloadAutoImportLibrary") as? Bool ?? true,
              let library = try? LibraryStore.libraryDirectory() else { return nil }
        let destination = Self.uniqueDestination(in: library, name: file.lastPathComponent)
        do {
            try FileManager.default.copyItem(at: file, to: destination)
            return destination
        } catch {
            return nil
        }
    }

    private func finish(_ id: UUID, fileAt url: URL, totalBytes: Int64) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].state = .completed
        items[index].totalBytes = totalBytes
        items[index].downloadedBytes = totalBytes
        items[index].completedPath = url.path
        items[index].errorMessage = items[index].kind == .torrent
            ? "Torrent file saved. Torrent peer engine is not integrated yet."
            : nil
        speedByID[id] = nil
        try? FileManager.default.removeItem(at: chunkDirectory(id))
        persist()
        notifyIfEnabled(items[index])
    }

    private func fail(_ id: UUID, _ error: Error) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].state = .failed
        items[index].errorMessage = error.localizedDescription
        speedByID[id] = nil
        persist()
    }

    private func notifyIfEnabled(_ item: DownloadItem) {
        guard defaults.object(forKey: "downloadNotifications") as? Bool ?? false
        else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Download complete"
            content.body = item.fileName
            center.add(UNNotificationRequest(
                identifier: item.id.uuidString, content: content, trigger: nil))
        }
    }

    // MARK: - HLS (unencrypted only)

    private func startHLS(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }),
              let url = URL(string: item.urlString) else { return }
        hlsTasks[id]?.cancel()
        hlsTasks[id] = Task { [weak self] in
            guard let self else { return }
            do {
                let segments = try await Self.hlsSegments(from: url)
                let directory = self.chunkDirectory(id)
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true)
                let partial = directory.appendingPathComponent("hls.partial")
                if !FileManager.default.fileExists(atPath: partial.path) {
                    FileManager.default.createFile(atPath: partial.path, contents: nil)
                }
                let handle = try FileHandle(forWritingTo: partial)
                try handle.seekToEnd()
                var downloaded = (try? FileManager.default.attributesOfItem(
                    atPath: partial.path)[.size] as? NSNumber)?.int64Value ?? 0
                let startSegment = await MainActor.run {
                    self.items.first(where: { $0.id == id })?.completedSegments ?? 0
                }
                for (offset, segment) in segments.enumerated()
                where offset >= startSegment {
                    try Task.checkCancellation()
                    let (temp, response) = try await URLSession.shared
                        .download(from: segment)
                    if let http = response as? HTTPURLResponse,
                       !(200...299).contains(http.statusCode) {
                        throw NSError(domain: "ArchiveXDownload", code: 2, userInfo: [
                            NSLocalizedDescriptionKey:
                                "Segment \(offset + 1) returned HTTP \(http.statusCode)."])
                    }
                    let input = try FileHandle(forReadingFrom: temp)
                    while let data = try input.read(upToCount: 256 * 1024),
                          !data.isEmpty {
                        try handle.write(contentsOf: data)
                        downloaded += Int64(data.count)
                    }
                    try input.close()
                    try? FileManager.default.removeItem(at: temp)
                    let bytes = downloaded
                    await MainActor.run {
                        guard let index = self.items.firstIndex(
                            where: { $0.id == id }) else { return }
                        self.items[index].completedSegments = offset + 1
                        self.items[index].downloadedBytes = bytes
                        self.persist()
                    }
                }
                try handle.close()
                let inbox = try LibraryStore.inboxDirectory()
                let destination = Self.uniqueDestination(
                    in: inbox, name: item.fileName)
                try FileManager.default.moveItem(at: partial, to: destination)
                let libraryCopy = self.copyToLibraryIfEnabled(destination)
                await MainActor.run {
                    self.finish(id, fileAt: libraryCopy ?? destination,
                                totalBytes: downloaded)
                }
            } catch is CancellationError {
                // Pause already recorded the state.
            } catch {
                await MainActor.run { self.fail(id, error) }
            }
        }
    }

    /// Fetches a playlist, follows the highest-bandwidth variant, and returns
    /// segment URLs. Encrypted playlists are refused honestly.
    private static func hlsSegments(from url: URL) async throws -> [URL] {
        let (data, _) = try await URLSession.shared.data(from: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "ArchiveXDownload", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Playlist is not readable text."])
        }
        if text.contains("#EXT-X-KEY") && !text.contains("METHOD=NONE") {
            throw NSError(domain: "ArchiveXDownload", code: 4, userInfo: [
                NSLocalizedDescriptionKey:
                    "Encrypted HLS is not supported. Only unencrypted playlists can be grabbed."])
        }
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if text.contains("#EXT-X-STREAM-INF") {
            var best: (bandwidth: Int, url: URL)?
            for (index, line) in lines.enumerated()
            where line.hasPrefix("#EXT-X-STREAM-INF") {
                let bandwidth = line.components(separatedBy: "BANDWIDTH=").last
                    .flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
                if let next = lines.dropFirst(index + 1).first(where: {
                    !$0.isEmpty && !$0.hasPrefix("#")
                }), let variant = URL(string: next, relativeTo: url)?.absoluteURL,
                   bandwidth >= (best?.bandwidth ?? -1) {
                    best = (bandwidth, variant)
                }
            }
            guard let best else {
                throw NSError(domain: "ArchiveXDownload", code: 5, userInfo: [
                    NSLocalizedDescriptionKey: "No playable variant in playlist."])
            }
            return try await hlsSegments(from: best.url)
        }
        let segments = lines.filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .compactMap { URL(string: $0, relativeTo: url)?.absoluteURL }
        guard !segments.isEmpty else {
            throw NSError(domain: "ArchiveXDownload", code: 6, userInfo: [
                NSLocalizedDescriptionKey: "Playlist contains no segments."])
        }
        return segments
    }

    // MARK: - Storage

    private func downloadsDirectory() -> URL {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = support.appendingPathComponent(
            "ArchiveX/Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func chunkDirectory(_ id: UUID) -> URL {
        downloadsDirectory().appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func chunkURL(_ id: UUID, _ chunk: Int) -> URL {
        chunkDirectory(id).appendingPathComponent(
            String(format: "%06d.part", chunk))
    }

    static func uniqueDestination(in directory: URL, name: String) -> URL {
        let manager = FileManager.default
        var candidate = directory.appendingPathComponent(name)
        var counter = 2
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        while manager.fileExists(atPath: candidate.path) {
            let renamed = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            candidate = directory.appendingPathComponent(renamed)
            counter += 1
        }
        return candidate
    }

    private func persist() {
        let url = downloadsDirectory().appendingPathComponent("items.json")
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func loadItems() {
        let url = downloadsDirectory().appendingPathComponent("items.json")
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([DownloadItem].self, from: data)
        else { return }
        items = decoded.map { item in
            var item = item
            if item.state == .probing || item.state == .assembling {
                item.state = .paused
            }
            return item
        }
        for item in items { refreshDownloadedBytes(item.id) }
    }

    private func refreshDownloadedBytes(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items[index]
        guard item.supportsRanges, let total = item.totalBytes else { return }
        var bytes: Int64 = 0
        for chunk in item.completedChunks {
            let range = item.chunkRange(chunk)
            bytes += range.end - range.start + 1
        }
        let active = inFlight.filter { $0.key.hasPrefix(id.uuidString) }
            .values.reduce(0, +)
        items[index].downloadedBytes = min(total, bytes + active)
        updateSpeed(id, bytes: items[index].downloadedBytes)
    }

    private func updateSpeed(_ id: UUID, bytes: Int64) {
        let now = Date()
        if let last = lastSpeedSample[id] {
            let elapsed = now.timeIntervalSince(last.date)
            if elapsed >= 0.5 {
                let instant = Double(max(0, bytes - last.bytes)) / elapsed
                let previous = speedByID[id] ?? instant
                speedByID[id] = previous * 0.6 + instant * 0.4
                lastSpeedSample[id] = (bytes, now)
            }
        } else {
            lastSpeedSample[id] = (bytes, now)
        }
    }
}

// MARK: - Background session delegate

extension DownloadManager: URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let key = downloadTask.taskDescription else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.inFlight[key] = totalBytesWritten
            if let id = UUID(uuidString: String(key.prefix(36))) {
                self.refreshDownloadedBytes(id)
            }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let key = downloadTask.taskDescription,
              let id = UUID(uuidString: String(key.prefix(36))),
              let chunk = Int(key.dropFirst(37)) else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        // Move synchronously: the temp file dies when this callback returns.
        let staging = downloadsDirectory().appendingPathComponent(
            "staging-\(UUID().uuidString)")
        let moved = (try? FileManager.default.moveItem(
            at: location, to: staging)) != nil
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.inFlight[key] = nil
            guard let index = self.items.firstIndex(where: { $0.id == id }) else {
                try? FileManager.default.removeItem(at: staging)
                return
            }
            let item = self.items[index]
            guard moved, (200...299).contains(status) else {
                try? FileManager.default.removeItem(at: staging)
                self.chunkFailed(id, chunk: chunk,
                                 message: "Server returned HTTP \(status).")
                return
            }
            if chunk < 0 {
                // Whole-file fallback.
                do {
                    let inbox = try LibraryStore.inboxDirectory()
                    let destination = Self.uniqueDestination(
                        in: inbox, name: item.fileName)
                    try FileManager.default.moveItem(at: staging, to: destination)
                    let size = (try? FileManager.default.attributesOfItem(
                        atPath: destination.path)[.size] as? NSNumber)?
                        .int64Value ?? 0
                    let libraryCopy = self.copyToLibraryIfEnabled(destination)
                    self.finish(id, fileAt: libraryCopy ?? destination,
                                totalBytes: size)
                } catch {
                    self.fail(id, error)
                }
                return
            }
            let range = item.chunkRange(chunk)
            let expected = range.end - range.start + 1
            let actual = (try? FileManager.default.attributesOfItem(
                atPath: staging.path)[.size] as? NSNumber)?.int64Value ?? -1
            guard status == 206, actual == expected else {
                try? FileManager.default.removeItem(at: staging)
                self.chunkFailed(
                    id, chunk: chunk,
                    message: "Chunk \(chunk + 1) size mismatch (got \(actual), expected \(expected)). Server may not honor ranges.")
                return
            }
            do {
                try FileManager.default.createDirectory(
                    at: self.chunkDirectory(id), withIntermediateDirectories: true)
                let destination = self.chunkURL(id, chunk)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: staging, to: destination)
            } catch {
                self.fail(id, error)
                return
            }
            if !self.items[index].completedChunks.contains(chunk) {
                self.items[index].completedChunks.append(chunk)
            }
            self.chunkAttempts[key] = nil
            self.refreshDownloadedBytes(id)
            self.persist()
            if self.items[index].state == .downloading {
                self.schedule(id)
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        guard let error, let key = task.taskDescription,
              let id = UUID(uuidString: String(key.prefix(36))),
              let chunk = Int(key.dropFirst(37)) else { return }
        if (error as NSError).code == NSURLErrorCancelled { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.inFlight[key] = nil
            guard self.items.first(where: { $0.id == id })?.state == .downloading
            else { return }
            self.chunkFailed(id, chunk: chunk,
                             message: error.localizedDescription)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            AppDelegate.backgroundCompletionHandler?()
            AppDelegate.backgroundCompletionHandler = nil
        }
    }

    private func chunkFailed(_ id: UUID, chunk: Int, message: String) {
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].state == .downloading else { return }
        let key = "\(id.uuidString)|\(chunk)"
        let attempts = (chunkAttempts[key] ?? 0) + 1
        chunkAttempts[key] = attempts
        if attempts <= 3 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(attempts)) {
                [weak self] in
                guard let self,
                      self.items.first(where: { $0.id == id })?.state == .downloading
                else { return }
                if chunk < 0 { self.startWholeFile(id) } else { self.schedule(id) }
            }
        } else {
            items[index].state = .failed
            items[index].errorMessage = message + " Tap Retry to resume from saved chunks."
            speedByID[id] = nil
            persist()
            session.getAllTasks { tasks in
                for task in tasks
                where task.taskDescription?.hasPrefix(id.uuidString) == true {
                    task.cancel()
                }
            }
            inFlight = inFlight.filter { !$0.key.hasPrefix(id.uuidString) }
        }
    }
}
