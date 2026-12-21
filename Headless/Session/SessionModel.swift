import AVFoundation
import Foundation
import GameController
import Observation
import SwiftUI
import UIKit
import VideoToolbox

/// What the bottom half shows in laptop mode.
/// Owns one remote session: the RFB client, connection state, and all input sent to the computer.
@Observable
final class SessionModel: Identifiable {
    enum Phase: Equatable {
        case connecting(String)
        case connected
        case needsPassword(message: String?)
        /// Sunshine: waiting for this PIN to be typed in on the PC.
        case pairing(pin: String)
        /// Sunshine: pick an app or game to open (`running` is already open on the PC).
        case choosingApp(apps: [SunshineApp], running: Int?)
        case failed(String)
        case paused
    }

    let id = UUID()
    private(set) var host: Host
    var phase: Phase = .connecting("Connecting…")
    var desktopName = ""
    var inputMode: InputMode
    var keyboardVisible = false {
        // The keyboard and the on-screen controller take turns.
        didSet { if keyboardVisible, onScreenGamepad { setOnScreenGamepad(false) } }
    }
    /// Sunshine: the on-screen game controller is showing.
    private(set) var onScreenGamepad = false
    /// Push-to-talk typing.
    let dictation = Dictation()
    var toolbarCollapsed = false
    /// Desktop on the top half, PC keyboard or trackpad on the bottom half.
    var laptopMode = UserDefaults.standard.bool(forKey: AppSettings.laptopModeKey)
    /// Monitors reported by the server (empty if it doesn't say).
    var screens: [RemoteScreen] = []
    /// Index into `screens` being shown, or nil for the whole desktop.
    var selectedScreen: Int?
    /// Fill the screen area with the desktop (no black bars); remembered per PC.
    private(set) var fillScreen = false
    /// The PC allows file transfer (TightVNC with "Enable file transfers" on).
    var canTransferFiles = false
    var showFiles = false
    /// The PC is also showing on a connected monitor or TV.
    var externalDisplayActive = false
    /// The floating Picture in Picture window is open.
    var pictureInPictureActive = false
    /// A Bluetooth or USB mouse is connected.
    var mouseConnected = false
    /// Connection stats overlay.
    private(set) var showStats = false
    private(set) var stats: ConnectionStats?

    @ObservationIgnored let pictureInPicture = PictureInPicture()
    @ObservationIgnored private let mouse = HardwareMouse()
    @ObservationIgnored private(set) weak var externalScreen: RemoteScreenView?
    @ObservationIgnored private var lastCursor: RemoteCursor?
    /// The TV or display the PC is showing on, like "Living Room" (AirPlay), if known.
    private(set) var externalDisplayName: String?
    /// How to start AirPlay Screen Mirroring.
    var showTVHelp = false
    /// The deck's PC keyboard is tucked away, so the whole deck is trackpad.
    var deckKeyboardHidden = false
    @ObservationIgnored private var lastHardwareButtonTime: CFTimeInterval = 0
    /// While waking the PC: keep retrying the connection until this time.
    @ObservationIgnored private var wakeDeadline: CFTimeInterval?
    @ObservationIgnored private var statsTimer: Timer?
    @ObservationIgnored private var statsTick = 0
    @ObservationIgnored private var lastStatsSample: (time: CFTimeInterval, updates: UInt64, received: UInt64, sent: UInt64)?

    @ObservationIgnored private(set) var client: RemoteClient?
    @ObservationIgnored private var lastVideoGeneration = -1
    /// Sunshine: show the app list on the next connection, whatever the computer's setting.
    @ObservationIgnored var forceAppPicker = false
    /// Sunshine: saves the home's internet address once it's found.
    @ObservationIgnored var onExternalAddress: ((String) -> Void)?
    /// Sunshine: reconnecting after a pause rejoins what's running instead of asking again.
    @ObservationIgnored private var rejoining = false
    /// Sunshine: the app on the PC is being closed; the session ends when it's done.
    @ObservationIgnored private var endingApp = false
    @ObservationIgnored private var controllerObserver: NSObjectProtocol?
    @ObservationIgnored private var controllerGoneObserver: NSObjectProtocol?
    /// The game controller connected, by name (Sunshine sessions).
    private(set) var controllerName: String?
    /// The user asked for the trackpad and keyboard back while a controller is connected.
    var showDeckWithController = false
    /// Sunshine: the PC display picked this session (nil = whichever Sunshine starts on).
    private(set) var sunshineDisplay: Int?
    /// The session asks its view to close itself.
    var requestClose = false
    @ObservationIgnored private(set) var files: FileTransferService?
    @ObservationIgnored weak var canvas: SessionCanvasView?
    @ObservationIgnored private var password: String?
    /// A Mac's account name (its built-in Screen Sharing signs in with user name and password).
    private(set) var username: String
    /// The computer is a Mac: Mac key labels and shortcuts.
    private(set) var isMac: Bool
    /// The sign-in prompt also asks for a user name (Macs).
    private(set) var asksForUsername = false
    private let persist: Bool
    @ObservationIgnored private var hasConnectedOnce = false
    private let onConnected: ((_ username: String?, _ isMac: Bool) -> Void)?
    private let onSnapshot: ((CGImage) -> Void)?

    // Pointer state, in framebuffer pixels.
    @ObservationIgnored private(set) var pointer = CGPoint.zero {
        didSet {
            externalScreen?.cursorPosition = pointer
            pictureInPicture.setPointer(pointer)
        }
    }
    @ObservationIgnored private var buttons: UInt8 = 0
    /// When we last sent a pointer event; position reports from the PC right after that are
    /// echoes of our own movement and are ignored.
    @ObservationIgnored private var lastLocalPointerTime: CFTimeInterval = 0
    @ObservationIgnored private var lastServerClipboard: String?
    @ObservationIgnored private var scrollRemainder = CGPoint.zero
    @ObservationIgnored private var laptopModeIsAutomatic = false
    @ObservationIgnored private var redrawPending = false
    private let redrawLock = NSLock()

