import SwiftUI

struct SessionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State var model: SessionModel
    @State private var passwordInput = ""
    /// iPhone Duo hinge: true = partially open, false = closed/flat, nil = no hinge (or unknown).
    @State private var hingePartiallyOpen: Bool?

    var body: some View {
        GeometryReader { outer in
            let insets = outer.safeAreaInsets
            GeometryReader { geo in
                let fold = Self.fold(in: geo)
                let creaseIsHorizontal = fold.map { $0.frame.width > $0.frame.height } ?? (geo.size.height > geo.size.width)
                let laptopPose = (hingePartiallyOpen == true && creaseIsHorizontal)
                    || (hingePartiallyOpen == nil && fold?.isActive == true && creaseIsHorizontal)
                let split = Self.split(height: geo.size.height, crease: creaseIsHorizontal ? fold?.frame : nil)
                VStack(spacing: 0) {
                    screenArea(topInset: insets.top)
                        .frame(height: model.laptopMode ? split.top : geo.size.height)
                        .clipped()
                    if model.laptopMode {
                        Color.black.frame(height: split.gap)
                        DeckView(model: model, bottomInset: insets.bottom)
                            .frame(height: split.bottom)
                            .transition(.asymmetric(
                                insertion: .move(edge: .bottom).combined(with: .opacity),
                                removal: .move(edge: .bottom).combined(with: .opacity)
                            ))
                    }
                }
                .onAppear { model.applyLaptopPose(laptopPose) }
                .onChange(of: laptopPose) { _, inPose in model.applyLaptopPose(inPose) }
            }
            .ignoresSafeArea()
            .modifier(HingeObserver { hingePartiallyOpen = $0 })
        }
        .background(Color.black.ignoresSafeArea())
        .animation(.snappy, value: model.phase)
        .animation(.snappy, value: model.laptopMode)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        .preferredColorScheme(.dark)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            HapticEngine.shared.prepare()
            model.connect()
        }
        .sheet(isPresented: $model.showFiles) {
            FileBrowserView(service: model.files, computerName: model.host.displayName)
                .preferredColorScheme(nil)
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            model.close()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: model.enterBackground()
            case .active: model.enterForeground()
            default: break
            }
        }
        // iOS 27: lets the PC's screen appear on a connected monitor or TV.
        .background {
            ExternalDisplayRegistration()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        .alert(passwordTitle, isPresented: passwordPromptShown) {
            SecureField("Password", text: $passwordInput)
            Button("Connect") {
                let pw = passwordInput
                passwordInput = ""
                model.submitPassword(pw)
            }
            Button("Cancel", role: .cancel) { close() }
        } message: {
            Text(passwordMessage)
        }
    }

    /// iPhone Duo: the fold crease (active or not) in this view's coordinate space.
    private static func fold(in geo: GeometryProxy) -> (frame: CGRect, isActive: Bool)? {
        if #available(iOS 27.1, *) {
            guard let region = geo.reservedRegions(kind: .division, options: .includeInactive).first,
                  region.frame.width > 0 || region.frame.height > 0 else { return nil }
            return (region.frame, region.isActive)
        }
        return nil
    }

    /// Laptop-mode split: exactly at the crease on iPhone Duo, otherwise 50/50.
    private static func split(height: CGFloat, crease: CGRect?) -> (top: CGFloat, gap: CGFloat, bottom: CGFloat) {
        if let crease, crease.minY > 80, crease.maxY < height - 80 {
            let top = crease.minY.rounded(.down)
            let gap = (crease.maxY - top).rounded(.up)
            return (top, gap, max(0, height - top - gap))
        }
        let top = (height * 0.5).rounded()
        return (top, 0, height - top)
    }

    /// Remote desktop plus its floating toolbar and status overlays.
    private func screenArea(topInset: CGFloat) -> some View {
        ZStack(alignment: .top) {
            Color.black
            RemoteScreenRepresentable(model: model)
            if model.phase == .connected {
                SessionToolbar(model: model, onDisconnect: close)
                    .padding(.top, topInset + 4)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            statusOverlay
        }
        .overlay(alignment: .topLeading) {
            if model.showStats, model.phase == .connected {
                ConnectionStatsView(stats: model.stats)
                    .padding(.top, topInset + (model.toolbarCollapsed ? 40 : 52))
                    .padding(.leading, 12)
                    .onTapGesture { model.setShowStats(false) }
                    .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .topLeading)))
            }
        }
        .overlay(alignment: .bottom) {
            if model.externalDisplayActive, model.phase == .connected {
                Label("Showing on External Display", systemImage: "display")
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassCapsule()
                    .environment(\.colorScheme, .dark)
                    .padding(.bottom, 10)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.snappy, value: model.showStats)
        .animation(.snappy, value: model.externalDisplayActive)
    }

    private func close() {
        model.disconnect()
        dismiss()
    }

    // MARK: Password prompt

    private var passwordPromptShown: Binding<Bool> {
        Binding(
            get: { if case .needsPassword = model.phase { return true } else { return false } },
            set: { _ in }
        )
    }

    private var passwordTitle: String {
        "Password for \(model.host.displayName)"
    }

    private var passwordMessage: String {
        if case .needsPassword(let message?) = model.phase { return message }
        return "Enter the VNC password set in the server on that computer."
    }

    // MARK: Status overlay

    @ViewBuilder
    private var statusOverlay: some View {
        switch model.phase {
        case .connecting(let text):
            VStack(spacing: 18) {
                ComputerTile(symbolSize: 26)
                    .frame(width: 84, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .phaseAnimator([0.55, 1.0]) { tile, opacity in
                        tile.opacity(opacity)
                    } animation: { _ in .easeInOut(duration: 0.9) }
                VStack(spacing: 4) {
                    Text(model.host.displayName).font(.title3.weight(.semibold))
                    Text(text).font(.subheadline).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                Button("Cancel", role: .cancel, action: close)
                    .secondaryButtonStyle()
                    .controlSize(.large)
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 28)
            .frame(maxWidth: 340)
            .glassPanel(cornerRadius: 32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity.combined(with: .scale(scale: 0.96)))

        case .failed(let message):
            VStack(spacing: 16) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.orange)
                    .frame(width: 64, height: 64)
                    .background(.orange.opacity(0.15), in: Circle())
                VStack(spacing: 6) {
                    Text("Can\u{2019}t Reach \(model.host.displayName)")
                        .font(.title3.weight(.semibold))
                        .multilineTextAlignment(.center)
                    Text(message.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(12)
                        .minimumScaleFactor(0.8)
                }
                HStack(spacing: 12) {
                    Button("Close", action: close)
                        .secondaryButtonStyle()
                    Button("Try Again") { model.connect() }
                        .prominentButtonStyle()
                }
                .controlSize(.large)
                if model.host.canWake {
                    Button {
                        model.wakeAndConnect()
                    } label: {
                        Label("Wake PC and Connect", systemImage: "power")
                    }
                    .secondaryButtonStyle()
                    .controlSize(.large)
                }
            }
            .padding(28)
            .frame(maxWidth: 360)
            .glassPanel(cornerRadius: 32)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity.combined(with: .scale(scale: 0.96)))

        case .paused:
            ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)

        case .connected, .needsPassword:
            EmptyView()
        }
    }
}

