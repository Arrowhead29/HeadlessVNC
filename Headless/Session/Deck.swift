import SwiftUI
import UIKit

// MARK: - Deck (bottom half in laptop mode)

struct DeckView: View {
    @Bindable var model: SessionModel
    var bottomInset: CGFloat
    @AppStorage(AppSettings.tvSendBoxKey) private var sendBoxEnabled = true

    private let side: CGFloat = 4
    private let top: CGFloat = 6
    private let spacing: CGFloat = 8
    private let sendBoxHeight: CGFloat = 42

    /// On a TV: a box for typing or dictating, sent in one go.
    private var showsSendBox: Bool { sendBoxEnabled && !model.showsDesktopOnPhone }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// iPhone: the keyboard spans the width at its natural height and the trackpad takes the rest.
    /// iPad: like a laptop, the keyboard stops growing at a comfortable size and the trackpad is a
    /// centred pad below it rather than a huge slab.
    static func layout(width: CGFloat, available: CGFloat, isPad: Bool)
        -> (keyboardWidth: CGFloat, keyboardHeight: CGFloat, trackpadWidth: CGFloat) {
        guard isPad else {
            let ideal = PCKeyboardView.idealHeight(forWidth: width)
            let height = max(0, min(ideal, max(available - 150, available * 0.6)))
            return (width, height, width)
        }
        var keyboardWidth = min(width, 880)
        let maxHeight = max(0, available * 0.6)
        let ideal = PCKeyboardView.idealHeight(forWidth: keyboardWidth)
        if ideal > maxHeight, ideal > 0 {
            keyboardWidth = max(320, keyboardWidth * maxHeight / ideal)
        }
        let keyboardHeight = min(PCKeyboardView.idealHeight(forWidth: keyboardWidth), maxHeight)
        let trackpadWidth = min(width, max(380, keyboardWidth * 0.62))
        return (keyboardWidth, keyboardHeight, trackpadWidth)
    }

    var body: some View {
        GeometryReader { geo in
            // The buttons run down into the home-indicator area, stopping `side` points above the
            // bottom edge, so the gap is the same on the sides and along the bottom.
            let bottom = max(bottomInset, 6)
            let available = geo.size.height - top - bottom - spacing - (showsSendBox ? sendBoxHeight + spacing : 0)
            let fullWidth = geo.size.width - side * 2
            let layout = Self.layout(width: fullWidth, available: available, isPad: isPad)
            VStack(spacing: spacing) {
                if showsSendBox {
                    SendTextBar(model: model)
                        .frame(height: sendBoxHeight)
                        .frame(maxWidth: layout.keyboardWidth)
                }
                if !model.deckKeyboardHidden {
                    PCKeyboardRepresentable(model: model)
                        .frame(width: layout.keyboardWidth, height: layout.keyboardHeight)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                TrackpadRepresentable(model: model, bottomInset: max(0, bottom - side))
                    .frame(maxWidth: model.deckKeyboardHidden ? layout.keyboardWidth : layout.trackpadWidth)
                    .overlay(alignment: .topTrailing) {
                        HStack(spacing: 0) {
                            PushToTalkButton(model: model, width: 40, height: 36, fontSize: 15, weight: .semibold,
                                             tint: .white.opacity(0.7))
                            // One tap: the whole deck becomes trackpad (and back).
                            Button {
                                model.toggleDeckKeyboard()
                            } label: {
                                Image(systemName: model.deckKeyboardHidden ? "keyboard" : "keyboard.chevron.compact.down")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.7))
                                    .frame(width: 40, height: 36)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel(model.deckKeyboardHidden ? "Show keyboard" : "Hide keyboard")
                            if model.showsDesktopOnPhone {
                                Button {
                                    model.setLaptopMode(false)
                                } label: {
                                    Image(systemName: "chevron.down.circle.fill")
                                        .font(.title3)
                                        .symbolRenderingMode(.hierarchical)
                                        .foregroundStyle(.white.opacity(0.7))
                                        .padding(8)
                                }
                                .accessibilityLabel("Close laptop mode")
                            }
                        }
                    }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, side)
            .padding(.top, top)
            .padding(.bottom, side)
        }
        .background(Color(white: 0.09))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
        .environment(\.colorScheme, .dark)
    }
}

/// Type or dictate on the iPhone, check it, then send it to the PC in one go. Return sends it
/// and presses Enter; the arrow sends it without Enter and keeps typing.
struct SendTextBar: View {
    @Bindable var model: SessionModel
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "text.cursor")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                TextField("Type or dictate, then send", text: $text)
                    .focused($focused)
                    .submitLabel(.send)
                    .onSubmit { send(pressEnter: true) }
                    .textInputAutocapitalization(.sentences)
                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .accessibilityLabel("Clear")
                }
            }
            .padding(.horizontal, 12)
            .frame(maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(white: 0.17)))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(focused ? Palette.ember.opacity(0.8) : Color.white.opacity(0.08), lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture { focused = true }

            if focused || !text.isEmpty {
                Button {
                    send(pressEnter: false)
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 32))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, text.isEmpty ? Color.gray : Palette.ember)
                }
                .disabled(text.isEmpty)
                .accessibilityLabel("Send without Enter")
                .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.snappy, value: focused)
        .animation(.snappy, value: text.isEmpty)
        .onChange(of: focused) { _, isFocused in
            if !isFocused { model.restoreKeyboardFocus() }
        }
    }

    private func send(pressEnter: Bool) {
        let value = text
        guard !value.isEmpty || pressEnter else { return }
        model.sendComposedText(value, pressEnter: pressEnter)
        text = ""
        Haptics.tap()
    }
}