    init(host: Host, persist: Bool, onConnected: ((_ username: String?, _ isMac: Bool) -> Void)? = nil,
         onSnapshot: ((CGImage) -> Void)? = nil) {
        self.username = host.username
        self.isMac = host.isMac
        self.host = host
        self.persist = persist
        self.inputMode = host.inputMode
        self.fillScreen = UserDefaults.standard.bool(forKey: "fill.\(host.id.uuidString)")
        self.onConnected = onConnected
        self.onSnapshot = onSnapshot
        self.password = persist ? Keychain.password(for: host.id) : nil

        mouse.onMove = { [weak self] delta in self?.moveMouse(by: delta) }
        mouse.onButton = { [weak self] button, down in
            guard let self, self.phase == .connected else { return }
            self.lastHardwareButtonTime = CACurrentMediaTime()
            self.setButton(button, down: down)
        }
        mouse.onScroll = { [weak self] dx, dy in
            guard let self, self.phase == .connected else { return }
            self.scroll(dx: dx, dy: dy)
        }
        mouse.onConnectionChange = { [weak self] connected in
            guard let self else { return }
            self.mouseConnected = connected
            // iPad with a mouse or trackpad: the iPad's own (hidden) pointer can wander onto the
            // toolbar, so tuck it into its small pill to keep stray clicks off it.
            if connected, UIDevice.current.userInterfaceIdiom == .pad {
                withAnimation(.snappy) { self.toolbarCollapsed = true }
            }
        }
        pictureInPicture.onActiveChange = { [weak self] active in
            guard let self else { return }
            self.pictureInPictureActive = active
            self.updatePictureInPictureSource()
            // Closed the floating window while in another app: we'll be suspended, so disconnect cleanly.
            if !active, UIApplication.shared.applicationState == .background { self.pause() }
        }
    }

    var screen: RemoteScreenView? { canvas?.screen }

    // MARK: Connection

    func attach(canvas: SessionCanvasView) {
        self.canvas = canvas
        canvas.screen.fillsScreen = fillScreen
        canvas.screen.drawsPointer = !host.usesSunshine
        if let client { canvas.screen.attach(framebuffer: client.framebuffer) }
        applyScreenSelection(recenterPointer: false)
        pictureInPicture.install(in: canvas)
        mouse.start()
        ExternalDisplay.shared.session = self
    }

    /// The session's view is gone for good.
    func close() {
        dictation.cancel()
        GamepadLayoutStore.shared.endEditing()
        if let controllerObserver { NotificationCenter.default.removeObserver(controllerObserver) }
        if let controllerGoneObserver { NotificationCenter.default.removeObserver(controllerGoneObserver) }
        controllerObserver = nil
        controllerGoneObserver = nil
        disconnect()
        setShowStats(false)
        pictureInPicture.teardown()
        mouse.stop()
        if ExternalDisplay.shared.session === self { ExternalDisplay.shared.session = nil }
    }

    func connect() {
        client?.cancel()
        phase = .connecting(connectingMessage)
        if host.usesSunshine {
            connectSunshine()
            return
        }
        var config = RFBClient.Config(
            host: host.address,
            port: UInt16(clamping: host.port),
            password: password,
            quality: host.quality
        )
        config.username = username.isEmpty ? nil : username
        if host.hasAwayAddress {
            config.alternates = [(host.awayAddress.trimmingCharacters(in: .whitespaces),
                                  UInt16(clamping: host.awayPort ?? host.port))]
        }
        let c = RFBClient(config: config)
        c.delegate = self
        client = c
        files = FileTransferService(client: c)
        canTransferFiles = false
        screen?.attach(framebuffer: c.framebuffer)
        externalScreen?.attach(framebuffer: c.framebuffer)
        pictureInPicture.setFramebuffer(c.framebuffer)
        if PictureInPicture.isSupported { pictureInPicture.activateAudioSession() }
        lastStatsSample = nil
        c.start()
    }

    private func connectSunshine() {
        let size = host.streamResolution.size
        let away = host.awayAddress.trimmingCharacters(in: .whitespaces)
        var config = SunshineClient.Config(
            hostID: host.id,
            name: host.displayName,
            address: host.address,
            awayAddress: away.isEmpty ? nil : away,
            externalAddress: host.sunshineExternalAddress,
            port: host.sunshinePort,
            width: size.width,
            height: size.height,
            fps: host.streamFPS,
            bitrateKbps: host.streamBitrate
                ?? SunshineClient.automaticBitrate(width: size.width, height: size.height, fps: host.streamFPS)
        )
        config.codec = host.videoCodec
        config.opens = forceAppPicker ? .ask : (rejoining ? .desktop : host.sunshineOpens)
        config.playAudioOnPC = host.playAudioOnPC
        config.optimizeGameSettings = host.optimizeGameSettings
        config.hdr = host.hdr
        sunshineDisplay = nil
        rejoining = false
        endingApp = false
        watchControllers()
        let c = SunshineClient(config: config, isMac: host.isMac)
        c.delegate = self
        client = c
        files = nil
        canTransferFiles = false
        lastVideoGeneration = -1
        screen?.drawsPointer = false
        externalScreen?.drawsPointer = false
        screen?.attach(framebuffer: c.framebuffer)
        externalScreen?.attach(framebuffer: c.framebuffer)
        pictureInPicture.setFramebuffer(c.framebuffer)
        if PictureInPicture.isSupported { pictureInPicture.activateAudioSession() }
        lastStatsSample = nil
        c.start()
        if onScreenGamepad { c.setOnScreenGamepad(true) }
        refreshControllers()
        updatePictureInPictureSource()
    }

    private var connectingMessage: String {
        wakeDeadline != nil ? "Waiting for \(host.displayName) to wake up\u{2026}" : "Connecting to \(host.displayName)\u{2026}"
    }

    // MARK: Wake on LAN

