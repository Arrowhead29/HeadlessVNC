import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Signing in to a Mac's built-in Screen Sharing with the Mac's user name and password
/// (RFB security type 30, Apple Remote Desktop authentication).
///
/// The Mac sends Diffie-Hellman parameters and its public key. Both sides derive a shared
/// secret; its MD5 hash is the AES-128 key that encrypts a 128-byte block holding the user
/// name (first 64 bytes) and password (last 64), each zero-terminated and padded with random
/// bytes. We reply with that block followed by our public key.
enum AppleAuth {
    /// The reply to send, or nil if the Mac's parameters are unusable.
    static func response(generator: [UInt8], prime: [UInt8], serverPublicKey: [UInt8],
                         username: String, password: String) -> [UInt8]? {
        let keyLength = prime.count
        guard keyLength >= 16, keyLength <= 1024, prime.last.map({ $0 & 1 == 1 }) == true,
              serverPublicKey.count == keyLength, !generator.isEmpty else { return nil }

        let limbCount = (keyLength + 3) / 4
        let group = Montgomery(modulus: limbs(fromBigEndian: prime, count: limbCount))
        // 512-bit private exponent: plenty for the session, and quick even with 4096-bit groups.
        var privateKey = randomBytes(min(keyLength, 64))
        privateKey[0] |= 0x80

        let publicKey = group.power(limbs(fromBigEndian: generator, count: limbCount), exponent: privateKey)
        let shared = group.power(limbs(fromBigEndian: serverPublicKey, count: limbCount), exponent: privateKey)
        let ourPublicKey = bigEndian(publicKey, length: keyLength)
        let secret = bigEndian(shared, length: keyLength)

        let aesKey = Array(Insecure.MD5.hash(data: Data(secret)))
        var credentials = randomBytes(128)
        put(username, into: &credentials, at: 0)
        put(password, into: &credentials, at: 64)
        guard let encrypted = aes128ECB(credentials, key: aesKey) else { return nil }
        return encrypted + ourPublicKey
    }

    // MARK: Helpers

    private static func put(_ string: String, into block: inout [UInt8], at offset: Int) {
        let bytes = Array(string.utf8.prefix(63))
        for (i, b) in bytes.enumerated() { block[offset + i] = b }
        block[offset + bytes.count] = 0
    }

    private static func randomBytes(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for i in 0..<count { bytes[i] = UInt8.random(in: 0...255, using: &rng) }
        }
        return bytes
    }

    private static func aes128ECB(_ input: [UInt8], key: [UInt8]) -> [UInt8]? {
        var output = [UInt8](repeating: 0, count: input.count)
        var moved = 0
        let status = CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                             key, key.count, nil, input, input.count, &output, output.count, &moved)
        return status == kCCSuccess && moved == input.count ? output : nil
    }

    /// Big-endian bytes to little-endian 32-bit limbs.
    static func limbs(fromBigEndian bytes: [UInt8], count: Int) -> [UInt32] {
        var out = [UInt32](repeating: 0, count: count)
        for (i, byte) in bytes.reversed().enumerated() {
            let index = i / 4
            if index < count { out[index] |= UInt32(byte) << UInt32(8 * (i % 4)) }
        }
        return out
    }

    static func bigEndian(_ limbs: [UInt32], length: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: length)
        for i in 0..<length {
            let index = i / 4
            let value: UInt8 = index < limbs.count ? UInt8(truncatingIfNeeded: limbs[index] >> UInt32(8 * (i % 4))) : 0
            out[length - 1 - i] = value
        }
        return out
    }
}

/// Modular exponentiation with Montgomery multiplication (32-bit limbs, little-endian).
/// The modulus must be odd, which a Diffie-Hellman prime is.
struct Montgomery {
    let modulus: [UInt32]
    private let size: Int
    private let inverse: UInt32  // -modulus⁻¹ mod 2³²
    private let rSquared: [UInt32]