struct PCKeyboardRepresentable: UIViewRepresentable {
    let model: SessionModel

    func makeUIView(context: Context) -> PCKeyboardView {
        let view = PCKeyboardView(frame: .zero)
        view.send = { [weak model] keysym, down in model?.key(keysym, down: down) }
        return view
    }

    func updateUIView(_ uiView: PCKeyboardView, context: Context) {
        uiView.isMac = model.isMac
    }

    static func dismantleUIView(_ uiView: PCKeyboardView, coordinator: ()) {
        uiView.releaseAll()
    }
}

struct TrackpadRepresentable: UIViewRepresentable {
    let model: SessionModel
    /// Space below the buttons' visible area (home indicator); the buttons extend through it.
    var bottomInset: CGFloat = 0

    func makeUIView(context: Context) -> TrackpadView {
        let view = TrackpadView(session: model)
        view.bottomInset = bottomInset
        return view
    }

    func updateUIView(_ uiView: TrackpadView, context: Context) {
        uiView.bottomInset = bottomInset
    }

    static func dismantleUIView(_ uiView: TrackpadView, coordinator: ()) {
        uiView.releaseButtons()
    }
}

// MARK: - Trackpad

/// A laptop-style trackpad: drag to move, tap to click, two-finger tap to right-click,
/// two fingers to scroll, press-and-hold then drag to select. Hold a button with one finger
/// while dragging on the pad with another, like a real laptop.
final class TrackpadView: UIView, UIGestureRecognizerDelegate {
    private weak var session: SessionModel?
    private let pad = UIView()
    private let leftButton = UIView()
    private let rightButton = UIView()
    /// The buttons run to the bottom edge; this much of them sits in the home-indicator area.
    var bottomInset: CGFloat = 0 {
        didSet { if bottomInset != oldValue { setNeedsLayout() } }
    }
    private var lastHoldLocation: CGPoint?
    private var buttonTouches: [ObjectIdentifier: UInt8] = [:]

    private let tap = UITapGestureRecognizer()
    private let twoFingerTap = UITapGestureRecognizer()
    private let pan = UIPanGestureRecognizer()
    private let scrollPan = UIPanGestureRecognizer()
    private let hold = UILongPressGestureRecognizer()
    private let pinch = UIPinchGestureRecognizer()
    private let multiFinger = MultiFingerGestures()

    /// A two-finger gesture on the pad is either a scroll or a pinch-to-zoom; decide once.
    private enum TwoFingerMode { case undecided, scroll, zoom }
    private var twoFingerMode = TwoFingerMode.undecided
    private var pinchScale: CGFloat = 1
    private var scrollTravel: CGFloat = 0

    init(session: SessionModel) {
        self.session = session
        super.init(frame: .zero)
        isMultipleTouchEnabled = true

        for v in [pad, leftButton, rightButton] {
            v.layer.cornerRadius = 12
            v.layer.cornerCurve = .continuous
            addSubview(v)
        }
        pad.layer.borderWidth = 1
        pad.layer.borderColor = UIColor(white: 1, alpha: 0.08).cgColor
        pad.backgroundColor = UIColor(white: 0.17, alpha: 1)
        pad.isMultipleTouchEnabled = true
        leftButton.backgroundColor = UIColor(white: 0.22, alpha: 1)
        rightButton.backgroundColor = UIColor(white: 0.22, alpha: 1)
        leftButton.isUserInteractionEnabled = false
        rightButton.isUserInteractionEnabled = false
        if #available(iOS 26.0, *) {
            // The outer bottom corners follow the curve of the screen, keeping the same gap from the
            // edge all the way around (concentric with the display's corners).
            let inner = UICornerRadius.fixed(12)
            let outer = UICornerRadius.containerConcentric(minimum: 12)
            leftButton.cornerConfiguration = .corners(topLeftRadius: inner, topRightRadius: inner,
                                                      bottomLeftRadius: outer, bottomRightRadius: inner)
            rightButton.cornerConfiguration = .corners(topLeftRadius: inner, topRightRadius: inner,
                                                       bottomLeftRadius: inner, bottomRightRadius: outer)
        }

