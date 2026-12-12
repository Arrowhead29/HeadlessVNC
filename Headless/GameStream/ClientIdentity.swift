import Foundation
import Security

/// Headless's own certificate and private key for talking to Sunshine. Sunshine remembers this
/// certificate when you pair, and asks for it on every connection after that. Made once and kept
/// in the Keychain on this device.
final class ClientIdentity {
    let identity: SecIdentity
    let privateKey: SecKey
    /// The certificate (DER).
    let certificate: Data
    /// The certificate's own signature, used in the pairing handshake.
    let signature: Data

    var pem: String { Self.pem(fromDER: certificate) }

    private static let label = "Headless Sunshine Client"
    private static let keyTag = Data("app.ichabod.ios.sunshine.client-key".utf8)
    private static let lock = NSLock()
    private static var cached: ClientIdentity?

    private init(identity: SecIdentity, privateKey: SecKey, certificate: Data, signature: Data) {
        self.identity = identity
        self.privateKey = privateKey
        self.certificate = certificate
        self.signature = signature
    }

    /// The saved identity, made on first use (generating the key takes a moment).
    static func load() throws -> ClientIdentity {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        if let found = find() {
            cached = found
            return found
        }
        let made = try create()
        cached = made
        return made
    }

    // MARK: Keychain

    private static func find() -> ClientIdentity? {
        let certQuery: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecAttrLabel as String: label,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var certItem: CFTypeRef?
        guard SecItemCopyMatching(certQuery as CFDictionary, &certItem) == errSecSuccess, let certItem else { return nil }
        let ourCert = certItem as! SecCertificate
        let der = SecCertificateCopyData(ourCert) as Data

        let identityQuery: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var items: CFTypeRef?
        guard SecItemCopyMatching(identityQuery as CFDictionary, &items) == errSecSuccess,
              let list = items as? [Any] else { return nil }
        for entry in list {
            let identity = entry as! SecIdentity
            var cert: SecCertificate?
            guard SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert,
                  SecCertificateCopyData(cert) as Data == der else { continue }
            var key: SecKey?
            guard SecIdentityCopyPrivateKey(identity, &key) == errSecSuccess, let key,
                  let signature = DER.certificateSignature(der) else { continue }
            return ClientIdentity(identity: identity, privateKey: key, certificate: der, signature: signature)
        }
        return nil
    }

    private static func removeAll() {
        SecItemDelete([kSecClass as String: kSecClassCertificate, kSecAttrLabel as String: label] as CFDictionary)
        SecItemDelete([kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: keyTag] as CFDictionary)
    }

