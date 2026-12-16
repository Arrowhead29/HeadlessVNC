import CoreMedia
import Foundation
import os
import UIKit

protocol SunshineClientDelegate: AnyObject {
    /// Called on any thread.
    func sunshineClient(_ client: SunshineClient, didChangeState state: SunshineClient.State)
    /// The home's internet address, looked up while connected at home (any thread).
    func sunshineClient(_ client: SunshineClient, didFindExternalAddress address: String)
    /// A new video frame is in the framebuffer (any thread).
    func sunshineClientDidUpdateFrame(_ client: SunshineClient)
}

/// A connection to a PC running Sunshine: finds it, pairs once with a PIN, starts its Desktop
/// app and streams video and audio while sending mouse and keyboard input back.
final class SunshineClient: RemoteClient {
    enum State {
        case connecting(String)
        /// Waiting for the user to type this PIN into Sunshine on the PC.
        case pairing(pin: String)
        /// Waiting for the user to pick an app (`running` is the one already open on the PC).
        case choosingApp(apps: [SunshineApp], running: Int?)
        case connected(width: Int, height: Int)
        case disconnected(Error?)
    }

    struct Config {
        var hostID: UUID
        var name: String
        var address: String
        var awayAddress: String?
        /// The home's internet address found automatically on an earlier visit home.
        var externalAddress: String?
        /// Sunshine's HTTP port (47989 unless changed in Sunshine).
        var port: Int
        var width: Int
        var height: Int
        var fps: Int
        var bitrateKbps: Int
        var codec: VideoCodecChoice = .auto
        /// Desktop, or ask which app to open.
        var opens: SunshineAppChoice = .desktop
        var playAudioOnPC = false
        var optimizeGameSettings = false
        /// Ask for HDR (HEVC Main 10) when this screen can show it.
        var hdr = false
    }

    let config: Config
    weak var delegate: SunshineClientDelegate?
    let framebuffer = Framebuffer()
    let isMac: Bool
    var supportsFileTransfer: Bool { false }

    fileprivate private(set) var video: StreamVideoDecoder!
    fileprivate let audio = StreamAudioPlayer()
    fileprivate let controllers = StreamControllers()
    private var appChoice: CheckedContinuation<SunshineApp?, Never>?
    private var appChoiceCancelled = false
    private var art: [Int: UIImage] = [:]
    private var mouseRemainder = CGPoint.zero
    private let refreshRate: Int
    private let deviceName: String
    /// This screen can show HDR (it has extra brightness to spare).
    private let screenSupportsHDR: Bool
    private var appObservers: [NSObjectProtocol] = []

    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var api: SunshineAPI?
    private var cancelled = false
    private var link = ""
    private var keys = SunshineKeyMapper()
    private var lastPointer: (x: Int, y: Int)?
    private var lastButtons: UInt8 = 0
    fileprivate var audioRunning = false
    fileprivate var sentDisconnect = false