        tap.addTarget(self, action: #selector(handleTap(_:)))
        twoFingerTap.numberOfTouchesRequired = 2
        twoFingerTap.addTarget(self, action: #selector(handleTwoFingerTap(_:)))
        pan.maximumNumberOfTouches = 1
        pan.addTarget(self, action: #selector(handlePan(_:)))
        scrollPan.minimumNumberOfTouches = 2
        scrollPan.maximumNumberOfTouches = 2
        scrollPan.addTarget(self, action: #selector(handleScroll(_:)))
        hold.minimumPressDuration = 0.3
        hold.allowableMovement = 12
        hold.addTarget(self, action: #selector(handleHold(_:)))
        pinch.addTarget(self, action: #selector(handlePinch(_:)))
        for g in [tap, twoFingerTap, pan, scrollPan, hold, pinch] as [UIGestureRecognizer] {
            g.delegate = self
            g.allowedTouchTypes = InputController.fingerTouchTypes
            pad.addGestureRecognizer(g)
        }
        multiFinger.session = { [weak self] in self?.session }
        multiFinger.install(on: pad)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let buttonHeight = min(52, max(36, (bounds.height - bottomInset) * 0.2)) + bottomInset
        let spacing: CGFloat = 6
        pad.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height - buttonHeight - spacing)
        let half = (bounds.width - spacing) / 2
        leftButton.frame = CGRect(x: 0, y: pad.frame.maxY + spacing, width: half, height: buttonHeight)
        rightButton.frame = CGRect(x: half + spacing, y: pad.frame.maxY + spacing, width: half, height: buttonHeight)
    }

    // MARK: Buttons (raw touches so they can be held while the other hand drags)

    private func button(at point: CGPoint) -> UInt8? {
        if leftButton.frame.contains(point) { return RFBClient.Button.left }
        if rightButton.frame.contains(point) { return RFBClient.Button.right }
        return nil
    }

    private func setHighlight(_ button: UInt8, _ on: Bool) {
        let view = button == RFBClient.Button.left ? leftButton : rightButton
        view.backgroundColor = UIColor(white: on ? 0.42 : 0.22, alpha: 1)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let b = button(at: touch.location(in: self)) else { continue }
            buttonTouches[ObjectIdentifier(touch)] = b
            session?.setButton(b, down: true)
            setHighlight(b, true)
            HapticEngine.shared.play(.press)
        }
        super.touchesBegan(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let b = buttonTouches.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
            session?.setButton(b, down: false)
            setHighlight(b, false)
            HapticEngine.shared.play(.release)
        }
        super.touchesEnded(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }

    func releaseButtons() {
        for b in Set(buttonTouches.values) {
            session?.setButton(b, down: false)
            setHighlight(b, false)
        }
        buttonTouches.removeAll()
        if lastHoldLocation != nil {
            session?.setButton(RFBClient.Button.left, down: false)
            lastHoldLocation = nil
        }
    }

    // MARK: Pad gestures

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        (g === scrollPan && other === pinch) || (g === pinch && other === scrollPan)
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended else { return }
        session?.click(RFBClient.Button.left)
        HapticEngine.shared.play(.click)
    }

    @objc private func handleTwoFingerTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended else { return }
        session?.click(RFBClient.Button.right)
        HapticEngine.shared.play(.click)
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: pad)
        g.setTranslation(.zero, in: pad)
        guard g.state == .changed || g.state == .ended else { return }
        session?.movePointerRelative(by: t, velocity: g.velocity(in: pad))
    }

    @objc private func handleScroll(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: pad)
        g.setTranslation(.zero, in: pad)
        switch g.state {
        case .began:
            if pinch.state != .changed { twoFingerMode = .undecided }
            scrollTravel = 0
        case .ended, .cancelled, .failed:
            if pinch.state != .changed { twoFingerMode = .undecided }
        default:
            break
        }
        scrollTravel += hypot(t.x, t.y)
        if twoFingerMode == .undecided, scrollTravel > 14 { twoFingerMode = .scroll }
        guard twoFingerMode == .scroll else { return }
        session?.scrollGesture(translation: t, began: g.state == .began)
        if g.state == .ended { session?.startScrollMomentum(velocity: g.velocity(in: pad)) }
    }

    /// Pinch on the pad zooms the desktop around the pointer (handy in laptop mode).
    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            pinchScale = 1
        case .changed:
            guard g.numberOfTouches == 2 else {
                g.scale = 1
                return
            }
            pinchScale *= g.scale
            if twoFingerMode == .undecided, abs(log(pinchScale)) > 0.12 {
                twoFingerMode = .zoom
                HapticEngine.shared.play(.key)
                session?.zoomAroundPointer(by: pinchScale)
            } else if twoFingerMode == .zoom {
                session?.zoomAroundPointer(by: g.scale)
            }
            g.scale = 1
        default:
            if twoFingerMode == .zoom { twoFingerMode = .undecided }
            pinchScale = 1
        }
    }

    @objc private func handleHold(_ g: UILongPressGestureRecognizer) {
        let location = g.location(in: pad)
        switch g.state {
        case .began:
            lastHoldLocation = location
            session?.setButton(RFBClient.Button.left, down: true)
            Haptics.press()
        case .changed:
            if let last = lastHoldLocation {
                session?.movePointerRelative(by: CGPoint(x: location.x - last.x, y: location.y - last.y), velocity: .zero)
            }
            lastHoldLocation = location
        default:
            if lastHoldLocation != nil {
                session?.setButton(RFBClient.Button.left, down: false)
            }
            lastHoldLocation = nil
        }
    }
}