    private static func create() throws -> ClientIdentity {
        removeAll()
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: keyTag,
                kSecAttrLabel as String: label,
            ] as [String: Any],
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error),
              let publicKey = SecKeyCopyPublicKey(privateKey),
              let publicBits = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw GameStreamError.identity("Couldn\u{2019}t make a key for this device.")
        }
        guard let der = makeCertificate(publicKey: publicBits, signer: privateKey),
              let cert = SecCertificateCreateWithData(nil, der as CFData) else {
            removeAll()
            throw GameStreamError.identity("Couldn\u{2019}t make a certificate for this device.")
        }
        let add: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: cert,
            kSecAttrLabel as String: label,
        ]
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem, let found = find() else {
            removeAll()
            throw GameStreamError.identity("Couldn\u{2019}t save this device\u{2019}s certificate (\(status)).")
        }
        return found
    }

    // MARK: Certificate

    /// A self-signed X.509 v3 certificate for the key, valid for 20 years.
    private static func makeCertificate(publicKey pkcs1: Data, signer: SecKey) -> Data? {
        let sha256WithRSA: [UInt8] = [0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B, 0x05, 0x00]
        let rsaEncryption: [UInt8] = [0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00]
        let commonName: [UInt8] = [0x06, 0x03, 0x55, 0x04, 0x03]
        let name = DER.sequence(DER.set(DER.sequence(commonName, DER.utf8String("Headless"))))

        var serial = [UInt8](GSCrypto.random(8))
        serial[0] = (serial[0] & 0x7F) | 0x01
        let now = Date()
        let validity = DER.sequence(DER.utcTime(now.addingTimeInterval(-86_400)),
                                    DER.utcTime(now.addingTimeInterval(20 * 365 * 86_400)))
        let publicKeyInfo = DER.sequence(rsaEncryption, DER.bitString([UInt8](pkcs1)))
        let version: [UInt8] = [0xA0, 0x03, 0x02, 0x01, 0x02]
        let tbs = DER.sequence(version, DER.integer(serial), sha256WithRSA, name, validity, name, publicKeyInfo)
        guard let signature = GSCrypto.sign(Data(tbs), with: signer) else { return nil }
        return Data(DER.sequence(tbs, sha256WithRSA, DER.bitString([UInt8](signature))))
    }

    static func pem(fromDER der: Data) -> String {
        let body = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN CERTIFICATE-----\n\(body)\n-----END CERTIFICATE-----\n"
    }

    static func der(fromPEM pem: String) -> Data? {
        let body = pem
            .components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") }
            .joined()
            .trimmingCharacters(in: .whitespaces)
        return Data(base64Encoded: body, options: .ignoreUnknownCharacters)
    }
}

/// Just enough ASN.1 DER to write a certificate and read one's signature.
enum DER {
    static func length(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var bytes: [UInt8] = []
        var v = n
        while v > 0 {
            bytes.insert(UInt8(v & 0xFF), at: 0)
            v >>= 8
        }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        [tag] + length(content.count) + content
    }

    static func sequence(_ parts: [UInt8]...) -> [UInt8] { tlv(0x30, parts.flatMap { $0 }) }
    static func set(_ parts: [UInt8]...) -> [UInt8] { tlv(0x31, parts.flatMap { $0 }) }

    static func integer(_ value: [UInt8]) -> [UInt8] {
        var v = Array(value.drop { $0 == 0 })
        if v.isEmpty { v = [0] }
        if v[0] & 0x80 != 0 { v.insert(0, at: 0) }
        return tlv(0x02, v)
    }

    static func bitString(_ bytes: [UInt8]) -> [UInt8] { tlv(0x03, [0] + bytes) }
    static func utf8String(_ s: String) -> [UInt8] { tlv(0x0C, Array(s.utf8)) }

    static func utcTime(_ date: Date) -> [UInt8] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyMMddHHmmss"
        return tlv(0x17, Array((f.string(from: date) + "Z").utf8))
    }

    /// One element: its tag, where its content is, and where the next element starts.
    static func element(_ bytes: [UInt8], at offset: Int) -> (tag: UInt8, content: Range<Int>, end: Int)? {
        guard offset + 2 <= bytes.count else { return nil }
        let tag = bytes[offset]
        var i = offset + 1
        var len = Int(bytes[i])
        i += 1
        if len & 0x80 != 0 {
            let n = len & 0x7F
            guard n > 0, n <= 4, i + n <= bytes.count else { return nil }
            len = 0
            for _ in 0..<n {
                len = len << 8 | Int(bytes[i])
                i += 1
            }
        }
        guard i + len <= bytes.count else { return nil }
        return (tag, i..<(i + len), i + len)
    }

    /// The signatureValue of an X.509 certificate.
    static func certificateSignature(_ der: Data) -> Data? {
        let b = [UInt8](der)
        guard let cert = element(b, at: 0), cert.tag == 0x30,
              let tbs = element(b, at: cert.content.lowerBound),
              let algorithm = element(b, at: tbs.end),
              let sig = element(b, at: algorithm.end), sig.tag == 0x03, sig.content.count > 1 else { return nil }
        return Data(b[(sig.content.lowerBound + 1)..<sig.content.upperBound])
    }
}
