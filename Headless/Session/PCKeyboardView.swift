import UIKit

/// A full PC keyboard for laptop mode.
///
/// - Letters and symbols type when you lift your finger. Hold one to get its other character
///   (for example "!" on the 1 key) and slide sideways to choose.
/// - Backspace, Delete and the arrows repeat while held.
/// - Hold the space bar until the keys fade, then slide to move the text cursor.
/// - Shift/Ctrl/Alt: hold with one finger while pressing keys or using the trackpad, or tap one
///   to apply it to the next key. A tapped modifier stays on through a run of arrow presses,
///   so tap Shift then press → → → to select. Win is a plain key: tap for Start, hold for combos.
/// - Caps Lock is a toggle with a light.
///
/// VNC servers (TightVNC included) type exactly the character in the keysym and adjust Shift and
/// Caps Lock themselves, so "A" is sent as the keysym for "A", not "a" + Shift.
final class PCKeyboardView: UIView {
    enum Modifier: CaseIterable {
        case shift, ctrl, alt, win

        var keysym: UInt32 {
            switch self {
            case .shift: return KeySym.shiftL
            case .ctrl: return KeySym.controlL
            case .alt: return KeySym.altL
            case .win: return KeySym.superL
            }
        }
    }

    struct Key {
        enum Kind {
            case character(base: Character, shifted: Character, isLetter: Bool)
            case space
            case action(UInt32, repeats: Bool)
            case modifier(Modifier)
            case capsLock
        }

        let label: String
        let kind: Kind
        let width: CGFloat

        var isSpecial: Bool {
            switch kind {
            case .character, .space: return false
            default: return true
            }
        }

        var isNavigation: Bool {
            if case .action(let ks, _) = kind {
                return [KeySym.left, KeySym.right, KeySym.up, KeySym.down].contains(ks)
            }
            return false
        }

        var isSpace: Bool {
            if case .space = kind { return true }
            return false
        }
    }

    private struct KeyIndex: Hashable {
        let row: Int
        let col: Int
    }

    private enum TouchMode {
        case normal
        case alternates(useAlternate: Bool)
        case cursor(anchor: CGPoint)
    }

    private struct TouchState {
        let index: KeyIndex
        let start: CGPoint
        var mode: TouchMode = .normal
        var sentKeysym: UInt32?
        var wrapped: [UInt32] = []

        var isCursor: Bool {
            if case .cursor = mode { return true }
            return false
        }
    }

    /// (keysym, isDown)
    var send: ((UInt32, Bool) -> Void)?

    // Geometry
    static let gap: CGFloat = 4
    static let inset: CGFloat = 1
    /// Key height / key width for a standard key; the function row is shorter.
    static let keyAspect: CGFloat = 0.95
    static let rowWeights: [CGFloat] = [0.72, 1, 1, 1, 1, 1]

    private let rows: [[Key]]
    private var caps: [[KeyCapView]] = []
    private let preview = KeyPreviewView()
    private var previewTouch: ObjectIdentifier?

    // State
    private var touchStates: [ObjectIdentifier: TouchState] = [:]
    private var holdTimers: [ObjectIdentifier: DispatchWorkItem] = [:]
    private var repeatTimers: [ObjectIdentifier: Timer] = [:]
    /// Modifiers armed by a tap, for the next key (or a run of arrows).
    private var oneShot: Set<Modifier> = []
    private var oneShotExpiry: DispatchWorkItem?
    /// Fingers currently on each modifier.
    private var held: [Modifier: Int] = [:]
    /// Held modifiers whose key-down has been sent to the PC.
    private var downSent: Set<Modifier> = []
    /// Held modifiers that were used (a key pressed, or held long enough to count as a hold).
    private var usedWhileHeld: Set<Modifier> = []
    private var modifierTimers: [Modifier: DispatchWorkItem] = [:]
    private var capsOn = false
    private var cursorMode = false {
        didSet { if cursorMode != oldValue { refresh() } }
    }

