import SwiftUI

struct ScanView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var scanner = NetworkScanner()
    var onPick: (DiscoveredHost) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if scanner.isScanning {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView(value: scanner.progress)
                            Text(scanner.status).font(.footnote).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    } else if !scanner.status.isEmpty {
                        Text(scanner.status).font(.footnote).foregroundStyle(.secondary)
                    }
                }

                Section("VNC Servers") {
                    if scanner.results.isEmpty {
                        Text(scanner.isScanning ? "Looking…" : "None found yet.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(scanner.results) { found in
                        Button {
                            onPick(found)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "desktopcomputer")
                                    .font(.title3)
                                    .foregroundStyle(.tint)
                                    .frame(width: 32)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(found.name).font(.body.weight(.medium)).foregroundStyle(.primary)
                                    Text("\(found.address):\(found.port) · \(found.detail)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "plus.circle.fill").foregroundStyle(.tint)
                            }
                        }
                    }
                }

                Section {
                    Label("Make sure the VNC server is running on the PC.", systemImage: "1.circle")
                    Label("Allow the server through Windows Firewall on Private networks (TCP 5900).", systemImage: "2.circle")
                    Label("Your iPhone must be on the same Wi-Fi network.", systemImage: "3.circle")
                } header: {
                    Text("Not seeing your PC?")
                }
                .font(.footnote)
            }
            .navigationTitle("Scan Network")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Rescan") { scanner.start() }
                        .disabled(scanner.isScanning)
                }
            }
            .onAppear { scanner.start() }
            .onDisappear { scanner.stop() }
        }
    }
}
