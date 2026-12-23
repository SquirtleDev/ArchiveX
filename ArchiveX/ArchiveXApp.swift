import SwiftUI
import UIKit

@main
struct ArchiveXApp: App {
    @StateObject private var preferences = AppPreferences()
    @StateObject private var library = FileLibrary()
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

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
                .environmentObject(DownloadManager.shared)
                .preferredColorScheme(preferences.colorScheme)
                .tint(preferences.accentColor)
                .onAppear { UIApplication.shared.isIdleTimerDisabled = preferences.keepScreenAwake }
                .onChange(of: preferences.keepScreenAwake) { _, enabled in
                    UIApplication.shared.isIdleTimerDisabled = enabled
                }
        }
    }
}


/// Receives background URLSession wake-ups so downloads finish and import
/// even when iOS relaunched ArchiveX only to deliver download events.
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var backgroundCompletionHandler: (() -> Void)?

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        Self.backgroundCompletionHandler = completionHandler
        _ = DownloadManager.shared
    }
}
