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
                            .transition(.move(edge: .bottom))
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
            model.connect()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            model.disconnect()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: model.pause()
            case .active: model.resumeIfPaused()
            default: break
            }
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
            VStack(spacing: 16) {
                ProgressView().controlSize(.large).tint(.white)
                Text(text).font(.headline).foregroundStyle(.white)
                Text(model.host.endpointDescription).font(.subheadline).foregroundStyle(.white.opacity(0.6))
                Button("Cancel", action: close)
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .padding(.top, 8)
            }
            .padding(28)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .failed(let message):
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.yellow)
                Text("Couldn't stay connected").font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    Button("Close", action: close).buttonStyle(.bordered)
                    Button("Reconnect") { model.connect() }.buttonStyle(.borderedProminent)
                }
                .padding(.top, 6)
            }
            .padding(28)
            .frame(maxWidth: 360)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .frame(maxWidth: .infinity, maxHeight: .infinity)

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
        HStack(spacing: 2) {
            if model.toolbarCollapsed {
                Button {
                    withAnimation(.snappy) { model.toolbarCollapsed = false }
                } label: {
                    Image(systemName: "chevron.compact.down")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 64, height: 26)
                }
            } else {
                barButton("xmark", label: "Disconnect", action: onDisconnect)
                divider
                barButton(keyboardSymbol, label: "Keyboard") {
                    if model.laptopMode {
                        model.deckPage = .keyboard
                    } else {
                        model.keyboardVisible.toggle()
                    }
                }
                Button {
                    model.setLaptopMode(!model.laptopMode)
                } label: {
                    icon("laptopcomputer")
                        .foregroundStyle(model.laptopMode ? Color.accentColor : Color.white)
                }
                .accessibilityLabel("Laptop mode")
                Group {
                    if model.screens.count > 1 {
                        Menu {
                            Picker("Display", selection: displaySelection) {
                                Text("All Displays").tag(-1)
                                ForEach(Array(model.screens.enumerated()), id: \.offset) { index, screen in
                                    Text("Display \(index + 1)  (\(screen.width)×\(screen.height))").tag(index)
                                }
                            }
                        } label: {
                            icon("display.2")
                        }
                        .accessibilityLabel("Displays")
                    }
                    Menu {
                        Picker("Input mode", selection: $model.inputMode) {
                            ForEach(InputMode.allCases) { mode in
                                Label(mode.title, systemImage: mode.symbol).tag(mode)
                            }
                        }
                    } label: {
                        icon(model.inputMode.symbol)
                    }
                    .accessibilityLabel("Input mode")
                    Menu {
                        Button("Toggle HDR  (Win+Alt+B)") { model.sendCombo([KeySym.superL, KeySym.altL, UInt32(UInt8(ascii: "b"))]) }
                        Button("Ctrl + Alt + Del") { model.sendCombo([KeySym.controlL, KeySym.altL, KeySym.delete]) }
                        Button("Task Manager  (Ctrl+Shift+Esc)") { model.sendCombo([KeySym.controlL, KeySym.shiftL, KeySym.escape]) }
                        Button("Start Menu  (Win)") { model.tapKey(KeySym.superL) }
                        Button("Run  (Win+R)") { model.sendCombo([KeySym.superL, UInt32(UInt8(ascii: "r"))]) }
                        Button("Show Desktop  (Win+D)") { model.sendCombo([KeySym.superL, UInt32(UInt8(ascii: "d"))]) }
                        Button("Switch Apps  (Alt+Tab)") { model.sendCombo([KeySym.altL, KeySym.tab]) }
                        Button("Close Window  (Alt+F4)") { model.sendCombo([KeySym.altL, KeySym.function(4)]) }
                        Button("Print Screen") { model.tapKey(KeySym.printScreen) }
                    } label: {
                        icon("command")
                    }
                    .accessibilityLabel("Special keys")
                    Menu {
                        Button("Send iPhone Clipboard to PC", systemImage: "arrow.up.doc.on.clipboard") {
                            model.sendClipboardToRemote()
                        }
                        Button("Type Clipboard as Keystrokes", systemImage: "keyboard.badge.ellipsis") {
                            model.typeClipboard()
                        }
                    } label: {
                        icon("doc.on.clipboard")
                    }
                    .accessibilityLabel("Clipboard")
                }
                barButton("arrow.up.left.and.arrow.down.right", label: "Fit to screen") {
                    model.fitToScreen()
                }
                divider
                barButton("chevron.compact.up", label: "Hide toolbar") {
                    withAnimation(.snappy) { model.toolbarCollapsed = true }
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }

    private var displaySelection: Binding<Int> {
        Binding(
            get: { model.selectedScreen ?? -1 },
            set: { model.selectScreen($0 < 0 ? nil : $0) }
        )
    }

    private var keyboardSymbol: String {
        if model.laptopMode { return "keyboard" }
        return model.keyboardVisible ? "keyboard.chevron.compact.down" : "keyboard"
    }

    private var divider: some View {
        Rectangle().fill(.white.opacity(0.2)).frame(width: 1, height: 20).padding(.horizontal, 2)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 16, weight: .medium))
            .frame(width: 40, height: 34)
            .contentShape(Rectangle())
    }

    private func barButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { icon(symbol) }
            .accessibilityLabel(label)
    }
}
