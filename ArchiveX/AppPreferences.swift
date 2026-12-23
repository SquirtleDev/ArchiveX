import SwiftUI

final class AppPreferences: ObservableObject {
    @Published var appearance: String { didSet { defaults.set(appearance, forKey: "appearanceMode") } }
    @Published var glassEnabled: Bool { didSet { defaults.set(glassEnabled, forKey: "glassEnabled") } }
    @Published var compactLayout: Bool { didSet { defaults.set(compactLayout, forKey: "compactLayout") } }
    @Published var hapticsEnabled: Bool { didSet { defaults.set(hapticsEnabled, forKey: "hapticsEnabled") } }
    @Published var showFileDetails: Bool { didSet { defaults.set(showFileDetails, forKey: "showFileDetails") } }
    @Published var zarCompressionLevel: Int { didSet { defaults.set(zarCompressionLevel, forKey: "zarCompressionLevel") } }
    @Published var keepScreenAwake: Bool { didSet { defaults.set(keepScreenAwake, forKey: "keepScreenAwake") } }
    /// Keep imported files in the persistent Library. When off, imports are
    /// temporary copies that are removed after extraction / swept when stale.
    @Published var keepImportsInLibrary: Bool { didSet { defaults.set(keepImportsInLibrary, forKey: "keepImportsInLibrary") } }
    /// Delete the app's copy of an archive right after a verified extraction.
    /// Default off; never touches the original in Files.
    @Published var deleteArchiveAfterExtraction: Bool { didSet { defaults.set(deleteArchiveAfterExtraction, forKey: "deleteArchiveAfterExtraction") } }
    /// Prism-style downloads (opt-in): parallel Range connections, 1...32.
    @Published var downloadConnections: Int { didSet { defaults.set(min(32, max(1, downloadConnections)), forKey: "downloadConnections") } }
    @Published var downloadCellular: Bool { didSet { defaults.set(downloadCellular, forKey: "downloadCellular") } }
    @Published var downloadAutoImportLibrary: Bool { didSet { defaults.set(downloadAutoImportLibrary, forKey: "downloadAutoImportLibrary") } }
    @Published var downloadNotifications: Bool { didSet { defaults.set(downloadNotifications, forKey: "downloadNotifications") } }
    @Published private var red: Double { didSet { defaults.set(red, forKey: "accentRed") } }
    @Published private var green: Double { didSet { defaults.set(green, forKey: "accentGreen") } }
    @Published private var blue: Double { didSet { defaults.set(blue, forKey: "accentBlue") } }

    private let defaults = UserDefaults.standard

    init() {
        appearance = defaults.string(forKey: "appearanceMode") ?? "system"
        glassEnabled = defaults.object(forKey: "glassEnabled") as? Bool ?? true
        compactLayout = defaults.object(forKey: "compactLayout") as? Bool ?? false
        hapticsEnabled = defaults.object(forKey: "hapticsEnabled") as? Bool ?? true
        showFileDetails = defaults.object(forKey: "showFileDetails") as? Bool ?? true
        zarCompressionLevel = min(19, max(1, defaults.object(forKey: "zarCompressionLevel") as? Int ?? 6))
        keepScreenAwake = defaults.object(forKey: "keepScreenAwake") as? Bool ?? false
        keepImportsInLibrary = defaults.object(forKey: "keepImportsInLibrary") as? Bool ?? true
        deleteArchiveAfterExtraction = defaults.object(forKey: "deleteArchiveAfterExtraction") as? Bool ?? false
        downloadConnections = min(32, max(1, defaults.object(forKey: "downloadConnections") as? Int ?? 8))
        downloadCellular = defaults.object(forKey: "downloadCellular") as? Bool ?? false
        downloadAutoImportLibrary = defaults.object(forKey: "downloadAutoImportLibrary") as? Bool ?? true
        downloadNotifications = defaults.object(forKey: "downloadNotifications") as? Bool ?? false
        red = defaults.object(forKey: "accentRed") as? Double ?? 0.20
        green = defaults.object(forKey: "accentGreen") as? Double ?? 0.48
        blue = defaults.object(forKey: "accentBlue") as? Double ?? 0.96
    }

    var colorScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var accentColor: Color {
        Color(red: red, green: green, blue: blue)
    }

    var redValue: Double { red }
    var greenValue: Double { green }
    var blueValue: Double { blue }

    func setRGB(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    func setPreset(_ preset: AccentPreset) {
        setRGB(red: preset.red, green: preset.green, blue: preset.blue)
    }

    func reset() {
        appearance = "system"
        setRGB(red: 0.20, green: 0.48, blue: 0.96)
        glassEnabled = true
        compactLayout = false
        hapticsEnabled = true
        showFileDetails = true
        zarCompressionLevel = 6
        keepScreenAwake = false
        keepImportsInLibrary = true
        deleteArchiveAfterExtraction = false
        downloadConnections = 8
        downloadCellular = false
        downloadAutoImportLibrary = true
        downloadNotifications = false
    }
}

enum AccentPreset: String, CaseIterable, Identifiable {
    case blue, violet, teal, green, orange, pink, red, monochrome
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var red: Double {
        switch self {
        case .blue: return 0.20; case .violet: return 0.55; case .teal: return 0.05
        case .green: return 0.10; case .orange: return 1.0; case .pink: return 0.96
        case .red: return 0.95; case .monochrome: return 0.72
        }
    }
    var green: Double {
        switch self {
        case .blue: return 0.48; case .violet: return 0.32; case .teal: return 0.72
        case .green: return 0.72; case .orange: return 0.52; case .pink: return 0.30
        case .red: return 0.25; case .monochrome: return 0.72
        }
    }
    var blue: Double {
        switch self {
        case .blue: return 0.96; case .violet: return 0.96; case .teal: return 0.68
        case .green: return 0.25; case .orange: return 0.10; case .pink: return 0.62
        case .red: return 0.25; case .monochrome: return 0.72
        }
    }
}