    /// Create on the main thread.
    init(config: Config, isMac: Bool) {
        self.config = config
        self.isMac = isMac
        self.refreshRate = UIScreen.main.maximumFramesPerSecond
        self.deviceName = UIDevice.current.userInterfaceIdiom == .pad ? "Headless iPad" : "Headless iPhone"
        self.screenSupportsHDR = UIScreen.main.potentialEDRHeadroom > 1
        video = StreamVideoDecoder(framebuffer: framebuffer) { [weak self] in
            guard let self else { return }
            self.delegate?.sunshineClientDidUpdateFrame(self)
        }
        controllers.isLive = { [weak self] in
            guard let self else { return false }
            return StreamEngine.shared.isStreaming(self)
        }
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// Call on the main thread.
    func start() {
        controllers.start()
        // The hardware decoder stops in the background; Picture in Picture decodes on its own there.
        let center = NotificationCenter.default
        appObservers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.video.setSuspended(true)
        })
        appObservers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.video.setSuspended(false)
        })
        task = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.run()
        }
    }

    /// Stops everything; the delegate hears nothing more.
    func cancel() {
        delegate = nil
        lock.lock()
        cancelled = true
        let t = task
        let a = api
        lock.unlock()
        releaseInput()
        chooseApp(nil)
        controllers.stop()
        appObservers.forEach { NotificationCenter.default.removeObserver($0) }
        appObservers.removeAll()
        t?.cancel()
        a?.invalidate()
        StreamEngine.shared.stop(self)
    }

    // MARK: Apps

    /// The user's pick from the app list (nil = cancel).
    func chooseApp(_ app: SunshineApp?) {
        lock.lock()
        let waiting = appChoice
        appChoice = nil
        if app == nil { appChoiceCancelled = true }
        lock.unlock()
        waiting?.resume(returning: app)
    }

    private func waitForAppChoice() async -> SunshineApp? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<SunshineApp?, Never>) in
                storeChoice(continuation)
            }
        } onCancel: { [weak self] in
            self?.chooseApp(nil)
        }
    }

    private func storeChoice(_ continuation: CheckedContinuation<SunshineApp?, Never>) {
        lock.lock()
        if appChoiceCancelled || cancelled {
            lock.unlock()
            continuation.resume(returning: nil)
            return
        }
        appChoice = continuation
        lock.unlock()
    }

    /// An app's box art from Sunshine (cached).
    func artwork(for app: SunshineApp) async -> UIImage? {
        let (cached, api) = cachedArt(app.id)
        if let cached { return cached }
        guard let api, let data = await api.boxArt(for: app.id), let image = UIImage(data: data) else { return nil }
        storeArt(image, for: app.id)
        return image
    }

    private func cachedArt(_ id: Int) -> (UIImage?, SunshineAPI?) {
        lock.lock()
        defer { lock.unlock() }
        return (art[id], api)
    }

    private func storeArt(_ image: UIImage, for id: Int) {
        lock.lock()
        art[id] = image
        lock.unlock()
    }

    private func currentAPI() -> SunshineAPI? {
        lock.lock()
        defer { lock.unlock() }
        return api
    }

    /// Closes whatever app is running on the PC (which ends the stream).
    func quitRunningApp() async throws {
        guard let api = currentAPI() else { return }
        _ = try await api.request("cancel", secure: true, timeout: 30)
    }

    fileprivate func report(_ state: State) {
        if case .disconnected = state {
            lock.lock()
            let already = sentDisconnect
            sentDisconnect = true
            lock.unlock()
            if already { return }
        }
        guard !isCancelled else { return }
        delegate?.sunshineClient(self, didChangeState: state)
    }

    // MARK: Connecting

    private func run() async {
        do {
            report(.connecting("Connecting to \(config.name)\u{2026}"))
            let identity = try await Task.detached(priority: .userInitiated) { try ClientIdentity.load() }.value
            try Task.checkCancellation()

            // Home address first, then the away address.
            // Home address first, then the typed away address, then the one found automatically.
            var candidates = [config.address]
            for extra in [config.awayAddress, config.externalAddress] {
                if let extra, !extra.isEmpty, !candidates.contains(extra) { candidates.append(extra) }
            }
            var found: (SunshineAPI, GameStreamXML)?
            var failures: [String] = []
            for address in candidates {
                let api = SunshineAPI(address: address, httpPort: config.port, identity: identity,
                                      pinnedCertificate: SunshinePairings.certificate(for: config.hostID),
                                      deviceName: deviceName)
                do {
                    let info = try await api.request("serverinfo", secure: false, timeout: 5)
                    found = (api, info)
                    break
                } catch {
                    try Task.checkCancellation()
                    api.invalidate()
                    failures.append("\(address): \(Self.describe(error))")
                }
            }
            guard let found else {
                var detail = failures.joined(separator: "\n")
                if candidates.count == 1 {
                    detail += "\n\nAway from home? Connect once while you're home and Headless will learn your home's internet address, or type it under Away From Home in this computer's settings."
                }
                throw GameStreamError.unreachable(detail)
            }
            let (api, plainInfo) = found
            use(api)
            if let https = Int(plainInfo.values["HttpsPort"] ?? ""), https > 0 { api.httpsPort = https }
            let major = Int(plainInfo.values["appversion"]?.split(separator: ".").first ?? "") ?? 7

            // A paired device gets an answer over HTTPS; anything else means pairing (again).
            var info: GameStreamXML?
            if api.pinnedCertificate != nil {
                do {
                    let secure = try await api.request("serverinfo", secure: true)
                    if secure.values["PairStatus"] == "1" { info = secure }
                } catch {
                    try Task.checkCancellation()
                    guard Self.meansNotPaired(error) else { throw error }
                }
            }
            if info == nil {
                SunshinePairings.setCertificate(nil, for: config.hostID)
                api.pinnedCertificate = nil
                let pin = String(format: "%04d", Int.random(in: 0...9999))
                report(.pairing(pin: pin))
                let certificate = try await api.pair(pin: pin, serverMajorVersion: major)
                SunshinePairings.setCertificate(certificate, for: config.hostID)
                report(.connecting("Paired. Starting\u{2026}"))
                info = try await api.request("serverinfo", secure: true)
            }
            guard let info else { throw GameStreamError.notPaired }
            try Task.checkCancellation()
            // At home (the PC answered as itself on its home address): look up the home's internet
            // address for next time we're away, like Moonlight does.
            if api.address == config.address, Self.isPrivateIPv4(config.address) { findExternalAddress() }

            let session = try await launch(api: api, info: info)
            try Task.checkCancellation()
            report(.connecting("Starting the stream\u{2026}"))
            try await StreamEngine.shared.start(self, session: session)
        } catch is CancellationError {
            // We stopped it ourselves.
        } catch {
            if isCancelled { return }
            report(.disconnected(error))
        }
    }

    private func use(_ api: SunshineAPI) {
        lock.lock()
        self.api = api
        link = "\(api.address):\(config.port)"
        lock.unlock()
    }

    struct LaunchedSession {
        var address: String
        var appVersion: String
        var gfeVersion: String
        var rtspURL: String
        var codecSupport: Int32
        var config: STREAM_CONFIGURATION
    }

    /// Starts (or rejoins) the Desktop app on the PC.
    private func launch(api: SunshineAPI, info: GameStreamXML) async throws -> LaunchedSession {
        let width = config.width, height = config.height, fps = config.fps
        let key = GSCrypto.random(16)
        let keyID = UInt32.random(in: 1..<0x7FFF_FFFF)
        let hevc = StreamVideoDecoder.supportsHEVC && config.codec != .h264
        let hdr = hevc && config.hdr && screenSupportsHDR
        var extra = String(cString: LiGetLaunchUrlQueryParameters())
        if hdr {
            extra += "&hdrMode=1&clientHdrCapVersion=0&clientHdrCapSupportedFlagsInUint32=0"
                + "&clientHdrCapMetaDataId=NV_STATIC_METADATA_TYPE_1&clientHdrCapDisplayData=0x0x0x0x0x0x0x0x0x0x0"
        }
        let common: [(String, String)] = [
            ("mode", "\(width)x\(height)x\(fps)"),
            ("additionalStates", "1"),
            ("sops", config.optimizeGameSettings ? "1" : "0"),
            ("rikey", key.hexString),
            ("rikeyid", String(keyID)),
            ("localAudioPlayMode", config.playAudioOnPC ? "1" : "0"),
            ("surroundAudioInfo", String(Self.surroundAudioInfo)),
            ("remoteControllersBitmap", String(controllers.connectedMask)),
            ("gcmap", String(controllers.connectedMask)),
            ("gcpersist", "0"),
        ]

        var running = Int(info.values["currentgame"] ?? "0") ?? 0
        var picked: SunshineApp?
        if config.opens == .ask {
            let list = try await api.request("applist", secure: true)
            guard !list.apps.isEmpty else {
                throw GameStreamError.launch("Sunshine has no apps set up. Add some on the Applications page of Sunshine\u{2019}s web interface.")
            }
            report(.choosingApp(apps: list.apps, running: running == 0 ? nil : running))
            guard let choice = await waitForAppChoice() else { throw CancellationError() }
            try Task.checkCancellation()
            if running != 0, choice.id != running {
                let current = list.apps.first { $0.id == running }?.title ?? "the open app"
                report(.connecting("Closing \(current)\u{2026}"))
                _ = try await api.request("cancel", secure: true, timeout: 30)
                running = 0
            }
            picked = choice
        }

        let answer: GameStreamXML
        if running != 0 {
            report(.connecting("Rejoining\u{2026}"))
            answer = try await api.request("resume", common, secure: true, timeout: 30, extraQuery: extra)
            guard answer.values["resume"] != "0" else {
                throw GameStreamError.launch("Sunshine couldn\u{2019}t rejoin what\u{2019}s running on the PC.")
            }
        } else {
            let app: SunshineApp
            if let picked {
                app = picked
            } else {
                let list = try await api.request("applist", secure: true)
                guard let desktop = list.apps.first(where: { $0.title.caseInsensitiveCompare("Desktop") == .orderedSame })
                        ?? list.apps.first else {
                    throw GameStreamError.launch("Sunshine has no apps to start. Add \u{201C}Desktop\u{201D} on the Applications page of Sunshine\u{2019}s web interface.")
                }
                app = desktop
            }
            report(.connecting("Starting \(app.title)\u{2026}"))
            answer = try await api.request("launch", [("appid", String(app.id))] + common, secure: true,
                                           timeout: 30, extraQuery: extra)
            guard answer.values["gamesession"] != "0" else {
                throw GameStreamError.launch("Sunshine couldn\u{2019}t start \(app.title).")
            }
        }

        var stream = STREAM_CONFIGURATION()
        LiInitializeStreamConfiguration(&stream)
        stream.width = Int32(width)
        stream.height = Int32(height)
        stream.fps = Int32(fps)
        stream.bitrate = Int32(config.bitrateKbps)
        stream.packetSize = 1392
        stream.streamingRemotely = STREAM_CFG_AUTO
        stream.audioConfiguration = Self.stereo
        stream.supportedVideoFormats = config.codec == .hevc && hevc
            ? VIDEO_FORMAT_H265
            : VIDEO_FORMAT_H264 | (hevc ? VIDEO_FORMAT_H265 : 0)
        if hdr { stream.supportedVideoFormats |= VIDEO_FORMAT_H265_MAIN10 }
        stream.clientRefreshRateX100 = Int32(refreshRate * 100)
        stream.colorSpace = hdr ? COLORSPACE_REC_2020 : COLORSPACE_REC_709
        stream.colorRange = COLOR_RANGE_LIMITED
        // Audio is encrypted; video only if the PC asks (it does away from home).
        stream.encryptionFlags = ENCFLG_AUDIO
        withUnsafeMutableBytes(of: &stream.remoteInputAesKey) { $0.copyBytes(from: key) }
        withUnsafeMutableBytes(of: &stream.remoteInputAesIv) { iv in
            for i in 0..<iv.count { iv[i] = 0 }
            iv[0] = UInt8(truncatingIfNeeded: keyID >> 24)
            iv[1] = UInt8(truncatingIfNeeded: keyID >> 16)
            iv[2] = UInt8(truncatingIfNeeded: keyID >> 8)
            iv[3] = UInt8(truncatingIfNeeded: keyID)
        }

        var codecs = Int32(info.values["ServerCodecModeSupport"] ?? "") ?? 0
        if codecs == 0 { codecs = SCM_H264 }
        return LaunchedSession(
            address: api.address,
            appVersion: info.values["appversion"] ?? "7.1.431.-1",
            gfeVersion: info.values["GfeVersion"] ?? "",
            rtspURL: answer.values["sessionUrl0"] ?? "",
            codecSupport: codecs,
            config: stream
        )
    }

    /// Stereo: 2 channels, front left + right.
    private static let stereo: Int32 = (0x3 << 16) | (2 << 8) | 0xCA
    private static let surroundAudioInfo = (0x3 << 16) | 2

    private func findExternalAddress() {
        Task.detached(priority: .utility) { [weak self] in
            var wan: UInt32 = 0
            guard LiFindExternalAddressIP4("stun.moonlight-stream.org", 3478, &wan) == 0, wan != 0 else { return }
            // Network byte order: the first octet is the lowest byte in memory.
            let b = withUnsafeBytes(of: wan) { Array($0) }
            let address = "\(b[0]).\(b[1]).\(b[2]).\(b[3])"
            guard let self, !self.isCancelled, !Self.isPrivateIPv4(address) else { return }
            self.delegate?.sunshineClient(self, didFindExternalAddress: address)
        }
    }

    /// A home-network IPv4 address (10/8, 172.16/12, 192.168/16, 169.254/16).
    static func isPrivateIPv4(_ address: String) -> Bool {
        let parts = address.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        switch (parts[0], parts[1]) {
        case (10, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        default: return false
        }
    }

    private static func meansNotPaired(_ error: Error) -> Bool {
        if case GameStreamError.server(let code, _) = error { return code == 401 || code == 403 }
        if let url = error as? URLError {
            switch url.code {
            case .cancelled, .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
                 .clientCertificateRequired, .userCancelledAuthentication, .networkConnectionLost:
                return true
            default:
                return false
            }
        }
        return false
    }

    private static func describe(_ error: Error) -> String {
        if let url = error as? URLError {
            switch url.code {
            case .timedOut: return "no answer"
            case .cannotConnectToHost: return "nothing listening (is Sunshine running?)"
            case .cannotFindHost: return "address not found"
            case .notConnectedToInternet: return "no network"
            default: return url.localizedDescription
            }
        }
        return error.localizedDescription
    }

    // MARK: Library callbacks

    fileprivate func stageFailed(_ stage: Int32, code: Int32) {
        let name = String(cString: LiGetStageName(stage))
        report(.disconnected(GameStreamError.stream(
            "The stream couldn\u{2019}t start (\(name), error \(code)). Check that Sunshine is running and that the PC\u{2019}s firewall allows it.")))
    }

    fileprivate func connectionStarted() {
        lock.lock()
        lastPointer = nil
        lastButtons = 0
        mouseRemainder = .zero
        lock.unlock()
        controllers.streamStarted()
        report(.connected(width: config.width, height: config.height))
    }

    fileprivate func connectionTerminated(_ code: Int32) {
        let message: String
        switch code {
        case ML_ERROR_GRACEFUL_TERMINATION:
            message = "The stream was ended on the PC."
        case ML_ERROR_NO_VIDEO_TRAFFIC:
            message = "No video arrived from the PC. Its firewall may be blocking Sunshine (UDP ports 47998\u{2013}48000)."
        case ML_ERROR_NO_VIDEO_FRAME:
            message = "The connection is too unsteady for video right now. Try again, or lower the frame rate or resolution."
        case ML_ERROR_UNEXPECTED_EARLY_TERMINATION:
            message = "Sunshine stopped the stream right after it started. Check Sunshine\u{2019}s log on the PC."
        case ML_ERROR_PROTECTED_CONTENT:
            message = "The PC is showing protected content that can\u{2019}t be streamed."
        default:
            message = "The connection to the PC was lost (\(code))."
        }
        report(.disconnected(GameStreamError.stream(message)))
        StreamEngine.shared.stop(self)
    }

    fileprivate func hdrModeChanged(_ enabled: Bool) {
        guard enabled else { return }
        var metadata = SS_HDR_METADATA()
        if LiGetHdrMetadata(&metadata), metadata.maxDisplayLuminance > 0 {
            framebuffer.hdrLuminance = (Float(metadata.minDisplayLuminance) / 10_000, Float(metadata.maxDisplayLuminance))
        }
    }

    // MARK: Picture in Picture and stats

    /// Shows or hides the on-screen controller to the PC.
    func setOnScreenGamepad(_ on: Bool) {
        controllers.setVirtual(on)
    }

    func sendOnScreenGamepad(_ state: GamepadState) {
        controllers.sendVirtual(state)
    }

    /// Sends the compressed video to Picture in Picture too (nil stops).
    func setPictureInPictureTap(_ tap: ((CMSampleBuffer) -> Void)?) {
        video.setTap(tap)
    }

    /// Extra lines for the stats overlay, covering the time since the last call.
    func statLines() -> [StatLine] {
        let w = video.takeWindow()
        var lines: [StatLine] = []
        func ms(_ total: Double, _ count: Int) -> String {
            String(format: "%.1f ms", total / Double(max(1, count)))
        }
        if w.hostSamples > 0 { lines.append(StatLine(label: "PC Encode", value: ms(w.hostLatency, w.hostSamples))) }
        if w.frames > 0 {
            lines.append(StatLine(label: "Network", value: ms(w.network, w.frames)))
            lines.append(StatLine(label: "Queue", value: ms(w.queue, w.frames)))
        }
        if w.decoded > 0 { lines.append(StatLine(label: "Decode", value: ms(w.decode, w.decoded))) }
        lines.append(StatLine(label: "Dropped", value: w.dropped == 0 ? "None" : "\(w.dropped) frames"))
        if streaming {
            var rtp = RTP_VIDEO_STATS()
            LiGetRTPVideoStats(&rtp)
            if rtp.packetCountVideo > 0 {
                let lost = Double(rtp.packetCountFecFailed) / Double(rtp.packetCountVideo) * 100
                lines.append(StatLine(label: "Packet Loss", value: String(format: "%.2f%%", lost)))
            }
        }
        lines.append(StatLine(label: "Bitrate Limit", value: "\(config.bitrateKbps / 1000) Mbps"))
        return lines
    }

    fileprivate func startAudio(_ opus: OPUS_MULTISTREAM_CONFIGURATION) -> Int32 {
        audioRunning = audio.start(sampleRate: Int(opus.sampleRate), channels: Int(opus.channelCount),
                                   samplesPerFrame: Int(opus.samplesPerFrame))
        if !audioRunning { StreamLog.add("Audio: this device couldn't decode the stream's sound") }
        return 0
    }

    fileprivate func stopAudio() {
        if audioRunning { audio.stop() }
        audioRunning = false
    }

    // MARK: Input (any thread)

    private var streaming: Bool { StreamEngine.shared.isStreaming(self) }

    func sendPointer(x: Int, y: Int, buttons: UInt8) {
        lock.lock()
        defer { lock.unlock() }
        guard streaming else { return }
        let w = max(1, framebuffer.width), h = max(1, framebuffer.height)
        let px = max(0, min(x, w - 1)), py = max(0, min(y, h - 1))
        if lastPointer?.x != px || lastPointer?.y != py {
            LiSendMousePositionEvent(Int16(clamping: px), Int16(clamping: py), Int16(clamping: w), Int16(clamping: h))
            lastPointer = (px, py)
        }
        let changed = buttons ^ lastButtons
        let mapping: [(UInt8, Int32)] = [(RFBClient.Button.left, BUTTON_LEFT),
                                         (RFBClient.Button.middle, BUTTON_MIDDLE),
                                         (RFBClient.Button.right, BUTTON_RIGHT)]
        for (bit, button) in mapping where changed & bit != 0 {
            let action = buttons & bit != 0 ? BUTTON_ACTION_PRESS : BUTTON_ACTION_RELEASE
            LiSendMouseButtonEvent(CChar(action), button)
        }
        // VNC-style wheel "buttons": one notch per press.
        let pressed = buttons & ~lastButtons
        if pressed & RFBClient.Button.wheelUp != 0 { LiSendScrollEvent(1) }
        if pressed & RFBClient.Button.wheelDown != 0 { LiSendScrollEvent(-1) }
        if pressed & RFBClient.Button.wheelLeft != 0 { LiSendHScrollEvent(-1) }
        if pressed & RFBClient.Button.wheelRight != 0 { LiSendHScrollEvent(1) }
        lastButtons = buttons
    }

    /// Streams another of the PC's displays (0 = the first), using Sunshine's own shortcut,
    /// Ctrl+Alt+Shift+F1…F12. Sunshine catches it; the PC never sees the F key.
    func switchDisplay(_ index: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard streaming, (0..<12).contains(index) else { return }
        let ctrl = SunshineKeyMapper.modifierControl
        let alt = SunshineKeyMapper.modifierAlt
        let all = ctrl | alt | SunshineKeyMapper.modifierShift
        func key(_ vk: UInt8, _ down: Bool, _ modifiers: UInt8) {
            LiSendKeyboardEvent(Int16(bitPattern: 0x8000 | UInt16(vk)), CChar(down ? KEY_ACTION_DOWN : KEY_ACTION_UP),
                                CChar(bitPattern: modifiers))
        }
        let f = UInt8(0x70 + index)
        key(0xA2, true, ctrl)
        key(0xA4, true, ctrl | alt)
        key(0xA0, true, all)
        key(f, true, all)
        key(f, false, all)
        key(0xA0, false, ctrl | alt)
        key(0xA4, false, ctrl)
        key(0xA2, false, 0)
    }

    /// Raw mouse movement, for games that capture the mouse.
    func sendMouseDelta(dx: CGFloat, dy: CGFloat) {
        lock.lock()
        defer { lock.unlock() }
        guard streaming else { return }
        let x = dx + mouseRemainder.x, y = dy + mouseRemainder.y
        let ix = Int16(clamping: Int(x.rounded(.towardZero)))
        let iy = Int16(clamping: Int(y.rounded(.towardZero)))
        mouseRemainder = CGPoint(x: x - CGFloat(ix), y: y - CGFloat(iy))
        guard ix != 0 || iy != 0 else { return }
        LiSendMouseMoveEvent(ix, iy)
    }

    func sendKey(_ keysym: UInt32, down: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard streaming else { return }
        switch keys.map(keysym, down: down) {
        case .key(let vk, let isDown):
            sendVirtualKey(vk, down: isDown)
        case .text(let text):
            sendUTF8(text)
        case .none:
            break
        }
    }

    /// Types text on the PC in one go (any characters, whatever the PC's keyboard layout).
    func sendText(_ text: String) {
        lock.lock()
        defer { lock.unlock() }
        guard streaming else { return }
        var run = ""
        func flush() {
            if !run.isEmpty { sendUTF8(run) }
            run = ""
        }
        for scalar in text.unicodeScalars {
            let special: UInt8?
            switch scalar.value {
            case 0x0A, 0x0D: special = 0x0D
            case 0x09: special = 0x09
            case 0x08: special = 0x08
            default: special = nil
            }
            if let vk = special {
                flush()
                sendVirtualKey(vk, down: true)
                sendVirtualKey(vk, down: false)
            } else {
                run.unicodeScalars.append(scalar)
                if run.utf8.count > 200 { flush() }
            }
        }
        flush()
    }

    private func sendVirtualKey(_ vk: UInt8, down: Bool) {
        LiSendKeyboardEvent(Int16(bitPattern: 0x8000 | UInt16(vk)), CChar(down ? KEY_ACTION_DOWN : KEY_ACTION_UP),
                            CChar(bitPattern: keys.modifiers))
    }

    private func sendUTF8(_ text: String) {
        guard !text.isEmpty else { return }
        text.withCString { p in
            _ = LiSendUtf8TextEvent(p, UInt32(strlen(p)))
        }
    }

    private func releaseInput() {
        lock.lock()
        defer { lock.unlock() }
        guard streaming else { return }
        for vk in keys.heldKeys { sendVirtualKey(vk, down: false) }
        keys.reset()
        if lastButtons != 0 {
            for button in [BUTTON_LEFT, BUTTON_MIDDLE, BUTTON_RIGHT] {
                LiSendMouseButtonEvent(CChar(BUTTON_ACTION_RELEASE), button)
            }
            lastButtons = 0
        }
    }

    func sendClipboard(_ text: String) {
        // Sunshine has no shared clipboard; type it instead.
        sendText(text)
    }

    func sendLatencyProbe() {}

    func stats() -> RFBClient.Stats {
        let counters = video.counters()
        var rtt: UInt32 = 0, variance: UInt32 = 0
        var haveRTT = false
        if streaming { haveRTT = LiGetEstimatedRttInfo(&rtt, &variance) }
        lock.lock()
        let link = self.link
        lock.unlock()
        return RFBClient.Stats(
            updates: counters.frames,
            bytesReceived: counters.bytes,
            bytesSent: 0,
            latencyMs: haveRTT ? Double(rtt) : nil,
            encoding: "Sunshine \(video.codecName)",
            link: link,
            width: framebuffer.width,
            height: framebuffer.height
        )
    }

    /// A sensible bitrate for the picture size and frame rate, in kbps.
    static func automaticBitrate(width: Int, height: Int, fps: Int) -> Int {
        let pixels = Double(width * height) / Double(1920 * 1080)
        let rate = 20_000 * pixels * (Double(fps) / 60).squareRoot() * (fps > 60 ? 1.2 : 1)
        return Int(min(150_000, max(5_000, rate)).rounded())
    }
}

