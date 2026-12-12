import CommonCrypto
import CryptoKit
import Foundation
import Security

// MARK: - AES-GCM for the streaming library

// The vendored streaming library's crypto backend (Vendor/MoonlightCommon/src/PlatformCrypto.c)
// calls these two functions for AES-GCM, which CommonCrypto doesn't offer.

@_cdecl("HLAesGcmSeal")
func hlAesGcmSeal(_ key: UnsafePointer<UInt8>?, _ keyLength: Int32,
                  _ iv: UnsafePointer<UInt8>?, _ ivLength: Int32,
                  _ input: UnsafePointer<UInt8>?, _ inputLength: Int32,
                  _ output: UnsafeMutablePointer<UInt8>?,
                  _ tag: UnsafeMutablePointer<UInt8>?, _ tagLength: Int32) -> Bool {
    guard let key, let iv, let tag, keyLength > 0, ivLength >= 12, tagLength == 16, inputLength >= 0 else { return false }
    let count = Int(inputLength)
    do {
        let symmetric = SymmetricKey(data: Data(bytes: key, count: Int(keyLength)))
        let nonce = try AES.GCM.Nonce(data: Data(bytes: iv, count: Int(ivLength)))
        let plain = (count > 0 && input != nil) ? Data(bytes: input!, count: count) : Data()
        let box = try AES.GCM.seal(plain, using: symmetric, nonce: nonce)
        if count > 0 {
            guard let output else { return false }
            box.ciphertext.copyBytes(to: output, count: count)
        }
        box.tag.copyBytes(to: tag, count: 16)
        return true
    } catch {
        return false
    }
}

@_cdecl("HLAesGcmOpen")
func hlAesGcmOpen(_ key: UnsafePointer<UInt8>?, _ keyLength: Int32,
                  _ iv: UnsafePointer<UInt8>?, _ ivLength: Int32,
                  _ input: UnsafePointer<UInt8>?, _ inputLength: Int32,
                  _ output: UnsafeMutablePointer<UInt8>?,
                  _ tag: UnsafePointer<UInt8>?, _ tagLength: Int32) -> Bool {
    guard let key, let iv, let tag, keyLength > 0, ivLength >= 12, tagLength == 16, inputLength >= 0 else { return false }
    let count = Int(inputLength)
    do {
        let symmetric = SymmetricKey(data: Data(bytes: key, count: Int(keyLength)))
        let nonce = try AES.GCM.Nonce(data: Data(bytes: iv, count: Int(ivLength)))
        let cipher = (count > 0 && input != nil) ? Data(bytes: input!, count: count) : Data()
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: cipher, tag: Data(bytes: tag, count: 16))
        let plain = try AES.GCM.open(box, using: symmetric)
        guard plain.count == count else { return false }
        if count > 0 {
            guard let output else { return false }
            plain.copyBytes(to: output, count: count)
        }
        return true
    } catch {
        return false
    }
}

// MARK: - Helpers for pairing

enum GSCrypto {
    static func random(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        arc4random_buf(&bytes, count)
        return Data(bytes)
    }

    static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    static func sha1(_ data: Data) -> Data {
        Data(Insecure.SHA1.hash(data: data))
    }

    /// AES-128-ECB without padding (the input must be a multiple of 16 bytes).
    static func aesECB(_ data: Data, key: Data, encrypt: Bool) -> Data? {
        guard data.count % kCCBlockSizeAES128 == 0 else { return nil }
        var out = Data(count: data.count)
        var moved = 0
        let status = out.withUnsafeMutableBytes { o in
            data.withUnsafeBytes { i in
                key.withUnsafeBytes { k in
                    CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionECBMode), k.baseAddress, key.count, nil,
                            i.baseAddress, data.count, o.baseAddress, data.count, &moved)
                }
            }
        }
        guard status == CCCryptorStatus(kCCSuccess), moved == data.count else { return nil }
        return out
    }

    static func sign(_ data: Data, with key: SecKey) -> Data? {
        SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, data as CFData, nil) as Data?
    }

    static func verify(_ signature: Data, of data: Data, with key: SecKey) -> Bool {
        SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, data as CFData, signature as CFData, nil)
    }
}

extension Data {
    var hexString: String {
        let digits = Array("0123456789abcdef".utf8)
        var chars = [UInt8]()
        chars.reserveCapacity(count * 2)
        for b in self {
            chars.append(digits[Int(b >> 4)])
            chars.append(digits[Int(b & 0x0F)])
        }
        return String(decoding: chars, as: UTF8.self)
    }

    init?(hex: String) {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return nil }
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 0x30...0x39: return c - 0x30
            case 0x41...0x46: return c - 0x41 + 10
            case 0x61...0x66: return c - 0x61 + 10
            default: return nil
            }
        }
        var bytes = [UInt8]()
        bytes.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let hi = nibble(chars[i]), let lo = nibble(chars[i + 1]) else { return nil }
            bytes.append(hi << 4 | lo)
            i += 2
        }
        self.init(bytes)
    }
}
