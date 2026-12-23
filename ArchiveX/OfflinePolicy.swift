import Foundation

/// ArchiveX's offline-first contract. Every archive feature works offline.
/// The single online feature is the opt-in Downloads tab, which only fetches
/// URLs the user pastes in; there is no account system, analytics, telemetry
/// or downloadable engine. `scripts/offline_audit.sh` confines networking
/// APIs to DownloadManager.swift and the unit tests enforce this list.
enum OfflinePolicy {
    /// No ArchiveX feature requires an internet connection.
    static let optionalOnlineFeatures: [String] = ["Downloads (opt-in, user-entered URLs only)"]

    static let offlineFeatures: [String] = [
        "File analysis and format detection",
        "Archive extraction",
        "ZIP creation",
        "File validation",
        "File management and recent activity",
        "Settings and preferences"
    ]
}