    /// Sends a wake signal, then keeps trying to connect while the PC starts up.
    func wakeAndConnect() {
        guard host.canWake else { return }
        client?.cancel()
        client = nil
        wakeDeadline = CACurrentMediaTime() + 75
        phase = .connecting("Waking \(host.displayName)\u{2026}")
        Haptics.tap()
        sendWake()
        retryWhileWaking(after: 4)
    }

    private func sendWake() {
        let host = self.host
        Task.detached { await WakeOnLAN.wake(host) }
    }

    private func retryWhileWaking(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.wakeDeadline != nil, case .connecting = self.phase else { return }
            self.connect()
        }
    }

    // MARK: Background and Picture in Picture

    /// The app left the screen. Keep going if Picture in Picture takes over; otherwise disconnect
    /// cleanly before iOS suspends the app.
    func enterBackground() {
        guard phase == .connected, !pictureInPicture.isActive else { return }
        let app = UIApplication.shared
        var task = UIBackgroundTaskIdentifier.invalid
        task = app.beginBackgroundTask(withName: "Picture in Picture") {
            app.endBackgroundTask(task)
            task = .invalid
        }
        // Picture in Picture starts a moment after the app leaves the screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            if let self, !self.pictureInPicture.isActive, app.applicationState == .background { self.pause() }
            if task != .invalid {
                app.endBackgroundTask(task)
                task = .invalid
            }
        }
    }

    func enterForeground() {
        if pictureInPicture.isActive { pictureInPicture.stop() }
        resumeIfPaused()
    }

    func startPictureInPicture() {
        pictureInPicture.start()
        Haptics.tap()
    }

    // MARK: External display

    /// A TV (AirPlay Screen Mirroring) or monitor connected or disconnected. While connected,
    /// the PC shows only there and the iPhone becomes its keyboard and trackpad.
    func externalDisplayChanged(connected: Bool) {
        guard connected != externalDisplayActive else { return }
        withAnimation(.spring(duration: 0.45, bounce: 0.12)) { externalDisplayActive = connected }
        pictureInPicture.updateAutomaticStart(onTV: connected)
        if connected {
            keyboardVisible = false
            showTVHelp = false
            externalDisplayName = Self.currentDisplayName()
            // The AirPlay route can take a moment to show up.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.externalDisplayActive else { return }
                self.externalDisplayName = Self.currentDisplayName() ?? self.externalDisplayName
            }
            Haptics.success()
        } else {
            externalDisplayName = nil
            screen?.setNeedsDisplay()
        }
    }

    private static func currentDisplayName() -> String? {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        if let airPlay = outputs.first(where: { $0.portType == .airPlay }) { return airPlay.portName }
        return nil
    }

    /// False while a TV or monitor shows the PC: the iPhone shows only the keyboard and trackpad.
    var showsDesktopOnPhone: Bool { !(externalDisplayActive && phase == .connected) }

    /// The screen the user is looking at: zoom and "keep the pointer in view" apply to it.
    var displayScreen: RemoteScreenView? {
        showsDesktopOnPhone ? screen : (externalScreen ?? screen)
    }

    /// Desktop scale used to turn finger travel on the trackpad into pointer movement.
    private var trackpadScale: CGFloat {
        if !showsDesktopOnPhone, let width = canvas?.bounds.width, width > 0, let client {
            // As if the desktop were fitted to the iPhone's width, slower when zoomed in on the TV.
            let regionWidth = selectedRegion?.width ?? CGFloat(client.framebuffer.width)
            if regionWidth > 0 { return width / regionWidth * (externalScreen?.zoomLevel ?? 1) }
        }
        return screen?.scale ?? 1
    }

    func attachExternalScreen(_ view: RemoteScreenView) {
        externalScreen = view
        view.fillsScreen = false
        view.pointerAssist = AppSettings.tvPointer
        view.drawsPointer = !host.usesSunshine
        if let client { view.attach(framebuffer: client.framebuffer) }
        view.setCursor(lastCursor)
        view.cursorPosition = pointer
        view.region = selectedRegion
    }

    private var selectedRegion: CGRect? {
        if let i = selectedScreen, screens.indices.contains(i) { return screens[i].rect }
        return nil
    }

    // MARK: Bluetooth mouse

    private func moveMouse(by delta: CGPoint) {
        guard phase == .connected else { return }
        let factor = CGFloat(AppSettings.mouseSpeed)
        if host.gameMouse, let sunshine = client as? SunshineClient {
            sunshine.sendMouseDelta(dx: delta.x * factor, dy: delta.y * factor)
            return
        }
        movePointer(to: CGPoint(x: pointer.x + delta.x * factor, y: pointer.y + delta.y * factor))
        displayScreen?.ensureVisible(framebufferPoint: pointer)
    }

    // MARK: Connection stats

    func setShowStats(_ on: Bool) {
        statsTimer?.invalidate()
        statsTimer = nil
        lastStatsSample = nil
        showStats = on
        guard on else {
            stats = nil
            return
        }
        sampleStats()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.sampleStats() }
        RunLoop.main.add(timer, forMode: .common)
        statsTimer = timer
    }

    private func sampleStats() {
        guard let client, phase == .connected else { return }
        statsTick += 1
        if statsTick % 2 == 1 { client.sendLatencyProbe() }
        let s = client.stats()
        let now = CACurrentMediaTime()
        var fps = 0.0, down = 0.0, up = 0.0
        if let last = lastStatsSample, now > last.time,
           s.updates >= last.updates, s.bytesReceived >= last.received, s.bytesSent >= last.sent {
            let dt = now - last.time
            fps = Double(s.updates - last.updates) / dt
            down = Double(s.bytesReceived - last.received) / dt
            up = Double(s.bytesSent - last.sent) / dt
        } else if let previous = stats {
            fps = previous.framesPerSecond
            down = previous.downloadRate
            up = previous.uploadRate
        }
        lastStatsSample = (now, s.updates, s.bytesReceived, s.bytesSent)
        let away = host.hasAwayAddress && s.link.contains(host.awayAddress.trimmingCharacters(in: .whitespaces))
            && !s.link.contains(" \(host.address):")
        stats = ConnectionStats(
            latencyMs: s.latencyMs,
            framesPerSecond: fps,
            downloadRate: down,
            uploadRate: up,
            totalReceived: s.bytesReceived,
            resolution: "\(s.width) \u{00D7} \(s.height)",
            encoding: s.encoding ?? "\u{2014}",
            network: s.link,
            route: away ? "Away (internet)" : "Home network",
            details: (client as? SunshineClient)?.statLines() ?? []
        )
    }

    func disconnect() {
        wakeDeadline = nil
        takeSnapshot()
        releaseAllInput()
        stopScrollMomentum()
        client?.cancel()
        client = nil
        files = nil
        canTransferFiles = false
        showFiles = false
    }

    func submitPassword(_ value: String) {
        password = value
        connect()
    }

    /// Mac sign-in: user name and password. A blank user name uses the Mac's VNC password, if set.
    func submitCredentials(username: String, password: String) {
        self.username = username.trimmingCharacters(in: .whitespaces)
        self.password = password
        connect()
    }

    /// App went to the background: iOS will suspend us soon, so close cleanly.
    func pause() {
        guard phase == .connected else { return }
        disconnect()
        phase = .paused
    }

    func resumeIfPaused() {
        if phase == .paused {
            rejoining = true
            connect()
        }
    }

    // MARK: Sunshine apps

    func chooseApp(_ app: SunshineApp) {
        forceAppPicker = false
        phase = .connecting("Starting \(app.title)\u{2026}")
        (client as? SunshineClient)?.chooseApp(app)
        Haptics.tap()
    }

    func artwork(for app: SunshineApp) async -> UIImage? {
        await (client as? SunshineClient)?.artwork(for: app)
    }

    /// Stream another of the PC's displays.
    func switchSunshineDisplay(_ index: Int) {
        guard let sunshine = client as? SunshineClient, phase == .connected else { return }
        sunshine.switchDisplay(index)
        sunshineDisplay = index
        Haptics.tap()
    }

    /// Stop streaming and pick another app or game.
    func switchApp() {
        guard host.usesSunshine else { return }
        forceAppPicker = true
        disconnect()
        connect()
    }

    /// Closes the app or game on the PC, then ends the session.
    func quitAppOnPC() {
        guard let sunshine = client as? SunshineClient else { return }
        endingApp = true
        phase = .connecting("Closing it on \(host.displayName)\u{2026}")
        Task { [weak self] in
            try? await sunshine.quitRunningApp()
            await MainActor.run { self?.requestClose = true }
        }
    }

    /// A controller connected while streaming: tuck the toolbar away so it's all game.
    private func watchControllers() {
        guard controllerObserver == nil else { return }
        let center = NotificationCenter.default
        controllerObserver = center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.refreshControllers()
            self.showDeckWithController = false
            // A real controller takes over from the on-screen one.
            if self.onScreenGamepad { self.setOnScreenGamepad(false) }
            guard self.phase == .connected else { return }
            withAnimation(.snappy) {
                self.toolbarCollapsed = true
                self.keyboardVisible = false
            }
            Haptics.success()
        }
        controllerGoneObserver = center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            self?.refreshControllers()
        }
    }

    private func refreshControllers() {
        let pads = GCController.controllers().filter { $0.extendedGamepad != nil }
        let name = pads.first.map { $0.vendorName ?? "A controller" }
        if name != controllerName {
            withAnimation(.snappy) { controllerName = name }
        }
    }

    /// On a TV with a controller, the iPhone shows a quiet panel instead of the trackpad.
    var playsWithControllerOnTV: Bool {
        host.usesSunshine && controllerName != nil && !showDeckWithController && !showsDesktopOnPhone
    }

    func showDeckOnTV() {
        withAnimation(.spring(duration: 0.4, bounce: 0.1)) { showDeckWithController = true }
        Haptics.tap()
    }

    /// Sunshine + Picture in Picture: the floating window gets the compressed stream and decodes
    /// it itself, so it keeps playing in the background.
    private func updatePictureInPictureSource() {
        guard let sunshine = client as? SunshineClient else {
            pictureInPicture.setCompressedSource(false)
            return
        }
        if pictureInPictureActive {
            pictureInPicture.setCompressedSource(true)
            let pip = pictureInPicture
            sunshine.setPictureInPictureTap { sample in pip.enqueueCompressed(sample) }
        } else {
            sunshine.setPictureInPictureTap(nil)
            pictureInPicture.setCompressedSource(false)
        }
    }

    func fitToScreen() {
        displayScreen?.resetZoom()
    }

    /// Zoom relative to "fit" (1 = whole desktop), centred on the pointer.
    func setZoom(_ level: CGFloat) {
        displayScreen?.setZoom(level, centeredOn: pointer)
    }

    /// Pinch on the laptop-mode trackpad: zoom the desktop around the pointer.
    func zoomAroundPointer(by factor: CGFloat) {
        guard let screen = displayScreen else { return }
        screen.zoom(by: factor, around: screen.viewPoint(fromFramebuffer: pointer))
        screen.ensureVisible(framebufferPoint: pointer)
    }

    func setFillScreen(_ on: Bool) {
        fillScreen = on
        screen?.fillsScreen = on
        screen?.ensureVisible(framebufferPoint: pointer)
        UserDefaults.standard.set(on, forKey: "fill.\(host.id.uuidString)")
        Haptics.tap()
    }

    /// Toggle between the current view and 2× around the pointer (three-finger double-tap).
    func toggleQuickZoom() {
        guard let screen = displayScreen else { return }
        if screen.zoomLevel > 1.05 {
            screen.setZoom(1, centeredOn: pointer)
        } else {
            screen.setZoom(2, centeredOn: pointer)
        }
        Haptics.tap()
    }

    // MARK: Momentum scrolling

    @ObservationIgnored private var momentumLink: CADisplayLink?
    @ObservationIgnored private var momentumVelocity: CGPoint = .zero
    @ObservationIgnored private var momentumTime: CFTimeInterval = 0

    /// Keeps scrolling after the fingers lift, slowing down like iOS, until touched again.
    func startScrollMomentum(velocity: CGPoint) {
        stopScrollMomentum()
        guard hypot(velocity.x, velocity.y) > 300 else { return }
        momentumVelocity = velocity
        momentumTime = CACurrentMediaTime()
        let link = CADisplayLink(target: DisplayLinkTarget { [weak self] in self?.stepMomentum() },
                                 selector: #selector(DisplayLinkTarget.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 60)
        link.add(to: .main, forMode: .common)
        momentumLink = link
    }

    func stopScrollMomentum() {
        momentumLink?.invalidate()
        momentumLink = nil
    }

    private func stepMomentum() {
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(0.05, now - momentumTime))
        momentumTime = now
        scrollGesture(translation: CGPoint(x: momentumVelocity.x * dt, y: momentumVelocity.y * dt), began: false)
        let decay = pow(0.135, dt) // UIScrollView's normal deceleration
        momentumVelocity = CGPoint(x: momentumVelocity.x * decay, y: momentumVelocity.y * decay)
        if hypot(momentumVelocity.x, momentumVelocity.y) < 40 { stopScrollMomentum() }
    }

    func setLaptopMode(_ on: Bool) {
        withAnimation(.spring(duration: 0.45, bounce: 0.12)) {
            laptopMode = on
        }
        laptopModeIsAutomatic = false
        if on { keyboardVisible = false }
        UserDefaults.standard.set(on, forKey: AppSettings.laptopModeKey)
        Haptics.tap()
    }

    /// iPhone Duo: called when the device enters or leaves the half-folded "laptop" pose.
    /// Only undoes laptop mode it turned on itself, never one the user chose.
    func applyLaptopPose(_ inPose: Bool) {
        guard AppSettings.autoLaptopMode else { return }
        if inPose, !laptopMode {
            withAnimation(.spring(duration: 0.45, bounce: 0.12)) { laptopMode = true }
            laptopModeIsAutomatic = true
            keyboardVisible = false
        } else if !inPose, laptopMode, laptopModeIsAutomatic, !externalDisplayActive {
            withAnimation(.spring(duration: 0.45, bounce: 0.12)) { laptopMode = false }
            laptopModeIsAutomatic = false
        }
    }

    private func takeSnapshot() {
        guard onSnapshot != nil, hasConnectedOnce, phase == .connected, let fb = client?.framebuffer,
              let image = fb.snapshot(maxWidth: 640) else { return }
        onSnapshot?(image)
    }

    // MARK: Pointer

    /// Pointer limits: the selected monitor, or the whole desktop.
    private var pointerBounds: CGRect? {
        guard let fb = client?.framebuffer, fb.width > 0 else { return nil }
        let full = CGRect(x: 0, y: 0, width: fb.width, height: fb.height)
        if let i = selectedScreen, screens.indices.contains(i) {
            let r = screens[i].rect.intersection(full)
            if !r.isNull, r.width > 0, r.height > 0 { return r }
        }
        return full
    }

    func movePointer(to p: CGPoint) {
        guard let b = pointerBounds else { return }
        pointer = CGPoint(x: min(max(b.minX, p.x), b.maxX - 1),
                          y: min(max(b.minY, p.y), b.maxY - 1))
        screen?.cursorPosition = pointer
        sendPointer()
    }

    // MARK: Monitors

    private var displayPreferenceKey: String { "display.\(host.id.uuidString)" }

    /// Show one monitor (index into `screens`), or the whole desktop (nil). Remembered per computer.
    func selectScreen(_ index: Int?) {
        let valid = index.flatMap { screens.indices.contains($0) ? $0 : nil }
        selectedScreen = valid
        if persist {
            if let i = valid {
                let s = screens[i]
                UserDefaults.standard.set([s.x, s.y, s.width, s.height, i], forKey: displayPreferenceKey)
            } else {
                UserDefaults.standard.removeObject(forKey: displayPreferenceKey)
            }
        }
        applyScreenSelection(recenterPointer: true)
    }

    private func applyScreenSelection(recenterPointer: Bool) {
        screen?.region = selectedRegion
        externalScreen?.region = selectedRegion
        pictureInPicture.setRegion(selectedRegion)
        if recenterPointer, let b = pointerBounds, !b.contains(pointer) || selectedScreen != nil {
            movePointer(to: CGPoint(x: b.midX, y: b.midY))
        }
    }

    /// Re-picks the remembered monitor when the server reports its layout.
    private func restoreScreenPreference() {
        guard screens.count > 1,
              let saved = UserDefaults.standard.array(forKey: displayPreferenceKey) as? [Int],
              saved.count == 5 else {
            selectedScreen = nil
            applyScreenSelection(recenterPointer: false)
            return
        }
        let match = screens.firstIndex { $0.x == saved[0] && $0.y == saved[1] && $0.width == saved[2] && $0.height == saved[3] }
            ?? (screens.indices.contains(saved[4]) ? saved[4] : nil)
        selectedScreen = match
        applyScreenSelection(recenterPointer: true)
    }

    func setButton(_ button: UInt8, down: Bool) {
        if down { buttons |= button } else { buttons &= ~button }
        sendPointer()
    }

    func click(_ button: UInt8) {
        // With a mouse on iPhone (AssistiveTouch), a mouse click also arrives as a tap. It was sent already.
        guard CACurrentMediaTime() - lastHardwareButtonTime > 0.35 else { return }
        setButton(button, down: true)
        setButton(button, down: false)
    }

    /// Trackpad-style relative movement: a finger moving across the glass moves the pointer the
    /// same visual distance on the desktop, with acceleration for fast swipes.
    func movePointerRelative(by delta: CGPoint, velocity: CGPoint) {
        guard screen != nil else { return }
        let speed = hypot(velocity.x, velocity.y)
        let acceleration = 1 + min(speed / 1400, 1.5)
        let factor = CGFloat(AppSettings.trackpadSpeed) * acceleration / max(trackpadScale, 0.01)
        if host.gameMouse, let sunshine = client as? SunshineClient {
            sunshine.sendMouseDelta(dx: delta.x * factor, dy: delta.y * factor)
            return
        }
        movePointer(to: CGPoint(x: pointer.x + delta.x * factor, y: pointer.y + delta.y * factor))
        displayScreen?.ensureVisible(framebufferPoint: pointer)
    }

    /// Two-finger scroll: turns finger travel (points) into wheel notches.
    func scrollGesture(translation t: CGPoint, began: Bool) {
        if began { scrollRemainder = .zero }
        let step = 14 / CGFloat(max(0.25, AppSettings.scrollSpeed))
        scrollRemainder.x += t.x
        scrollRemainder.y += t.y
        let ticksY = Int(scrollRemainder.y / step)
        let ticksX = Int(scrollRemainder.x / step)
        scrollRemainder.y -= CGFloat(ticksY) * step
        scrollRemainder.x -= CGFloat(ticksX) * step
        guard ticksX != 0 || ticksY != 0 else { return }
        // Natural: content follows the fingers (fingers down → scroll up).
        let natural = AppSettings.naturalScrolling
        scroll(dx: natural ? -ticksX : ticksX, dy: natural ? -ticksY : ticksY)
    }

    /// Positive dy scrolls down, positive dx scrolls right (one wheel notch per unit).
    func scroll(dx: Int, dy: Int) {
        lastLocalPointerTime = CACurrentMediaTime()
        let vertical = dy > 0 ? RFBClient.Button.wheelDown : RFBClient.Button.wheelUp
        for _ in 0..<min(abs(dy), 20) {
            client?.sendPointer(x: Int(pointer.x), y: Int(pointer.y), buttons: buttons | vertical)
            client?.sendPointer(x: Int(pointer.x), y: Int(pointer.y), buttons: buttons)
        }
        let horizontal = dx > 0 ? RFBClient.Button.wheelRight : RFBClient.Button.wheelLeft
        for _ in 0..<min(abs(dx), 20) {
            client?.sendPointer(x: Int(pointer.x), y: Int(pointer.y), buttons: buttons | horizontal)
            client?.sendPointer(x: Int(pointer.x), y: Int(pointer.y), buttons: buttons)
        }
    }

    private func sendPointer() {
        lastLocalPointerTime = CACurrentMediaTime()
        client?.sendPointer(x: Int(pointer.x), y: Int(pointer.y), buttons: buttons)
    }

    // MARK: Keyboard

    func key(_ keysym: UInt32, down: Bool) {
        client?.sendKey(keysym, down: down)
    }

    /// Press and release a key, holding `modifiers` around it.
    func tapKey(_ keysym: UInt32, modifiers: [UInt32] = []) {
        for m in modifiers { key(m, down: true) }
        key(keysym, down: true)
        key(keysym, down: false)
        for m in modifiers.reversed() { key(m, down: false) }
    }

    /// Press keys in order, release in reverse (e.g. Ctrl+Alt+Del).
    func sendCombo(_ keys: [UInt32]) {
        for k in keys { key(k, down: true) }
        for k in keys.reversed() { key(k, down: false) }
        Haptics.tap()
    }

    /// Show or hide the deck's PC keyboard (laptop mode and TV mode).
    func toggleDeckKeyboard() {
        if onScreenGamepad {
            // Back from the controller to the keyboard.
            setOnScreenGamepad(false)
            withAnimation(.spring(duration: 0.4, bounce: 0.1)) { deckKeyboardHidden = false }
            return
        }
        withAnimation(.spring(duration: 0.4, bounce: 0.1)) { deckKeyboardHidden.toggle() }
        Haptics.tap()
    }

    /// Sunshine: show or hide the on-screen game controller (it hides the keyboard).
    func setOnScreenGamepad(_ on: Bool) {
        guard on != onScreenGamepad, !on || host.usesSunshine else { return }
        if !on { finishCustomizingGamepad() }
        withAnimation(.snappy) {
            onScreenGamepad = on
            if on { keyboardVisible = false }
        }
        (client as? SunshineClient)?.setOnScreenGamepad(on)
        Haptics.tap()
    }

    func sendOnScreenGamepad(_ state: GamepadState) {
        (client as? SunshineClient)?.sendOnScreenGamepad(state)
    }

    /// Arrange the on-screen controller: drag, resize and hide its controls.
    func customizeGamepad() {
        guard host.usesSunshine else { return }
        setOnScreenGamepad(true)
        keyboardVisible = false
        GamepadLayoutStore.shared.beginEditing()
        withAnimation(.snappy) { toolbarCollapsed = true }
    }

    func finishCustomizingGamepad() {
        guard GamepadLayoutStore.shared.isEditing else { return }
        GamepadLayoutStore.shared.endEditing()
        withAnimation(.snappy) { toolbarCollapsed = false }
        Haptics.success()
    }

    // MARK: Push-to-talk

    /// The mic went down: start listening (unless a quick tap already has it listening).
    func dictationPressBegan() {
        guard phase == .connected, !dictation.isListening else { return }
        dictation.latched = false
        Haptics.tap()
        dictation.start()
    }

    /// The mic came up: a quick tap keeps listening until the next tap; otherwise type what was said.
    func dictationPressEnded(heldFor: TimeInterval) {
        if dictation.latched || heldFor >= 0.35 {
            dictation.stop { [weak self] text in self?.typeDictated(text) }
            Haptics.tap()
        } else {
            dictation.latched = true
        }
    }

    private func typeDictated(_ text: String) {
        guard phase == .connected else { return }
        typeText(text)
    }

    /// Text typed or dictated in the send box, typed on the PC in one go.
    func sendComposedText(_ text: String, pressEnter: Bool) {
        guard phase == .connected else { return }
        if !text.isEmpty { typeText(text) }
        if pressEnter { tapKey(KeySym.returnKey) }
    }

    /// Give keyboard focus back to the session (so a hardware keyboard reaches the PC) after
    /// typing in a text box.
    func restoreKeyboardFocus() {
        guard let canvas, canvas.window != nil, !canvas.isFirstResponder else { return }
        _ = canvas.becomeFirstResponder()
    }

    func typeText(_ text: String, modifiers: [UInt32] = []) {
        if modifiers.isEmpty, let sunshine = client as? SunshineClient {
            sunshine.sendText(text)
            return
        }
        for scalar in text.unicodeScalars {
            if scalar == "…" {
                for _ in 0..<3 { tapKey(0x2E, modifiers: modifiers) }
                continue
            }
            tapKey(KeySym.forScalar(scalar), modifiers: modifiers)
        }
    }

    func releaseAllInput() {
        if buttons != 0 {
            buttons = 0
            sendPointer()
        }
        canvas?.hardwareKeyboard.releaseAll()
    }

    // MARK: Clipboard

    func sendClipboardToRemote() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else { return }
        lastServerClipboard = text
        client?.sendClipboard(text)
        Haptics.tap()
    }

    /// Types the clipboard as keystrokes — works even where the server ignores clipboard sync
    /// (e.g. the Windows login screen).
    func typeClipboard() {
        guard let text = UIPasteboard.general.string, !text.isEmpty, let client else { return }
        if let sunshine = client as? SunshineClient {
            sunshine.sendText(String(text.prefix(10_000)))
            return
        }
        let chars = Array(text.unicodeScalars.prefix(10_000))
        DispatchQueue.global(qos: .userInitiated).async {
            for scalar in chars {
                let ks = KeySym.forScalar(scalar)
                client.sendKey(ks, down: true)
                client.sendKey(ks, down: false)
                Thread.sleep(forTimeInterval: 0.004)
            }
        }
    }
}

