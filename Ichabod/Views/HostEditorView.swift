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
                } header: {
                    Text("Computer")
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
                    Text("Optional. Ichabod tries the home address first, then this one, like 203.0.113.7:49152.")
                }

                Section {
                    SecureField("VNC password", text: $password)
                        .textContentType(.password)
                    Toggle("Remember password", isOn: $host.rememberPassword)
                } header: {
                    Text("Authentication")
                } footer: {
                    Text("Saved in the iOS Keychain on this device only. Classic VNC passwords use at most 8 characters.")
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
                    Toggle("⌘ on hardware keyboards sends Ctrl", isOn: $host.commandSendsControl)
                } header: {
                    Text("Display & Input")
                } footer: {
                    Text("Use Balanced or Low bandwidth when connecting away from home. With ⌘ → Ctrl on, ⌘C / ⌘V work like Ctrl+C / Ctrl+V on Windows.")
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