    init(modulus: [UInt32]) {
        self.modulus = modulus
        size = modulus.count
        var x: UInt32 = 1
        for _ in 0..<5 { x = x &* (2 &- modulus[0] &* x) }
        inverse = 0 &- x
        var t = [UInt32](repeating: 0, count: modulus.count)
        t[0] = 1
        for _ in 0..<(2 * modulus.count * 32) { t = Montgomery.double(t, modulus: modulus) }
        rSquared = t
    }

    func power(_ base: [UInt32], exponent: [UInt8]) -> [UInt32] {
        var b = base
        for _ in 0..<4 where !Montgomery.less(b, modulus) { b = Montgomery.subtract(b, modulus) }
        var one = [UInt32](repeating: 0, count: size)
        one[0] = 1
        let baseM = multiply(b, rSquared)
        var x = multiply(one, rSquared)
        for byte in exponent {
            for bit in stride(from: 7, through: 0, by: -1) {
                x = multiply(x, x)
                if (byte >> UInt8(bit)) & 1 == 1 { x = multiply(x, baseM) }
            }
        }
        return multiply(x, one)
    }

    /// a · b · R⁻¹ mod n (CIOS).
    private func multiply(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        let s = size
        var t = [UInt32](repeating: 0, count: s + 2)
        modulus.withUnsafeBufferPointer { n in
            b.withUnsafeBufferPointer { bp in
                t.withUnsafeMutableBufferPointer { t in
                    for i in 0..<s {
                        var c: UInt64 = 0
                        let ai = UInt64(a[i])
                        for j in 0..<s {
                            let uv = UInt64(t[j]) + ai * UInt64(bp[j]) + c
                            t[j] = UInt32(truncatingIfNeeded: uv)
                            c = uv >> 32
                        }
                        var uv = UInt64(t[s]) + c
                        t[s] = UInt32(truncatingIfNeeded: uv)
                        t[s + 1] = UInt32(truncatingIfNeeded: uv >> 32)
                        let m = UInt64(t[0] &* inverse)
                        uv = UInt64(t[0]) + m * UInt64(n[0])
                        c = uv >> 32
                        if s > 1 {
                            for j in 1..<s {
                                uv = UInt64(t[j]) + m * UInt64(n[j]) + c
                                t[j - 1] = UInt32(truncatingIfNeeded: uv)
                                c = uv >> 32
                            }
                        }
                        uv = UInt64(t[s]) + c
                        t[s - 1] = UInt32(truncatingIfNeeded: uv)
                        c = uv >> 32
                        t[s] = t[s + 1] &+ UInt32(truncatingIfNeeded: c)
                    }
                }
            }
        }
        var result = Array(t[0..<s])
        if t[s] != 0 || !Montgomery.less(result, modulus) { result = Montgomery.subtract(result, modulus) }
        return result
    }

    private static func double(_ a: [UInt32], modulus: [UInt32]) -> [UInt32] {
        var out = [UInt32](repeating: 0, count: a.count)
        var carry: UInt32 = 0
        for i in 0..<a.count {
            let v = a[i]
            out[i] = (v << 1) | carry
            carry = v >> 31
        }
        if carry != 0 || !less(out, modulus) { out = subtract(out, modulus) }
        return out
    }

    static func less(_ a: [UInt32], _ b: [UInt32]) -> Bool {
        for i in stride(from: a.count - 1, through: 0, by: -1) where a[i] != b[i] {
            return a[i] < b[i]
        }
        return false
    }

    static func subtract(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        var out = [UInt32](repeating: 0, count: a.count)
        var borrow: UInt64 = 0
        for i in 0..<a.count {
            let d = UInt64(a[i]) &- UInt64(b[i]) &- borrow
            out[i] = UInt32(truncatingIfNeeded: d)
            borrow = (d >> 63) & 1
        }
        return out
    }
}
