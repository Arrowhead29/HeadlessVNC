import UIKit

/// A full PC keyboard for laptop mode. Unlike the iOS keyboard it sends real key-down and
/// key-up events, so holding a key repeats on the PC, and Alt+Tab, Shift-click, Ctrl+drag etc.
/// work.
///
/// Modifiers: hold Shift/Ctrl/Alt with one finger while pressing keys (or using the trackpad),
/// or tap one to apply it to the next key only. Win behaves like a real key: tap opens Start,
/// hold it and press another key for shortcuts. Caps Lock is a toggle.
///
/// VNC servers (TightVNC included) type exactly the character in the keysym and adjust Shift
/// and Caps Lock themselves, so "A" must be sent as the keysym for "A", not "a" + Shift.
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
            case action(UInt32)
            case modifier(Modifier)
            case capsLock
        }

        let label: String
        let kind: Kind
        let width: CGFloat

        var isSpecial: Bool {
            if case .character = kind { return false }
            return true
        }

        var modifier: Modifier? {
            if case .modifier(let m) = kind { return m }
            return nil
        }
    }

    private struct KeyIndex: Hashable {
        let row: Int
        let col: Int
    }

    /// (keysym, isDown)
    var send: ((UInt32, Bool) -> Void)?

    // Geometry
    static let gap: CGFloat = 4
    static let inset: CGFloat = 1
    /// Key height / key width for a standard key; function row is shorter.
    static let keyAspect: CGFloat = 0.95
    static let rowWeights: [CGFloat] = [0.72, 1, 1, 1, 1, 1]

    private let rows: [[Key]]
    private var caps: [[KeyCapView]] = []
    private let preview = KeyPreviewView()
    private var previewTouch: ObjectIdentifier?

    // State
    private var touchKeys: [ObjectIdentifier: KeyIndex] = [:]
    private var sentKeysym: [ObjectIdentifier: UInt32] = [:]
    private var wrapped: [ObjectIdentifier: [UInt32]] = [:]
    /// Modifiers armed for the next key only (tap).
    private var oneShot: Set<Modifier> = []
    /// Fingers currently on each modifier.
    private var held: [Modifier: Int] = [:]
    /// Held modifiers whose key-down has been sent to the PC.
    private var downSent: Set<Modifier> = []
    /// Held modifiers that were used (a key pressed, or held long enough to count as a hold).
    private var usedWhileHeld: Set<Modifier> = []
    private var holdTimers: [Modifier: DispatchWorkItem] = [:]
    private var capsOn = false
    private let feedback = UIImpactFeedbackGenerator(style: .light)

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
        func action(_ label: String, _ keysym: UInt32, width: CGFloat = 1) -> Key {
            Key(label: label, kind: .action(keysym), width: width)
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
        functionRow.append(action("del", KeySym.delete))

        var numberRow: [Key] = [char("`", "~")]
        for (base, shifted) in digits { numberRow.append(char(base, shifted)) }
        numberRow.append(char("-", "_"))
        numberRow.append(char("=", "+"))
        numberRow.append(action("⌫", KeySym.backspace, width: 1.6))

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
        bottomRow.append(action("↑", KeySym.up))
        bottomRow.append(mod("shift", .shift, width: 1.4))

        let spaceRow: [Key] = [
            mod("ctrl", .ctrl, width: 1.3),
            mod("win", .win, width: 1.2),
            mod("alt", .alt, width: 1.2),
            Key(label: "", kind: .character(base: " ", shifted: " ", isLetter: false), width: 6.7),
            mod("alt", .alt, width: 1.2),
            action("←", KeySym.left),
            action("↓", KeySym.down),
            action("→", KeySym.right),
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

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let index = keyIndex(at: touch.location(in: self)) else { continue }
            let id = ObjectIdentifier(touch)
            touchKeys[id] = index
            press(index, id: id)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            if let index = touchKeys.removeValue(forKey: id) { release(index, id: id) }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }

    private var shiftActive: Bool {
        (held[.shift] ?? 0) > 0 || oneShot.contains(.shift)
    }

    private func press(_ index: KeyIndex, id: ObjectIdentifier) {
        let key = rows[index.row][index.col]
        let cap = caps[index.row][index.col]
        cap.isPressed = true
        if AppSettings.haptics { feedback.impactOccurred(intensity: 0.55) }

        switch key.kind {
        case .modifier(let m):
            pressModifier(m)
            refresh()
            return
        case .capsLock:
            capsOn.toggle()
            refresh()
            return
        case .action, .character:
            break
        }

        // Physically held modifiers: make sure the PC sees them down before this key.
        for (m, count) in held where count > 0 {
            usedWhileHeld.insert(m)
            sendModifierDownIfNeeded(m)
        }

        // Tapped (one-shot) modifiers that aren't held wrap just this key.
        let wrap = Modifier.allCases
            .filter { oneShot.contains($0) && (held[$0] ?? 0) == 0 }
            .map(\.keysym)
        for k in wrap { send?(k, true) }
        wrapped[id] = wrap

        let keysym: UInt32
        switch key.kind {
        case .character(let base, let shifted, let isLetter):
            let upper = isLetter ? (shiftActive != capsOn) : shiftActive
            let ch = upper ? shifted : base
            keysym = ch.unicodeScalars.first.map { $0.value } ?? 0x20
            if !key.label.isEmpty { showPreview(String(ch), over: cap, touch: id) }
        case .action(let ks):
            keysym = ks
        default:
            return
        }
        sentKeysym[id] = keysym
        send?(keysym, true)
    }

    private func release(_ index: KeyIndex, id: ObjectIdentifier) {
        let key = rows[index.row][index.col]
        caps[index.row][index.col].isPressed = false
        if previewTouch == id { hidePreview() }

        switch key.kind {
        case .modifier(let m):
            releaseModifier(m)
            refresh()
            return
        case .capsLock:
            return
        case .action, .character:
            break
        }

        if let keysym = sentKeysym.removeValue(forKey: id) { send?(keysym, false) }
        for k in (wrapped.removeValue(forKey: id) ?? []).reversed() { send?(k, false) }
        if !oneShot.isEmpty {
            oneShot.removeAll()
            refresh()
        }
    }

    // MARK: Modifiers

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
        holdTimers[m]?.cancel()
        holdTimers[m] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func releaseModifier(_ m: Modifier) {
        let remaining = max(0, (held[m] ?? 1) - 1)
        held[m] = remaining
        guard remaining == 0 else { return }
        holdTimers.removeValue(forKey: m)?.cancel()

        let wasUsed = usedWhileHeld.contains(m)
        usedWhileHeld.remove(m)
        if downSent.contains(m) {
            downSent.remove(m)
            send?(m.keysym, false)
        }
        guard !wasUsed else { return }

        // A quick tap.
        if m == .win {
            // Win is a plain key: a tap is a press (opens Start).
            send?(m.keysym, true)
            send?(m.keysym, false)
        } else if oneShot.contains(m) {
            oneShot.remove(m)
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
        for (id, _) in touchKeys {
            if let keysym = sentKeysym.removeValue(forKey: id) { send?(keysym, false) }
            for k in (wrapped.removeValue(forKey: id) ?? []).reversed() { send?(k, false) }
        }
        for row in caps { for cap in row { cap.isPressed = false } }
        touchKeys.removeAll()
        for m in downSent { send?(m.keysym, false) }
        downSent.removeAll()
        for timer in holdTimers.values { timer.cancel() }
        holdTimers.removeAll()
        held.removeAll()
        usedWhileHeld.removeAll()
        oneShot.removeAll()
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
                switch key.kind {
                case .character(let base, let shifted, let isLetter):
                    guard !key.label.isEmpty else { continue }
                    let upper = isLetter ? (shift != capsOn) : shift
                    cap.title = String(upper ? shifted : base)
                case .modifier(let m):
                    cap.latch = oneShot.contains(m) ? .once : .none
                case .capsLock:
                    cap.latch = capsOn ? .locked : .none
                case .action:
                    break
                }
            }
        }
    }

    // MARK: Key preview

    private func showPreview(_ text: String, over cap: KeyCapView, touch: ObjectIdentifier) {
        let f = cap.frame
        let w = max(f.width * 1.5, 44)
        let h = f.height * 1.15
        var x = f.midX - w / 2
        x = min(max(x, 0), bounds.width - w)
        preview.frame = CGRect(x: x, y: f.minY - h - 4, width: w, height: h)
        preview.text = text
        preview.isHidden = false
        bringSubviewToFront(preview)
        previewTouch = touch
    }

    private func hidePreview() {
        preview.isHidden = true
        previewTouch = nil
    }
}

