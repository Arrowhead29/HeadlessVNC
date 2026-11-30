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
                    sliderRow("Trackpad Speed", icon: "cursorarrow.motionlines", color: .blue,
                              value: $trackpadSpeed, range: 0.4...3.0)
                    sliderRow("Scroll Speed", icon: "arrow.up.and.down", color: .indigo,
                              value: $scrollSpeed, range: 0.5...3.0)
                    Toggle(isOn: $naturalScrolling) {
                        Label { Text("Natural Scrolling") } icon: { SettingsIcon(symbol: "hand.draw.fill", color: .teal) }
                    }
                } header: {
                    Text("Pointer")
                } footer: {
                    Text("Drag to move the pointer, tap to click, tap with two fingers to right-click, press and hold then drag to select, swipe with two fingers to scroll, and pinch to zoom.")
                }

                Section {
                    Toggle(isOn: $haptics) {
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Haptics")
                                Text("Keys, clicks and taps").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            SettingsIcon(symbol: "hand.tap.fill", color: .pink)
                        }
                    }
                    NavigationLink {
                        HapticsTestView()
                    } label: {
                        Label { Text("Test Haptics") } icon: { SettingsIcon(symbol: "waveform", color: .purple) }
                    }
                    Toggle(isOn: $syncClipboard) {
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Sync Clipboard")
                                Text("Copy on the PC, paste on iPhone").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            SettingsIcon(symbol: "doc.on.clipboard.fill", color: .green)
                        }
                    }
                } header: {
                    Text("Feedback & Clipboard")
                }

                Section {
                    Toggle(isOn: $autoLaptopMode) {
                        Label { Text("Laptop Mode When Half-Folded") } icon: { SettingsIcon(symbol: "laptopcomputer", color: .orange) }
                    }
                    NavigationLink {
                        DuoDiagnosticsView()
                    } label: {
                        Label { Text("Fold Diagnostics") } icon: { SettingsIcon(symbol: "waveform.path.ecg", color: .gray) }
                    }
                } header: {
                    Text("iPhone Duo")
                } footer: {
                    Text("Fold iPhone Duo like a laptop and your PC moves to the top half, with a PC keyboard and trackpad below. Lay it flat to go back to full screen.")
                }

                Section {
                    helpRow(icon: "globe", color: .blue,
                            text: "In your router's settings, forward an unusual external port (like 49152) to port 5900 on the PC. Then edit the PC in Ichabod and enter your home's public IP and that port under Away From Home.")
                    helpRow(icon: "lock.fill", color: .gray,
                            text: "VNC traffic isn't encrypted and its password is at most 8 characters, so use a random one you don't use anywhere else.")
                } header: {
                    Text("Connecting Away From Home")
                }

                Section {
                    helpRow(icon: "1.circle.fill", color: .orange, text: "Install TightVNC Server on the PC.")
                    helpRow(icon: "2.circle.fill", color: .orange, text: "In its settings, set a VNC password (8 characters or fewer). On TightVNC 4, turn on Legacy VNC Passwords.")
                    helpRow(icon: "3.circle.fill", color: .orange, text: "Allow TightVNC through Windows Firewall.")
                    helpRow(icon: "4.circle.fill", color: .orange, text: "Add the PC here by its IP address, or use Scan Network.")
                } header: {
                    Text("Setting Up a Windows PC")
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

    private func sliderRow(_ title: String, icon: String, color: Color,
                           value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label { Text(title) } icon: { SettingsIcon(symbol: icon, color: color) }
            Slider(value: value, in: range) {
                Text(title)
            } minimumValueLabel: {
                Image(systemName: "tortoise.fill").foregroundStyle(.secondary)
            } maximumValueLabel: {
                Image(systemName: "hare.fill").foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func helpRow(icon: String, color: Color, text: String) -> some View {
        Label {
            Text(text).font(.subheadline)
        } icon: {
            SettingsIcon(symbol: icon, color: color)
        }
        .padding(.vertical, 2)
    }
}

/// Live readout of what iOS reports about the iPhone Duo hinge and fold crease, for troubleshooting
/// automatic laptop mode. Fold and unfold the phone while this screen is open.
struct DuoDiagnosticsView: View {
    @State private var hinge = "No hinge update yet. Fold or unfold the phone."

    var body: some View {
        GeometryReader { geo in
            List {
                Section("Hinge") {
                    Text(hinge).monospacedDigit()
                }
                Section("Fold crease") {
                    Text(Self.foldDescription(geo)).monospacedDigit()
                }
                Section("This screen") {
                    Text("\(Int(geo.size.width)) × \(Int(geo.size.height)) pt")
                        .monospacedDigit()
                }
            }
        }
        .modifier(HingeTextObserver { hinge = $0 })
        .navigationTitle("Fold Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static func foldDescription(_ geo: GeometryProxy) -> String {
        if #available(iOS 27.1, *) {
            let regions = geo.reservedRegions(kind: .division, options: .includeInactive)
            guard !regions.isEmpty else { return "No fold reported for this screen." }
            return regions.map { r in
                let f = r.frame
                let direction = f.width > f.height ? "side to side" : "top to bottom"
                return "x \(Int(f.minX)), y \(Int(f.minY)), \(Int(f.width)) × \(Int(f.height)) (\(direction)), \(r.isActive ? "active" : "inactive")"
            }
            .joined(separator: "\n")
        }
        return "Needs iOS 27.1 or later."
    }
}

private struct HingeTextObserver: ViewModifier {
    var onChange: (String) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.onHingeChange { _, context in
                guard let hinge = context.hinge else {
                    onChange("No hinge on this device or display.")
                    return
                }
                let status: String
                switch hinge.status {
                case .closed: status = "closed"
                case .partiallyOpen: status = "partially open"
                case .fullyOpen: status = "fully open"
                default: status = "unknown"
                }
                onChange("\(status), \(Int(hinge.angle.degrees))°")
            }
        } else {
            content
        }
    }
}

/// Plays each kind of haptic so we can tell which ones this iPhone actually produces.
struct HapticsTestView: View {
    @State private var status = HapticEngine.shared.status
    @State private var swiftUITrigger = 0

    var body: some View {
        List {
            Section {
                LabeledContent("Core Haptics", value: HapticEngine.shared.supportsHaptics ? "Supported" : "Not supported")
                LabeledContent("Engine", value: status)
            }
            Section {
                Button("Core Haptics: Key") { play(.key) }
                Button("Core Haptics: Click") { play(.click) }
                Button("Core Haptics: Press") { play(.press) }
            } header: {
                Text("Ichabod's Haptics")
            }
            Section {
                Button("UIKit: Light") { HapticEngine.shared.playUIKit(.light) }
                Button("UIKit: Heavy") { HapticEngine.shared.playUIKit(.heavy) }
                Button("SwiftUI: Impact") { swiftUITrigger += 1 }
                    .sensoryFeedback(.impact(weight: .heavy), trigger: swiftUITrigger)
                Button("System: Success") { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            } header: {
                Text("iOS Built-In Haptics")
            } footer: {
                Text("If none of these buzz, check Settings \u{203A} Sounds & Haptics \u{203A} System Haptics, and Settings \u{203A} Accessibility \u{203A} Touch \u{203A} Vibration.")
            }
        }
        .navigationTitle("Test Haptics")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func play(_ kind: HapticEngine.Kind) {
        HapticEngine.shared.play(kind, force: true)
        status = HapticEngine.shared.status
    }
}
