import SwiftUI
import UIKit

@main
struct ArchiveXApp: App {
    @StateObject private var preferences = AppPreferences()
    @StateObject private var library = FileLibrary()

    init() {
        // Inbox exists from first launch so imported files are always
        // viewable in Files > On My iPhone > ArchiveX > Inbox.
        _ = try? LibraryStore.inboxDirectory()
    }

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(preferences)
                .environmentObject(library)
                .preferredColorScheme(preferences.colorScheme)
                .tint(preferences.accentColor)
                .onAppear { UIApplication.shared.isIdleTimerDisabled = preferences.keepScreenAwake }
                .onChange(of: preferences.keepScreenAwake) { _, enabled in
                    UIApplication.shared.isIdleTimerDisabled = enabled
                }
        }
    }
}