// MARK: - RFBClientDelegate (called on the protocol thread)

extension SessionModel: RFBClientDelegate {
    func rfbClient(_ client: RFBClient, didChangeState state: RFBClient.State) {
        DispatchQueue.main.async { [weak self] in
            guard let self, client === self.client else { return }
            switch state {
            case .connecting:
                self.phase = .connecting(self.connectingMessage)
            case .authenticating:
                self.phase = .connecting("Signing in…")
            case .connected(let name, _, _):
                self.wakeDeadline = nil
                self.desktopName = name
                self.phase = .connected
                self.hasConnectedOnce = true
                self.canTransferFiles = client.supportsFileTransfer
                self.isMac = client.isMac
                self.canvas?.applyComputerKind(isMac: client.isMac)
                self.asksForUsername = false
                if self.persist, self.host.rememberPassword, let pw = self.password,
                   Keychain.password(for: self.host.id) != pw {
                    Keychain.setPassword(pw, for: self.host.id)
                }
                self.onConnected?(self.username.isEmpty ? nil : self.username, client.isMac)
                Haptics.success()
            case .disconnected(let error):
                guard let error else { return } // we closed it ourselves
                if self.handleWakeRetry(after: error) { return }
                if let rfb = error as? RFBError {
                    switch rfb {
                    case .passwordRequired:
                        self.asksForUsername = client.isMac
                        self.isMac = client.isMac || self.isMac
                        self.phase = .needsPassword(message: nil)
                    case .accountRequired:
                        self.asksForUsername = true
                        self.isMac = true
                        self.phase = .needsPassword(message: nil)
                    case .authFailed(let reason):
                        self.asksForUsername = client.isMac
                        self.isMac = client.isMac || self.isMac
                        self.phase = .needsPassword(message: reason.isEmpty
                            ? (client.isMac ? "That user name or password didn\u{2019}t work." : "That password didn't work.")
                            : reason)
                    case .connectionClosed where self.phase == .connected:
                        self.phase = .failed("The connection was closed by the computer.")
                    default:
                        self.phase = .failed(rfb.localizedDescription)
                    }
                } else {
                    self.phase = .failed(error.localizedDescription)
                }
                self.keyboardVisible = false
            }
        }
    }

