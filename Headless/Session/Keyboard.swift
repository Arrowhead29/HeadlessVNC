import UIKit

// MARK: - Hardware keyboard

/// Maps physical keyboard presses (iPad Magic Keyboard, Bluetooth keyboards) to keysyms,
/// remembering what was sent on key-down so key-up always matches.
final class HardwareKeyboard {
    var sendKey: ((UInt32, Bool) -> Void)?
    var commandSendsControl = true
    private(set) var lastHandledTime: CFTimeInterval = 0
    private var down: [Int: UInt32] = [:]

    /// Returns the presses it didn't handle (to pass to super).
    func began(_ presses: Set<UIPress>) -> Set<UIPress> {
        var unhandled = Set<UIPress>()
        for press in presses {
            guard let key = press.key, let ks = keysym(for: key) else {
                unhandled.insert(press)
                continue
            }
            down[key.keyCode.rawValue] = ks
            sendKey?(ks, true)
            lastHandledTime = CACurrentMediaTime()
        }
        return unhandled
    }

    func ended(_ presses: Set<UIPress>) -> Set<UIPress> {
        var unhandled = Set<UIPress>()
        for press in presses {
            guard let key = press.key, let ks = down.removeValue(forKey: key.keyCode.rawValue) else {
                unhandled.insert(press)
                continue
            }
            sendKey?(ks, false)
        }
        return unhandled
    }

    func releaseAll() {
        for ks in down.values { sendKey?(ks, false) }
        down.removeAll()
    }

    private func keysym(for key: UIKey) -> UInt32? {
        let code = key.keyCode
        switch code {
        case .keyboardReturnOrEnter, .keyboardReturn: return KeySym.returnKey
        case .keypadEnter: return KeySym.keypadEnter
        case .keyboardEscape: return KeySym.escape
        case .keyboardDeleteOrBackspace: return KeySym.backspace
        case .keyboardTab: return KeySym.tab
        case .keyboardSpacebar: return 0x20
        case .keyboardDeleteForward: return KeySym.delete
        case .keyboardLeftArrow: return KeySym.left
        case .keyboardRightArrow: return KeySym.right
        case .keyboardUpArrow: return KeySym.up
        case .keyboardDownArrow: return KeySym.down
        case .keyboardHome: return KeySym.home
        case .keyboardEnd: return KeySym.end
        case .keyboardPageUp: return KeySym.pageUp
        case .keyboardPageDown: return KeySym.pageDown
        case .keyboardInsert: return KeySym.insert
        case .keyboardPrintScreen: return KeySym.printScreen
        case .keyboardPause: return KeySym.pause
        case .keyboardApplication: return KeySym.menu
        case .keyboardLeftShift: return KeySym.shiftL
        case .keyboardRightShift: return KeySym.shiftR
        case .keyboardLeftControl: return KeySym.controlL
        case .keyboardRightControl: return KeySym.controlR
        case .keyboardLeftAlt: return KeySym.altL
        case .keyboardRightAlt: return KeySym.altR
        case .keyboardLeftGUI: return commandSendsControl ? KeySym.controlL : KeySym.superL
        case .keyboardRightGUI: return commandSendsControl ? KeySym.controlR : KeySym.superR
        case .keyboardCapsLock: return KeySym.capsLock
        default: break
        }
        // F1–F12 are contiguous HID usages 0x3A…0x45
        let raw = code.rawValue
        if (0x3A...0x45).contains(raw) {
            return KeySym.function(raw - 0x3A + 1)
        }
        // VNC servers type exactly the keysym's character and fix up Shift/Caps Lock themselves,
        // so send "A" (not "a") when Shift or Caps Lock is on.
        let flags = key.modifierFlags
        if flags.isDisjoint(with: [.control, .alternate, .command]),
           key.characters.unicodeScalars.count == 1,
           let typed = key.characters.unicodeScalars.first,
           (0x20...0x7E).contains(typed.value) {
            return KeySym.forScalar(typed)
        }
        guard var scalar = key.charactersIgnoringModifiers.unicodeScalars.first else { return nil }
        let wantsUpper = flags.contains(.shift) != flags.contains(.alphaShift)
        if wantsUpper, ("a"..."z").contains(Character(scalar)),
           let upper = String(Character(scalar)).uppercased().unicodeScalars.first {
            scalar = upper
        }
        return KeySym.forScalar(scalar)
    }
}

// MARK: - Extra keys bar

/// The row above the software keyboard: Esc, Tab, sticky modifiers, arrows, navigation and F-keys.
/// Modifiers cycle off → once (next key only) → locked → off.
final class ExtraKeysBar: UIInputView {
    enum Modifier: CaseIterable {
        case ctrl, alt, win, shift

