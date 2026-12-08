import Observation
import SwiftUI

@main
struct HeadlessApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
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
    static let autoPictureInPictureKey = "autoPictureInPicture"
    static let mouseSpeedKey = "mouseSpeed"
    static let tvSendBoxKey = "tvSendBox"
    static let tvPointerKey = "tvPointer"
    static let tvShrinkKey = "tvShrink"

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
    static var autoPictureInPicture: Bool { bool(autoPictureInPictureKey, default: true) }
    static var mouseSpeed: Double { double(mouseSpeedKey, default: 1.0) }
    /// On a TV: a box for typing or dictating text and sending it in one go.
    static var tvSendBox: Bool { bool(tvSendBoxKey, default: true) }
    /// On a TV: bigger pointer that glows when it starts moving and hides when still.
    static var tvPointer: Bool { bool(tvPointerKey, default: true) }
    /// On a TV: shrink the picture by this fraction (0–0.1) for TVs that crop the edges.
    static var tvShrink: Double { min(0.1, max(0, double(tvShrinkKey, default: 0))) }
}

/// Requests from outside the computer list (Siri, Shortcuts) to open a computer.
@Observable
final class AppRouter {
    static let shared = AppRouter()
    /// A computer to connect to as soon as the list is on screen.
    var pendingConnect: UUID?
}