    /// While waking the PC, a failed connection just means it isn't up yet: send another wake
    /// signal and try again. Returns true if it's handling the error.
    private func handleWakeRetry(after error: Error) -> Bool {
        guard let deadline = wakeDeadline else { return false }
        if let rfb = error as? RFBError {
            switch rfb {
            case .passwordRequired, .authFailed, .accountRequired:
                wakeDeadline = nil
                return false
            default:
                break
            }
        }
        if CACurrentMediaTime() < deadline {
            phase = .connecting(connectingMessage)
            sendWake()
            retryWhileWaking(after: 3)
            return true
        }
        wakeDeadline = nil
        phase = .failed("\(host.displayName) didn\u{2019}t wake up. Check that Wake on LAN is turned on for the PC\u{2019}s network adapter, then try again.")
        keyboardVisible = false
        return true
    }

    func rfbClient(_ client: RFBClient, didResizeTo width: Int, height: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, client === self.client else { return }
            self.framebufferResized(width: width, height: height)
        }
    }

    fileprivate func framebufferResized(width: Int, height: Int) {
        if pointer == .zero || pointer.x >= CGFloat(width) || pointer.y >= CGFloat(height) {
            pointer = CGPoint(x: width / 2, y: height / 2)
        }
        screen?.cursorPosition = pointer
        screen?.framebufferDidResize()
        externalScreen?.framebufferDidResize()
        applyScreenSelection(recenterPointer: false)
    }

    func rfbClientDidUpdateFramebuffer(_ client: RFBClient) {
        scheduleRedraw()
    }

    /// Coalesces frame updates into one redraw per main-thread turn.
    fileprivate func scheduleRedraw() {
        redrawLock.lock()
        let alreadyPending = redrawPending
        redrawPending = true
        redrawLock.unlock()
        guard !alreadyPending else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.redrawLock.lock()
            self.redrawPending = false
            self.redrawLock.unlock()
            // Sunshine: the picture size is known from the first frame.
            if let video = self.client as? SunshineClient {
                let fb = video.framebuffer
                if fb.generation != self.lastVideoGeneration, fb.width > 1 {
                    self.lastVideoGeneration = fb.generation
                    self.framebufferResized(width: fb.width, height: fb.height)
                }
            }
            // While a TV shows the PC, the iPhone's copy is hidden: skip drawing it.
            if self.showsDesktopOnPhone { self.screen?.setNeedsDisplay() }
            self.externalScreen?.setNeedsDisplay()
        }
    }

    func rfbClient(_ client: RFBClient, didReceiveScreens screens: [RemoteScreen]) {
        DispatchQueue.main.async { [weak self] in
            guard let self, client === self.client else { return }
            let usable = screens.filter { $0.width > 0 && $0.height > 0 }
            guard usable != self.screens else { return }
            self.screens = usable
            self.restoreScreenPreference()
        }
    }

    func rfbClient(_ client: RFBClient, serverMovedPointerTo x: Int, y: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, client === self.client else { return }
            // Ignore reports while we're moving the pointer ourselves (they're our own echo).
            guard self.buttons == 0, CACurrentMediaTime() - self.lastLocalPointerTime > 0.8 else { return }
            let p = CGPoint(x: x, y: y)
            guard p != self.pointer else { return }
            self.pointer = p
            self.screen?.cursorPosition = p
            self.displayScreen?.ensureVisible(framebufferPoint: p)
        }
    }

    func rfbClient(_ client: RFBClient, didReceiveCursor cursor: RemoteCursor?) {
        pictureInPicture.setCursor(cursor)
        DispatchQueue.main.async { [weak self] in
            self?.lastCursor = cursor
            self?.screen?.setCursor(cursor)
            self?.externalScreen?.setCursor(cursor)
        }
    }

    func rfbClient(_ client: RFBClient, didReceiveClipboard text: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self, AppSettings.syncClipboard, text != self.lastServerClipboard else { return }
            self.lastServerClipboard = text
            UIPasteboard.general.string = text
        }
    }

    func rfbClientDidRingBell(_ client: RFBClient) {
        DispatchQueue.main.async { Haptics.warning() }
    }
}