        var title: String {
            switch self {
            case .ctrl: return "Ctrl"
            case .alt: return "Alt"
            case .win: return "Win"
            case .shift: return "Shift"
            }
        }

        var keysym: UInt32 {
            switch self {
            case .ctrl: return KeySym.controlL
            case .alt: return KeySym.altL
            case .win: return KeySym.superL
            case .shift: return KeySym.shiftL
            }
        }
    }

    private enum ModState { case off, once, locked }

    var onKey: ((UInt32) -> Void)?
    var onCombo: (([UInt32]) -> Void)?
    var onDismiss: (() -> Void)?

    private var states: [Modifier: ModState] = [:]
    private var modifierButtons: [Modifier: UIButton] = [:]
    private var repeatTimer: Timer?
    private var repeatKeysym: UInt32 = 0
    private let scroll = UIScrollView()
    private let stack = UIStackView()

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 48), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        autoresizingMask = .flexibleHeight
        build()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 48)
    }

    /// Active modifier keysyms for the next key; one-shot modifiers are cleared.
    func consumeModifiers() -> [UInt32] {
        var result: [UInt32] = []
        for m in Modifier.allCases {
            switch states[m] ?? .off {
            case .off: break
            case .once:
                result.append(m.keysym)
                states[m] = .off
            case .locked:
                result.append(m.keysym)
            }
        }
        refreshModifierButtons()
        return result
    }

    private func build() {
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = 6
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        let dismiss = makeButton(symbol: "keyboard.chevron.compact.down")
        dismiss.addAction(UIAction { [weak self] _ in self?.onDismiss?() }, for: .touchUpInside)
        dismiss.translatesAutoresizingMaskIntoConstraints = false

        addSubview(scroll)
        addSubview(dismiss)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.trailingAnchor.constraint(equalTo: dismiss.leadingAnchor, constant: -4),
            dismiss.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -6),
            dismiss.centerYAnchor.constraint(equalTo: centerYAnchor),
            dismiss.widthAnchor.constraint(equalToConstant: 44),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])

        addKey("Esc", KeySym.escape)
        addKey("Tab", KeySym.tab)
        for m in Modifier.allCases { addModifier(m) }
        addSeparator()
        addKey(symbol: "arrow.left", KeySym.left, repeats: true)
        addKey(symbol: "arrow.up", KeySym.up, repeats: true)
        addKey(symbol: "arrow.down", KeySym.down, repeats: true)
        addKey(symbol: "arrow.right", KeySym.right, repeats: true)
        addSeparator()
        addKey("Home", KeySym.home)
        addKey("End", KeySym.end)
        addKey("PgUp", KeySym.pageUp, repeats: true)
        addKey("PgDn", KeySym.pageDown, repeats: true)
        addKey("Del", KeySym.delete, repeats: true)
        addKey("Ins", KeySym.insert)
        addSeparator()
        for n in 1...12 { addKey("F\(n)", KeySym.function(n)) }
        addSeparator()
        addKey("PrtSc", KeySym.printScreen)
        let cad = makeButton(title: "Ctrl‑Alt‑Del")
        cad.addAction(UIAction { [weak self] _ in
            self?.onCombo?([KeySym.controlL, KeySym.altL, KeySym.delete])
        }, for: .touchUpInside)
        stack.addArrangedSubview(cad)
    }

    private func makeButton(title: String? = nil, symbol: String? = nil) -> UIButton {
        var config = UIButton.Configuration.gray()
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        if let title {
            var attr = AttributedString(title)
            attr.font = .systemFont(ofSize: 15, weight: .medium)
            config.attributedTitle = attr
        }
        if let symbol {
            config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        }
        config.baseForegroundColor = .label
        let b = UIButton(configuration: config)
        b.heightAnchor.constraint(equalToConstant: 36).isActive = true
        b.widthAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        return b
    }

    private func addKey(_ title: String, _ keysym: UInt32, repeats: Bool = false) {
        stack.addArrangedSubview(wire(makeButton(title: title), keysym, repeats: repeats))
    }

    private func addKey(symbol: String, _ keysym: UInt32, repeats: Bool = false) {
        stack.addArrangedSubview(wire(makeButton(symbol: symbol), keysym, repeats: repeats))
    }

    private func wire(_ button: UIButton, _ keysym: UInt32, repeats: Bool) -> UIButton {
        if repeats {
            button.addAction(UIAction { [weak self] _ in self?.startRepeat(keysym) }, for: .touchDown)
            button.addAction(UIAction { [weak self] _ in self?.stopRepeat() },
                             for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        } else {
            button.addAction(UIAction { [weak self] _ in self?.onKey?(keysym) }, for: .touchUpInside)
        }
        return button
    }

    /// Mac labels: ⌘ for the Windows key, Option for Alt.
    var isMac = false {
        didSet {
            guard isMac != oldValue else { return }
            for (m, b) in modifierButtons {
                var attr = AttributedString(title(for: m))
                attr.font = .systemFont(ofSize: 15, weight: .medium)
                b.configuration?.attributedTitle = attr
            }
        }
    }

    private func title(for m: Modifier) -> String {
        guard isMac else { return m.title }
        switch m {
        case .alt: return "Option"
        case .win: return "\u{2318}"
        default: return m.title
        }
    }

    private func addModifier(_ m: Modifier) {
        let b = makeButton(title: title(for: m))
        b.addAction(UIAction { [weak self] _ in self?.cycle(m) }, for: .touchUpInside)
        modifierButtons[m] = b
        stack.addArrangedSubview(b)
    }

    private func addSeparator() {
        let v = UIView()
        v.backgroundColor = .separator
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        v.heightAnchor.constraint(equalToConstant: 22).isActive = true
        stack.addArrangedSubview(v)
    }

    private func cycle(_ m: Modifier) {
        switch states[m] ?? .off {
        case .off: states[m] = .once
        case .once: states[m] = .locked
        case .locked: states[m] = .off
        }
        UISelectionFeedbackGenerator().selectionChanged()
        refreshModifierButtons()
    }

    private func refreshModifierButtons() {
        for (m, b) in modifierButtons {
            guard var config = b.configuration else { continue }
            switch states[m] ?? .off {
            case .off:
                config.baseBackgroundColor = nil
                config.baseForegroundColor = .label
                config.image = nil
            case .once:
                config.baseBackgroundColor = .tintColor.withAlphaComponent(0.35)
                config.baseForegroundColor = .label
                config.image = nil
            case .locked:
                config.baseBackgroundColor = .tintColor
                config.baseForegroundColor = .white
                config.image = UIImage(systemName: "lock.fill",
                                       withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .bold))
                config.imagePlacement = .trailing
                config.imagePadding = 3
            }
            b.configuration = config
        }
    }

    private func startRepeat(_ keysym: UInt32) {
        onKey?(keysym)
        repeatKeysym = keysym
        repeatTimer?.invalidate()
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.07, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.onKey?(self.repeatKeysym)
            }
        }
    }

    private func stopRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }
}

