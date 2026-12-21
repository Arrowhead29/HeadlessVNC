import SwiftUI

struct SessionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State var model: SessionModel
    @State private var passwordInput = ""
    @State private var usernameInput = ""
    /// iPhone Duo hinge: true = partially open, false = closed/flat, nil = no hinge (or unknown).
    @State private var hingePartiallyOpen: Bool?
    /// Where the controller-layout panel sits (moved out of the way of controls under it).
    @State private var editPanelAtBottom = false

    var body: some View {
        GeometryReader { outer in
            let insets = outer.safeAreaInsets
            GeometryReader { geo in
                let fold = Self.fold(in: geo)
                let creaseIsHorizontal = fold.map { $0.frame.width > $0.frame.height } ?? (geo.size.height > geo.size.width)
                let laptopPose = (hingePartiallyOpen == true && creaseIsHorizontal)
                    || (hingePartiallyOpen == nil && fold?.isActive == true && creaseIsHorizontal)
                let split = Self.split(height: geo.size.height, crease: creaseIsHorizontal ? fold?.frame : nil)
                // On a TV: the iPhone is just the keyboard and trackpad. Folded like a laptop, the
                // top half shows what's on the TV and the bottom half is the deck; otherwise a slim
                // header sits above a full-height deck.
                let onTV = !model.showsDesktopOnPhone
                // Playing on the TV with a controller: the whole iPhone is a quiet status panel, or
                // the on-screen controller.
                let gamepadTV = model.playsWithControllerOnTV || (onTV && model.onScreenGamepad)
                let tvSplit = onTV && laptopPose && fold != nil && !gamepadTV
                let topHeight = gamepadTV ? geo.size.height : onTV
                    ? (tvSplit ? split.top : insets.top + 100)
                    : (model.laptopMode ? split.top : geo.size.height)
                VStack(spacing: 0) {
                    screenArea(topInset: insets.top, onTV: onTV, roomy: tvSplit || gamepadTV)
                        .frame(height: topHeight)
                        .clipped()
                    if (onTV || model.laptopMode) && !gamepadTV {
                        if !onTV || tvSplit {
                            Color.black.frame(height: split.gap)
                        }
                        Group {
                            if model.onScreenGamepad && !onTV {
                                OnScreenGamepadRepresentable(model: model)
                            } else {
                                DeckView(model: model, bottomInset: insets.bottom)
                            }
                        }
                            .frame(height: max(0, geo.size.height - topHeight - (!onTV || tvSplit ? split.gap : 0)))
                            .transition(.asymmetric(
                                insertion: .move(edge: .bottom).combined(with: .opacity),
                                removal: .move(edge: .bottom).combined(with: .opacity)
                            ))
                    }
                }
                .overlay(alignment: .topLeading) {
                    if model.showStats, model.phase == .connected {
                        ConnectionStatsView(stats: model.stats)
                            .padding(.top, insets.top + (model.toolbarCollapsed ? 40 : 52))
                            .padding(.leading, 12)
                            .onTapGesture { model.setShowStats(false) }
                            .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .topLeading)))
                    }
                }
                .overlay(alignment: .top) {
                    DictationBanner(dictation: model.dictation)
                        .padding(.top, insets.top + (model.toolbarCollapsed ? 40 : 52))
                        .padding(.horizontal, 16)
                }
                .overlay(alignment: editPanelAtBottom ? .bottom : .top) {
                    if GamepadLayoutStore.shared.isEditing {
                        GamepadEditPanel(onDone: { model.finishCustomizingGamepad() }, atBottom: $editPanelAtBottom)
                            .padding(.horizontal, 16)
                            .padding(.top, insets.top + 8)
                            .padding(.bottom, insets.bottom + 8)
                            .transition(.opacity)
                    }
                }
                .animation(.snappy, value: model.dictation.state)
                .onAppear { model.applyLaptopPose(laptopPose) }
                .onChange(of: laptopPose) { _, inPose in model.applyLaptopPose(inPose) }
            }
            .ignoresSafeArea()
            .modifier(HingeObserver { hingePartiallyOpen = $0 })
        }
        .background(Color.black.ignoresSafeArea())
        .animation(.snappy, value: model.phase)
        .animation(.snappy, value: model.laptopMode)
        .animation(.snappy, value: model.showStats)
        .sheet(isPresented: $model.showTVHelp) {
            TVHelpView()
                .presentationDetents([.medium, .large])
                .preferredColorScheme(nil)
        }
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
        .onChange(of: model.requestClose) { _, shouldClose in
            if shouldClose { close() }
        }
        .onChange(of: model.asksForUsername) { _, asks in
            if asks, usernameInput.isEmpty { usernameInput = model.username }
        }
        .alert(passwordTitle, isPresented: passwordPromptShown) {
            if model.asksForUsername {
                TextField("User Name", text: $usernameInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            SecureField("Password", text: $passwordInput)
            Button("Connect") {
                let pw = passwordInput
                passwordInput = ""
                if model.asksForUsername {
                    model.submitCredentials(username: usernameInput, password: pw)
                } else {
                    model.submitPassword(pw)
                }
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

    /// Remote desktop plus its floating toolbar and status overlays. On a TV, the desktop stays
    /// in place (it handles the hardware keyboard) but is covered by what's-on-the-TV panel.
    private func screenArea(topInset: CGFloat, onTV: Bool, roomy: Bool) -> some View {
        ZStack(alignment: .top) {
            Color.black
            RemoteScreenRepresentable(model: model)
            if onTV && !model.onScreenGamepad {
                TVStatusPanel(name: model.externalDisplayName, computer: model.host.displayName, roomy: roomy,
                              topInset: topInset,
                              controller: model.playsWithControllerOnTV ? model.controllerName : nil,
                              onShowDeck: { model.showDeckOnTV() })
                    .transition(.opacity)
            }
            if model.phase == .connected {
                SessionToolbar(model: model, onDisconnect: close)
                    .padding(.top, topInset + 4)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            statusOverlay
        }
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
        model.asksForUsername ? "Sign In to \(model.host.displayName)" : "Password for \(model.host.displayName)"
    }

    private var passwordMessage: String {
        if case .needsPassword(let message?) = model.phase { return message }
        if model.asksForUsername { return "Use the user name and password you log in to this Mac with." }
        return "Enter the VNC password set in the server on that computer."
    }

    // MARK: Status overlay

    @ViewBuilder
    private var statusOverlay: some View {
        switch model.phase {
        case .connecting(let text):
            VStack(spacing: 18) {
                ComputerTile(color: model.host.tile, symbol: model.host.symbol, symbolSize: 26)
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

        case .choosingApp(let apps, let running):
            AppPickerView(model: model, apps: apps, running: running, onCancel: close)
                .padding(.horizontal, 16)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))

        case .pairing(let pin):
            PairingPINView(pin: pin, computerName: model.host.displayName, onCancel: close)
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
        // Over the desktop, or the whole iPhone on a TV; folded like a laptop it takes the bottom half instead.
        let onTV = !model.showsDesktopOnPhone
        canvas.setGamepad(visible: model.onScreenGamepad && model.phase == .connected && (onTV || !model.laptopMode),
                          dedicated: onTV)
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
                if model.showsDesktopOnPhone && !model.laptopMode {
                    barButton(model.keyboardVisible ? "keyboard.chevron.compact.down" : "keyboard", label: "Keyboard") {
                        model.keyboardVisible.toggle()
                    }
                } else {
                    // Laptop mode and TV: show or hide the deck's keyboard (the rest is trackpad).
                    barButton(model.deckKeyboardHidden ? "keyboard" : "keyboard.chevron.compact.down", label: "Keyboard") {
                        model.toggleDeckKeyboard()
                    }
                }
                PushToTalkButton(model: model)
                if model.host.usesSunshine {
                    Button {
                        model.setOnScreenGamepad(!model.onScreenGamepad)
                    } label: {
                        icon("gamecontroller")
                            .foregroundStyle(model.onScreenGamepad ? Color.accentColor : Color.primary)
                    }
                    .accessibilityLabel("On-screen controller")
                }
                if model.showsDesktopOnPhone {
                    Button {
                        model.setLaptopMode(!model.laptopMode)
                    } label: {
                        icon("laptopcomputer")
                            .foregroundStyle(model.laptopMode ? Color.accentColor : Color.primary)
                    }
                    .accessibilityLabel("Laptop mode")
                }
                zoomMenu
                if !model.host.usesSunshine {
                    barButton("folder", label: "Files") {
                        model.showFiles = true
                    }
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
            if model.showsDesktopOnPhone {
                Toggle(isOn: Binding(get: { model.fillScreen }, set: { model.setFillScreen($0) })) {
                    Label("Fill Screen", systemImage: "rectangle.expand.vertical")
                }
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
            if model.isMac {
                macKeys
            } else {
                pcKeys
            }
        } label: {
            icon("command")
        }
        .accessibilityLabel("Special keys")
    }

    private var command: UInt32 { KeySym.superL }
    private var option: UInt32 { KeySym.altL }

    @ViewBuilder
    private var macKeys: some View {
        Section {
            Button("Spotlight", systemImage: "magnifyingglass") { model.sendCombo([command, KeySym.forScalar(" ")]) }
            Button("Switch Apps", systemImage: "rectangle.on.rectangle") { model.sendCombo([command, KeySym.tab]) }
            Button("Mission Control", systemImage: "rectangle.3.group") { model.sendCombo([KeySym.controlL, KeySym.up]) }
            Button("Force Quit\u{2026}", systemImage: "exclamationmark.octagon") { model.sendCombo([command, option, KeySym.escape]) }
        }
        Section {
            Button("Close Window", systemImage: "xmark.rectangle") { model.sendCombo([command, UInt32(UInt8(ascii: "w"))]) }
            Button("Screenshot", systemImage: "camera.viewfinder") { model.sendCombo([command, KeySym.shiftL, UInt32(UInt8(ascii: "3"))]) }
            Button("Lock Screen", systemImage: "lock") { model.sendCombo([KeySym.controlL, command, UInt32(UInt8(ascii: "q"))]) }
        }
    }

    @ViewBuilder
    private var pcKeys: some View {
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
            if model.host.usesSunshine {
                Picker(selection: sunshineDisplaySelection) {
                    ForEach(0..<4, id: \.self) { index in
                        Text("Display \(index + 1)").tag(index)
                    }
                } label: {
                    Label("Display", systemImage: "display.2")
                }
                .pickerStyle(.menu)
            }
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
                if model.showsDesktopOnPhone {
                    Button("Show on TV\u{2026}", systemImage: "airplay.video") { model.showTVHelp = true }
                    if PictureInPicture.isSupported {
                        Button("Picture in Picture", systemImage: "pip.enter") { model.startPictureInPicture() }
                    }
                }
                Toggle(isOn: Binding(get: { model.showStats }, set: { model.setShowStats($0) })) {
                    Label("Connection Stats", systemImage: "gauge.with.dots.needle.33percent")
                }
            }
            if model.host.usesSunshine {
                Section("Controller") {
                    Button("Customize Controller\u{2026}", systemImage: "slider.horizontal.3") { model.customizeGamepad() }
                    if GamepadLayoutStore.shared.layouts.count > 1 {
                        Picker(selection: Binding(get: { GamepadLayoutStore.shared.activeID },
                                                  set: { GamepadLayoutStore.shared.use($0) })) {
                            ForEach(GamepadLayoutStore.shared.layouts) { layout in
                                Text(layout.name).tag(layout.id)
                            }
                        } label: {
                            Label("Controller Layout", systemImage: "square.on.square")
                        }
                        .pickerStyle(.menu)
                    }
                }
                Section("Sunshine") {
                    Button("Open Another App\u{2026}", systemImage: "square.grid.2x2") { model.switchApp() }
                    Button("Close App on PC", systemImage: "xmark.app", role: .destructive) { model.quitAppOnPC() }
                }
                Section("Clipboard") {
                    Button("Type iPhone Clipboard on PC", systemImage: "keyboard.badge.ellipsis") {
                        model.typeClipboard()
                    }
                }
            } else {
                Section("Clipboard") {
                    Button("Send iPhone Clipboard to PC", systemImage: "arrow.up.doc.on.clipboard") {
                        model.sendClipboardToRemote()
                    }
                    Button("Type Clipboard as Keystrokes", systemImage: "keyboard.badge.ellipsis") {
                        model.typeClipboard()
                    }
                }
            }
        } label: {
            icon("ellipsis")
        }
        .accessibilityLabel("More")
    }

    private var sunshineDisplaySelection: Binding<Int> {
        Binding(
            get: { model.sunshineDisplay ?? -1 },
            set: { model.switchSunshineDisplay($0) }
        )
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
            if stats?.details.isEmpty ?? true {
                row("Upload", stats.map { Self.rate($0.uploadRate) } ?? "\u{2014}")
            }
            row("Data Used", stats.map { ByteCountFormatter.string(fromByteCount: Int64($0.totalReceived), countStyle: .file) } ?? "\u{2014}")
            row("Resolution", stats?.resolution ?? "\u{2014}")
            row("Encoding", stats?.encoding ?? "\u{2014}")
            row("Route", stats?.route ?? "\u{2014}")
            if let details = stats?.details, !details.isEmpty {
                Divider().padding(.vertical, 2)
                ForEach(details, id: \.label) { line in
                    row(line.label, line.value)
                }
            }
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

// MARK: - TV

/// Covers the iPhone's copy of the desktop while a TV shows it.
private struct TVStatusPanel: View {
    let name: String?
    let computer: String
    /// Half the screen (folded like a laptop) rather than a slim header.
    let roomy: Bool
    let topInset: CGFloat
    /// Playing with a game controller: its name.
    var controller: String? = nil
    var onShowDeck: () -> Void = {}

    private var title: String {
        if controller != nil { return name.map { "Playing on \($0)" } ?? "Playing on Your TV" }
        return name.map { "Showing on \($0)" } ?? "Showing on Your TV"
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.13), Color(white: 0.07)], startPoint: .top, endPoint: .bottom)
            if let controller {
                VStack(spacing: 14) {
                    Image(systemName: "gamecontroller.fill")
                        .font(.system(size: 52, weight: .light))
                        .foregroundStyle(Palette.ember)
                        .symbolEffect(.pulse, options: .repeating.speed(0.4))
                    Text(title)
                        .font(.title3.weight(.semibold))
                    Text("\(controller) is connected. Everything you press goes to \(computer).")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                    Button("Show Trackpad and Keyboard", action: onShowDeck)
                        .secondaryButtonStyle()
                        .controlSize(.large)
                        .padding(.top, 6)
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if roomy {
                VStack(spacing: 12) {
                    Image(systemName: "tv.inset.filled")
                        .font(.system(size: 52, weight: .light))
                        .foregroundStyle(Palette.ember)
                        .symbolEffect(.pulse, options: .repeating.speed(0.4))
                    Text(title)
                        .font(.title3.weight(.semibold))
                    Text("\(computer) is on the big screen. Type and point with the keyboard and trackpad below.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 320)
                }
                .padding(.top, topInset + 64)
                .padding(.horizontal, 24)
            } else {
                VStack {
                    Spacer()
                    Label(title, systemImage: "tv.inset.filled")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .labelStyle(TintedIconLabelStyle())
                        .padding(.bottom, 12)
                }
            }
        }
        .contentShape(Rectangle())
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
    }
}

private struct TintedIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.foregroundStyle(Palette.ember)
            configuration.title
        }
    }
}

/// How to put the PC on a TV with AirPlay.
struct TVHelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Image(systemName: "airplay.video")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(Palette.ember)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                    Text("Your PC fills the TV, and this iPhone becomes its keyboard and trackpad.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 16) {
                        step(1, "Open Control Center", "Swipe down from the top-right corner of the screen.")
                        step(2, "Tap Screen Mirroring", "The button with two overlapping rectangles.")
                        step(3, "Choose your TV", "An Apple TV or an AirPlay-compatible TV on the same Wi-Fi.")
                    }
                    Label("A USB-C to HDMI adapter works too. Just plug it in.", systemImage: "cable.connector")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
            }
            .navigationTitle("Show on TV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Palette.ember))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Sunshine pairing

/// Shows the PIN to type into Sunshine on the PC. Pairing finishes by itself once it's entered.
private struct PairingPINView: View {
    let pin: String
    let computerName: String
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Palette.ember)
                .frame(width: 60, height: 60)
                .background(Palette.ember.opacity(0.15), in: Circle())
            VStack(spacing: 6) {
                Text("Pair with \(computerName)")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text("On the PC, open Sunshine\u{2019}s web page, choose **PIN**, and enter:")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 10) {
                ForEach(Array(pin.enumerated()), id: \.offset) { _, digit in
                    Text(String(digit))
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .frame(width: 52, height: 64)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("PIN \(pin.map(String.init).joined(separator: " "))")
            Text("Sunshine\u{2019}s page is at https://localhost:47990 on the PC. Headless connects as soon as the PIN is in.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for the PIN\u{2026}")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Button("Cancel", role: .cancel, action: onCancel)
                .secondaryButtonStyle()
                .controlSize(.large)
        }
        .padding(28)
        .frame(maxWidth: 380)
        .glassPanel(cornerRadius: 32)
    }
}

