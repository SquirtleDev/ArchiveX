import SwiftUI
import UIKit

struct DownloadsView: View {
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var preferences: AppPreferences
    @State private var linkText = ""
    @State private var searchText = ""
    @State private var filter = "All"

    var body: some View {
        NavigationStack {
            List {
                Section("Add download") {
                    TextField("File, media, HLS or magnet link (one per line for bulk)", text: $linkText, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    HStack {
                        Button {
                            if let pasted = UIPasteboard.general.string {
                                linkText = pasted
                            }
                        } label: {
                            Label("Paste", systemImage: "doc.on.clipboard")
                        }
                        Spacer()
                        Button {
                            // One link, or many: every non-empty line queues.
                            for line in linkText.split(whereSeparator: \.isNewline) {
                                downloads.add(urlString: String(line))
                            }
                            linkText = ""
                        } label: {
                            Label("Download", systemImage: "arrow.down.circle.fill")
                        }
                        .disabled(linkText.trimmingCharacters(
                            in: .whitespacesAndNewlines).isEmpty)
                    }
                    Text("Up to \(preferences.downloadConnections) connections, background downloads, pause/resume from saved chunks. Finished files land in Inbox\(preferences.downloadAutoImportLibrary ? " and Library" : ""). Only download files you have the rights to.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                if !downloads.items.isEmpty {
                    Section("Queue") {
                        let active = downloads.items.filter { $0.state == .downloading || $0.state == .probing }.count
                        let done = downloads.items.filter { $0.state == .completed }.count
                        let totalSpeed = downloads.speedByID.values.reduce(0, +)
                        Text("\(downloads.items.count) item(s) · \(active) active · \(done) done" +
                             (totalSpeed > 0 ? " · " + ByteCountFormatter.string(fromByteCount: Int64(totalSpeed), countStyle: .file) + "/s total" : ""))
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        Picker("Show", selection: $filter) {
                            ForEach(["All", "Active", "Paused", "Done", "Failed"], id: \.self) { Text($0) }
                        }
                        .pickerStyle(.segmented)
                        HStack(spacing: 16) {
                            Button("Pause all") {
                                for item in downloads.items where item.state == .downloading || item.state == .probing {
                                    downloads.pause(item.id)
                                }
                            }
                            Button("Resume all") {
                                for item in downloads.items where item.state == .paused || item.state == .failed {
                                    downloads.retry(item.id)
                                }
                            }
                            Button("Clear done", role: .destructive) {
                                for item in downloads.items where item.state == .completed || item.state == .cancelled {
                                    downloads.delete(item.id)
                                }
                            }
                        }
                        .font(.subheadline)
                        .buttonStyle(.borderless)
                    }
                }

                if downloads.items.isEmpty {
                    Section {
                        Label("No downloads yet.", systemImage: "tray")
                            .foregroundStyle(.secondary)
                    }
                }

                ForEach(filteredItems) { item in
                    Section {
                        row(item)
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search downloads")
            .navigationTitle("Downloads")
        }
    }

    private var filteredItems: [DownloadItem] {
        downloads.items.filter { item in
            let matchesSearch = searchText.isEmpty ||
                item.fileName.localizedCaseInsensitiveContains(searchText) ||
                item.urlString.localizedCaseInsensitiveContains(searchText)
            let matchesFilter: Bool
            switch filter {
            case "Active": matchesFilter = [.downloading, .probing, .assembling, .queued].contains(item.state)
            case "Paused": matchesFilter = item.state == .paused
            case "Done": matchesFilter = item.state == .completed
            case "Failed": matchesFilter = item.state == .failed || item.state == .unsupported
            default: matchesFilter = true
            }
            return matchesSearch && matchesFilter
        }
    }

    @ViewBuilder
    private func row(_ item: DownloadItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: symbol(for: item))
                Text(item.fileName).font(.headline).lineLimit(2)
                Spacer()
                Text(stateLabel(item)).font(.caption).foregroundStyle(.secondary)
            }
            if item.state == .downloading || item.state == .paused
                || item.state == .probing || item.state == .assembling {
                ProgressView(value: item.progress)
                Text(detailLine(item))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            } else if item.state == .completed, let total = item.totalBytes {
                Text(ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                     + " · saved to Inbox/Library")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = item.errorMessage {
                Text(error).font(.caption).foregroundStyle(
                    item.state == .unsupported ? Color.secondary : Color.red)
            }
            HStack(spacing: 16) {
                switch item.state {
                case .downloading, .probing, .assembling:
                    Button("Pause") { downloads.pause(item.id) }
                    Button("Cancel", role: .destructive) { downloads.cancel(item.id) }
                case .paused, .failed, .cancelled:
                    Button(item.state == .paused ? "Resume" : "Retry") {
                        downloads.retry(item.id)
                    }
                    Button("Delete", role: .destructive) { downloads.delete(item.id) }
                case .completed:
                    if let path = item.completedPath {
                        ShareLink(item: URL(fileURLWithPath: path)) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button("Delete", role: .destructive) { downloads.delete(item.id) }
                case .queued, .unsupported:
                    Button("Delete", role: .destructive) { downloads.delete(item.id) }
                }
                Spacer()
                Button { UIPasteboard.general.string = item.urlString } label: {
                    Image(systemName: "link")
                }
                .accessibilityLabel("Copy link")
            }
            .font(.subheadline)
        }
        .padding(.vertical, 2)
    }

    private func symbol(for item: DownloadItem) -> String {
        switch item.kind {
        case .magnet, .torrent: return "link"
        case .hls: return "play.rectangle"
        case .file:
            let ext = (item.fileName as NSString).pathExtension.lowercased()
            if ["mp4", "mov", "mkv", "webm", "ts"].contains(ext) { return "film" }
            if ["mp3", "m4a", "aac", "flac", "wav"].contains(ext) { return "music.note" }
            return "doc"
        }
    }

    private func stateLabel(_ item: DownloadItem) -> String {
        switch item.state {
        case .queued: return "Queued"
        case .probing: return "Checking link…"
        case .downloading: return "Downloading"
        case .paused: return "Paused"
        case .assembling: return "Assembling…"
        case .completed: return "Done"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        case .unsupported: return "Not yet"
        }
    }

    private func detailLine(_ item: DownloadItem) -> String {
        var parts: [String] = []
        let done = ByteCountFormatter.string(
            fromByteCount: item.downloadedBytes, countStyle: .file)
        if let total = item.totalBytes {
            parts.append("\(done) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
            parts.append("\(Int(item.progress * 100))%")
        } else {
            parts.append(done)
        }
        if let speed = downloads.speedByID[item.id], speed > 0 {
            parts.append(ByteCountFormatter.string(
                fromByteCount: Int64(speed), countStyle: .file) + "/s")
        }
        if let eta = downloads.etaSeconds(for: item) {
            parts.append("ETA " + Self.duration(eta))
        }
        return parts.joined(separator: " · ")
    }

    private static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total)s" }
        if total < 3600 { return "\(total / 60)m \(total % 60)s" }
        return "\(total / 3600)h \((total % 3600) / 60)m"
    }
}
