import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var preferences: AppPreferences
    @EnvironmentObject private var library: FileLibrary
    @State private var cleanupStatus: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker("Color scheme", selection: Binding(
                        get: { preferences.appearance },
                        set: { preferences.appearance = $0 }
                    )) {
                        Text("System").tag("system")
                        Text("Light").tag("light")
                        Text("Dark").tag("dark")
                    }
                    Toggle("Liquid Glass surfaces", isOn: $preferences.glassEnabled)
                    Toggle("Compact layout", isOn: $preferences.compactLayout)
                }

                Section("Interface color") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 76))], spacing: 12) {
                        ForEach(AccentPreset.allCases) { preset in
                            Button {
                                preferences.setPreset(preset)
                            } label: {
                                VStack(spacing: 6) {
                                    Circle().fill(Color(red: preset.red, green: preset.green, blue: preset.blue))
                                        .frame(width: 30, height: 30)
                                    Text(preset.title).font(.caption)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    rgbSlider("Red", value: preferences.redValue, channel: 0)
                    rgbSlider("Green", value: preferences.greenValue, channel: 1)
                    rgbSlider("Blue", value: preferences.blueValue, channel: 2)
                    HStack {
                        Text("Custom accent")
                        Spacer()
                        RoundedRectangle(cornerRadius: 8)
                            .fill(preferences.accentColor)
                            .frame(width: 46, height: 28)
                    }
                }

                Section("Behavior") {
                    Toggle("Haptic feedback", isOn: $preferences.hapticsEnabled)
                    Toggle("Show detailed file analysis", isOn: $preferences.showFileDetails)
                    Toggle("Keep screen awake", isOn: $preferences.keepScreenAwake)
                }

                Section("Library & storage") {
                    Toggle("Keep imported files in Library", isOn: $preferences.keepImportsInLibrary)
                    Text(preferences.keepImportsInLibrary
                         ? "Imports are copied into the Library and kept until you delete them. They count toward ArchiveX storage."
                         : "Imports are temporary copies, removed after extraction and swept when stale. Only files you add to the Library are kept.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Delete archive after extraction", isOn: $preferences.deleteArchiveAfterExtraction)
                    Text("Warning: when on, ArchiveX deletes its own copy of the archive (Library or temporary import) immediately after extraction succeeds and the output is verified. Your original file in Files is never touched, but the ArchiveX copy cannot be recovered. Deleting pieces during extraction is not done: most formats need the whole archive until the end, and unlinking an open file does not free space on iOS.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Text("Library storage used")
                        Spacer()
                        Text(ByteCountFormatter.string(
                            fromByteCount: library.libraryTotalBytes, countStyle: .file))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                }

                Section("ZAR compression") {
                    HStack {
                        Text("Compression level")
                        Spacer()
                        Text("\(preferences.zarCompressionLevel)").monospacedDigit().foregroundStyle(.secondary)
                    }
                    Slider(value: Binding(
                        get: { Double(preferences.zarCompressionLevel) },
                        set: { preferences.zarCompressionLevel = Int($0.rounded()) }
                    ), in: 1...19, step: 1)
                    Text("Higher levels may create smaller archives but take longer. The default is 6.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("Downloads") {
                    HStack {
                        Text("Connections")
                        Spacer()
                        Text("\(preferences.downloadConnections)").monospacedDigit().foregroundStyle(.secondary)
                    }
                    Slider(value: Binding(
                        get: { Double(preferences.downloadConnections) },
                        set: { preferences.downloadConnections = Int($0.rounded()) }
                    ), in: 1...32, step: 1)
                    Text("Parallel Range connections per download (Prism-style, up to 32). More is not always faster and some servers throttle or refuse many connections.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Allow cellular downloads", isOn: $preferences.downloadCellular)
                    Text("Off by default. Changing this applies to new downloads after relaunch.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Save finished downloads to Library", isOn: $preferences.downloadAutoImportLibrary)
                    Toggle("Notify when a download finishes", isOn: $preferences.downloadNotifications)
                }

                Section("Offline & Privacy") {
                    Label("Archive features work fully offline, including in Airplane Mode. Downloads is the only online feature and only fetches links you paste.", systemImage: "airplane")
                    Label("No account, login, server or subscription check.", systemImage: "person.crop.circle.badge.xmark")
                    Label("Extraction engines are bundled inside the app; no engine or plugin is downloaded.", systemImage: "shippingbox")
                    Label("File contents, filenames and passwords never leave this iPhone. No analytics or telemetry.", systemImage: "lock.shield")
                    Label("Imported files are copied into ArchiveX's private on-device storage.", systemImage: "iphone")
                    Text("No archive feature requires an internet connection.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("About") {
                    LabeledContent("Version", value: appVersion)
                    LabeledContent("Build", value: appBuild)
                    Text("Imported files are copied to the Inbox folder in ArchiveX's data folder (Files > On My iPhone > ArchiveX > Inbox).")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("Storage & cleanup") {
                    LabeledContent("Library", value: "\(library.libraryItems.count) files · \(ByteTools.human(library.libraryTotalBytes))")
                    NavigationLink { StorageToolsView() } label: {
                        Label("Storage analyzer", systemImage: "chart.pie")
                    }
                    NavigationLink { DuplicateToolsView() } label: {
                        Label("Find duplicates", systemImage: "doc.on.doc")
                    }
                    Button {
                        let reclaimed = LibraryStore.sweepTemporaryFiles(olderThan: 0)
                        library.refreshLibrary()
                        cleanupStatus = reclaimed > 0
                            ? "Cleaned \(ByteTools.human(reclaimed)) of temporary imports. Library untouched."
                            : "Nothing temporary to clean. Library untouched."
                    } label: { Label("Clean temporary imports now", systemImage: "trash") }
                    Button("Clear recent activity", role: .destructive) {
                        library.clearRecentItems()
                        cleanupStatus = "Recent activity cleared."
                    }
                    Button("Clear Library favorites", role: .destructive) {
                        UserDefaults.standard.removeObject(forKey: "libraryFavorites")
                        cleanupStatus = "Favorites cleared."
                    }
                    if let cleanupStatus {
                        Text(cleanupStatus).font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button("Reset all settings", role: .destructive) {
                        preferences.reset()
                    }
                }
            }
            .navigationTitle("Settings")
            .onAppear { library.refreshLibrary() }
        }
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    private var appBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }

    @ViewBuilder
    private func rgbSlider(_ title: String, value: Double, channel: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(value * 255))").monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: Binding(
                get: { value },
                set: { newValue in
                    var r = preferences.redValue
                    var g = preferences.greenValue
                    var b = preferences.blueValue
                    if channel == 0 { r = newValue }
                    if channel == 1 { g = newValue }
                    if channel == 2 { b = newValue }
                    preferences.setRGB(red: r, green: g, blue: b)
                }
            ), in: 0...1)
        }
    }
}
