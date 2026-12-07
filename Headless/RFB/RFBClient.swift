import Foundation
import QuartzCore

protocol RFBClientDelegate: AnyObject {
    /// All delegate calls arrive on the client's protocol thread.
    func rfbClient(_ client: RFBClient, didChangeState state: RFBClient.State)
    func rfbClient(_ client: RFBClient, didResizeTo width: Int, height: Int)
    func rfbClientDidUpdateFramebuffer(_ client: RFBClient)
    func rfbClient(_ client: RFBClient, didReceiveCursor cursor: RemoteCursor?)
    /// The pointer moved on the PC itself (someone using its mouse), in framebuffer pixels.
    func rfbClient(_ client: RFBClient, serverMovedPointerTo x: Int, y: Int)
    /// Monitor layout inside the framebuffer (TightVNC DesktopConfiguration or ExtendedDesktopSize).
    func rfbClient(_ client: RFBClient, didReceiveScreens screens: [RemoteScreen])
    func rfbClient(_ client: RFBClient, didReceiveClipboard text: String)
    func rfbClientDidRingBell(_ client: RFBClient)
}

/// A VNC (RFB 3.3 / 3.7 / 3.8) client. Runs its protocol loop on a dedicated thread;
/// input methods (`sendPointer`, `sendKey`, …) are safe to call from any thread.
final class RFBClient {
    struct Config {
        var host: String
        var port: UInt16
        var password: String?
        /// A Mac's account name, for its built-in Screen Sharing.
        var username: String?
        var quality: StreamQuality
        var shared = true
        /// Tried in order if `host` can't be reached (e.g. the home router's public address).
        var alternates: [(host: String, port: UInt16)] = []
    }

    enum State {
        case connecting
        case authenticating
        case connected(desktopName: String, width: Int, height: Int)
        case disconnected(Error?)
    }

    enum Button {
        static let left: UInt8 = 1 << 0
        static let middle: UInt8 = 1 << 1
        static let right: UInt8 = 1 << 2
        static let wheelUp: UInt8 = 1 << 3
        static let wheelDown: UInt8 = 1 << 4
        static let wheelLeft: UInt8 = 1 << 5
        static let wheelRight: UInt8 = 1 << 6
    }

    let config: Config
    weak var delegate: RFBClientDelegate?
    let framebuffer = Framebuffer()

    private let makeStream: (Config) throws -> ByteStream
    private let lock = NSLock()
    private var _supportsFileTransfer = false
    private var _connectionInfo = ""
    private var _isMac = false