// MARK: - Software keyboard proxy

/// Invisible first responder that receives software-keyboard text and shows the extra keys bar.
final class KeyboardProxyView: UIView, UIKeyInput {
    var onInsert: ((String) -> Void)?
    var onDelete: (() -> Void)?
    var onResign: (() -> Void)?
    weak var hardware: HardwareKeyboard?
    let bar = ExtraKeysBar()

    // UITextInputTraits: keep iOS from "fixing" what you type on the remote computer.
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var inlinePredictionType: UITextInlinePredictionType = .no
    var keyboardType: UIKeyboardType = .asciiCapable
    var keyboardAppearance: UIKeyboardAppearance = .dark
    var returnKeyType: UIReturnKeyType = .default

    override var canBecomeFirstResponder: Bool { true }
    override var inputAccessoryView: UIView? { bar }
    var hasText: Bool { true }

    /// A hardware key handled by pressesBegan may also arrive as text; drop the duplicate.
    private var isEchoOfHardwareKey: Bool {
        guard let hardware else { return false }
        return CACurrentMediaTime() - hardware.lastHandledTime < 0.08
    }

    func insertText(_ text: String) {
        guard !isEchoOfHardwareKey else { return }
        onInsert?(text)
    }

    func deleteBackward() {
        guard !isEchoOfHardwareKey else { return }
        onDelete?()
    }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onResign?() }
        return resigned
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = hardware?.began(presses) ?? presses
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = hardware?.ended(presses) ?? presses
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = hardware?.ended(presses) ?? presses
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }
}

// MARK: - Canvas (screen + keyboard plumbing)

/// Hosts the Metal screen view, gesture handling, and both keyboards for one session.
final class SessionCanvasView: UIView {
    let screen = RemoteScreenView()
    let proxy = KeyboardProxyView(frame: CGRect(x: -10, y: -10, width: 1, height: 1))
    let input = InputController()
    let hardwareKeyboard = HardwareKeyboard()
    private weak var session: SessionModel?
    /// Hides the iPad/AssistiveTouch pointer over the desktop; the PC's own pointer is drawn instead.
    private let pointerHider = HiddenPointer()

