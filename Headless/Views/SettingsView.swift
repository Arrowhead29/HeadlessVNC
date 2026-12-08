import SwiftUI
import UIKit

struct SettingsView: View {
    /// Called when a guide finishes with something for the computer list to do (scan, add).
    var onGuideAction: (GuideAction) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var path: [Route] = []

    enum Route: Hashable {
        case pcGuide, awayGuide
    }
    @AppStorage(AppSettings.syncClipboardKey) private var syncClipboard = true
    @AppStorage(AppSettings.hapticsKey) private var haptics = true
    @AppStorage(AppSettings.naturalScrollingKey) private var naturalScrolling = true
    @AppStorage(AppSettings.trackpadSpeedKey) private var trackpadSpeed = 1.0
    @AppStorage(AppSettings.scrollSpeedKey) private var scrollSpeed = 1.0
    @AppStorage(AppSettings.autoLaptopModeKey) private var autoLaptopMode = true
    @AppStorage(AppSettings.autoPictureInPictureKey) private var autoPictureInPicture = true
    @AppStorage(AppSettings.mouseSpeedKey) private var mouseSpeed = 1.0
    @AppStorage(AppSettings.tvSendBoxKey) private var tvSendBox = true
    @AppStorage(AppSettings.tvPointerKey) private var tvPointer = true
    @AppStorage(AppSettings.tvShrinkKey) private var tvShrink = 0.0

    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(v) (\(b))"
    }

    var body: some View {
        NavigationStack(path: $path) {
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
                    sliderRow("Mouse Speed", icon: "computermouse.fill", color: .gray,
                              value: $mouseSpeed, range: 0.3...3.0)
                } header: {
                    Text("Bluetooth Mouse & Keyboard")
                } footer: {
                    Text("Connect a mouse or keyboard in Settings \u{2192} Bluetooth and it controls the PC directly: buttons, wheel and every key, including shortcuts like Alt+Tab.")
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

                if UIDevice.current.userInterfaceIdiom == .phone {
                    Section {
                        Toggle(isOn: $autoLaptopMode) {
                            Label { Text("Laptop Mode When Half-Folded") } icon: { SettingsIcon(symbol: "laptopcomputer", color: .orange) }
                        }
                    } header: {
                        Text("iPhone Duo")
                    } footer: {
                        Text("Fold iPhone Duo like a laptop and your PC moves to the top half, with a PC keyboard and trackpad below. Lay it flat to go back to full screen.")
                    }
                }

                Section {
                    Toggle(isOn: $tvSendBox) {
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Type Then Send")
                                Text("A box to type or dictate in, sent in one go").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            SettingsIcon(symbol: "text.bubble.fill", color: .green)
                        }
                    }
                    Toggle(isOn: $tvPointer) {
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Easy-to-See Pointer")
                                Text("Bigger, glows as it moves, hides when still").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            SettingsIcon(symbol: "cursorarrow.rays", color: .orange)
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label { Text("Shrink Picture") } icon: { SettingsIcon(symbol: "arrow.down.right.and.arrow.up.left", color: .indigo) }
                            Spacer()
                            Text(tvShrink < 0.005 ? "Off" : "\(Int((tvShrink * 100).rounded()))%")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $tvShrink, in: 0...0.1, step: 0.01) {
                            Text("Shrink Picture")
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("TV")
                } footer: {
                    Text("For when your PC is on a TV through AirPlay Screen Mirroring or an adapter. If the TV cuts off the edges of the picture, like the taskbar, shrink it until everything fits.")
                }

                Section {
                    Toggle(isOn: $autoPictureInPicture) {
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Picture in Picture")
                                Text("Start when you leave the app").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            SettingsIcon(symbol: "pip.fill", color: .blue)
                        }
                    }
                } header: {
                    Text("Multitasking")
                } footer: {
                    Text("Your PC keeps playing in a floating window and stays connected while you use other apps. Connect a monitor or TV and your PC fills it, with this iPhone as the keyboard and trackpad.")
                }

                Section {
                    NavigationLink(value: Route.pcGuide) {
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Set Up a PC")
                                Text("Install TightVNC and add your PC").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            SettingsIcon(symbol: "desktopcomputer", color: .orange)
                        }
                    }
                    NavigationLink(value: Route.awayGuide) {
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Connect From Anywhere")
                                Text("Reach your PC away from home").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            SettingsIcon(symbol: "globe", color: .indigo)
                        }
                    }
                } header: {
                    Text("Guides")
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
            .navigationDestination(for: Route.self) { route in
                Group {
                    switch route {
                    case .pcGuide:
                        PCSetupGuideView { action in
                            if let action { onGuideAction(action) } else { path.removeAll() }
                        }
                    case .awayGuide:
                        AwayGuideView(target: .store(nil)) { path.removeAll() }
                    }
                }
                .navigationBarBackButtonHidden(true)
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
}
