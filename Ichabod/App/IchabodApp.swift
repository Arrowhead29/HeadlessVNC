import SwiftUI

@main
struct IchabodApp: App {
    @State private var store = HostStore()

    var body: some Scene {
        WindowGroup {
            HostListView()
                .environment(store)
                .tint(.accentColor)
        }
    }
}

/// App-wide preferences (also bound directly with @AppStorage in SettingsView).
enum AppSettings {
    static let syncClipboardKey = "syncClipboard"
    static let hapticsKey = "hapticsEnabled"
    static let naturalScrollingKey = "naturalScrolling"
    static let trackpadSpeedKey = "trackpadSpeed"
    static let scrollSpeedKey = "scrollSpeed"
    static let laptopModeKey = "laptopMode"
    static let autoLaptopModeKey = "autoLaptopMode"

    private static func bool(_ key: String, default value: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? value
    }

    private static func double(_ key: String, default value: Double) -> Double {
        UserDefaults.standard.object(forKey: key) as? Double ?? value
    }

    static var syncClipboard: Bool { bool(syncClipboardKey, default: true) }
    static var haptics: Bool { bool(hapticsKey, default: true) }
    static var naturalScrolling: Bool { bool(naturalScrollingKey, default: true) }
    static var trackpadSpeed: Double { double(trackpadSpeedKey, default: 1.0) }
    static var scrollSpeed: Double { double(scrollSpeedKey, default: 1.0) }
    static var autoLaptopMode: Bool { bool(autoLaptopModeKey, default: true) }
}