    init(session: SessionModel) {
        self.session = session
        super.init(frame: .zero)
        backgroundColor = .black

        screen.translatesAutoresizingMaskIntoConstraints = false
        addSubview(screen)
        NSLayoutConstraint.activate([
            screen.leadingAnchor.constraint(equalTo: leadingAnchor),
            screen.trailingAnchor.constraint(equalTo: trailingAnchor),
            screen.topAnchor.constraint(equalTo: topAnchor),
            screen.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        addSubview(proxy)
        screen.addInteraction(UIPointerInteraction(delegate: pointerHider))

        input.session = session
        input.mode = session.inputMode
        input.install(on: screen)

        applyComputerKind(isMac: session.isMac)
        hardwareKeyboard.sendKey = { [weak session] ks, down in session?.key(ks, down: down) }
        proxy.hardware = hardwareKeyboard

        proxy.onInsert = { [weak self] text in
            guard let self, let session = self.session else { return }
            session.typeText(text, modifiers: self.proxy.bar.consumeModifiers())
            if session.inputMode == .trackpad { self.screen.ensureVisible(framebufferPoint: session.pointer) }
        }
        proxy.onDelete = { [weak self] in
            guard let self else { return }
            self.session?.tapKey(KeySym.backspace, modifiers: self.proxy.bar.consumeModifiers())
        }
        proxy.onResign = { [weak self] in
            guard let self else { return }
            if self.session?.keyboardVisible == true { self.session?.keyboardVisible = false }
            DispatchQueue.main.async { if self.window != nil { _ = self.becomeFirstResponder() } }
        }
        proxy.bar.onKey = { [weak self] ks in
            guard let self else { return }
            self.session?.tapKey(ks, modifiers: self.proxy.bar.consumeModifiers())
        }
        proxy.bar.onCombo = { [weak self] keys in self?.session?.sendCombo(keys) }
        proxy.bar.onDismiss = { [weak self] in self?.session?.keyboardVisible = false }

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(keyboardFrameChanged(_:)),
                           name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardWillHide(_:)),
                           name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var canBecomeFirstResponder: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.proxy.isFirstResponder else { return }
            _ = self.becomeFirstResponder() // receive hardware keys while the soft keyboard is hidden
        }
    }

    /// Sunshine's on-screen game controller, laid over the desktop (touches that miss it still
    /// reach the desktop). `dedicated`: the phone is only a controller (a TV shows the PC).
    private var gamepad: OnScreenGamepadView?

    func setGamepad(visible: Bool, dedicated: Bool) {
        if visible {
            let pad: OnScreenGamepadView
            if let gamepad {
                pad = gamepad
            } else {
                pad = OnScreenGamepadView(frame: bounds)
                pad.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                pad.onChange = { [weak session] state in session?.sendOnScreenGamepad(state) }
                pad.alpha = 0
                insertSubview(pad, aboveSubview: screen)
                gamepad = pad
                UIView.animate(withDuration: 0.2) { pad.alpha = 1 }
            }
            pad.dedicated = dedicated
        } else if let pad = gamepad {
            gamepad = nil
            pad.releaseAll()
            UIView.animate(withDuration: 0.2, animations: { pad.alpha = 0 }, completion: { _ in pad.removeFromSuperview() })
        }
    }

    func setKeyboardVisible(_ visible: Bool) {
        if visible {
            if !proxy.isFirstResponder { proxy.becomeFirstResponder() }
        } else if proxy.isFirstResponder {
            proxy.resignFirstResponder()
        }
    }

    @objc private func keyboardFrameChanged(_ note: Notification) {
        guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let local = convert(frame, from: nil)
        screen.keyboardInset = max(0, bounds.maxY - local.minY)
        if let session, session.inputMode == .trackpad, screen.keyboardInset > 0 {
            screen.ensureVisible(framebufferPoint: session.pointer)
        }
    }

    @objc private func keyboardWillHide(_ note: Notification) {
        screen.keyboardInset = 0
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = hardwareKeyboard.began(presses)
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = hardwareKeyboard.ended(presses)
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = hardwareKeyboard.ended(presses)
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }
}

extension SessionCanvasView {
    /// Mac or PC: ⌘ on a hardware keyboard is the Mac's Command key (on a PC it can send Ctrl),
    /// and the key bar's labels follow.
    func applyComputerKind(isMac: Bool) {
        hardwareKeyboard.commandSendsControl = (session?.host.commandSendsControl ?? true) && !isMac
        proxy.bar.isMac = isMac
    }
}

final class HiddenPointer: NSObject, UIPointerInteractionDelegate {
    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        .hidden()
    }
}
