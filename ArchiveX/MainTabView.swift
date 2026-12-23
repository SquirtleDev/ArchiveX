import SwiftUI

struct MainTabView: View {
    @EnvironmentObject private var preferences: AppPreferences
    @State private var selection: MainTab = .home

    var body: some View {
        TabView(selection: $selection) {
            HomeView(selection: $selection)
                .tabItem { Label("Home", systemImage: "house") }
                .tag(MainTab.home)
            ExtractView()
                .tabItem { Label("Extract", systemImage: "archivebox") }
                .tag(MainTab.extract)
            CompressView()
                .tabItem { Label("Compress", systemImage: "doc.zipper") }
                .tag(MainTab.compress)
            LibraryView()
                .tabItem { Label("Library", systemImage: "books.vertical") }
                .tag(MainTab.library)
            DownloadsView()
                .tabItem { Label("Downloads", systemImage: "arrow.down.circle") }
                .tag(MainTab.downloads)
            FormatsView()
                .tabItem { Label("Formats", systemImage: "square.grid.2x2") }
                .tag(MainTab.formats)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "slider.horizontal.3") }
                .tag(MainTab.settings)
        }
        .tint(preferences.accentColor)
    }
}
