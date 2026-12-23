import Foundation
import SwiftUI

enum MainTab: String, CaseIterable, Identifiable {
    case home = "Home"
    case extract = "Extract"
    case compress = "Compress"
    case library = "Library"
    case downloads = "Downloads"
    case formats = "Formats"
    case settings = "Settings"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .home: return "house"
        case .extract: return "archivebox"
        case .compress: return "doc.zipper"
        case .library: return "books.vertical"
        case .downloads: return "arrow.down.circle"
        case .formats: return "square.grid.2x2"
        case .settings: return "slider.horizontal.3"
        }
    }
}

enum OperationStatus: String {
    case available = "Available"
    case conditional = "Conditional"
    case inspectOnly = "Inspect only"
    case planned = "Planned"
    case unavailable = "Unavailable"

    var color: Color {
        switch self {
        case .available: return .green
        case .conditional: return .orange
        case .inspectOnly: return .blue
        case .planned: return .secondary
        case .unavailable: return .red
        }
    }
}

struct FormatCapability: Identifiable {
    let ext: String
    let extraction: OperationStatus
    let compression: OperationStatus
    let notes: String

    var id: String { ext }
}

struct AnalyzedFile: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    let detectedFormat: String
    let confidence: String
    let summary: String
    let extraction: OperationStatus
    let compression: OperationStatus
    let notes: [String]
}

struct ProcessedItem: Identifiable {
    let id = UUID()
    let name: String
    let action: String
    let date: Date
    let location: URL
}
