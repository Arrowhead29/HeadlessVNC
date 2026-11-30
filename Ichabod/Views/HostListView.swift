import SwiftUI

struct HostListView: View {
    @Environment(HostStore.self) private var store
    @State private var editing: Host?
    @State private var showScan = false
    @State private var showSettings = false
    @State private var session: SessionModel?
    @State private var pendingDelete: Host?
    @State private var hostFromScan: Host?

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
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Add Computer", systemImage: "plus") { editing = Host() }
                        Button("Scan Network", systemImage: "dot.radiowaves.left.and.right") { showScan = true }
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
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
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

    private func connect(_ host: Host) {
        let store = self.store
        session = SessionModel(
            host: host,
            persist: true,
            onConnected: { store.markConnected(host.id) }
        )
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 158, maximum: 300), spacing: 14)], spacing: 14) {
                ForEach(store.sortedHosts) { host in
                    Button { connect(host) } label: {
                        HostCard(host: host)
                    }
                    .buttonStyle(PressableCardStyle())
                    .contextMenu {
                        Button("Connect", systemImage: "play.fill") { connect(host) }
                        Button("Edit", systemImage: "pencil") { editing = host }
                        Button("Duplicate", systemImage: "plus.square.on.square") { store.duplicate(host) }
                        Divider()
                        Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = host }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 32)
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
            Text("Ichabod connects to Windows PCs running TightVNC. Scan your Wi-Fi to find one, or add it by its IP address.")
        } actions: {
            Button {
                showScan = true
            } label: {
                Label("Scan Network", systemImage: "dot.radiowaves.left.and.right")
                    .padding(.horizontal, 6)
            }
            .prominentButtonStyle()
            .controlSize(.large)
            Button("Add Manually") { editing = Host() }
                .secondaryButtonStyle()
        }
    }
}

struct HostCard: View {
    let host: Host

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ComputerTile()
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