// MARK: - SunshineClientDelegate (called on any thread)

extension SessionModel: SunshineClientDelegate {
    func sunshineClient(_ client: SunshineClient, didChangeState state: SunshineClient.State) {
        DispatchQueue.main.async { [weak self] in
            guard let self, client === self.client else { return }
            switch state {
            case .connecting(let text):
                self.phase = .connecting(self.wakeDeadline != nil ? self.connectingMessage : text)
            case .pairing(let pin):
                self.wakeDeadline = nil
                self.phase = .pairing(pin: pin)
                Haptics.tap()
            case .choosingApp(let apps, let running):
                self.wakeDeadline = nil
                self.phase = .choosingApp(apps: apps, running: running)
            case .connected:
                self.wakeDeadline = nil
                self.desktopName = self.host.displayName
                self.phase = .connected
                self.hasConnectedOnce = true
                self.canTransferFiles = false
                self.asksForUsername = false
                self.screens = []
                self.selectedScreen = nil
                self.canvas?.applyComputerKind(isMac: self.isMac)
                self.onConnected?(nil, self.isMac)
                Haptics.success()
            case .disconnected(let error):
                guard let error, !self.endingApp else { return }
                if self.handleWakeRetry(after: error) { return }
                self.phase = .failed(error.localizedDescription)
                self.keyboardVisible = false
            }
        }
    }