// MARK: - The streaming library

/// moonlight-common-c runs one stream at a time through global state; this owns it.
final class StreamEngine {
    static let shared = StreamEngine()

    private let queue = DispatchQueue(label: "headless.stream.engine", qos: .userInitiated)
    private let lock = NSLock()
    private var current: SunshineClient?
    private var live = false

    private init() {
        HLInstallStreamLogger()
    }

    func isStreaming(_ client: SunshineClient) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return live && current === client
    }

    /// Connects (blocking the engine queue until the stream is up or has failed).
    func start(_ client: SunshineClient, session: SunshineClient.LaunchedSession) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                if client.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                lock.lock()
                current = client
                live = false
                lock.unlock()
                streamClient = client

                let address = strdup(session.address)
                let appVersion = strdup(session.appVersion)
                let gfeVersion = strdup(session.gfeVersion)
                let rtsp = strdup(session.rtspURL)
                defer {
                    free(address)
                    free(appVersion)
                    free(gfeVersion)
                    free(rtsp)
                }
                var server = SERVER_INFORMATION()
                LiInitializeServerInformation(&server)
                server.address = UnsafePointer(address)
                server.serverInfoAppVersion = UnsafePointer(appVersion)
                server.serverInfoGfeVersion = UnsafePointer(gfeVersion)
                server.rtspSessionUrl = session.rtspURL.isEmpty ? nil : UnsafePointer(rtsp)
                server.serverCodecModeSupport = session.codecSupport

                var config = session.config
                var listener = CONNECTION_LISTENER_CALLBACKS()
                LiInitializeConnectionCallbacks(&listener)
                listener.stageFailed = { stage, code in streamClient?.stageFailed(stage, code: code) }
                listener.connectionStarted = { streamClient?.connectionStarted() }
                listener.connectionTerminated = { code in streamClient?.connectionTerminated(code) }
                listener.setHdrMode = { enabled in streamClient?.hdrModeChanged(enabled) }
                listener.rumble = { number, low, high in
                    streamClient?.controllers.rumble(controller: number, low: low, high: high)
                }

                var decoder = DECODER_RENDERER_CALLBACKS()
                LiInitializeVideoCallbacks(&decoder)
                decoder.setup = { format, _, _, _, _, _ in
                    streamClient?.video.setup(videoFormat: format)
                    return 0
                }
                decoder.cleanup = { streamClient?.video.cleanup() }
                decoder.submitDecodeUnit = { unit in
                    guard let unit, let client = streamClient else { return DR_OK }
                    return client.video.submit(unit)
                }
                decoder.capabilities = 0

                var audio = AUDIO_RENDERER_CALLBACKS()
                LiInitializeAudioCallbacks(&audio)
                audio.`init` = { _, opus, _, _ in
                    guard let opus, let client = streamClient else { return -1 }
                    return client.startAudio(opus.pointee)
                }
                audio.cleanup = { streamClient?.stopAudio() }
                audio.decodeAndPlaySample = { data, length in
                    guard let client = streamClient, client.audioRunning else { return }
                    client.audio.play(data, length: length)
                }
                // 10 ms audio packets: steadier with iOS's Opus decoder.
                audio.capabilities = CAPABILITY_SLOW_OPUS_DECODER

                let result = LiStartConnection(&server, &config, &listener, &decoder, &audio, nil, 0, nil, 0)
                if result == 0, !client.isCancelled {
                    lock.lock()
                    live = true
                    lock.unlock()
                    continuation.resume()
                } else {
                    if result == 0 { LiStopConnection() }
                    lock.lock()
                    if current === client { current = nil }
                    live = false
                    lock.unlock()
                    streamClient = nil
                    if client.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuation.resume(throwing: GameStreamError.stream(
                            "The stream couldn\u{2019}t start. Check that Sunshine is running and that the PC\u{2019}s firewall allows it.\n\n\(StreamLog.lastLine)"))
                    }
                }
            }
        }
    }

    /// Ends the client's stream, if it has one. Safe from any thread.
    func stop(_ client: SunshineClient) {
        lock.lock()
        let connecting = current === client && !live
        lock.unlock()
        // Wakes a connection attempt that's still in progress.
        if connecting { LiInterruptConnection() }
        queue.async { [self] in
            lock.lock()
            guard current === client else {
                lock.unlock()
                return
            }
            live = false
            lock.unlock()
            LiStopConnection()
            lock.lock()
            current = nil
            lock.unlock()
            streamClient = nil
        }
    }
}

/// The client receiving the library's callbacks (C callbacks can't carry a context pointer).
private var streamClient: SunshineClient?

// MARK: - Library log

enum StreamLog {
    private static let lock = NSLock()
    private static var lines: [String] = []
    private static let logger = Logger(subsystem: "app.ichabod.ios", category: "stream")

    static func add(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        logger.debug("\(trimmed, privacy: .public)")
        lock.lock()
        lines.append(trimmed)
        if lines.count > 200 { lines.removeFirst(lines.count - 200) }
        lock.unlock()
    }

    static var lastLine: String {
        lock.lock()
        defer { lock.unlock() }
        return lines.last ?? ""
    }

    static var recent: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}

@_cdecl("HLStreamLogLine")
func hlStreamLogLine(_ line: UnsafePointer<CChar>?) {
    guard let line else { return }
    StreamLog.add(String(cString: line))
}
