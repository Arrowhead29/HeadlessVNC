import Foundation
import Security

enum GameStreamError: LocalizedError {
    case unreachable(String)
    case server(Int, String)
    case badResponse
    case pairing(String)
    case wrongPIN
    case alreadyPairing
    case notPaired
    case launch(String)
    case identity(String)
    case stream(String)

    var errorDescription: String? {
        switch self {
        case .unreachable(let detail):
            return "Sunshine didn\u{2019}t answer. Check that the PC is on and Sunshine is running.\(detail.isEmpty ? "" : "\n\n" + detail)"
        case .server(let code, let message):
            return message.isEmpty ? "Sunshine said no (error \(code))." : "Sunshine: \(message) (\(code))"
        case .badResponse:
            return "Sunshine sent an answer Headless didn\u{2019}t understand."
        case .pairing(let message):
            return message
        case .wrongPIN:
            return "That PIN didn\u{2019}t match. Try again and type the PIN exactly as shown."
        case .alreadyPairing:
            return "Another device is pairing with this PC right now. Finish or cancel that first, then try again."
        case .notPaired:
            return "This PC isn\u{2019}t paired with Headless any more. Try again to pair it."
        case .launch(let message):
            return message
        case .identity(let message):
            return message
        case .stream(let message):
            return message
        }
    }
}

/// An app or game set up in Sunshine (Desktop, Steam Big Picture, …).
struct SunshineApp: Identifiable, Hashable {
    let id: Int
    let title: String
}

/// A Sunshine answer: `<root status_code="200"> <name>value</name> … </root>`.
struct GameStreamXML {
    var statusCode = 0
    var statusMessage = ""
    /// First value of each element name.
    var values: [String: String] = [:]
    var apps: [SunshineApp] = []

    static func parse(_ data: Data) -> GameStreamXML? {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse(), reader.sawRoot else { return nil }
        return reader.result
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var result = GameStreamXML()
        var sawRoot = false
        private var text = ""
        private var app: [String: String]?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            text = ""
            if name == "root" {
                sawRoot = true
                result.statusCode = Int(attributes["status_code"] ?? "") ?? 0
                result.statusMessage = attributes["status_message"] ?? ""
            } else if name == "App" {
                app = [:]
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            text = ""
            if name == "App" {
                if let a = app, let id = Int(a["ID"] ?? "") {
                    result.apps.append(SunshineApp(id: id, title: a["AppTitle"] ?? "App \(id)"))
                }
                app = nil
            } else if app != nil {
                app?[name] = value
            } else if name != "root", result.values[name] == nil {
                result.values[name] = value
            }
        }
    }
}

/// Sunshine's web API (the GameStream protocol): plain HTTP for pairing and status, HTTPS with
/// Headless's certificate for everything that needs a paired device.
final class SunshineAPI: NSObject, URLSessionTaskDelegate {
    /// GameStream servers ignore this; devices are told apart by their certificates.
    static let uniqueID = "0123456789ABCDEF"

    let address: String
    let httpPort: Int
    var httpsPort: Int
    let identity: ClientIdentity

    private let lock = NSLock()
    private var pinned: Data?
    private var session: URLSession!

    /// The PC's certificate saved when pairing. HTTPS only talks to a server presenting exactly this.
    var pinnedCertificate: Data? {
        get { lock.lock(); defer { lock.unlock() }; return pinned }
        set { lock.lock(); pinned = newValue; lock.unlock() }
    }

    /// How this device appears in Sunshine's list of clients.
    let deviceName: String

