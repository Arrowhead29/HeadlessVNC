import Foundation

/// Turns the app's key presses (X11 keysyms, as VNC uses) into what Sunshine expects:
/// Windows virtual-key codes for real key presses, or plain text when a character can't be typed
/// with the keys actually held down (like a capital letter from the on-screen keyboard).
struct SunshineKeyMapper {
    enum Action {
        case key(vk: UInt8, down: Bool)
        case text(String)
        case none
    }

    static let modifierShift: UInt8 = 0x01
    static let modifierControl: UInt8 = 0x02
    static let modifierAlt: UInt8 = 0x04
    static let modifierMeta: UInt8 = 0x08

    /// Shift, Ctrl, Alt, Windows currently held (MODIFIER_* bits).
    private(set) var modifiers: UInt8 = 0
    private var heldModifierKeys: [UInt32: UInt8] = [:]
    /// What each held key was sent as, so its release matches.
    private var sentAsKey: [UInt32: UInt8] = [:]

    mutating func reset() {
        modifiers = 0
        heldModifierKeys = [:]
        sentAsKey = [:]
    }

    /// All keys currently held down, to release when the session ends.
    var heldKeys: [UInt8] { Array(sentAsKey.values) }

    mutating func map(_ keysym: UInt32, down: Bool) -> Action {
        if case let (vk, bit)? = Self.modifierKeys[keysym] {
            if down {
                heldModifierKeys[keysym] = bit
                sentAsKey[keysym] = vk
            } else {
                heldModifierKeys[keysym] = nil
                sentAsKey[keysym] = nil
            }
            modifiers = heldModifierKeys.values.reduce(0) { $0 | $1 }
            return .key(vk: vk, down: down)
        }

        if !down {
            guard let vk = sentAsKey.removeValue(forKey: keysym) else { return .none }
            return .key(vk: vk, down: false)
        }

        if let vk = Self.specialKeys[keysym] {
            sentAsKey[keysym] = vk
            return .key(vk: vk, down: true)
        }

        guard let scalar = Self.scalar(for: keysym) else { return .none }
        let shortcutHeld = modifiers & (Self.modifierControl | Self.modifierAlt | Self.modifierMeta) != 0
        if case let (vk, needsShift)? = Self.usLayout(scalar) {
            let shiftHeld = modifiers & Self.modifierShift != 0
            // A real key press when the held keys produce this character (games need real
            // presses and releases), or for shortcuts like Ctrl+C whatever the case.
            if shortcutHeld || needsShift == shiftHeld {
                sentAsKey[keysym] = vk
                return .key(vk: vk, down: true)
            }
        }
        guard !shortcutHeld else { return .none }
        return .text(String(Character(scalar)))
    }

    private static func scalar(for keysym: UInt32) -> Unicode.Scalar? {
        if (0x20...0x7E).contains(keysym) || (0xA0...0xFF).contains(keysym) {
            return Unicode.Scalar(keysym)
        }
        if keysym & 0xFF00_0000 == 0x0100_0000 {
            return Unicode.Scalar(keysym & 0x00FF_FFFF)
        }
        return nil
    }

    /// The key that types a character on a US keyboard, and whether it needs Shift.
    static func usLayout(_ scalar: Unicode.Scalar) -> (UInt8, Bool)? {
        let v = scalar.value
        switch v {
        case 0x61...0x7A: return (UInt8(v - 0x61 + 0x41), false) // a–z
        case 0x41...0x5A: return (UInt8(v), true)                // A–Z
        case 0x30...0x39: return (UInt8(v), false)               // 0–9
        case 0x20: return (0x20, false)
        default: break
        }
        if let i = Array(")!@#$%^&*(").firstIndex(of: Character(scalar)) {
            return (UInt8(0x30 + i), true)
        }
        switch Character(scalar) {
        case "-": return (0xBD, false)
        case "_": return (0xBD, true)
        case "=": return (0xBB, false)
        case "+": return (0xBB, true)
        case "[": return (0xDB, false)
        case "{": return (0xDB, true)
        case "]": return (0xDD, false)
        case "}": return (0xDD, true)
        case "\\": return (0xDC, false)
        case "|": return (0xDC, true)
        case ";": return (0xBA, false)
        case ":": return (0xBA, true)
        case "'": return (0xDE, false)
        case "\"": return (0xDE, true)
        case ",": return (0xBC, false)
        case "<": return (0xBC, true)
        case ".": return (0xBE, false)
        case ">": return (0xBE, true)
        case "/": return (0xBF, false)
        case "?": return (0xBF, true)
        case "`": return (0xC0, false)
        case "~": return (0xC0, true)
        default: return nil
        }
    }

    private static let modifierKeys: [UInt32: (UInt8, UInt8)] = [
        KeySym.shiftL: (0xA0, modifierShift),
        KeySym.shiftR: (0xA1, modifierShift),
        KeySym.controlL: (0xA2, modifierControl),
        KeySym.controlR: (0xA3, modifierControl),
        KeySym.altL: (0xA4, modifierAlt),
        KeySym.altR: (0xA5, modifierAlt),
        0xFFE7: (0x5B, modifierMeta), // Meta_L
        0xFFE8: (0x5C, modifierMeta), // Meta_R
        KeySym.superL: (0x5B, modifierMeta),
        KeySym.superR: (0x5C, modifierMeta),
    ]

    private static let specialKeys: [UInt32: UInt8] = {
        var map: [UInt32: UInt8] = [
            KeySym.backspace: 0x08,
            KeySym.tab: 0x09,
            KeySym.returnKey: 0x0D,
            KeySym.keypadEnter: 0x0D,
            KeySym.pause: 0x13,
            KeySym.escape: 0x1B,
            KeySym.delete: 0x2E,
            KeySym.home: 0x24,
            KeySym.left: 0x25,
            KeySym.up: 0x26,
            KeySym.right: 0x27,
            KeySym.down: 0x28,
            KeySym.pageUp: 0x21,
            KeySym.pageDown: 0x22,
            KeySym.end: 0x23,
            KeySym.printScreen: 0x2C,
            KeySym.insert: 0x2D,
            KeySym.menu: 0x5D,
            KeySym.capsLock: 0x14,
            0xFF7F: 0x90, // Num Lock
            0xFF14: 0x91, // Scroll Lock
            0x20: 0x20,   // Space is always a real key
        ]
        for n in 1...24 { map[KeySym.function(n)] = UInt8(0x70 + n - 1) }
        return map
    }()
}