    /// The server is a Mac's built-in Screen Sharing.
    var isMac: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isMac
    }
    private var _capabilitySummary = ""
    /// Security types the server offered, and whether we're mid-way through TightVNC's
    /// own negotiation (so a failure there can fall back to plain VNC authentication).
    private var offeredSecurityTypes: [UInt8] = []
    private var negotiatingTight = false
    private var avoidTight = false

    // Connection stats
    private var updatesReceived: UInt64 = 0
    private var lastEncoding: Int32?
    private var probeSentAt: CFTimeInterval?
    private var latencySamples: [Double] = []
    private var _fileTransferReply: ((FileTransferReply) -> Void)?
    private var _fileTransferClosed: (() -> Void)?

    /// True when the server is TightVNC with file transfers enabled.
    var supportsFileTransfer: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _supportsFileTransfer
    }

    /// How we signed in, for troubleshooting (e.g. "TightVNC · VNC password").
    var connectionInfo: String {
        lock.lock()
        defer { lock.unlock() }
        return _connectionInfo
    }

    /// The TightVNC message codes the server listed, when file transfer wasn't among them.
    var capabilitySummary: String {
        lock.lock()
        defer { lock.unlock() }
        return _capabilitySummary
    }

    /// File-transfer replies (called on the protocol thread), and a call when the connection ends.
    func setFileTransferHandlers(reply: ((FileTransferReply) -> Void)?, closed: (() -> Void)?) {
        lock.lock()
        _fileTransferReply = reply
        _fileTransferClosed = closed
        lock.unlock()
    }
    private var stream: ByteStream?
    private var cancelled = false
    private var thread: Thread?

    // Decoder state (protocol thread only)
    private let scratch = ByteBuffer(capacity: 256 * 1024)
    private let zrle = ZRLEDecoder()
    private let tight = TightDecoder()

    /// - Parameter makeStream: Opens the transport. Defaults to a Network.framework TCP stream.
    init(config: Config, makeStream: ((Config) throws -> ByteStream)? = nil) {
        self.config = config
        if let makeStream {
            self.makeStream = makeStream
        } else {
            self.makeStream = { cfg in
                guard !cfg.alternates.isEmpty else {
                    let s = NWByteStream(host: cfg.host, port: cfg.port)
                    try s.open(timeout: 12)
                    return s
                }
                // Home address and away address. Off Wi-Fi the home address can't work,
                // so go straight to the away address; on Wi-Fi give home a short head start.
                let home = (label: "Home", host: cfg.host, port: cfg.port)
                let away = cfg.alternates.map { (label: "Away", host: $0.host, port: $0.port) }
                let onLAN = NWByteStream.isOnLocalNetwork()
                let attempts = onLAN
                    ? [(home, 3.0)] + away.map { ($0, 12.0) }
                    : away.map { ($0, 12.0) } + [(home, 3.0)]
                var failures: [String] = []
                for (target, timeout) in attempts {
                    let s = NWByteStream(host: target.host, port: target.port)
                    do {
                        try s.open(timeout: timeout)
                        return s
                    } catch {
                        var reason = error.localizedDescription
                        if reason.hasPrefix("Couldn't connect: ") { reason.removeFirst("Couldn't connect: ".count) }
                        failures.append("\(target.label) (\(target.host):\(target.port)): \(reason)")
                    }
                }
                throw RFBError.connectionFailed("\n" + failures.joined(separator: "\n"))
            }
        }
    }

    // MARK: Lifecycle

    func start() {
        let t = Thread { [weak self] in self?.run() }
        t.name = "headless.rfb"
        t.qualityOfService = .userInteractive
        t.stackSize = 1 << 20
        thread = t
        t.start()
    }

    func stop() {
        lock.lock()
        cancelled = true
        let s = stream
        lock.unlock()
        s?.close()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    private func run() {
        delegate?.rfbClient(self, didChangeState: .connecting)
        var mayRetryWithoutTight = true
        while true {
            do {
                let s = try makeStream(config)
                lock.lock()
                stream = s
                let wasCancelled = cancelled
                lock.unlock()
                if wasCancelled {
                    s.close()
                    delegate?.rfbClient(self, didChangeState: .disconnected(nil))
                    return
                }
                let reader = RFBReader(stream: s)
                negotiatingTight = false
                try handshake(reader)
                try messageLoop(reader)
                return
            } catch {
                lock.lock()
                let s = stream
                let wasCancelled = cancelled
                let ftClosed = _fileTransferClosed
                lock.unlock()
                s?.close()
                // TightVNC's own sign-in failed part-way: try once more with plain VNC auth.
                if !wasCancelled, mayRetryWithoutTight, negotiatingTight,
                   offeredSecurityTypes.contains(2), Self.canRetryWithoutTight(error) {
                    mayRetryWithoutTight = false
                    avoidTight = true
                    continue
                }
                ftClosed?()
                delegate?.rfbClient(self, didChangeState: .disconnected(wasCancelled ? nil : error))
                return
            }
        }
    }

    private static func canRetryWithoutTight(_ error: Error) -> Bool {
        guard let rfb = error as? RFBError else { return true }
        switch rfb {
        case .authFailed, .passwordRequired, .accountRequired: return false
        default: return true
        }
    }

    // MARK: Handshake

    private func handshake(_ r: RFBReader) throws {
        let banner = try r.bytes(12)
        guard let version = String(bytes: banner, encoding: .ascii), version.hasPrefix("RFB ") else {
            throw RFBError.notVNCServer
        }
        let numbers = version.dropFirst(4).trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".")
        guard numbers.count == 2, let major = Int(numbers[0]), let minor = Int(numbers[1]) else {
            throw RFBError.unsupportedVersion(version)
        }

        let minorUsed: Int
        if major > 3 || (major == 3 && minor >= 8) {
            minorUsed = 8          // includes Apple's 3.889
        } else if major == 3 && minor == 7 {
            minorUsed = 7
        } else if major == 3 && minor >= 3 {
            minorUsed = 3          // 3.3–3.6 (UltraVNC reports 3.4/3.6)
        } else {
            throw RFBError.unsupportedVersion(version)
        }
        send(Array("RFB 003.00\(minorUsed)\n".utf8))
        // Apple's Screen Sharing announces itself as 3.889.
        var isMac = major == 3 && minor == 889

        let securityType: UInt8
        if minorUsed == 3 {
            let t = try r.u32()
            if t == 0 { throw RFBError.serverRefused(try readReason(r)) }
            securityType = UInt8(truncatingIfNeeded: t)
        } else {
            let count = Int(try r.u8())
            if count == 0 { throw RFBError.serverRefused(try readReason(r)) }
            let offered = try r.bytes(count)
            offeredSecurityTypes = offered
            if offered.contains(30) { isMac = true }
            let hasUsername = !(config.username ?? "").isEmpty
            // Prefer TightVNC's own negotiation: it carries the extras (file transfer, cursor
            // position) and still signs in with the normal VNC password. On a Mac, sign in with
            // the Mac's account unless only a VNC password is set up.
            if offered.contains(16), !avoidTight {
                securityType = 16
            } else if offered.contains(1) {
                securityType = 1
            } else if offered.contains(30), hasUsername || !offered.contains(2) {
                securityType = 30
            } else if offered.contains(2) {
                securityType = 2
            } else if offered.contains(16) {
                securityType = 16
            } else {
                throw RFBError.noSupportedSecurity(offered)
            }
            send([securityType])
        }

        lock.lock()
        _isMac = isMac
        lock.unlock()
        delegate?.rfbClient(self, didChangeState: .authenticating)
        var tightExtensions = false
        switch securityType {
        case 1:
            if minorUsed >= 8 { try readSecurityResult(r, minor: minorUsed) }
        case 2:
            try vncAuthenticate(r)
            try readSecurityResult(r, minor: minorUsed)
        case 16:
            tightExtensions = true
            negotiatingTight = true
            try tightSecurity(r, minor: minorUsed)
        case 30:
            try appleAuthenticate(r)
            try readSecurityResult(r, minor: minorUsed)
        default:
            throw RFBError.noSupportedSecurity([securityType])
        }

        // ClientInit / ServerInit
        send([config.shared ? 1 : 0])
        let width = Int(try r.u16())
        let height = Int(try r.u16())
        _ = try r.bytes(16) // server's native pixel format; we override it below
        let nameLength = Int(try r.u32())
        guard nameLength <= 1 << 20 else { throw RFBError.protocolError("desktop name too long") }
        let nameBytes = try r.bytes(nameLength)
        let name = String(bytes: nameBytes, encoding: .utf8) ?? String(bytes: nameBytes, encoding: .isoLatin1) ?? ""
        if tightExtensions { try readTightInteractionCaps(r) }
        negotiatingTight = false
        let info: String
        switch securityType {
        case 16: info = "TightVNC sign-in"
        case 2: info = "Plain VNC password (TightVNC extras unavailable)"
        case 1: info = "No password"
        case 30: info = "Mac account sign-in"
        default: info = "Security type \(securityType)"
        }
        lock.lock()
        _connectionInfo = info
        lock.unlock()

        framebuffer.resize(width: width, height: height)
        delegate?.rfbClient(self, didResizeTo: width, height: height)

        sendSetPixelFormat()
        sendSetEncodings()
        requestUpdate(incremental: false)
        delegate?.rfbClient(self, didChangeState: .connected(desktopName: name, width: width, height: height))
    }

    private func readReason(_ r: RFBReader) throws -> String {
        let length = Int(try r.u32())
        guard length <= 1 << 16 else { return "" }
        let bytes = try r.bytes(length)
        return String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1) ?? ""
    }

    private func readSecurityResult(_ r: RFBReader, minor: Int) throws {
        let result = try r.u32()
        guard result != 0 else { return }
        var reason = ""
        if minor >= 8 { reason = (try? readReason(r)) ?? "" }
        throw RFBError.authFailed(reason)
    }

    /// macOS Screen Sharing: sign in with the Mac's user name and password.
    private func appleAuthenticate(_ r: RFBReader) throws {
        let generator = try r.bytes(2)
        let keyLength = Int(try r.u16())
        guard keyLength >= 16, keyLength <= 1024 else { throw RFBError.protocolError("bad Mac sign-in key length") }
        let prime = try r.bytes(keyLength)
        let serverPublicKey = try r.bytes(keyLength)
        guard let username = config.username, !username.isEmpty,
              let password = config.password, !password.isEmpty else {
            throw RFBError.accountRequired
        }
        guard let reply = AppleAuth.response(generator: generator, prime: prime, serverPublicKey: serverPublicKey,
                                             username: username, password: password) else {
            throw RFBError.protocolError("couldn\u{2019}t complete the Mac sign-in")
        }
        send(reply)
    }

    private func vncAuthenticate(_ r: RFBReader) throws {
        let challenge = try r.bytes(16)
        guard let password = config.password, !password.isEmpty else {
            throw RFBError.passwordRequired
        }
        send(DES.vncResponse(challenge: challenge, password: password))
    }

    /// One entry from a TightVNC capability list: 32-bit code, 4-char vendor, 8-char name.
    private struct TightCapability {
        let code: Int32
        let vendor: String
        let name: String
        var description: String { "\(code) \(vendor)\(name)" }
    }

    private func readTightCapabilities(_ r: RFBReader, count: Int) throws -> [TightCapability] {
        guard count <= 256 else { throw RFBError.protocolError("too many Tight capabilities (\(count))") }
        var caps: [TightCapability] = []
        for _ in 0..<count {
            let code = try r.s32()
            let raw = try r.bytes(12)
            let text = String(raw.map { (0x20...0x7E).contains($0) ? Character(Unicode.Scalar($0)) : "?" })
            caps.append(TightCapability(code: code, vendor: String(text.prefix(4)), name: String(text.suffix(8))))
        }
        return caps
    }

    /// TightVNC's security type 16: tunnel + auth capability negotiation.
    /// Auth types are matched by signature first (as other clients do), then by the standard
    /// codes, and we always answer with the code the server itself advertised.
    private func tightSecurity(_ r: RFBReader, minor: Int) throws {
        let tunnelCount = Int(try r.u32())
        if tunnelCount > 0 {
            let tunnels = try readTightCapabilities(r, count: tunnelCount)
            guard let none = tunnels.first(where: { $0.name == "NOTUNNEL" || $0.code == 0 }) else {
                let list = tunnels.map(\.description).joined(separator: ", ")
                throw RFBError.protocolError("the server requires a TightVNC tunnel Headless doesn't support [\(list)]")
            }
            send(Self.be32(UInt32(bitPattern: none.code)))
        }

        let authCount = Int(try r.u32())
        if authCount == 0 {
            if minor >= 8 { try readSecurityResult(r, minor: minor) }
            return
        }
        let auths = try readTightCapabilities(r, count: authCount)
        let noAuth = auths.first { $0.name == "NOAUTH__" } ?? auths.first { $0.code == 1 }
        let vncAuth = auths.first { $0.name == "VNCAUTH_" } ?? auths.first { $0.code == 2 }

        if let noAuth {
            send(Self.be32(UInt32(bitPattern: noAuth.code)))
            if minor >= 8 { try readSecurityResult(r, minor: minor) }
        } else if let vncAuth {
            send(Self.be32(UInt32(bitPattern: vncAuth.code)))
            try vncAuthenticate(r)
            try readSecurityResult(r, minor: minor)
        } else if auths.contains(where: { $0.name.hasPrefix("SRP") }) {
            throw RFBError.serverRefused(
                "This PC runs TightVNC 4 and only allows its new SRP sign-in, which Headless doesn't support yet. "
                + "Install TightVNC 2.8 on the PC instead, or turn on traditional VNC authentication in TightVNC 4 "
                + "and set a password of 8 characters or fewer.")
        } else {
            let list = auths.map(\.description).joined(separator: ", ")
            throw RFBError.serverRefused(
                "The TightVNC server only offered sign-in methods Headless doesn't support [\(list)]. "
                + "Set a VNC password in the server's settings.")
        }
    }

    /// TightVNC lists the extra messages it understands after ServerInit. File transfer
    /// messages only appear there when "Enable file transfers" is on in the server, and sending
    /// them otherwise would make it drop the connection — so this is what we check.
    private func readTightInteractionCaps(_ r: RFBReader) throws {
        let serverMessages = Int(try r.u16())
        let clientMessages = Int(try r.u16())
        let encodings = Int(try r.u16())
        _ = try r.u16()
        let serverCaps = try readTightCapabilities(r, count: serverMessages).map(\.code)
        let clientCaps = try readTightCapabilities(r, count: clientMessages).map(\.code)
        try r.skip(encodings * 16)
        let ft = clientCaps.contains(Int32(bitPattern: FTCode.fileListRequest))
            && serverCaps.contains(Int32(bitPattern: FTCode.fileListReply))
        if !ft {
            let names = (serverCaps + clientCaps).map { String(format: "%08X", UInt32(bitPattern: $0)) }
            lock.lock()
            _capabilitySummary = names.joined(separator: " ")
            lock.unlock()
        }
        lock.lock()
        _supportsFileTransfer = ft
        lock.unlock()
    }

    // MARK: Message loop

    private func messageLoop(_ r: RFBReader) throws {
        while !isCancelled {
            let type = try r.u8()
            switch type {
            case 0:
                lock.lock()
                updatesReceived += 1
                if let sent = probeSentAt {
                    latencySamples.append((CACurrentMediaTime() - sent) * 1000)
                    if latencySamples.count > 5 { latencySamples.removeFirst() }
                    probeSentAt = nil
                }
                lock.unlock()
                try readFramebufferUpdate(r)
                requestUpdate(incremental: true)
                delegate?.rfbClientDidUpdateFramebuffer(self)
            case 1: // SetColourMapEntries (we use true colour; skip)
                _ = try r.u8()
                _ = try r.u16()
                let count = Int(try r.u16())
                try r.skip(count * 6)
            case 2:
                delegate?.rfbClientDidRingBell(self)
            case 3:
                try r.skip(3)
                let length = try r.s32()
                let size = Int(length.magnitude)
                guard size <= 16 << 20 else { throw RFBError.protocolError("clipboard too large") }
                if length < 0 {
                    try r.skip(size) // extended clipboard; not negotiated
                } else {
                    let bytes = try r.bytes(size)
                    if let text = String(bytes: bytes, encoding: .isoLatin1) {
                        delegate?.rfbClient(self, didReceiveClipboard: text)
                    }
                }
            case 150: // EndOfContinuousUpdates
                break
            case 0xFC: // TightVNC extension message: 4-byte code starting with 0xFC
                let rest = try r.bytes(3)
                let code = UInt32(0xFC) << 24 | UInt32(rest[0]) << 16 | UInt32(rest[1]) << 8 | UInt32(rest[2])
                let reply = try readFileTransferReply(code: code, r)
                lock.lock()
                let handler = _fileTransferReply
                lock.unlock()
                handler?(reply)
            case 248: // ServerFence
                try r.skip(3)
                _ = try r.u32()
                let length = Int(try r.u8())
                try r.skip(length)
            default:
                throw RFBError.protocolError("unknown server message \(type)")
            }
        }
    }

    private func readFramebufferUpdate(_ r: RFBReader) throws {
        _ = try r.u8()
        let count = Int(try r.u16())
        var i = 0
        while i < count {
            i += 1
            let x = Int(try r.u16())
            let y = Int(try r.u16())
            let w = Int(try r.u16())
            let h = Int(try r.u16())
            let encoding = try r.s32()
            if encoding >= 0 {
                lock.lock()
                lastEncoding = encoding
                lock.unlock()
            }
            let rect = IntRect(x: x, y: y, width: w, height: h)

            switch encoding {
            case RFBEncoding.lastRect:
                return
            case RFBEncoding.desktopSize:
                resizeFramebuffer(width: w, height: h)
                continue
            case RFBEncoding.extendedDesktopSize:
                let count = Int(try r.u8())
                try r.skip(3)
                var screens: [RemoteScreen] = []
                for _ in 0..<count {
                    _ = try r.u32() // screen id
                    let sx = Int(try r.u16()), sy = Int(try r.u16())
                    let sw = Int(try r.u16()), sh = Int(try r.u16())
                    _ = try r.u32() // flags
                    screens.append(RemoteScreen(x: sx, y: sy, width: sw, height: sh))
                }
                if w != framebuffer.width || h != framebuffer.height {
                    resizeFramebuffer(width: w, height: h)
                }
                delegate?.rfbClient(self, didReceiveScreens: screens)
                continue
            case RFBEncoding.desktopConfiguration:
                let count = Int(try r.u8())
                try r.skip(3)
                var screens: [RemoteScreen] = []
                for _ in 0..<count {
                    let sx = Int(try r.u16()), sy = Int(try r.u16())
                    let sw = Int(try r.u16()), sh = Int(try r.u16())
                    screens.append(RemoteScreen(x: sx, y: sy, width: sw, height: sh))
                }
                if w != framebuffer.width || h != framebuffer.height {
                    resizeFramebuffer(width: w, height: h)
                }
                delegate?.rfbClient(self, didReceiveScreens: screens)
                continue
            case RFBEncoding.cursor:
                try readCursor(r, hotX: x, hotY: y, width: w, height: h)
                continue
            case RFBEncoding.pointerPos:
                delegate?.rfbClient(self, serverMovedPointerTo: x, y: y)
                continue
            default:
                break
            }

            guard x + w <= framebuffer.width, y + h <= framebuffer.height else {
                throw RFBError.protocolError("rectangle outside the screen")
            }

            switch encoding {
            case RFBEncoding.raw: try BasicDecoders.raw(r, framebuffer, rect, scratch: scratch)
            case RFBEncoding.copyRect: try BasicDecoders.copyRect(r, framebuffer, rect)
            case RFBEncoding.rre: try BasicDecoders.rre(r, framebuffer, rect, scratch: scratch)
            case RFBEncoding.hextile: try BasicDecoders.hextile(r, framebuffer, rect, scratch: scratch)
            case RFBEncoding.zrle: try zrle.decode(r, framebuffer, rect)
            case RFBEncoding.tight: try tight.decode(r, framebuffer, rect)
            default: throw RFBError.protocolError("server used unsupported encoding \(encoding)")
            }
        }
    }

    private func resizeFramebuffer(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        framebuffer.resize(width: width, height: height)
        delegate?.rfbClient(self, didResizeTo: width, height: height)
    }

    private func readCursor(_ r: RFBReader, hotX: Int, hotY: Int, width w: Int, height h: Int) throws {
        let maskRow = (w + 7) / 8
        let pixelBytes = w * h * 4
        let maskBytes = maskRow * h
        guard w > 0, h > 0 else {
            delegate?.rfbClient(self, didReceiveCursor: nil)
            return
        }
        guard w <= 512, h <= 512 else {
            try r.skip(pixelBytes + maskBytes)
            return
        }
        let pix = try r.bytes(pixelBytes)
        let mask = try r.bytes(maskBytes)
        var out = [UInt32](repeating: 0, count: w * h)
        for yy in 0..<h {
            for xx in 0..<w {
                let bit = (mask[yy * maskRow + (xx >> 3)] >> (7 - UInt8(xx & 7))) & 1
                guard bit != 0 else { continue }
                let o = (yy * w + xx) * 4
                let color = UInt32(pix[o]) | UInt32(pix[o + 1]) << 8 | UInt32(pix[o + 2]) << 16
                out[yy * w + xx] = color | 0xFF00_0000
            }
        }
        let cursor = RemoteCursor(width: w, height: h, hotX: min(hotX, w - 1), hotY: min(hotY, h - 1), pixels: out)
        delegate?.rfbClient(self, didReceiveCursor: cursor)
    }

    // MARK: Client → server

    private func send(_ bytes: [UInt8]) {
        lock.lock()
        let s = stream
        lock.unlock()
        s?.send(bytes)
    }

    private static func be16(_ v: Int) -> [UInt8] {
        [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    private static func be32(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    private func sendSetPixelFormat() {
        send([0, 0, 0, 0] + PixelFormat.bgrx32.encoded())
    }

    private func sendSetEncodings() {
        var encodings: [Int32] = [
            RFBEncoding.tight,
            RFBEncoding.zrle,
            RFBEncoding.hextile,
            RFBEncoding.copyRect,
            RFBEncoding.rre,
            RFBEncoding.raw,
            RFBEncoding.desktopConfiguration,
            RFBEncoding.desktopSize,
            RFBEncoding.extendedDesktopSize,
            RFBEncoding.cursor,
            RFBEncoding.pointerPos,
            RFBEncoding.lastRect,
            RFBEncoding.compressLevel(config.quality.compressLevel),
        ]
        if let q = config.quality.jpegQuality {
            encodings.append(RFBEncoding.jpegQuality(q))
        }
        var msg: [UInt8] = [2, 0] + Self.be16(encodings.count)
        for e in encodings {
            msg += Self.be32(UInt32(bitPattern: e))
        }
        send(msg)
    }

    struct Stats {
        var updates: UInt64
        var bytesReceived: UInt64
        var bytesSent: UInt64
        /// Median of the last few round trips, in milliseconds.
        var latencyMs: Double?
        var encoding: String?
        var link: String
        var width: Int
        var height: Int
    }

    func stats() -> Stats {
        lock.lock()
        let s = stream
        let updates = updatesReceived
        let samples = latencySamples.sorted()
        let encoding = lastEncoding
        lock.unlock()
        let traffic: (received: UInt64, sent: UInt64) = s?.traffic ?? (received: 0, sent: 0)
        return Stats(
            updates: updates,
            bytesReceived: traffic.received,
            bytesSent: traffic.sent,
            latencyMs: samples.isEmpty ? nil : samples[samples.count / 2],
            encoding: encoding.map(Self.encodingName),
            link: s?.linkDescription ?? "",
            width: framebuffer.width,
            height: framebuffer.height
        )
    }

    /// Asks for a single pixel right now. The server has to answer straight away, so the time
    /// until the next update is about one round trip.
    func sendLatencyProbe() {
        lock.lock()
        let pending = probeSentAt != nil && CACurrentMediaTime() - (probeSentAt ?? 0) < 5
        if !pending { probeSentAt = CACurrentMediaTime() }
        lock.unlock()
        guard !pending, framebuffer.width > 0 else { return }
        send([3, 0] + Self.be16(0) + Self.be16(0) + Self.be16(1) + Self.be16(1))
    }

    private static func encodingName(_ e: Int32) -> String {
        switch e {
        case RFBEncoding.tight: return "Tight"
        case RFBEncoding.zrle: return "ZRLE"
        case RFBEncoding.hextile: return "Hextile"
        case RFBEncoding.copyRect: return "CopyRect"
        case RFBEncoding.rre: return "RRE"
        case RFBEncoding.raw: return "Raw"
        default: return "#\(e)"
        }
    }

    func requestUpdate(incremental: Bool) {
        let w = framebuffer.width
        let h = framebuffer.height
        send([3, incremental ? 1 : 0] + Self.be16(0) + Self.be16(0) + Self.be16(w) + Self.be16(h))
    }

    func sendPointer(x: Int, y: Int, buttons: UInt8) {
        let cx = max(0, min(x, framebuffer.width - 1))
        let cy = max(0, min(y, framebuffer.height - 1))
        send([5, buttons] + Self.be16(cx) + Self.be16(cy))
    }

    func sendKey(_ keysym: UInt32, down: Bool) {
        send([4, down ? 1 : 0, 0, 0] + Self.be32(keysym))
    }

    /// Sends a raw TightVNC file-transfer request (already encoded).
    func sendFileTransferRequest(_ bytes: [UInt8]) {
        send(bytes)
    }

    func sendClipboard(_ text: String) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let bytes = Array(normalized.data(using: .isoLatin1, allowLossyConversion: true) ?? Data())
        send([6, 0, 0, 0] + Self.be32(UInt32(bytes.count)) + bytes)
    }
}