// MARK: - iPhone Duo hinge

/// Reports whether an iPhone Duo is partially open (nil on devices without a hinge).
private struct HingeObserver: ViewModifier {
    var onChange: (Bool?) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.onHingeChange { _, context in
                guard let hinge = context.hinge else {
                    onChange(nil)
                    return
                }
                onChange(hinge.status == .partiallyOpen)
            }
        } else {
            content
        }
    }
}

// MARK: - UIKit bridge

struct RemoteScreenRepresentable: UIViewRepresentable {
    let model: SessionModel

    func makeUIView(context: Context) -> SessionCanvasView {
        let canvas = SessionCanvasView(session: model)
        model.attach(canvas: canvas)
        return canvas
    }

    func updateUIView(_ canvas: SessionCanvasView, context: Context) {
        canvas.input.mode = model.inputMode
        canvas.setKeyboardVisible(model.keyboardVisible)
    }
}

// MARK: - Toolbar

struct SessionToolbar: View {
    @Bindable var model: SessionModel
    var onDisconnect: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            if model.toolbarCollapsed {
                Button {
                    withAnimation(.snappy) { model.toolbarCollapsed = false }
                    Haptics.tap()
                } label: {
                    Image(systemName: "chevron.compact.down")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 64, height: 28)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Show toolbar")
            } else {
                barButton("xmark", label: "Disconnect", action: onDisconnect)
                divider
                if !model.laptopMode {
                    barButton(model.keyboardVisible ? "keyboard.chevron.compact.down" : "keyboard", label: "Keyboard") {
                        model.keyboardVisible.toggle()
                    }
                }
                Button {
                    model.setLaptopMode(!model.laptopMode)
                } label: {
                    icon("laptopcomputer")
                        .foregroundStyle(model.laptopMode ? Color.accentColor : Color.primary)
                }
                .accessibilityLabel("Laptop mode")
                zoomMenu
                barButton("folder", label: "Files") {
                    model.showFiles = true
                }
                specialKeysMenu
                moreMenu
                divider
                barButton("chevron.compact.up", label: "Hide toolbar") {
                    withAnimation(.snappy) { model.toolbarCollapsed = true }
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .glassCapsule()
        .foregroundStyle(.primary)
        .environment(\.colorScheme, .dark)
    }

    private var zoomMenu: some View {
        Menu {
            Button("Fit to Screen", systemImage: "arrow.down.right.and.arrow.up.left") { model.fitToScreen() }
            Toggle(isOn: Binding(get: { model.fillScreen }, set: { model.setFillScreen($0) })) {
                Label("Fill Screen", systemImage: "rectangle.expand.vertical")
            }
            Section("Zoom Around Pointer") {
                Button("150%") { model.setZoom(1.5) }
                Button("200%") { model.setZoom(2) }
                Button("300%") { model.setZoom(3) }
            }
        } label: {
            icon("plus.magnifyingglass")
        }
        .accessibilityLabel("Zoom")
    }

    private var specialKeysMenu: some View {
        Menu {
            Section {
                Button("Ctrl + Alt + Del") { model.sendCombo([KeySym.controlL, KeySym.altL, KeySym.delete]) }
                Button("Task Manager", systemImage: "chart.bar.doc.horizontal") { model.sendCombo([KeySym.controlL, KeySym.shiftL, KeySym.escape]) }
                Button("Start Menu", systemImage: "square.grid.2x2") { model.tapKey(KeySym.superL) }
                Button("Run\u{2026}", systemImage: "terminal") { model.sendCombo([KeySym.superL, UInt32(UInt8(ascii: "r"))]) }
            }
            Section {
                Button("Show Desktop", systemImage: "menubar.dock.rectangle") { model.sendCombo([KeySym.superL, UInt32(UInt8(ascii: "d"))]) }
                Button("Switch Apps", systemImage: "rectangle.on.rectangle") { model.sendCombo([KeySym.altL, KeySym.tab]) }
                Button("Close Window", systemImage: "xmark.rectangle") { model.sendCombo([KeySym.altL, KeySym.function(4)]) }
                Button("Print Screen", systemImage: "camera.viewfinder") { model.tapKey(KeySym.printScreen) }
                Button("Toggle HDR", systemImage: "sun.max") { model.sendCombo([KeySym.superL, KeySym.altL, UInt32(UInt8(ascii: "b"))]) }
            }
        } label: {
            icon("command")
        }
        .accessibilityLabel("Special keys")
    }

    private var moreMenu: some View {
        Menu {
            Picker(selection: $model.inputMode) {
                ForEach(InputMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.symbol).tag(mode)
                }
            } label: {
                Label("Input Mode", systemImage: model.inputMode.symbol)
            }
            .pickerStyle(.menu)
            if model.screens.count > 1 {
                Picker(selection: displaySelection) {
                    Text("All Displays").tag(-1)
                    ForEach(Array(model.screens.enumerated()), id: \.offset) { index, screen in
                        Text("Display \(index + 1)  (\(screen.width)\u{00D7}\(screen.height))").tag(index)
                    }
                } label: {
                    Label("Display", systemImage: "display.2")
                }
                .pickerStyle(.menu)
            }
            Section {
                if PictureInPicture.isSupported {
                    Button("Picture in Picture", systemImage: "pip.enter") { model.startPictureInPicture() }
                }
                Toggle(isOn: Binding(get: { model.showStats }, set: { model.setShowStats($0) })) {
                    Label("Connection Stats", systemImage: "gauge.with.dots.needle.33percent")
                }
            }
            Section("Clipboard") {
                Button("Send iPhone Clipboard to PC", systemImage: "arrow.up.doc.on.clipboard") {
                    model.sendClipboardToRemote()
                }
                Button("Type Clipboard as Keystrokes", systemImage: "keyboard.badge.ellipsis") {
                    model.typeClipboard()
                }
            }
        } label: {
            icon("ellipsis")
        }
        .accessibilityLabel("More")
    }

