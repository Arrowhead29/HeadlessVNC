import UIKit

/// A full PC keyboard for laptop mode. Unlike the iOS keyboard it sends real key-down and
/// key-up events, so holding a key repeats on the PC, and Alt+Tab, Shift-click, Ctrl+drag etc.
/// work. Modifiers can be held with one finger, or tapped: once = next key only, twice = locked.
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

    private enum Latch { case off, once, locked }

    struct Key {
        let label: String
        let shifted: String?
        let keysym: UInt32
        let width: CGFloat
        let modifier: Modifier?
        let isSpecial: Bool

        init(_ label: String, _ keysym: UInt32, shifted: String? = nil, width: CGFloat = 1,
             modifier: Modifier? = nil, special: Bool = false) {
            self.label = label
            self.shifted = shifted
            self.keysym = keysym
            self.width = width
            self.modifier = modifier
            self.isSpecial = special || modifier != nil
        }
    }

    private struct KeyIndex: Hashable {
        let row: Int
        let col: Int
    }

    /// (keysym, isDown)
    var send: ((UInt32, Bool) -> Void)?

    private let rows: [[Key]]
    private let rowWeights: [CGFloat]
    private var caps: [[KeyCapView]] = []
    private var touchKeys: [ObjectIdentifier: KeyIndex] = [:]
    private var latches: [Modifier: Latch] = [:]
    private var held: [Modifier: Int] = [:]
    private var usedWhileHeld: Set<Modifier> = []
    private var wrapped: [ObjectIdentifier: [UInt32]] = [:]
    private let feedback = UIImpactFeedbackGenerator(style: .light)
    private let gap: CGFloat = 5

    override init(frame: CGRect) {
        rows = PCKeyboardView.layout()
        rowWeights = [0.8, 1, 1, 1, 1, 1]
        super.init(frame: frame)
        isMultipleTouchEnabled = true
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
        refresh()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Layout

    private static func layout() -> [[Key]] {
        func letter(_ c: Character) -> Key {
            Key(String(c), UInt32(c.asciiValue!), shifted: String(c).uppercased())
        }
        func char(_ base: Character, _ shifted: Character) -> Key {
            Key(String(base), UInt32(base.asciiValue!), shifted: String(shifted))
        }
        let digits: [(Character, Character)] = [
            ("1", "!"), ("2", "@"), ("3", "#"), ("4", "$"), ("5", "%"),
            ("6", "^"), ("7", "&"), ("8", "*"), ("9", "("), ("0", ")"),
        ]

        var functionRow: [Key] = [Key("esc", KeySym.escape, special: true)]
        for n in 1...12 { functionRow.append(Key("F\(n)", KeySym.function(n), special: true)) }
        functionRow.append(Key("del", KeySym.delete, special: true))

        var numberRow: [Key] = [char("`", "~")]
        for (base, shifted) in digits { numberRow.append(char(base, shifted)) }
        numberRow.append(char("-", "_"))
        numberRow.append(char("=", "+"))
        numberRow.append(Key("⌫", KeySym.backspace, width: 1.6, special: true))

        var topRow: [Key] = [Key("tab", KeySym.tab, width: 1.4, special: true)]
        for c in "qwertyuiop" { topRow.append(letter(c)) }
        topRow.append(char("[", "{"))
        topRow.append(char("]", "}"))
        topRow.append(Key("\\", 0x5C, shifted: "|", width: 1.2))

        var homeRow: [Key] = [Key("caps", KeySym.capsLock, width: 1.7, special: true)]
        for c in "asdfghjkl" { homeRow.append(letter(c)) }
        homeRow.append(char(";", ":"))
        homeRow.append(char("'", "\""))
        homeRow.append(Key("enter", KeySym.returnKey, width: 1.9, special: true))

        var bottomRow: [Key] = [Key("shift", KeySym.shiftL, width: 2.2, modifier: .shift)]
        for c in "zxcvbnm" { bottomRow.append(letter(c)) }
        bottomRow.append(char(",", "<"))
        bottomRow.append(char(".", ">"))
        bottomRow.append(char("/", "?"))
        bottomRow.append(Key("↑", KeySym.up, special: true))
        bottomRow.append(Key("shift", KeySym.shiftR, width: 1.4, modifier: .shift))

        let spaceRow: [Key] = [
            Key("ctrl", KeySym.controlL, width: 1.3, modifier: .ctrl),
            Key("win", KeySym.superL, width: 1.2, modifier: .win),
            Key("alt", KeySym.altL, width: 1.2, modifier: .alt),
            Key("", 0x20, width: 6.7),
            Key("alt", KeySym.altR, width: 1.2, modifier: .alt),
            Key("←", KeySym.left, special: true),
            Key("↓", KeySym.down, special: true),
            Key("→", KeySym.right, special: true),
        ]
        return [functionRow, numberRow, topRow, homeRow, bottomRow, spaceRow]
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let area = bounds.insetBy(dx: 2, dy: 2)
        guard area.width > 0, area.height > 0 else { return }
        let totalWeight = rowWeights.reduce(0, +)
        let rowGaps = gap * CGFloat(rows.count - 1)

        // Laptop-like proportions: a standard key is about 0.8 as tall as it is wide.
        // Never stretch taller than that; if there's spare height, center the keyboard.
        let referenceRow = rows[1]
        let referenceUnits = referenceRow.reduce(0) { $0 + $1.width }
        let unitWidth = (area.width - gap * CGFloat(referenceRow.count - 1)) / referenceUnits
        let idealHeight = unitWidth * 0.8 * totalWeight + rowGaps
        let height = min(area.height, idealHeight)
        var y = area.minY + ((area.height - height) / 2).rounded(.down)

        for (r, row) in rows.enumerated() {
            let h = ((height - rowGaps) * rowWeights[r] / totalWeight).rounded(.down)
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

    private func keyIndex(at point: CGPoint) -> KeyIndex? {
        for (r, row) in caps.enumerated() {
            for (c, cap) in row.enumerated() where cap.frame.insetBy(dx: -gap / 2, dy: -gap / 2).contains(point) {
                return KeyIndex(row: r, col: c)
            }
        }
        return nil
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

    private func press(_ index: KeyIndex, id: ObjectIdentifier) {
        let key = rows[index.row][index.col]
        caps[index.row][index.col].isPressed = true
        if AppSettings.haptics { feedback.impactOccurred(intensity: 0.55) }

        if let m = key.modifier {
            held[m, default: 0] += 1
            if held[m] == 1 {
                usedWhileHeld.remove(m)
                if (latches[m] ?? .off) == .off { send?(m.keysym, true) }
            }
            refresh()
            return
        }

        for (m, count) in held where count > 0 { usedWhileHeld.insert(m) }
        // Latched modifiers that aren't physically held wrap this one key press.
        let wrap = Modifier.allCases
            .filter { (latches[$0] ?? .off) != .off && (held[$0] ?? 0) == 0 }
            .map(\.keysym)
        for k in wrap { send?(k, true) }
        wrapped[id] = wrap
        send?(key.keysym, true)
    }

    private func release(_ index: KeyIndex, id: ObjectIdentifier) {
        let key = rows[index.row][index.col]
        caps[index.row][index.col].isPressed = false

        if let m = key.modifier {
            let remaining = max(0, (held[m] ?? 1) - 1)
            held[m] = remaining
            guard remaining == 0 else { return }
            let latch = latches[m] ?? .off
            if latch == .off { send?(m.keysym, false) }
            if !usedWhileHeld.contains(m) {
                // A tap (not used as a held modifier): off → once → locked → off
                switch latch {
                case .off: latches[m] = .once
                case .once: latches[m] = .locked
                case .locked: latches[m] = .off
                }
            }
            usedWhileHeld.remove(m)
            refresh()
            return
        }

        send?(key.keysym, false)
        for k in (wrapped.removeValue(forKey: id) ?? []).reversed() { send?(k, false) }
        var changed = false
        for m in Modifier.allCases where latches[m] == .once {
            latches[m] = .off
            changed = true
        }
        if changed { refresh() }
    }

    /// Lifts every key and modifier (view going away, page switch, disconnect).
    func releaseAll() {
        for (id, index) in touchKeys {
            let key = rows[index.row][index.col]
            if key.modifier == nil {
                send?(key.keysym, false)
                for k in (wrapped.removeValue(forKey: id) ?? []).reversed() { send?(k, false) }
            }
            caps[index.row][index.col].isPressed = false
        }
        touchKeys.removeAll()
        for (m, count) in held where count > 0 && (latches[m] ?? .off) == .off {
            send?(m.keysym, false)
        }
        held.removeAll()
        latches.removeAll()
        refresh()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { releaseAll() }
    }

    private func refresh() {
        let shiftOn = (held[.shift] ?? 0) > 0 || (latches[.shift] ?? .off) != .off
        for (r, row) in rows.enumerated() {
            for (c, key) in row.enumerated() {
                let cap = caps[r][c]
                cap.title = shiftOn ? (key.shifted ?? key.label) : key.label
                if let m = key.modifier {
                    switch latches[m] ?? .off {
                    case .off: cap.latch = .none
                    case .once: cap.latch = .once
                    case .locked: cap.latch = .locked
                    }
                }
            }
        }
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
        layer.cornerRadius = 7
        layer.cornerCurve = .continuous
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.5
        label.font = .systemFont(ofSize: isSpecial ? 13 : 18, weight: isSpecial ? .medium : .regular)
        label.textColor = .white
        addSubview(label)
        title = key.label
        label.text = key.label
        restyle()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 3, dy: 2)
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