    init(address: String, httpPort: Int, identity: ClientIdentity, pinnedCertificate: Data?, deviceName: String) {
        self.address = address
        self.deviceName = deviceName
        self.httpPort = httpPort
        self.httpsPort = httpPort - 5 // Sunshine's default layout: HTTPS on 47984, HTTP on 47989
        self.identity = identity
        self.pinned = pinnedCertificate
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 2
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func invalidate() {
        session.invalidateAndCancel()
    }

    private var urlHost: String { address.contains(":") ? "[\(address)]" : address }

    func request(_ path: String, _ params: [(String, String)] = [], secure: Bool,
                 timeout: TimeInterval = 8, extraQuery: String = "") async throws -> GameStreamXML {
        let data = try await raw(path, params, secure: secure, timeout: timeout, extraQuery: extraQuery)
        guard let xml = GameStreamXML.parse(data) else { throw GameStreamError.badResponse }
        guard xml.statusCode == 200 else { throw GameStreamError.server(xml.statusCode, xml.statusMessage) }
        return xml
    }

    /// An app's box art (PNG), if Sunshine has one.
    func boxArt(for appID: Int) async -> Data? {
        let params = [("appid", String(appID)), ("AssetRole", "1"), ("AssetType", "2"), ("AssetIdx", "0")]
        guard let data = try? await raw("appasset", params, secure: true, timeout: 10),
              data.count > 8, data.prefix(4) != Data("<?xm".utf8) else { return nil }
        return data
    }

    func raw(_ path: String, _ params: [(String, String)] = [], secure: Bool,
             timeout: TimeInterval = 8, extraQuery: String = "") async throws -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        var query = "uniqueid=\(Self.uniqueID)&uuid=\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
        for (key, value) in params {
            query += "&\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }
        query += extraQuery
        let scheme = secure ? "https" : "http"
        let port = secure ? httpsPort : httpPort
        guard let url = URL(string: "\(scheme)://\(urlHost):\(port)/\(path)?\(query)") else {
            throw GameStreamError.unreachable("That address doesn\u{2019}t look right.")
        }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        do {
            let (data, _) = try await session.data(for: request)
            return data
        } catch let error as URLError {
            if error.code == .cancelled, Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    // MARK: TLS

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        switch space.authenticationMethod {
        case NSURLAuthenticationMethodServerTrust:
            // Sunshine's certificate is self-signed: trust it only if it's the one we paired with.
            guard let trust = space.serverTrust, let pinned = pinnedCertificate,
                  let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                  let leaf = chain.first, SecCertificateCopyData(leaf) as Data == pinned else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
        case NSURLAuthenticationMethodClientCertificate:
            completionHandler(.useCredential,
                              URLCredential(identity: identity.identity, certificates: nil, persistence: .forSession))
        default:
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

// MARK: - Pairing

extension SunshineAPI {
    /// Pairs with the PC using a PIN the user types into Sunshine's web page. The first request
    /// waits (up to 10 minutes) until they do. Returns the PC's certificate to remember.
    func pair(pin: String, serverMajorVersion: Int) async throws -> Data {
        let modern = serverMajorVersion >= 7
        func hash(_ d: Data) -> Data { modern ? GSCrypto.sha256(d) : GSCrypto.sha1(d) }
        let hashLength = modern ? 32 : 20
        let salt = GSCrypto.random(16)
        let aesKey = Data(hash(salt + Data(pin.utf8)).prefix(16))
        let base: [(String, String)] = [("devicename", deviceName), ("updateState", "1")]
        func failed(_ step: String) -> GameStreamError {
            .pairing("Pairing stopped at the \(step) step. Try again.")
        }

        // 1. Send our certificate; Sunshine answers with its own once the PIN is entered on the PC.
        let first = try await request("pair", base + [
            ("phrase", "getservercert"),
            ("salt", salt.hexString),
            ("clientcert", Data(identity.pem.utf8).hexString),
        ], secure: false, timeout: 600)
        guard first.values["paired"] == "1" else { throw failed("first") }
        guard let plain = first.values["plaincert"], !plain.isEmpty else { throw GameStreamError.alreadyPairing }
        guard let pemData = Data(hex: plain),
              let serverDER = ClientIdentity.der(fromPEM: String(decoding: pemData, as: UTF8.self)),
              let serverCert = SecCertificateCreateWithData(nil, serverDER as CFData),
              let serverKey = SecCertificateCopyKey(serverCert),
              let serverCertSignature = DER.certificateSignature(serverDER) else {
            throw GameStreamError.pairing("Sunshine sent a certificate Headless couldn\u{2019}t read.")
        }

        do {
            // 2. Challenge the PC.
            let challenge = GSCrypto.random(16)
            guard let encrypted = GSCrypto.aesECB(challenge, key: aesKey, encrypt: true) else { throw failed("challenge") }
            let second = try await request("pair", base + [("clientchallenge", encrypted.hexString)], secure: false)
            guard second.values["paired"] == "1",
                  let responseHex = second.values["challengeresponse"], let response = Data(hex: responseHex),
                  let decrypted = GSCrypto.aesECB(response, key: aesKey, encrypt: false),
                  decrypted.count >= hashLength + 16 else { throw failed("challenge") }
            let serverResponse = Data(decrypted.prefix(hashLength))
            let serverChallenge = Data(decrypted[hashLength..<(hashLength + 16)])

            // 3. Answer the PC's challenge.
            let clientSecret = GSCrypto.random(16)
            var answer = hash(serverChallenge + identity.signature + clientSecret)
            if answer.count % 16 != 0 { answer += Data(count: 16 - answer.count % 16) }
            guard let encryptedAnswer = GSCrypto.aesECB(answer, key: aesKey, encrypt: true) else { throw failed("answer") }
            let third = try await request("pair", base + [("serverchallengeresp", encryptedAnswer.hexString)], secure: false)
            guard third.values["paired"] == "1",
                  let secretHex = third.values["pairingsecret"], let secretBlob = Data(hex: secretHex),
                  secretBlob.count > 16 else { throw failed("answer") }
            let serverSecret = Data(secretBlob.prefix(16))
            let serverSecretSignature = Data(secretBlob.dropFirst(16))
            guard GSCrypto.verify(serverSecretSignature, of: serverSecret, with: serverKey) else {
                throw GameStreamError.pairing("The PC\u{2019}s answer couldn\u{2019}t be verified, so Headless stopped pairing.")
            }
            // The PC proves it used the same PIN.
            guard hash(challenge + serverCertSignature + serverSecret) == serverResponse else {
                throw GameStreamError.wrongPIN
            }

            // 4. Prove we used it too.
            guard let clientSignature = GSCrypto.sign(clientSecret, with: identity.privateKey) else { throw failed("signing") }
            let fourth = try await request("pair", base + [("clientpairingsecret", (clientSecret + clientSignature).hexString)],
                                           secure: false)
            guard fourth.values["paired"] == "1" else { throw failed("final") }

            // 5. Confirm over the encrypted connection.
            pinnedCertificate = serverDER
            let fifth = try await request("pair", base + [("phrase", "pairchallenge")], secure: true)
            guard fifth.values["paired"] == "1" else { throw failed("confirmation") }
            return serverDER
        } catch {
            pinnedCertificate = nil
            _ = try? await request("unpair", [], secure: false)
            throw error
        }
    }
}

// MARK: - Saved pairings

/// Each paired PC's certificate, kept in the Keychain on this device.
enum SunshinePairings {
    private static let service = "app.ichabod.ios.sunshine"

    static func certificate(for id: UUID) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    static func setCertificate(_ data: Data?, for id: UUID) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
        ]
        SecItemDelete(base as CFDictionary)
        guard let data else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func isPaired(_ id: UUID) -> Bool { certificate(for: id) != nil }
}
