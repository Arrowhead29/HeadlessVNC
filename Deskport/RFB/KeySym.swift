import Foundation

/// X11 keysyms used by the RFB KeyEvent message.
enum KeySym {
    static let backspace: UInt32 = 0xFF08
    static let tab: UInt32 = 0xFF09
    static let returnKey: UInt32 = 0xFF0D
    static let pause: UInt32 = 0xFF13
    static let escape: UInt32 = 0xFF1B
    static let delete: UInt32 = 0xFFFF

    static let home: UInt32 = 0xFF50
    static let left: UInt32 = 0xFF51
    static let up: UInt32 = 0xFF52
    static let right: UInt32 = 0xFF53
    static let down: UInt32 = 0xFF54
    static let pageUp: UInt32 = 0xFF55
    static let pageDown: UInt32 = 0xFF56
    static let end: UInt32 = 0xFF57
    static let printScreen: UInt32 = 0xFF61
    static let insert: UInt32 = 0xFF63
    static let menu: UInt32 = 0xFF67
    static let keypadEnter: UInt32 = 0xFF8D

    static let shiftL: UInt32 = 0xFFE1
    static let shiftR: UInt32 = 0xFFE2
    static let controlL: UInt32 = 0xFFE3
    static let controlR: UInt32 = 0xFFE4
    static let capsLock: UInt32 = 0xFFE5
    static let altL: UInt32 = 0xFFE9
    static let altR: UInt32 = 0xFFEA
    static let superL: UInt32 = 0xFFEB   // Windows key
    static let superR: UInt32 = 0xFFEC

    /// F1 … F24
    static func function(_ n: Int) -> UInt32 {
        0xFFBE + UInt32(max(1, min(24, n)) - 1)
    }

    /// Keysym for a typed character.
    static func forScalar(_ scalar: Unicode.Scalar) -> UInt32 {
        let v = scalar.value
        switch v {
        case 0x0A, 0x0D: return returnKey
        case 0x09: return tab
        case 0x08: return backspace
        case 0x1B: return escape
        case 0x7F: return delete
        default: break
        }
        if (0x20...0x7E).contains(v) || (0xA0...0xFF).contains(v) {
            return v // Latin-1 keysyms equal their code points
        }
        // Common typographic characters that iOS may still produce.
        switch v {
        case 0x2018, 0x2019: return 0x27 // ‘ ’ → '
        case 0x201C, 0x201D: return 0x22 // “ ” → "
        case 0x2013, 0x2014: return 0x2D // – — → -
        case 0x2026: return 0x2E         // … (caller should expand; fallback '.')
        default: return 0x0100_0000 | v  // Unicode keysym
        }
    }
}