    func sunshineClient(_ client: SunshineClient, didFindExternalAddress address: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.persist, self.host.sunshineExternalAddress != address else { return }
            self.host.sunshineExternalAddress = address
            self.onExternalAddress?(address)
        }
    }

    func sunshineClientDidUpdateFrame(_ client: SunshineClient) {
        scheduleRedraw()
    }
}

// MARK: - Haptics

/// CADisplayLink needs an Objective-C target; this forwards ticks to a closure.
final class DisplayLinkTarget: NSObject {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func tick() { action() }
}

enum Haptics {
    /// Light tick for UI actions (toolbar, shortcuts).
    static func tap() { HapticEngine.shared.play(.click) }
    /// Firmer bump, e.g. pressing and holding to drag.
    static func press() { HapticEngine.shared.play(.press) }

    static func success() {
        guard AppSettings.haptics else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    static func warning() {
        guard AppSettings.haptics else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}

// MARK: - Framebuffer snapshot (for host thumbnails)

extension Framebuffer {
    func snapshot(maxWidth: Int) -> CGImage? {
        if let frame = currentVideoFrame {
            var image: CGImage?
            VTCreateCGImageFromCVPixelBuffer(frame, options: nil, imageOut: &image)
            guard let image else { return nil }
            return Self.scaled(image, maxWidth: maxWidth)
        }
        var w = 0
        var h = 0
        let data: Data = withLockedPixels { base, stride in
            w = stride
            h = height
            return Data(bytes: base, count: stride * height * 4)
        }
        guard w > 1, h > 1, let provider = CGDataProvider(data: data as CFData) else { return nil }
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let full = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                 space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                                 decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return Self.scaled(full, maxWidth: maxWidth)
    }

    private static func scaled(_ full: CGImage, maxWidth: Int) -> CGImage? {
        let w = full.width, h = full.height
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let scale = min(1.0, Double(maxWidth) / Double(w))
        let tw = max(1, Int(Double(w) * scale))
        let th = max(1, Int(Double(h) * scale))
        guard let ctx = CGContext(data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: info) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(full, in: CGRect(x: 0, y: 0, width: tw, height: th))
        return ctx.makeImage()
    }
}

/// One extra line in the stats overlay.
struct StatLine: Hashable {
    let label: String
    let value: String
}

/// One sample of the connection stats overlay.
struct ConnectionStats: Equatable {
    var latencyMs: Double?
    var framesPerSecond: Double
    /// Bytes per second.
    var downloadRate: Double
    var uploadRate: Double
    var totalReceived: UInt64
    var resolution: String
    var encoding: String
    var network: String
    var route: String
    /// Sunshine's stream timings and the like.
    var details: [StatLine] = []
}
