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
            .navigationTitle("Deskport")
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
                Text("Its saved password and thumbnail are removed too.")
            }
        }
    }

    private func connect(_ host: Host) {
        let store = self.store
        session = SessionModel(
            host: host,
            persist: true,
            onConnected: { store.markConnected(host.id) },
            onSnapshot: { image in
                ThumbnailStore.save(image, for: host.id)
                store.thumbnailVersion += 1
            }
        )
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 320), spacing: 16)], spacing: 22) {
                ForEach(store.sortedHosts) { host in
                    Button { connect(host) } label: {
                        HostCard(host: host)
                            .id("\(host.id)-\(store.thumbnailVersion)")
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Connect", systemImage: "play.fill") { connect(host) }
                        Button("Edit", systemImage: "pencil") { editing = host }
                        Button("Duplicate", systemImage: "plus.square.on.square") { store.duplicate(host) }
                        Divider()
                        Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = host }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Computers Yet", systemImage: "desktopcomputer")
        } description: {
            Text("Add a Windows PC running a VNC server (TightVNC or UltraVNC), or scan your network to find one.")
        } actions: {
            Button("Scan Network") { showScan = true }
                .buttonStyle(.borderedProminent)
            Button("Add Manually") { editing = Host() }
        }
    }
}

struct HostCard: View {
    let host: Host

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                if let image = ThumbnailStore.image(for: host.id) {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    LinearGradient(colors: [Color(red: 0.13, green: 0.20, blue: 0.34), Color(red: 0.05, green: 0.08, blue: 0.16)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
            .aspectRatio(16.0 / 10.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.15), radius: 6, y: 3)

            VStack(alignment: .leading, spacing: 2) {
                Text(host.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        if let date = host.lastConnected {
            return "\(host.endpointDescription) · \(date.formatted(.relative(presentation: .named)))"
        }
        return host.endpointDescription
    }
}
