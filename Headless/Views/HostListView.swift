import SwiftUI

struct HostListView: View {
    @Environment(HostStore.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var editing: Host?
    @State private var showScan = false
    @State private var showSettings = false
    @State private var session: SessionModel?
    @State private var pendingDelete: Host?
    @State private var hostFromScan: Host?
    @State private var showPCGuide = false
    @State private var pcGuideIsWelcome = false
    @State private var awayGuideHost: Host?
    @State private var pendingAction: GuideAction?
    @State private var router = AppRouter.shared
    @State private var toast: String?
    @AppStorage("hasSeenWelcome") private var hasSeenWelcome = false

    var body: some View {
        NavigationStack {
            Group {
                if store.hosts.isEmpty {
                    emptyState
                } else {
                    grid
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Computers")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                        .keyboardShortcut(",", modifiers: .command)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Add Computer", systemImage: "plus") { editing = Host() }
                            .keyboardShortcut("n", modifiers: .command)
                        Button("Scan Network", systemImage: "dot.radiowaves.left.and.right") { showScan = true }
                            .keyboardShortcut("f", modifiers: .command)
                        Section {
                            Button("Set Up a PC", systemImage: "questionmark.circle") { openPCGuide() }
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add")
                }
            }
            .sheet(item: $editing) { host in
                HostEditorView(host: host, isNew: store.host(id: host.id) == nil)
            }
            .sheet(isPresented: $showScan, onDismiss: {
                if let h = hostFromScan {
                    hostFromScan = nil
                    editing = h
                }
            }) {
                ScanView { found in
                    hostFromScan = Host(name: found.name, address: found.address, port: found.port)
                    showScan = false
                }
            }
            .sheet(isPresented: $showSettings, onDismiss: runPendingAction) {
                SettingsView { action in
                    pendingAction = action
                    showSettings = false
                }
            }
            .sheet(isPresented: $showPCGuide, onDismiss: runPendingAction) {
                NavigationStack {
                    PCSetupGuideView(isWelcome: pcGuideIsWelcome) { action in
                        pendingAction = action
                        showPCGuide = false
                    }
                }
                .interactiveDismissDisabled(pcGuideIsWelcome)
            }
            .sheet(item: $awayGuideHost) { host in
                NavigationStack {
                    AwayGuideView(target: .store(host.id)) { awayGuideHost = nil }
                }
            }
            .onAppear {
                if store.hosts.isEmpty, !hasSeenWelcome {
                    hasSeenWelcome = true
                    pcGuideIsWelcome = true
                    showPCGuide = true
                }
                openRequestedComputer()
            }
            .onChange(of: router.pendingConnect) { _, _ in openRequestedComputer() }
            .overlay(alignment: .bottom) {
                if let toast {
                    Label(toast, systemImage: "power")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassCapsule()
                        .padding(.bottom, 24)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: toast)
            .fullScreenCover(item: $session) { model in
                SessionView(model: model)
            }
            .confirmationDialog(
                "Delete \(pendingDelete?.displayName ?? "computer")?",
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    if let h = pendingDelete { store.delete(h) }
                    pendingDelete = nil
                }
            } message: {
                Text("Its saved password is removed too.")
            }
        }
    }

    private func openPCGuide() {
        pcGuideIsWelcome = false
        showPCGuide = true
    }

    private func runPendingAction() {
        guard let action = pendingAction else { return }
        pendingAction = nil
        switch action {
        case .scan: showScan = true
        case .addManually: editing = Host()
        }
    }

    /// Siri or Shortcuts asked to open a computer.
    private func openRequestedComputer() {
        guard let id = router.pendingConnect else { return }
        router.pendingConnect = nil
        guard let host = store.host(id: id) else { return }
        if session?.host.id == id { return }
        editing = nil
        showScan = false
        showSettings = false
        showPCGuide = false
        awayGuideHost = nil
        if session != nil {
            session = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { connect(host) }
        } else {
            connect(host)
        }
    }

    private func wake(_ host: Host) {
        Task {
            let sent = await WakeOnLAN.wake(host)
            if sent { Haptics.success() } else { Haptics.warning() }
            toast = sent ? "Wake signal sent to \(host.displayName)" : "Couldn\u{2019}t send the wake signal"
            try? await Task.sleep(for: .seconds(2.5))
            toast = nil
        }
    }

    private func connect(_ host: Host, chooseApp: Bool = false) {
        let store = self.store
        let model = SessionModel(
            host: host,
            persist: true,
            onConnected: { username, isMac in store.markConnected(host.id, username: username, isMac: isMac) }
        )
        model.forceAppPicker = chooseApp
        model.onExternalAddress = { store.setExternalAddress(host.id, $0) }
        session = model
    }

    private var grid: some View {
        ScrollView {
            // iPad: bigger cards and roomier spacing, and the grid doesn't sprawl across a huge screen.
            let regular = sizeClass == .regular
            LazyVGrid(columns: [GridItem(.adaptive(minimum: regular ? 220 : 158, maximum: regular ? 320 : 300),
                                         spacing: regular ? 20 : 14)],
                      spacing: regular ? 20 : 14) {
                ForEach(store.sortedHosts) { host in
                    Button { connect(host) } label: {
                        HostCard(host: host)
                    }
                    .buttonStyle(PressableCardStyle())
                    .hoverEffect(.lift)
                    .contextMenu {
                        Button("Connect", systemImage: "play.fill") { connect(host) }
                        if host.usesSunshine {
                            Button("Open App\u{2026}", systemImage: "square.grid.2x2") { connect(host, chooseApp: true) }
                        }
                        if host.canWake {
                            Button("Wake", systemImage: "power") { wake(host) }
                        }
                        Button("Edit", systemImage: "pencil") { editing = host }
                        Button("Duplicate", systemImage: "plus.square.on.square") { store.duplicate(host) }
                        Button("Connect From Anywhere", systemImage: "globe") { awayGuideHost = host }
                        Divider()
                        Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = host }
                    }
                }
            }
            .frame(maxWidth: 1180)
            .padding(.horizontal, regular ? 24 : 16)
            .padding(.top, regular ? 12 : 4)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label {
                Text("Add Your First PC")
            } icon: {
                ComputerTile(symbolSize: 34)
                    .frame(width: 96, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        } description: {
            Text("Headless connects to Windows PCs running TightVNC. The setup guide walks you through it in about five minutes.")
        } actions: {
            Button {
                openPCGuide()
            } label: {
                Text("Set Up My PC")
                    .fontWeight(.semibold)
                    .padding(.horizontal, 6)
            }
            .prominentButtonStyle()
            .controlSize(.large)
            HStack(spacing: 10) {
                Button("Scan Network") { showScan = true }
                Button("Add Manually") { editing = Host() }
            }
            .secondaryButtonStyle()
        }
    }
}

struct HostCard: View {
    let host: Host

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ComputerTile(color: host.tile, symbol: host.symbol)
                .aspectRatio(16.0 / 10.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(host.displayName)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(host.endpointDescription)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if host.hasAwayAddress {
                        Image(systemName: "globe")
                            .imageScale(.small)
                            .accessibilityLabel("Reachable away from home")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Text(lastUsed)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 4)
        }
        .padding(8)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.06), radius: 10, y: 4)
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var lastUsed: String {
        guard let date = host.lastConnected else { return "Never connected" }
        return "Used " + date.formatted(.relative(presentation: .named))
    }
}