    /// Mac labels: ⌘ (Command) for the Windows key and ⌥ (Option) for Alt. They send the same keys.
    var isMac = false {
        didSet {
            guard isMac != oldValue else { return }
            for (r, row) in rows.enumerated() {
                for (c, key) in row.enumerated() {
                    guard case .modifier(let m) = key.kind else { continue }
                    switch m {
                    case .win: caps[r][c].title = isMac ? "\u{2318}" : "\u{229E}"
                    case .alt: caps[r][c].title = isMac ? "\u{2325}" : "alt"
                    default: break
                    }
                }
            }
        }
    }

    override init(frame: CGRect) {
        rows = PCKeyboardView.layout()
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        clipsToBounds = false
        backgroundColor = .clear
        for row in rows {
            var capRow: [KeyCapView] = []
            for key in row {
                let cap = KeyCapView(key: key)
                addSubview(cap)
                capRow.append(cap)
            }
            caps.append(capRow)
        }
        preview.isHidden = true
        addSubview(preview)
        refresh()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Layout

    private static func layout() -> [[Key]] {
        func letter(_ c: Character) -> Key {
            Key(label: String(c), kind: .character(base: c, shifted: Character(String(c).uppercased()), isLetter: true), width: 1)
        }
        func char(_ base: Character, _ shifted: Character, width: CGFloat = 1) -> Key {
            Key(label: String(base), kind: .character(base: base, shifted: shifted, isLetter: false), width: width)
        }
        func action(_ label: String, _ keysym: UInt32, width: CGFloat = 1, repeats: Bool = false) -> Key {
            Key(label: label, kind: .action(keysym, repeats: repeats), width: width)
        }
        func mod(_ label: String, _ m: Modifier, width: CGFloat) -> Key {
            Key(label: label, kind: .modifier(m), width: width)
        }
        let digits: [(Character, Character)] = [
            ("1", "!"), ("2", "@"), ("3", "#"), ("4", "$"), ("5", "%"),
            ("6", "^"), ("7", "&"), ("8", "*"), ("9", "("), ("0", ")"),
        ]

        var functionRow: [Key] = [action("esc", KeySym.escape)]
        for n in 1...12 { functionRow.append(action("F\(n)", KeySym.function(n))) }
        functionRow.append(action("del", KeySym.delete, repeats: true))

        var numberRow: [Key] = [char("`", "~")]
        for (base, shifted) in digits { numberRow.append(char(base, shifted)) }
        numberRow.append(char("-", "_"))
        numberRow.append(char("=", "+"))
        numberRow.append(action("\u{232B}", KeySym.backspace, width: 1.6, repeats: true))

        var topRow: [Key] = [action("tab", KeySym.tab, width: 1.4)]
        for c in "qwertyuiop" { topRow.append(letter(c)) }
        topRow.append(char("[", "{"))
        topRow.append(char("]", "}"))
        topRow.append(char("\\", "|", width: 1.2))

        var homeRow: [Key] = [Key(label: "caps", kind: .capsLock, width: 1.7)]
        for c in "asdfghjkl" { homeRow.append(letter(c)) }
        homeRow.append(char(";", ":"))
        homeRow.append(char("'", "\""))
        homeRow.append(action("enter", KeySym.returnKey, width: 1.9))

        var bottomRow: [Key] = [mod("shift", .shift, width: 2.2)]
        for c in "zxcvbnm" { bottomRow.append(letter(c)) }
        bottomRow.append(char(",", "<"))
        bottomRow.append(char(".", ">"))
        bottomRow.append(char("/", "?"))
        bottomRow.append(action("\u{2191}", KeySym.up, repeats: true))
        bottomRow.append(mod("shift", .shift, width: 1.4))

        let spaceRow: [Key] = [
            mod("ctrl", .ctrl, width: 1.3),
            mod("\u{229E}", .win, width: 1.2),
            mod("alt", .alt, width: 1.2),
            Key(label: "", kind: .space, width: 6.7),
            mod("alt", .alt, width: 1.2),
            action("\u{2190}", KeySym.left, repeats: true),
            action("\u{2193}", KeySym.down, repeats: true),
            action("\u{2192}", KeySym.right, repeats: true),
        ]
        return [functionRow, numberRow, topRow, homeRow, bottomRow, spaceRow]
    }

    private static let referenceRow = layout()[1]

    private static func unitWidth(forAreaWidth width: CGFloat) -> CGFloat {
        let units = referenceRow.reduce(0) { $0 + $1.width }
        return (width - gap * CGFloat(referenceRow.count - 1)) / units
    }

    /// The height the keyboard wants for a given width (laptop key proportions).
    static func idealHeight(forWidth width: CGFloat) -> CGFloat {
        let areaWidth = width - inset * 2
        guard areaWidth > 0 else { return 0 }
        let unit = unitWidth(forAreaWidth: areaWidth)
        let rowsHeight = unit * keyAspect * rowWeights.reduce(0, +)
        return (rowsHeight + gap * CGFloat(rowWeights.count - 1) + inset * 2).rounded(.up)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let area = bounds.insetBy(dx: Self.inset, dy: Self.inset)
        guard area.width > 0, area.height > 0 else { return }
        let gap = Self.gap
        let totalWeight = Self.rowWeights.reduce(0, +)
        let rowGaps = gap * CGFloat(rows.count - 1)
        let ideal = Self.idealHeight(forWidth: bounds.width) - Self.inset * 2
        let height = min(area.height, ideal)
        var y = area.minY

        for (r, row) in rows.enumerated() {
            let h = ((height - rowGaps) * Self.rowWeights[r] / totalWeight).rounded(.down)
            let units = row.reduce(0) { $0 + $1.width }
            let rowUnitWidth = (area.width - gap * CGFloat(row.count - 1)) / units
            var x = area.minX
            for (c, key) in row.enumerated() {
                let w = rowUnitWidth * key.width
                caps[r][c].frame = CGRect(x: x.rounded(), y: y, width: (x + w).rounded() - x.rounded(), height: h)
                x += w + gap
            }
            y += h + gap
        }
    }

    /// The key under a touch; touches in the gaps go to the nearest key.
    private func keyIndex(at point: CGPoint) -> KeyIndex? {
        var best: (KeyIndex, CGFloat)?
        for (r, row) in caps.enumerated() {
            for (c, cap) in row.enumerated() {
                let f = cap.frame
                let dx = max(f.minX - point.x, 0, point.x - f.maxX)
                let dy = max(f.minY - point.y, 0, point.y - f.maxY)
                let d = dx * dx + dy * dy
                if d == 0 { return KeyIndex(row: r, col: c) }
                if best == nil || d < best!.1 { best = (KeyIndex(row: r, col: c), d) }
            }
        }
        guard let best, best.1 <= Self.gap * Self.gap * 4 else { return nil }
        return best.0
    }

    private func keyAt(_ i: KeyIndex) -> Key { rows[i.row][i.col] }
    private func capAt(_ i: KeyIndex) -> KeyCapView { caps[i.row][i.col] }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let point = touch.location(in: self)
            guard let index = keyIndex(at: point) else { continue }
            let id = ObjectIdentifier(touch)
            touchStates[id] = TouchState(index: index, start: point)
            press(id)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard var state = touchStates[id] else { continue }
            let point = touch.location(in: self)
            switch state.mode {
            case .alternates:
                // Slide left of where you started for the main character, otherwise the other one.
                let useAlternate = point.x > state.start.x - 14
                state.mode = .alternates(useAlternate: useAlternate)
                touchStates[id] = state
                showAlternates(for: state.index, useAlternate: useAlternate, touch: id)
            case .cursor(let anchor):
                let stepX: CGFloat = 11
                let stepY: CGFloat = 22
                let dx = Int((point.x - anchor.x) / stepX)
                let dy = Int((point.y - anchor.y) / stepY)
                guard dx != 0 || dy != 0 else { continue }
                for _ in 0..<abs(dx) { tapNavigation(dx > 0 ? KeySym.right : KeySym.left) }
                for _ in 0..<abs(dy) { tapNavigation(dy > 0 ? KeySym.down : KeySym.up) }
                state.mode = .cursor(anchor: CGPoint(x: anchor.x + CGFloat(dx) * stepX,
                                                     y: anchor.y + CGFloat(dy) * stepY))
                touchStates[id] = state
                HapticEngine.shared.play(.key)
            case .normal:
                break
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard let state = touchStates.removeValue(forKey: id) else { continue }
            release(state, id: id)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }

    private var shiftActive: Bool {
        (held[.shift] ?? 0) > 0 || oneShot.contains(.shift)
    }

    private func press(_ id: ObjectIdentifier) {
        guard var state = touchStates[id] else { return }
        let index = state.index
        let key = keyAt(index)
        capAt(index).isPressed = true
        HapticEngine.shared.play(.key)

        switch key.kind {
        case .modifier(let m):
            pressModifier(m)
            refresh()

        case .capsLock:
            capsOn.toggle()
            refresh()

        case .character(let base, let shifted, _):
            showPreview(String(character(for: key, alternate: false)), over: capAt(index), touch: id)
            if base != shifted {
                schedule(id, after: 0.42) { [weak self] in
                    guard let self, var s = self.touchStates[id], case .normal = s.mode else { return }
                    s.mode = .alternates(useAlternate: true)
                    self.touchStates[id] = s
                    self.showAlternates(for: index, useAlternate: true, touch: id)
                    HapticEngine.shared.play(.click)
                }
            }

        case .space:
            schedule(id, after: 0.45) { [weak self] in
                guard let self, var s = self.touchStates[id], case .normal = s.mode else { return }
                s.mode = .cursor(anchor: s.start)
                self.touchStates[id] = s
                self.cursorMode = true
                HapticEngine.shared.play(.press)
            }

        case .action(let keysym, let repeats):
            prepareHeldModifiers()
            state.wrapped = beginOneShotWrap()
            state.sentKeysym = keysym
            touchStates[id] = state
            send?(keysym, true)
            if repeats { startRepeat(keysym, touch: id) }
        }
    }

    private func release(_ state: TouchState, id: ObjectIdentifier) {
        let key = keyAt(state.index)
        capAt(state.index).isPressed = false
        holdTimers.removeValue(forKey: id)?.cancel()
        repeatTimers.removeValue(forKey: id)?.invalidate()
        if previewTouch == id { hidePreview() }

        switch key.kind {
        case .modifier(let m):
            releaseModifier(m)
            refresh()

        case .capsLock:
            break

        case .character:
            var alternate = false
            if case .alternates(let useAlternate) = state.mode { alternate = useAlternate }
            type(character(for: key, alternate: alternate))

        case .space:
            if state.isCursor {
                cursorMode = touchStates.values.contains { $0.isCursor }
            } else {
                type(" ")
            }

        case .action:
            if let keysym = state.sentKeysym { send?(keysym, false) }
            for k in state.wrapped.reversed() { send?(k, false) }
            finishOneShot(afterNavigation: key.isNavigation)
        }
    }

    /// The character a key types right now (its other character when `alternate`).
    private func character(for key: Key, alternate: Bool) -> Character {
        guard case .character(let base, let shifted, let isLetter) = key.kind else { return " " }
        var upper = isLetter ? (shiftActive != capsOn) : shiftActive
        if alternate { upper.toggle() }
        return upper ? shifted : base
    }

    /// Types one character as a press and release, with any active modifiers around it.
    private func type(_ ch: Character) {
        guard let keysym = ch.unicodeScalars.first?.value else { return }
        prepareHeldModifiers()
        let wrap = beginOneShotWrap()
        send?(keysym, true)
        send?(keysym, false)
        for k in wrap.reversed() { send?(k, false) }
        finishOneShot(afterNavigation: false)
    }

    /// An arrow press from the space-bar cursor, keeping Shift etc. for selection.
    private func tapNavigation(_ keysym: UInt32) {
        prepareHeldModifiers()
        let wrap = beginOneShotWrap()
        send?(keysym, true)
        send?(keysym, false)
        for k in wrap.reversed() { send?(k, false) }
        finishOneShot(afterNavigation: true)
    }

    private func schedule(_ id: ObjectIdentifier, after delay: TimeInterval, _ work: @escaping () -> Void) {
        let item = DispatchWorkItem(block: work)
        holdTimers[id]?.cancel()
        holdTimers[id] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Repeats a held key like a hardware keyboard: a pause, then a steady stream of key-downs.
    private func startRepeat(_ keysym: UInt32, touch id: ObjectIdentifier) {
        schedule(id, after: 0.4) { [weak self] in
            guard let self, self.touchStates[id] != nil else { return }
            let timer = Timer(timeInterval: 0.045, repeats: true) { [weak self] t in
                guard let self, self.touchStates[id] != nil else {
                    t.invalidate()
                    return
                }
                self.send?(keysym, true)
            }
            RunLoop.main.add(timer, forMode: .common)
            self.repeatTimers[id] = timer
        }
    }

    // MARK: Modifiers

    /// Makes sure physically held modifiers are down on the PC before a key.
    private func prepareHeldModifiers() {
        for (m, count) in held where count > 0 {
            usedWhileHeld.insert(m)
            sendModifierDownIfNeeded(m)
        }
    }

    /// Presses tapped modifiers that aren't also held; returns them so they can be released.
    private func beginOneShotWrap() -> [UInt32] {
        let wrap = Modifier.allCases.filter { oneShot.contains($0) && (held[$0] ?? 0) == 0 }.map(\.keysym)
        for k in wrap { send?(k, true) }
        return wrap
    }

    /// Tapped modifiers last for one key or, after an arrow, for a short run of arrows.
    private func finishOneShot(afterNavigation: Bool) {
        guard !oneShot.isEmpty else { return }
        oneShotExpiry?.cancel()
        if afterNavigation {
            let item = DispatchWorkItem { [weak self] in
                self?.oneShot.removeAll()
                self?.refresh()
            }
            oneShotExpiry = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: item)
        } else {
            oneShot.removeAll()
            refresh()
        }
    }

    private func pressModifier(_ m: Modifier) {
        held[m, default: 0] += 1
        guard held[m] == 1 else { return }
        usedWhileHeld.remove(m)
        // Don't tell the PC yet: a quick tap shouldn't send a lone Alt (which opens menus).
        // If it's still held after a moment, it's a hold (e.g. Ctrl + trackpad click).
        let work = DispatchWorkItem { [weak self] in
            guard let self, (self.held[m] ?? 0) > 0 else { return }
            self.usedWhileHeld.insert(m)
            self.sendModifierDownIfNeeded(m)
            self.refresh()
        }
        modifierTimers[m]?.cancel()
        modifierTimers[m] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func releaseModifier(_ m: Modifier) {
        let remaining = max(0, (held[m] ?? 1) - 1)
        held[m] = remaining
        guard remaining == 0 else { return }
        modifierTimers.removeValue(forKey: m)?.cancel()

        let wasUsed = usedWhileHeld.contains(m)
        usedWhileHeld.remove(m)
        if downSent.contains(m) {
            downSent.remove(m)
            send?(m.keysym, false)
        }
        guard !wasUsed else { return }

        // A quick tap.
        if m == .win {
            send?(m.keysym, true)
            send?(m.keysym, false)
        } else if oneShot.contains(m) {
            oneShot.remove(m)
            oneShotExpiry?.cancel()
        } else {
            oneShot.insert(m)
        }
    }

    private func sendModifierDownIfNeeded(_ m: Modifier) {
        guard !downSent.contains(m) else { return }
        downSent.insert(m)
        send?(m.keysym, true)
    }

    /// Lifts every key and modifier (view going away, disconnect).
    func releaseAll() {
        for (id, state) in touchStates {
            if let keysym = state.sentKeysym { send?(keysym, false) }
            for k in state.wrapped.reversed() { send?(k, false) }
            holdTimers.removeValue(forKey: id)?.cancel()
            repeatTimers.removeValue(forKey: id)?.invalidate()
        }
        touchStates.removeAll()
        for row in caps { for cap in row { cap.isPressed = false } }
        for m in downSent { send?(m.keysym, false) }
        downSent.removeAll()
        for timer in modifierTimers.values { timer.cancel() }
        modifierTimers.removeAll()
        oneShotExpiry?.cancel()
        held.removeAll()
        usedWhileHeld.removeAll()
        oneShot.removeAll()
        cursorMode = false
        hidePreview()
        refresh()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { releaseAll() }
    }

    private func refresh() {
        let shift = shiftActive
        for (r, row) in rows.enumerated() {
            for (c, key) in row.enumerated() {
                let cap = caps[r][c]
                cap.dimmed = cursorMode && !key.isSpace
                switch key.kind {
                case .character(let base, let shifted, let isLetter):
                    if isLetter {
                        cap.title = String(shift != capsOn ? shifted : base)
                    } else {
                        cap.setLegends(primary: String(base), secondary: String(shifted), secondaryActive: shift)
                    }
                case .modifier(let m):
                    cap.latch = oneShot.contains(m) ? .once : .none
                case .capsLock:
                    cap.lightOn = capsOn
                case .space:
                    cap.title = cursorMode ? "\u{2190}  \u{2191}  \u{2193}  \u{2192}" : ""
                case .action:
                    break
                }
            }
        }
    }

    // MARK: Key preview

    private func showPreview(_ text: String, over cap: KeyCapView, touch: ObjectIdentifier) {
        placePreview(over: cap, wide: false)
        preview.show(primary: text, alternate: nil, alternateSelected: false)
        previewTouch = touch
    }

    private func showAlternates(for index: KeyIndex, useAlternate: Bool, touch: ObjectIdentifier) {
        let key = keyAt(index)
        placePreview(over: capAt(index), wide: true)
        preview.show(primary: String(character(for: key, alternate: false)),
                     alternate: String(character(for: key, alternate: true)),
                     alternateSelected: useAlternate)
        previewTouch = touch
    }

    private func placePreview(over cap: KeyCapView, wide: Bool) {
        let f = cap.frame
        let w = max(f.width * (wide ? 2.4 : 1.5), wide ? 88 : 44)
        let h = max(f.height * 1.15, 40)
        var x = f.midX - w / 2
        x = min(max(x, 0), bounds.width - w)
        preview.frame = CGRect(x: x, y: f.minY - h - 4, width: w, height: h)
        preview.isHidden = false
        bringSubviewToFront(preview)
    }

    private func hidePreview() {
        preview.isHidden = true
        previewTouch = nil
    }
}

// MARK: - Key cap

private final class KeyCapView: UIView {
    enum LatchStyle { case none, once }

    private let label = UILabel()
    private let secondaryLabel = UILabel()
    private let light = UIView()
    private let sheen = CAGradientLayer()
    private let isSpecial: Bool
    private let isWide: Bool

    var title: String = "" {
        didSet { label.text = title }
    }

    var isPressed = false {
        didSet { if isPressed != oldValue { restyle() } }
    }

    var latch: LatchStyle = .none {
        didSet { if latch != oldValue { restyle() } }
    }

    var lightOn = false {
        didSet { light.backgroundColor = lightOn ? UIColor.systemGreen : UIColor(white: 0.4, alpha: 1) }
    }

    var dimmed = false {
        didSet {
            guard dimmed != oldValue else { return }
            UIView.animate(withDuration: 0.15) { self.alpha = self.dimmed ? 0.25 : 1 }
        }
    }

    init(key: PCKeyboardView.Key) {
        isSpecial = key.isSpecial
        isWide = key.width >= 1.3 && key.isSpecial
        var hasLight = false
        if case .capsLock = key.kind { hasLight = true }
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous
        // A crisp darker lip along the bottom edge gives each key some depth.
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.55
        layer.shadowRadius = 0
        layer.shadowOffset = CGSize(width: 0, height: 1.5)

        sheen.colors = [UIColor(white: 1, alpha: 0.07).cgColor, UIColor(white: 1, alpha: 0).cgColor]
        sheen.cornerRadius = 6
        sheen.cornerCurve = .continuous
        layer.addSublayer(sheen)

        label.textAlignment = isWide ? .left : .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.5
        label.font = .systemFont(ofSize: isSpecial ? (isWide ? 12 : 14) : 20, weight: isSpecial ? .medium : .regular)
        label.textColor = .white
        addSubview(label)

        secondaryLabel.textAlignment = .center
        secondaryLabel.font = .systemFont(ofSize: 11, weight: .medium)
        secondaryLabel.textColor = UIColor(white: 1, alpha: 0.5)
        secondaryLabel.isHidden = true
        addSubview(secondaryLabel)

        light.isHidden = !hasLight
        light.layer.cornerRadius = 2.5
        light.backgroundColor = UIColor(white: 0.4, alpha: 1)
        addSubview(light)

        title = key.label
        label.text = key.label // didSet doesn't run inside init
        restyle()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Two legends, like a real key: the shifted character small on top, the main one below.
    func setLegends(primary: String, secondary: String, secondaryActive: Bool) {
        let firstTime = secondaryLabel.isHidden
        secondaryLabel.isHidden = false
        secondaryLabel.text = secondary
        label.text = primary
        secondaryLabel.textColor = UIColor(white: 1, alpha: secondaryActive ? 1 : 0.5)
        label.textColor = UIColor(white: 1, alpha: secondaryActive ? 0.5 : 1)
        if firstTime {
            label.font = .systemFont(ofSize: 16, weight: .regular)
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        sheen.frame = bounds
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 6).cgPath
        let w = bounds.width
        let h = bounds.height
        if !secondaryLabel.isHidden {
            secondaryLabel.frame = CGRect(x: 2, y: h * 0.08, width: w - 4, height: h * 0.4)
            label.frame = CGRect(x: 2, y: h * 0.42, width: w - 4, height: h * 0.52)
        } else if isWide {
            label.frame = CGRect(x: 7, y: h * 0.45, width: w - 12, height: h * 0.5)
        } else {
            label.frame = bounds.insetBy(dx: 2, dy: 1)
        }
        light.frame = CGRect(x: w - 10, y: 5, width: 5, height: 5)
    }

    private func restyle() {
        let base = isSpecial ? UIColor(white: 0.21, alpha: 1) : UIColor(white: 0.30, alpha: 1)
        switch (isPressed, latch) {
        case (true, _):
            backgroundColor = UIColor(white: 0.52, alpha: 1)
        case (false, .once):
            backgroundColor = UIColor.tintColor.withAlphaComponent(0.55)
        default:
            backgroundColor = base
        }
        // Pressed keys sit down onto their lip.
        transform = isPressed ? CGAffineTransform(translationX: 0, y: 1) : .identity
        layer.shadowOffset = CGSize(width: 0, height: isPressed ? 0.5 : 1.5)
    }
}

// MARK: - Key preview bubble

private final class KeyPreviewView: UIView {
    private let primary = UILabel()
    private let alternate = UILabel()
    private let highlight = UIView()
    private var showsAlternate = false
    private var alternateSelected = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = UIColor(white: 0.46, alpha: 1)
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.4
        layer.shadowRadius = 6
        layer.shadowOffset = CGSize(width: 0, height: 2)
        highlight.backgroundColor = .tintColor
        highlight.layer.cornerRadius = 7
        highlight.layer.cornerCurve = .continuous
        addSubview(highlight)
        for l in [primary, alternate] {
            l.textAlignment = .center
            l.font = .systemFont(ofSize: 28, weight: .regular)
            l.adjustsFontSizeToFitWidth = true
            l.minimumScaleFactor = 0.5
            l.textColor = .white
            addSubview(l)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(primary text: String, alternate alt: String?, alternateSelected selected: Bool) {
        primary.text = text
        alternate.text = alt
        showsAlternate = alt != nil
        alternateSelected = selected
        alternate.isHidden = !showsAlternate
        highlight.isHidden = !showsAlternate
        setNeedsLayout()
        layoutIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds.insetBy(dx: 4, dy: 4)
        if showsAlternate {
            let half = b.width / 2
            primary.frame = CGRect(x: b.minX, y: b.minY, width: half, height: b.height)
            alternate.frame = CGRect(x: b.minX + half, y: b.minY, width: half, height: b.height)
            highlight.frame = alternateSelected ? alternate.frame : primary.frame
        } else {
            primary.frame = b
        }
    }
}
