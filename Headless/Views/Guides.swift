import Network
import SwiftUI

// Step-by-step guides: setting up a Windows PC, and connecting from away from home.

// MARK: - Building blocks

/// A guide page: icon, title, subtitle, then content.
struct GuidePage<Icon: View, Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var icon: Icon
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                icon
                VStack(alignment: .leading, spacing: 8) {
                    Text(title)
                        .font(.largeTitle.bold())
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                content
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

extension GuidePage where Icon == GuideIcon {
    init(symbol: String, tint: Color, title: String, subtitle: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.icon = GuideIcon(symbol: symbol, tint: tint)
        self.content = content()
    }
}

struct GuideIcon: View {
    let symbol: String
    let tint: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 30, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 64, height: 64)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: tint.opacity(0.35), radius: 10, y: 4)
    }
}

/// Numbered instructions in a card. Items support **bold** Markdown.
struct NumberedSteps: View {
    let items: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("\(index + 1)")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 26, height: 26)
                        .background(Color.accentColor.opacity(0.15), in: Circle())
                    Text(LocalizedStringKey(item))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct GuideNote: View {
    let symbol: String
    let tint: Color
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 22)
            Text(LocalizedStringKey(text))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Back / Continue controls with page dots.
struct GuideControls: View {
    let count: Int
    @Binding var page: Int
    var showsContinue = true

    var body: some View {
        HStack {
            Button {
                withAnimation(.snappy) { page = max(0, page - 1) }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 22, height: 22)
            }
            .secondaryButtonStyle()
            .controlSize(.large)
            .opacity(page > 0 ? 1 : 0)
            .disabled(page == 0)
            .accessibilityLabel("Back")

            Spacer()
            HStack(spacing: 7) {
                ForEach(0..<count, id: \.self) { i in
                    Capsule()
                        .fill(i == page ? Color.accentColor : Color.secondary.opacity(0.3))
                        .frame(width: i == page ? 18 : 7, height: 7)
                }
            }
            .animation(.snappy, value: page)
            .accessibilityHidden(true)
            Spacer()

            Button {
                withAnimation(.snappy) { page = min(count - 1, page + 1) }
                Haptics.tap()
            } label: {
                Text("Continue").fontWeight(.semibold).padding(.horizontal, 6)
            }
            .prominentButtonStyle()
            .controlSize(.large)
            .opacity(showsContinue && page < count - 1 ? 1 : 0)
            .disabled(!showsContinue || page >= count - 1)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }
}

// MARK: - PC setup

/// What to do after a guide closes.
enum GuideAction: Equatable {
    case scan
    case addManually
}

struct PCSetupGuideView: View {
    /// First launch: the first page is a welcome.
    var isWelcome = false
    var onFinish: (GuideAction?) -> Void

    @State private var page = 0
    private let pageCount = 6
    private static let downloadURL = URL(string: "https://www.tightvnc.com/download/")!