// MARK: - Sunshine app picker

/// The apps and games set up in Sunshine, with their box art.
private struct AppPickerView: View {
    let model: SessionModel
    let apps: [SunshineApp]
    let running: Int?
    let onCancel: () -> Void
    @State private var pendingSwitch: SunshineApp?

    private var runningTitle: String? {
        running.flatMap { id in apps.first { $0.id == id }?.title }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Open on \(model.host.displayName)")
                        .font(.title3.weight(.semibold))
                    Text(runningTitle.map { "\($0) is open now." } ?? "Apps and games set up in Sunshine.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Button("Cancel", role: .cancel, action: onCancel)
                    .secondaryButtonStyle()
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 112, maximum: 160), spacing: 14)], spacing: 18) {
                    ForEach(apps) { app in
                        Button {
                            pick(app)
                        } label: {
                            AppTile(model: model, app: app, isOpen: app.id == running)
                        }
                        .buttonStyle(PressableCardStyle())
                        .hoverEffect(.lift)
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
        }
        .padding(22)
        .frame(maxWidth: 760, maxHeight: 680)
        .glassPanel(cornerRadius: 32)
        .confirmationDialog(switchTitle, isPresented: Binding(get: { pendingSwitch != nil },
                                                               set: { if !$0 { pendingSwitch = nil } }),
                            titleVisibility: .visible) {
            if let app = pendingSwitch {
                Button("Close and Open \(app.title)", role: .destructive) { model.chooseApp(app) }
            }
            Button("Cancel", role: .cancel) { pendingSwitch = nil }
        } message: {
            Text("Anything unsaved in it will be lost.")
        }
    }

    private var switchTitle: String {
        "Close \(runningTitle ?? "the open app") first?"
    }

    private func pick(_ app: SunshineApp) {
        if let running, running != app.id {
            pendingSwitch = app
        } else {
            model.chooseApp(app)
        }
    }
}

private struct AppTile: View {
    let model: SessionModel
    let app: SunshineApp
    let isOpen: Bool
    @State private var image: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Color.white.opacity(0.07)
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Image(systemName: symbol)
                            .font(.system(size: 30, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if isOpen {
                        Text("Open")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Palette.ember, in: Capsule())
                            .padding(6)
                    }
                }
            Text(app.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .task(id: app.id) {
            image = await model.artwork(for: app)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isOpen ? "\(app.title), open now" : app.title)
    }

    private var symbol: String {
        let title = app.title.lowercased()
        if title.contains("desktop") { return "desktopcomputer" }
        if title.contains("steam") || title.contains("big picture") { return "gamecontroller" }
        return "app.dashed"
    }
}