    private var displaySelection: Binding<Int> {
        Binding(
            get: { model.selectedScreen ?? -1 },
            set: { model.selectScreen($0 < 0 ? nil : $0) }
        )
    }

    private var divider: some View {
        Capsule().fill(.primary.opacity(0.18)).frame(width: 1, height: 18).padding(.horizontal, 3)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 16, weight: .medium))
            .frame(width: 38, height: 36)
            .contentShape(Rectangle())
    }

    private func barButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { icon(symbol) }
            .accessibilityLabel(label)
    }
}

// MARK: - Connection stats

struct ConnectionStatsView: View {
    let stats: ConnectionStats?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Connection")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 2)
            row("Latency", stats.map { s in s.latencyMs.map { "\(Int($0.rounded())) ms" } ?? "Measuring\u{2026}" } ?? "\u{2014}")
            row("Frame Rate", stats.map { "\(Int($0.framesPerSecond.rounded())) fps" } ?? "\u{2014}")
            row("Download", stats.map { Self.rate($0.downloadRate) } ?? "\u{2014}")
            row("Upload", stats.map { Self.rate($0.uploadRate) } ?? "\u{2014}")
            row("Data Used", stats.map { ByteCountFormatter.string(fromByteCount: Int64($0.totalReceived), countStyle: .file) } ?? "\u{2014}")
            row("Resolution", stats?.resolution ?? "\u{2014}")
            row("Encoding", stats?.encoding ?? "\u{2014}")
            row("Route", stats?.route ?? "\u{2014}")
            if let network = stats?.network, !network.isEmpty {
                Text(network)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.top, 2)
            }
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 228, alignment: .leading)
        .glassPanel(cornerRadius: 20)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Double-tap to hide")
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).fontWeight(.medium)
        }
    }

    /// Bytes per second as megabits or kilobits per second.
    static func rate(_ bytesPerSecond: Double) -> String {
        let bits = bytesPerSecond * 8
        if bits >= 1_000_000 { return String(format: "%.1f Mbps", bits / 1_000_000) }
        return String(format: "%.0f kbps", bits / 1_000)
    }
}