    var body: some View {
        TabView(selection: $page) {
            intro.tag(0)
            install.tag(1)
            password.tag(2)
            reachable.tag(3)
            find.tag(4)
            add.tag(5)
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            GuideControls(count: pageCount, page: $page)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(isWelcome ? "Skip" : "Close") { onFinish(nil) }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private var intro: some View {
        Group {
            if isWelcome {
                GuidePage(title: "Welcome to Headless",
                          subtitle: "Control your Windows PC or Mac from your iPhone.") {
                    ComputerTile(symbolSize: 30)
                        .frame(width: 96, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .shadow(color: Palette.embers.opacity(0.35), radius: 12, y: 5)
                } content: {
                    VStack(alignment: .leading, spacing: 20) {
                        feature("cursorarrow.rays", .blue, "Your PC, in Your Pocket",
                                "A trackpad, a full PC keyboard and every Windows shortcut.")
                        feature("laptopcomputer", .orange, "Laptop Mode",
                                "Half-fold iPhone Duo for a screen on top and a keyboard below.")
                        feature("folder.fill", .teal, "Files Both Ways",
                                "Move photos and files between your iPhone and PC.")
                        feature("globe", .indigo, "Home or Away",
                                "Connect on your Wi-Fi, or from anywhere once your router is set up.")
                    }
                    skipAhead
                    macNote
                }
            } else {
                GuidePage(symbol: "desktopcomputer", tint: .orange, title: "Set Up Your PC",
                          subtitle: "Headless connects through TightVNC, a free app that shares the PC\u{2019}s screen. You\u{2019}ll do these steps on the PC, and it takes about five minutes.") {
                    skipAhead
                    macNote
                }
            }
        }
    }

    private var macNote: some View {
        GuideNote(symbol: "apple.logo", tint: .gray,
                  text: "Using a Mac? There\u{2019}s nothing to install. On the Mac, turn on **Screen Sharing** in System Settings \u{2192} General \u{2192} Sharing. Then add the Mac in Headless and sign in with the user name and password you log in to it with.")
    }

    private var skipAhead: some View {
        Button {
            withAnimation(.snappy) { page = pageCount - 1 }
        } label: {
            Text("Already using TightVNC? Skip ahead")
                .font(.subheadline.weight(.medium))
        }
        .padding(.top, 4)
    }

    private var install: some View {
        GuidePage(symbol: "arrow.down.circle.fill", tint: .blue, title: "Install TightVNC",
                  subtitle: "TightVNC runs quietly on the PC and lets Headless see and control it.") {
            NumberedSteps(items: [
                "On the PC, go to **tightvnc.com/download**.",
                "Download the **64-bit installer for Windows** and run it.",
                "Accept the defaults. TightVNC Server then starts with Windows and runs in the background.",
            ])
            HStack(spacing: 12) {
                Button {
                    UIPasteboard.general.url = Self.downloadURL
                    Haptics.success()
                } label: {
                    Label("Copy Link", systemImage: "doc.on.doc")
                }
                .secondaryButtonStyle()
                ShareLink(item: Self.downloadURL) {
                    Label("Send Link", systemImage: "square.and.arrow.up")
                }
                .secondaryButtonStyle()
            }
            .controlSize(.large)
            GuideNote(symbol: "paperplane.fill", tint: .blue,
                      text: "Send the link to yourself by email or Messages to open it on the PC.")
        }
    }

    private var password: some View {
        GuidePage(symbol: "key.fill", tint: .yellow, title: "Set a Password",
                  subtitle: "This is the password Headless asks for when you connect.") {
            NumberedSteps(items: [
                "Open TightVNC Server\u{2019}s settings: right-click its icon by the clock and choose **Configuration**, or search Start for **TightVNC**.",
                "On the **Authentication** tab, turn on **Allow primary passwords** and set a password of **8 characters or fewer**.",
                "On TightVNC 4, also turn on **Legacy VNC Passwords**. That\u{2019}s the kind Headless uses.",
                "Click **Apply**.",
            ])
            GuideNote(symbol: "lock.fill", tint: .gray,
                      text: "Pick something random that you don\u{2019}t use anywhere else, especially if you\u{2019}ll connect from outside your home.")
        }
    }

    private var reachable: some View {
        GuidePage(symbol: "shield.lefthalf.filled", tint: .green, title: "Keep It Reachable",
                  subtitle: "Make sure Windows lets Headless in, and that the PC stays awake.") {
            NumberedSteps(items: [
                "Open **Windows Security** \u{2192} **Firewall & network protection** \u{2192} **Allow an app through firewall**.",
                "Make sure **TightVNC Server** is allowed on **Private** networks. Click **Change settings** first if the boxes are gray.",
                "In **Settings \u{2192} System \u{2192} Power**, set the PC to never sleep when plugged in.",
            ])
            GuideNote(symbol: "moon.zzz.fill", tint: .indigo,
                      text: "Headless can\u{2019}t reach a PC that\u{2019}s asleep or shut down.")
        }
    }

    private var find: some View {
        GuidePage(symbol: "magnifyingglass", tint: .teal, title: "Find Your PC",
                  subtitle: "Your iPhone needs to be on the same Wi-Fi as the PC. Headless can scan for it on the next step, or you can look up its address on the PC:") {
            NumberedSteps(items: [
                "Open **Settings \u{2192} Network & internet** and select your connection.",
                "Look for **IPv4 address**, something like **192.168.1.25**.",
            ])
            GuideNote(symbol: "info.circle.fill", tint: .teal,
                      text: "TightVNC listens on port 5900, the standard VNC port. You don\u{2019}t need to type it.")
        }
    }

    private var add: some View {
        GuidePage(symbol: "checkmark.circle.fill", tint: .green, title: "Add Your PC",
                  subtitle: "You\u{2019}re ready. Find the PC on your Wi-Fi, or type in its address.") {
            VStack(spacing: 12) {
                Button {
                    onFinish(.scan)
                } label: {
                    Label("Scan Network", systemImage: "dot.radiowaves.left.and.right")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                }
                .prominentButtonStyle()
                Button {
                    onFinish(.addManually)
                } label: {
                    Text("Enter Address").frame(maxWidth: .infinity)
                }
                .secondaryButtonStyle()
            }
            .controlSize(.large)
            GuideNote(symbol: "globe", tint: .indigo,
                      text: "Want to connect when you\u{2019}re away from home? Once it works on your Wi-Fi, open **Settings \u{2192} Connect From Anywhere**.")
        }
    }

    private func feature(_ symbol: String, _ tint: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(tint)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Away from home

/// Looks up the public IPv4 address the internet sees for the current network.
enum PublicIP {
    static func lookup() async throws -> String {
        let sources: [(URL, (String) -> String?)] = [
            (URL(string: "https://1.1.1.1/cdn-cgi/trace")!, { text in
                text.split(separator: "\n").first { $0.hasPrefix("ip=") }.map { String($0.dropFirst(3)) }
            }),
            (URL(string: "https://api.ipify.org")!, { text in
                text.trimmingCharacters(in: .whitespacesAndNewlines)
            }),
        ]
        for (url, parse) in sources {
            var request = URLRequest(url: url, timeoutInterval: 8)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            guard let response = try? await URLSession.shared.data(for: request) else { continue }
            if let ip = parse(String(decoding: response.0, as: UTF8.self)), isIPv4(ip) { return ip }
        }
        throw URLError(.cannotFindHost)
    }

    static func isIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { !$0.isEmpty && UInt8($0) != nil }
    }
}

struct AwayGuideView: View {
    /// Where the result goes: saved straight onto a PC, or handed back to the PC editor.
    enum Target {
        case store(UUID?)
        case editor(name: String, homeAddress: String, homePort: Int, onUse: (String) -> Void)
    }

    let target: Target
    var onClose: () -> Void

    @Environment(HostStore.self) private var store
    @State private var page = 0
    @State private var hostID: UUID?
    @State private var port = Int.random(in: 40000...59999)
    @State private var publicIP = ""
    @State private var lookup: LookupState = .idle
    @State private var saved = false
    private let pageCount = 5

    enum LookupState: Equatable {
        case idle, looking, notOnWiFi, failed, found
    }

    init(target: Target, onClose: @escaping () -> Void) {
        self.target = target
        self.onClose = onClose
        if case .store(let id) = target { _hostID = State(initialValue: id) }
    }

    private var host: Host? {
        guard case .store = target else { return nil }
        if let hostID, let h = store.host(id: hostID) { return h }
        return store.sortedHosts.first
    }

    private var pcName: String {
        switch target {
        case .store: return host?.displayName ?? "your PC"
        case .editor(let name, _, _, _): return name.isEmpty ? "this PC" : name
        }
    }

    private var homeAddress: String? {
        switch target {
        case .store: return host?.address
        case .editor(_, let address, _, _): return address.isEmpty ? nil : address
        }
    }

    private var internalPort: Int {
        switch target {
        case .store: return host?.port ?? 5900
        case .editor(_, _, let port, _): return port
        }
    }

    private var isStoreTarget: Bool {
        if case .store = target { return true }
        return false
    }

    private var awayAddress: String {
        let ip = publicIP.trimmingCharacters(in: .whitespaces)
        return ip.isEmpty ? "" : "\(ip):\(port)"
    }

    var body: some View {
        TabView(selection: $page) {
            overview.tag(0)
            reserve.tag(1)
            forward.tag(2)
            findIP.tag(3)
            finish.tag(4)
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            GuideControls(count: pageCount, page: $page)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(saved ? "Done" : "Close") { onClose() }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: loadExisting)
        .onChange(of: hostID) { _, _ in loadExisting() }
        .onChange(of: page) { _, newPage in
            if newPage == 3, publicIP.isEmpty, lookup == .idle { Task { await findPublicIP() } }
        }
    }

    // MARK: Pages

    private var overview: some View {
        GuidePage(symbol: "globe", tint: .indigo, title: "Connect From Anywhere",
                  subtitle: "Reach your PC over cellular or any Wi-Fi without installing anything else. You\u{2019}ll set your router to pass one connection through to the PC.") {
            if isStoreTarget {
                if store.hosts.isEmpty {
                    GuideNote(symbol: "exclamationmark.circle.fill", tint: .orange,
                              text: "Add your PC and make sure it connects at home first.")
                } else if store.hosts.count > 1 {
                    HStack {
                        Text("PC").font(.headline)
                        Spacer()
                        Picker("PC", selection: Binding(get: { host?.id }, set: { hostID = $0 })) {
                            ForEach(store.sortedHosts) { h in
                                Text(h.displayName).tag(Optional(h.id))
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            NumberedSteps(items: [
                "Make sure Headless already connects to **\(pcName)** at home.",
                "Have your router\u{2019}s app or settings page handy.",
            ])
            GuideNote(symbol: "exclamationmark.shield.fill", tint: .orange,
                      text: "VNC traffic isn\u{2019}t encrypted, and its password is 8 characters at most. Anyone who finds the port can try to guess it, so use a random password you don\u{2019}t use anywhere else.")
        }
    }

    private var reserve: some View {
        GuidePage(symbol: "pin.fill", tint: .red, title: "Give the PC a Fixed Address",
                  subtitle: "Routers can hand out a different address each time a PC restarts. Reserving one keeps the connection pointed at the right PC.") {
            if let homeAddress {
                valueRow(title: "\(pcName)\u{2019}s home address", value: homeAddress)
            }
            NumberedSteps(items: [
                "Open your router\u{2019}s app (like Google Home, Eero or Xfinity) or its settings page, often **192.168.1.1** or **192.168.0.1** in a browser.",
                "Find **DHCP reservation**. Some routers call it address reservation or static IP.",
                "Reserve the PC\u{2019}s current address\(homeAddress.map { ", **\($0)**" } ?? "").",
            ])
        }
    }

    private var forward: some View {
        GuidePage(symbol: "arrow.triangle.branch", tint: .blue, title: "Forward a Port",
                  subtitle: "This tells your router to send connections on one outside port to TightVNC on the PC.") {
            VStack(spacing: 6) {
                Text("Outside port").font(.subheadline).foregroundStyle(.secondary)
                Text(String(port))
                    .font(.system(size: 44, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                HStack(spacing: 12) {
                    Button {
                        UIPasteboard.general.string = String(port)
                        Haptics.success()
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                    Button {
                        withAnimation(.snappy) { port = Int.random(in: 40000...59999) }
                    } label: {
                        Label("New Number", systemImage: "arrow.clockwise")
                    }
                }
                .secondaryButtonStyle()
                .controlSize(.small)
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            NumberedSteps(items: [
                "In your router, find **Port forwarding**. In Google Home it\u{2019}s **Wi-Fi \u{2192} Settings \u{2192} Advanced networking \u{2192} Port management**.",
                "Add a rule for the PC: protocol **TCP**, outside (external) port **\(port)**, inside (internal) port **\(internalPort)**.",
                "Save it.",
            ])
            GuideNote(symbol: "eye.slash.fill", tint: .blue,
                      text: "An unusual outside port keeps most automated internet scans away from your PC.")
        }
    }

    private var findIP: some View {
        GuidePage(symbol: "network", tint: .teal, title: "Your Home\u{2019}s Address",
                  subtitle: "This is the address the internet sees for your home. Headless can look it up while you\u{2019}re on your home Wi-Fi.") {
            VStack(spacing: 14) {
                switch lookup {
                case .looking:
                    ProgressView("Looking it up\u{2026}")
                        .frame(maxWidth: .infinity, minHeight: 60)
                case .notOnWiFi:
                    Label("Connect to your home Wi-Fi to look it up, or enter the WAN IP shown in your router\u{2019}s app.",
                          systemImage: "wifi.slash")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                case .failed:
                    Label("Couldn\u{2019}t look it up. Enter the WAN IP shown in your router\u{2019}s app.",
                          systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                case .idle, .found:
                    EmptyView()
                }
                TextField("Public IP, like 203.0.113.7", text: $publicIP)
                    .font(.system(.title2, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .multilineTextAlignment(.center)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button {
                    Task { await findPublicIP() }
                } label: {
                    Label("Look Up Again", systemImage: "arrow.clockwise")
                }
                .secondaryButtonStyle()
                .controlSize(.small)
                .disabled(lookup == .looking)
            }
            .frame(maxWidth: .infinity)
            .padding(18)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            GuideNote(symbol: "exclamationmark.triangle.fill", tint: .orange,
                      text: "If your router\u{2019}s app shows a different WAN IP, or one starting with 10., 192.168. or 100.64\u{2013}100.127, your internet provider shares addresses between customers and port forwarding won\u{2019}t work. Ask them for a public IP.")
            GuideNote(symbol: "hand.raised.fill", tint: .gray,
                      text: "To find it, Headless asks Cloudflare which address your connection comes from.")
        }
    }

    private var finish: some View {
        GuidePage(symbol: saved ? "checkmark.circle.fill" : "square.and.arrow.down.fill",
                  tint: .green,
                  title: saved ? "You\u{2019}re Set" : "Save It",
                  subtitle: saved
                    ? "To test it, turn off Wi-Fi on your iPhone and connect. Headless tries your home address first, then switches to this one."
                    : "Headless will use this address whenever it can\u{2019}t reach \(pcName) at home.") {
            valueRow(title: "Away address", value: awayAddress.isEmpty ? "Enter your public IP first" : awayAddress)
            if !saved {
                Button {
                    save()
                } label: {
                    Text(saveTitle).fontWeight(.semibold).frame(maxWidth: .infinity)
                }
                .prominentButtonStyle()
                .controlSize(.large)
                .disabled(!canSave)
            }
            GuideNote(symbol: "arrow.triangle.2.circlepath", tint: .indigo,
                      text: "Your home\u{2019}s public address can change now and then. If connecting from away stops working, run this guide again to update it.")
        }
    }

    private func valueRow(title: String, value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .fontWeight(.semibold)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.subheadline)
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: Actions

    private var saveTitle: String {
        if case .editor = target { return "Use This Address" }
        return "Save to \(pcName)"
    }

    private var canSave: Bool {
        guard PublicIP.isIPv4(publicIP.trimmingCharacters(in: .whitespaces)) else { return false }
        if case .store = target { return host != nil }
        return true
    }

    private func loadExisting() {
        guard case .store = target, let host, host.hasAwayAddress else { return }
        publicIP = host.awayAddress
        if let p = host.awayPort { port = p }
    }

    private func findPublicIP() async {
        lookup = .looking
        let onWiFi = await Task.detached { NWByteStream.isOnLocalNetwork() }.value
        guard onWiFi else {
            lookup = .notOnWiFi
            return
        }
        do {
            publicIP = try await PublicIP.lookup()
            lookup = .found
        } catch {
            lookup = .failed
        }
    }

    private func save() {
        let ip = publicIP.trimmingCharacters(in: .whitespaces)
        switch target {
        case .editor(_, _, _, let onUse):
            onUse("\(ip):\(port)")
            Haptics.success()
            onClose()
        case .store:
            guard var h = host else { return }
            h.awayAddress = ip
            h.awayPort = port
            store.upsert(h)
            Haptics.success()
            withAnimation(.snappy) { saved = true }
        }
    }
}
