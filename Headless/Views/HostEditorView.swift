import SwiftUI

struct HostEditorView: View {
    @Environment(HostStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var host: Host
    @State private var addressText: String
    @State private var portText: String
    @State private var password: String
    @State private var awayText: String
    @State private var showAwayGuide = false
    let isNew: Bool

    init(host: Host, isNew: Bool) {
        self.isNew = isNew
        _host = State(initialValue: host)
        _addressText = State(initialValue: host.address)
        _portText = State(initialValue: String(host.port))
        _password = State(initialValue: Keychain.password(for: host.id) ?? "")
        _awayText = State(initialValue: host.hasAwayAddress ? host.awayEndpointDescription : "")
    }

    private var canSave: Bool {
        !addressText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name (optional)", text: $host.name)
                    TextField("IP address or host name", text: $addressText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Port", text: $portText)
                        .keyboardType(.numberPad)
                    Picker("Type", selection: $host.kind) {
                        Text("PC").tag(ComputerKind.pc)
                        Text("Mac").tag(ComputerKind.mac)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Computer")
                }

                Section {
                    TileAppearancePicker(color: Binding(get: { host.tile }, set: { host.tileColor = $0 }),
                                         symbol: Binding(get: { host.symbol }, set: { host.tileSymbol = $0 }))
                } header: {
                    Text("Look")
                } footer: {
                    Text("A colour and icon to tell your computers apart at a glance.")
                } footer: {
                    Text("VNC servers listen on port 5900 by default. You can also type an address like 192.168.1.20:5901.")
                }

                Section {
                    TextField("Public IP and port", text: $awayText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        showAwayGuide = true
                    } label: {
                        Label("Set Up Step by Step", systemImage: "globe")
                    }
                } header: {
                    Text("Away From Home")
                } footer: {
                    Text("Optional. Headless tries the home address first, then this one, like 203.0.113.7:49152.")
                }

                Section {
                    TextField("MAC address, like 3C:7C:3F:12:AB:CD", text: $host.macAddress)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                    if !host.macAddress.trimmingCharacters(in: .whitespaces).isEmpty, !host.canWake {
                        Label("That doesn\u{2019}t look like a MAC address.", systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("Wake on LAN")
                } footer: {
                    Text("Optional. Lets Headless turn on this PC when it\u{2019}s asleep. On the PC, open Command Prompt and type **getmac /v**, then copy the Physical Address of the adapter it\u{2019}s connected with (Ethernet works best).")
                }

                Section {
                    if host.isMac {
                        TextField("Mac user name", text: $host.username)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Mac password", text: $password)
                            .textContentType(.password)
                    } else {
                        SecureField("VNC password", text: $password)
                            .textContentType(.password)
                    }
                    Toggle("Remember password", isOn: $host.rememberPassword)
                } header: {
                    Text("Authentication")
                } footer: {
                    if host.isMac {
                        Text("The account you log in to this Mac with. On the Mac, turn on Screen Sharing in System Settings \u{2192} General \u{2192} Sharing. Nothing to install.")
                    } else {
                        Text("Saved in the iOS Keychain on this device only. Classic VNC passwords use at most 8 characters.")
                    }
                }

                Section {
                    Picker("Quality", selection: $host.quality) {
                        ForEach(StreamQuality.allCases) { q in
                            Text(q.title).tag(q)
                        }
                    }
                    Picker("Start in", selection: $host.inputMode) {
                        ForEach(InputMode.allCases) { mode in
                            Label(mode.title, systemImage: mode.symbol).tag(mode)
                        }
                    }
                    if !host.isMac {
                        Toggle("⌘ on hardware keyboards sends Ctrl", isOn: $host.commandSendsControl)
                    }
                } header: {
                    Text("Display & Input")
                } footer: {
                    Text(host.isMac
                         ? "Use Balanced or Low bandwidth when connecting away from home."
                         : "Use Balanced or Low bandwidth when connecting away from home. With ⌘ → Ctrl on, ⌘C / ⌘V work like Ctrl+C / Ctrl+V on Windows.")
                }
            }
            .sheet(isPresented: $showAwayGuide) {
                NavigationStack {
                    AwayGuideView(target: .editor(
                        name: host.name.isEmpty ? addressText : host.name,
                        homeAddress: Host.parseAddress(addressText).host,
                        homePort: Int(portText) ?? 5900,
                        onUse: { awayText = $0 }
                    )) { showAwayGuide = false }
                }
            }
            .navigationTitle(isNew ? "Add Computer" : "Edit Computer")
            .onAppear {
                if host.tileColor == nil { host.tileColor = store.nextTileColor(excluding: host.id) }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(!canSave)
                }
            }
        }
    }

    private func save() {
        let parsed = Host.parseAddress(addressText)
        host.address = parsed.host
        let port = parsed.port ?? Int(portText.trimmingCharacters(in: .whitespaces)) ?? 5900
        host.port = min(max(port, 1), 65535)
        host.name = host.name.trimmingCharacters(in: .whitespacesAndNewlines)
        host.username = host.username.trimmingCharacters(in: .whitespaces)
        if let mac = host.wakeMAC {
            host.macAddress = WakeOnLAN.format(mac)
        } else {
            host.macAddress = host.macAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let away = awayText.trimmingCharacters(in: .whitespacesAndNewlines)
        if away.isEmpty {
            host.awayAddress = ""
            host.awayPort = nil
        } else {
            let parsed = Host.parseAddress(away)
            host.awayAddress = parsed.host
            host.awayPort = parsed.port.map { min(max($0, 1), 65535) }
        }
        Keychain.setPassword(host.rememberPassword ? password : nil, for: host.id)
        store.upsert(host)
        dismiss()
    }
}

/// Colour swatches and icons for a computer's tile, with a live preview.
struct TileAppearancePicker: View {
    @Binding var color: TileColor
    @Binding var symbol: String

    var body: some View {
        VStack(spacing: 16) {
            ComputerTile(color: color, symbol: symbol, symbolSize: 32)
                .frame(width: 128, height: 80)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: color.stops[1].opacity(0.35), radius: 10, y: 4)
                .animation(.snappy, value: color)
                .padding(.top, 6)

            HStack(spacing: 0) {
                ForEach(TileColor.allCases) { option in
                    Button {
                        color = option
                    } label: {
                        Circle()
                            .fill(option.gradient)
                            .frame(width: 26, height: 26)
                            .padding(3)
                            .overlay(
                                Circle().strokeBorder(Color.primary.opacity(option == color ? 0.85 : 0), lineWidth: 2)
                            )
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.name)
                    .accessibilityAddTraits(option == color ? .isSelected : [])
                }
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 8), spacing: 8) {
                ForEach(TileSymbol.all, id: \.self) { option in
                    Button {
                        symbol = option
                    } label: {
                        Image(systemName: option)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(option == symbol ? Color.white : Color.primary.opacity(0.75))
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(option == symbol ? AnyShapeStyle(color.gradient) : AnyShapeStyle(Color(.tertiarySystemFill)))
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.replacingOccurrences(of: ".fill", with: "").replacingOccurrences(of: ".", with: " "))
                    .accessibilityAddTraits(option == symbol ? .isSelected : [])
                }
            }
            .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity)
    }
}
