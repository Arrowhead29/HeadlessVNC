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
    @State private var sunshinePortText: String
    @State private var paired: Bool
    @State private var confirmForget = false
    let isNew: Bool

    init(host: Host, isNew: Bool) {
        self.isNew = isNew
        _host = State(initialValue: host)
        _addressText = State(initialValue: host.address)
        _portText = State(initialValue: String(host.port))
        _password = State(initialValue: Keychain.password(for: host.id) ?? "")
        _awayText = State(initialValue: host.hasAwayAddress
                          ? (host.usesSunshine ? host.awayAddress : host.awayEndpointDescription) : "")
        _sunshinePortText = State(initialValue: String(host.sunshinePort))
        _paired = State(initialValue: SunshinePairings.isPaired(host.id))
    }

    private var automaticBitrateText: String {
        let size = host.streamResolution.size
        let kbps = SunshineClient.automaticBitrate(width: size.width, height: size.height, fps: host.streamFPS)
        return "\(Int((Double(kbps) / 1000).rounded())) Mbps"
    }

    private var canSave: Bool {
        !addressText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Connect With", selection: $host.connection) {
                        ForEach(ConnectionMethod.allCases) { method in
                            Text(method.title).tag(method)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Connect With")
                } footer: {
                    Text(host.usesSunshine
                         ? "Sunshine streams the PC like a video, with sound \u{2014} smooth enough for games. Needs Sunshine installed on the PC."
                         : "VNC works with TightVNC on a PC, or Screen Sharing on a Mac. Best for working on the desktop.")
                }

                Section {
                    TextField("Name (optional)", text: $host.name)
                    TextField("IP address or host name", text: $addressText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if host.usesSunshine {
                        TextField("Port", text: $sunshinePortText)
                            .keyboardType(.numberPad)
                    } else {
                        TextField("Port", text: $portText)
                            .keyboardType(.numberPad)
                    }
                    Picker("Type", selection: $host.kind) {
                        Text("PC").tag(ComputerKind.pc)
                        Text("Mac").tag(ComputerKind.mac)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Computer")
                } footer: {
                    Text(host.usesSunshine
                         ? "Sunshine uses port 47989 unless you changed it in Sunshine\u{2019}s settings."
                         : "VNC servers listen on port 5900 by default. You can also type an address like 192.168.1.20:5901.")
                }

                Section {
                    TileAppearancePicker(color: Binding(get: { host.tile }, set: { host.tileColor = $0 }),
                                         symbol: Binding(get: { host.symbol }, set: { host.tileSymbol = $0 }))
                } header: {
                    Text("Look")
                } footer: {
                    Text("A color and icon to tell your computers apart at a glance.")
                }

                Section {
                    TextField(host.usesSunshine ? "Away address" : "Public IP and port", text: $awayText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !host.usesSunshine {
                        Button {
                            showAwayGuide = true
                        } label: {
                            Label("Set Up Step by Step", systemImage: "globe")
                        }
                    }
                } header: {
                    Text("Away From Home")
                } footer: {
                    Text(host.usesSunshine
                         ? (host.sunshineExternalAddress.map {
                             "Optional. Headless already found your home\u{2019}s internet address (\($0)) and tries it away from home, using your router\u{2019}s port forwarding. Type an address here only to use another one, like a Tailscale address."
                         } ?? "Optional. Connect once at home and Headless finds your home\u{2019}s internet address by itself (it needs Sunshine\u{2019}s ports forwarded on your router, as for Moonlight). Or type an address here, like a Tailscale address.")
                         : "Optional. Headless tries the home address first, then this one, like 203.0.113.7:49152.")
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

                if host.usesSunshine {
                    Section {
                        if paired {
                            Label("Paired", systemImage: "checkmark.seal.fill")
                                .foregroundStyle(.green)
                            Button("Forget Pairing", role: .destructive) { confirmForget = true }
                        } else {
                            Label("Not paired yet", systemImage: "link.badge.plus")
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("Pairing")
                    } footer: {
                        Text("The first time you connect, Headless shows a 4-digit PIN. On the PC, open Sunshine\u{2019}s web page (https://localhost:47990), choose PIN, and type it in. You only do this once.")
                    }
                    .confirmationDialog("Forget pairing with this PC?", isPresented: $confirmForget, titleVisibility: .visible) {
                        Button("Forget Pairing", role: .destructive) {
                            SunshinePairings.setCertificate(nil, for: host.id)
                            paired = false
                        }
                    } message: {
                        Text("You\u{2019}ll get a new PIN to enter on the PC next time. To remove Headless from the PC too, delete it under Clients in Sunshine.")
                    }
                } else {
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
                }

                Section {
                    if host.usesSunshine {
                        Picker("Resolution", selection: $host.streamResolution) {
                            ForEach(StreamResolution.allCases) { r in
                                Text(r.title).tag(r)
                            }
                        }
                        Picker("Frame Rate", selection: $host.streamFPS) {
                            Text("30 fps").tag(30)
                            Text("60 fps").tag(60)
                            Text("120 fps").tag(120)
                        }
                        Picker("Bitrate", selection: $host.streamBitrate) {
                            Text("Automatic (\(automaticBitrateText))").tag(Int?.none)
                            ForEach([5, 10, 15, 20, 30, 40, 50, 80, 100, 150], id: \.self) { mbps in
                                Text("\(mbps) Mbps").tag(Int?.some(mbps * 1000))
                            }
                        }
                        Picker("Video", selection: $host.videoCodec) {
                            ForEach(VideoCodecChoice.allCases) { codec in
                                Text(codec.title).tag(codec)
                            }
                        }
                        Toggle("HDR", isOn: $host.hdr)
                            .disabled(host.videoCodec == .h264)
                    } else {
                        Picker("Quality", selection: $host.quality) {
                            ForEach(StreamQuality.allCases) { q in
                                Text(q.title).tag(q)
                            }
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
                    Text(host.usesSunshine ? "Stream & Input" : "Display & Input")
                } footer: {
                    if host.usesSunshine {
                        Text("1080p at 60 fps suits most screens and TVs. Higher settings need a strong Wi-Fi connection. HDR needs HDR turned on in the PC\u{2019}s Windows display settings, an HDR screen here, and HEVC.")
                    } else {
                        Text(host.isMac
                             ? "Use Balanced or Low bandwidth when connecting away from home."
                             : "Use Balanced or Low bandwidth when connecting away from home. With ⌘ → Ctrl on, ⌘C / ⌘V work like Ctrl+C / Ctrl+V on Windows.")
                    }
                }

                if host.usesSunshine {
                    Section {
                        Picker("Open", selection: $host.sunshineOpens) {
                            ForEach(SunshineAppChoice.allCases) { choice in
                                Text(choice.title).tag(choice)
                            }
                        }
                        Picker("Mouse", selection: $host.gameMouse) {
                            Text("Desktop").tag(false)
                            Text("Games").tag(true)
                        }
                        Toggle("Play Sound on the PC Too", isOn: $host.playAudioOnPC)
                        Toggle("Optimize Game Settings", isOn: $host.optimizeGameSettings)
                    } header: {
                        Text("Sunshine")
                    } footer: {
                        Text("**Open** picks what starts when you connect: the PC\u{2019}s desktop, or a list of the apps and games set up in Sunshine. **Games** mouse mode sends raw movement for games that take over the mouse, like shooters. Controllers, like a Razer Kishi, work automatically.")
                    }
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
        if host.usesSunshine {
            let parts = addressText.trimmingCharacters(in: .whitespaces).split(separator: ":")
            let typed = parts.count == 2 ? Int(parts[1]) : nil
            let port = typed ?? Int(sunshinePortText.trimmingCharacters(in: .whitespaces)) ?? Host.defaultSunshinePort
            host.sunshinePort = min(max(port, 1), 65535)
        } else {
            let port = parsed.port ?? Int(portText.trimmingCharacters(in: .whitespaces)) ?? 5900
            host.port = min(max(port, 1), 65535)
        }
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
            if !host.usesSunshine {
                host.awayPort = parsed.port.map { min(max($0, 1), 65535) }
            }
        }
        if !host.usesSunshine {
            Keychain.setPassword(host.rememberPassword ? password : nil, for: host.id)
        }
        store.upsert(host)
        dismiss()
    }
}

/// Color swatches and icons for a computer's tile, with a live preview.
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
