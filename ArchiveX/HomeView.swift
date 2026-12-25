import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var library: FileLibrary
    @EnvironmentObject private var preferences: AppPreferences
    @Binding var selection: MainTab
    @State private var showImporter = false
    @State private var exportURL: URL?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: preferences.compactLayout ? 14 : 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("ArchiveX")
                            .font(.largeTitle.bold())
                        Text("Your files. Your device. Your control.")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 8)

                    Button { showImporter = true } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "plus.square.dashed")
                                .font(.system(size: 34, weight: .medium))
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Import a file").font(.headline)
                                Text("Identify, extract, inspect or prepare it")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .padding(18)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .archiveGlass()

                    HStack(spacing: 12) {
                        HomeActionCard(title: "Extract", subtitle: "Unpack archives", symbol: "archivebox") {
                            selection = .extract
                        }
                        HomeActionCard(title: "Compress", subtitle: "Create archives", symbol: "doc.zipper") {
                            selection = .compress
                        }
                    }

                    NavigationLink {
                        PowerToolsView()
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "bolt.fill").font(.system(size: 26, weight: .medium))
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Power Tools").font(.headline)
                                Text("Duplicates, checksums, QR, passwords, torrent inspector and more")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .padding(16)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .archiveGlass()

                    HStack(spacing: 12) {
                        HomeStatCard(title: "Library", value: "\(library.libraryItems.count) files",
                                     subtitle: ByteCountFormatter.string(fromByteCount: library.libraryTotalBytes, countStyle: .file),
                                     symbol: "books.vertical") { selection = .library }
                        HomeStatCard(title: "Downloads", value: "Queue",
                                     subtitle: "Background, resumable",
                                     symbol: "arrow.down.circle") { selection = .downloads }
                        HomeStatCard(title: "Formats", value: "\(FormatCatalog.all.count)",
                                     subtitle: "capabilities listed",
                                     symbol: "square.grid.2x2") { selection = .formats }
                    }

                    NavigationLink {
                        ToolsView()
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "wrench.and.screwdriver.fill").font(.system(size: 26, weight: .medium))
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Toolbox").font(.headline)
                                Text("Xbox disc tools, ZAR, hashes, patches and more")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .padding(16)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .archiveGlass()

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Recent activity").font(.title3.bold())
                        if library.recentItems.isEmpty {
                            ContentUnavailableView("Nothing here yet", systemImage: "clock", description: Text("Files you process will appear here."))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        } else {
                            ForEach(library.recentItems.prefix(5)) { item in
                                HStack {
                                    Image(systemName: "doc.zipper").foregroundStyle(.tint)
                                    VStack(alignment: .leading) {
                                        Text(item.name).lineLimit(1)
                                        Text("\(item.action) · \(item.date.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    ShareLink(item: item.location) { Image(systemName: "square.and.arrow.up") }
                                }
                                .padding(12)
                                .archiveGlass()
                            }
                        }
                    }
                }
                .padding()
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
        }
        .archiveFileImporter(isPresented: $showImporter) { urls in
            library.addImportedFiles(urls)
            selection = .extract
        }
        .alert("ArchiveX", isPresented: Binding(
            get: { library.statusMessage != nil },
            set: { if !$0 { library.statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { library.statusMessage = nil }
        } message: {
            Text(library.statusMessage ?? "")
        }
    }
}

private struct HomeActionCard: View {
    let title: String
    let subtitle: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: symbol).font(.title2)
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .buttonStyle(.plain)
        .archiveGlass()
    }
}


private struct HomeStatCard: View {
    let title: String
    let value: String
    let subtitle: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: symbol).font(.title3)
                Text(value).font(.headline).lineLimit(1)
                Text(title).font(.caption.bold())
                Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
        .buttonStyle(.plain)
        .archiveGlass()
    }
}