// MARK: - Key cap

private final class KeyCapView: UIView {
    enum LatchStyle { case none, once, locked }

    private let label = UILabel()
    private let isSpecial: Bool

    var title: String = "" {
        didSet { label.text = title }
    }

    var isPressed = false {
        didSet { if isPressed != oldValue { restyle() } }
    }

    var latch: LatchStyle = .none {
        didSet { if latch != oldValue { restyle() } }
    }

    init(key: PCKeyboardView.Key) {
        isSpecial = key.isSpecial
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.5
        label.font = .systemFont(ofSize: isSpecial ? 14 : 20, weight: isSpecial ? .medium : .regular)
        label.textColor = .white
        addSubview(label)
        title = key.label
        label.text = key.label // didSet doesn't run inside init
        restyle()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 2, dy: 1)
    }

    private func restyle() {
        let base = isSpecial ? UIColor(white: 0.24, alpha: 1) : UIColor(white: 0.32, alpha: 1)
        switch (isPressed, latch) {
        case (true, _):
            backgroundColor = UIColor(white: 0.55, alpha: 1)
        case (false, .locked):
            backgroundColor = .tintColor
        case (false, .once):
            backgroundColor = UIColor.tintColor.withAlphaComponent(0.45)
        default:
            backgroundColor = base
        }
    }
}

// MARK: - Key preview bubble

private final class KeyPreviewView: UIView {
    private let label = UILabel()

    var text: String = "" {
        didSet { label.text = text }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = UIColor(white: 0.5, alpha: 1)
        layer.cornerRadius = 9
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.4
        layer.shadowRadius = 6
        layer.shadowOffset = CGSize(width: 0, height: 2)
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 30, weight: .regular)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.5
        label.textColor = .white
        addSubview(label)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 4, dy: 2)
    }
}
