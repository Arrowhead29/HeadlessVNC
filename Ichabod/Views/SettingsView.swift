import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppSettings.syncClipboardKey) private var syncClipboard = true
    @AppStorage(AppSettings.hapticsKey) private var haptics = true
    @AppStorage(AppSettings.naturalScrollingKey) private var naturalScrolling = true
    @AppStorage(AppSettings.trackpadSpeedKey) private var trackpadSpeed = 1.0
    @AppStorage(AppSettings.scrollSpeedKey) private var scrollSpeed = 1.0
    @AppStorage(AppSettings.autoLaptopModeKey) private var autoLaptopMode = true

    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(v) (\(b))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading) {
                        Text("Trackpad speed")
                        Slider(value: $trackpadSpeed, in: 0.4...3.0) {
                            Text("Trackpad speed")
                        } minimumValueLabel: {
                            Image(systemName: "tortoise")
                        } maximumValueLabel: {
                            Image(systemName: "hare")
                        }
                    }
                    VStack(alignment: .leading) {
                        Text("Scroll speed")
                        Slider(value: $scrollSpeed, in: 0.5...3.0) {
                            Text("Scroll speed")
                        } minimumValueLabel: {
                            Image(systemName: "tortoise")
                        } maximumValueLabel: {
                            Image(systemName: "hare")
                        }
                    }
                    Toggle("Natural scrolling", isOn: $naturalScrolling)
                } header: {
                    Text("Pointer")
                } footer: {
                    Text("Trackpad mode: drag to move the pointer, tap to click, two-finger tap to right-click, press and hold then drag to select, two fingers to scroll, pinch to zoom.")
                }

                Section {
                    Toggle("Laptop mode when half-folded", isOn: $autoLaptopMode)
                } header: {
                    Text("iPhone Duo")
                } footer: {
                    Text("Fold iPhone Duo like a laptop and your PC moves to the top half, with a PC keyboard or trackpad on the bottom half. Lay it flat to go back to full screen.")
                }

                Section("Clipboard") {
                    Toggle("Copy the PC's clipboard to this iPhone", isOn: $syncClipboard)
                }

                Section("Feedback") {
                    Toggle("Haptics", isOn: $haptics)
                }

                Section {
                    Text("VNC traffic isn't encrypted. To reach your PC away from home, install Tailscale on the PC and on this iPhone, then add the PC using its Tailscale address. That avoids opening port 5900 on your router.")
                        .font(.footnote)
                } header: {
                    Text("Connecting away from home")
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. Install TightVNC Server (or UltraVNC) on the PC.")
                        Text("2. In its settings, set a primary VNC password.")
                        Text("3. Allow it through Windows Firewall for Private networks.")
                        Text("4. Add the PC here by its IP address, or use Scan Network.")
                    }
                    .font(.footnote)
                } header: {
                    Text("Setting up a Windows PC")
                }

                Section {
                    LabeledContent("Version", value: version)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
