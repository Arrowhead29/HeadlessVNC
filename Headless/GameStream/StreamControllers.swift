import CoreHaptics
import Foundation
import GameController

/// One controller's buttons (the library's *_FLAG bits), triggers (0–255) and sticks.
struct GamepadState: Equatable {
    var buttons: Int32 = 0
    var leftTrigger: UInt8 = 0
    var rightTrigger: UInt8 = 0
    var lx: Int16 = 0, ly: Int16 = 0, rx: Int16 = 0, ry: Int16 = 0
}

/// Game controllers (Razer Kishi, Xbox, PlayStation, …) sent to Sunshine as virtual gamepads,
/// so the PC sees a real controller. Plugged in or connected mid-stream, up to 16 at once.
final class StreamControllers {
    /// Whether input can be sent right now (the stream is up).
    var isLive: () -> Bool = { false }

    private let queue = DispatchQueue(label: "headless.controllers", qos: .userInteractive)
    private var slots: [ObjectIdentifier: Slot] = [:]
    private var mask: UInt16 = 0
    private var observers: [NSObjectProtocol] = []
    private let maskLock = NSLock()
    private var publishedMask: UInt16 = 0

    private final class Slot {
        let number: UInt8
        let controller: GCController
        var rumble: Rumble?
        var lastSent: GamepadState?

        init(number: UInt8, controller: GCController) {
            self.number = number
            self.controller = controller
        }
    }

    /// The on-screen controller's slot, while it's shown.
    private var virtualNumber: UInt8?
    private var virtualLast = GamepadState()

    /// Bits for the controllers connected now (for the launch request).
    var connectedMask: UInt16 {
        maskLock.lock()
        defer { maskLock.unlock() }
        return publishedMask
    }

    // MARK: Lifecycle (main thread)

    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
            guard let controller = note.object as? GCController else { return }
            self?.attach(controller)
        })
        observers.append(center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] note in
            guard let controller = note.object as? GCController else { return }
            self?.detach(controller)
        })
        for controller in GCController.controllers() { attach(controller) }
    }

    func stop() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        for controller in GCController.controllers() {
            controller.extendedGamepad?.valueChangedHandler = nil
        }
        queue.async { [self] in
            for slot in slots.values { slot.rumble?.stop() }
            slots.removeAll()
            virtualNumber = nil
            mask = 0
            publish()
        }
    }

    private func attach(_ controller: GCController) {
        guard let pad = controller.extendedGamepad else { return }
        // The Home / Xbox / PS button goes to the PC instead of opening Game Center.
        pad.buttonHome?.preferredSystemGestureState = .disabled
        pad.buttonOptions?.preferredSystemGestureState = .disabled
        pad.buttonMenu.preferredSystemGestureState = .disabled
        controller.handlerQueue = queue
        queue.async { [self] in
            let id = ObjectIdentifier(controller)
            guard slots[id] == nil else { return }
            guard let number = (0..<16).first(where: { mask & (1 << $0) == 0 }) else { return }
            let slot = Slot(number: UInt8(number), controller: controller)
            slots[id] = slot
            mask |= 1 << number
            publish()
            if isLive() { announce(slot) }
            pad.valueChangedHandler = { [weak self, weak slot] gamepad, _ in
                guard let self, let slot else { return }
                self.send(slot, gamepad)
            }
        }
    }

    private func detach(_ controller: GCController) {
        controller.extendedGamepad?.valueChangedHandler = nil
        queue.async { [self] in
            guard let slot = slots.removeValue(forKey: ObjectIdentifier(controller)) else { return }
            slot.rumble?.stop()
            mask &= ~(1 << UInt16(slot.number))
            publish()
            if isLive() {
                // An empty event without its bit in the mask tells the PC it's gone.
                LiSendMultiControllerEvent(slot.number, mask, 0, 0, 0, 0, 0, 0, 0)
            }
        }
    }

    private func publish() {
        maskLock.lock()
        publishedMask = mask
        maskLock.unlock()
    }

    // MARK: Stream events

    /// The stream is up: tell the PC about every controller that's already connected.
    func streamStarted() {
        queue.async { [self] in
            for slot in slots.values.sorted(by: { $0.number < $1.number }) {
                slot.lastSent = nil
                announce(slot)
                if let pad = slot.controller.extendedGamepad { send(slot, pad) }
            }
            if let number = virtualNumber {
                announceVirtual(number)
                sendVirtualNow(virtualLast, force: true)
            }
        }
    }

    // MARK: On-screen controller

    /// Shows or hides the on-screen controller to the PC: it gets a slot of its own, like a
    /// controller being plugged in or out.
    func setVirtual(_ on: Bool) {
        queue.async { [self] in
            if on {
                guard virtualNumber == nil,
                      let number = (0..<16).first(where: { mask & (1 << $0) == 0 }) else { return }
                virtualNumber = UInt8(number)
                virtualLast = GamepadState()
                mask |= 1 << number
                publish()
                if isLive() { announceVirtual(UInt8(number)) }
            } else {
                guard let number = virtualNumber else { return }
                virtualNumber = nil
                mask &= ~(1 << UInt16(number))
                publish()
                if isLive() { LiSendMultiControllerEvent(number, mask, 0, 0, 0, 0, 0, 0, 0) }
            }
        }
    }

    func sendVirtual(_ state: GamepadState) {
        queue.async { [self] in sendVirtualNow(state, force: false) }
    }

    private func sendVirtualNow(_ state: GamepadState, force: Bool) {
        guard let number = virtualNumber, force || state != virtualLast else { return }
        virtualLast = state
        guard isLive() else { return }
        LiSendMultiControllerEvent(number, mask, state.buttons, state.leftTrigger, state.rightTrigger,
                                   state.lx, state.ly, state.rx, state.ry)
    }

    private func announceVirtual(_ number: UInt8) {
        let buttons: Int32 = A_FLAG | B_FLAG | X_FLAG | Y_FLAG | UP_FLAG | DOWN_FLAG | LEFT_FLAG | RIGHT_FLAG
            | LB_FLAG | RB_FLAG | PLAY_FLAG | BACK_FLAG | SPECIAL_FLAG | LS_CLK_FLAG | RS_CLK_FLAG
        LiSendControllerArrivalEvent(number, mask, UInt8(LI_CTYPE_XBOX), UInt32(bitPattern: buttons),
                                     UInt16(LI_CCAP_ANALOG_TRIGGERS))
    }

    /// The PC asks a controller to rumble (library thread).
    func rumble(controller number: UInt16, low: UInt16, high: UInt16) {
        queue.async { [self] in
            guard let slot = slots.values.first(where: { UInt16($0.number) == number }) else { return }
            if slot.rumble == nil {
                guard low > 0 || high > 0 else { return }
                slot.rumble = Rumble(controller: slot.controller)
            }
            slot.rumble?.set(low: low, high: high)
        }
    }

    // MARK: Sending (controller queue)

    private func announce(_ slot: Slot) {
        guard let pad = slot.controller.extendedGamepad else { return }
        var buttons: Int32 = A_FLAG | B_FLAG | X_FLAG | Y_FLAG | UP_FLAG | DOWN_FLAG | LEFT_FLAG | RIGHT_FLAG
            | LB_FLAG | RB_FLAG | PLAY_FLAG
        if pad.buttonOptions != nil { buttons |= BACK_FLAG }
        if pad.buttonHome != nil { buttons |= SPECIAL_FLAG }
        if pad.leftThumbstickButton != nil { buttons |= LS_CLK_FLAG }
        if pad.rightThumbstickButton != nil { buttons |= RS_CLK_FLAG }
        if let xbox = pad as? GCXboxGamepad {
            if xbox.paddleButton1 != nil { buttons |= PADDLE1_FLAG }
            if xbox.paddleButton2 != nil { buttons |= PADDLE2_FLAG }
            if xbox.paddleButton3 != nil { buttons |= PADDLE3_FLAG }
            if xbox.paddleButton4 != nil { buttons |= PADDLE4_FLAG }
            if xbox.buttonShare != nil { buttons |= MISC_FLAG }
        }
        if pad is GCDualSenseGamepad || pad is GCDualShockGamepad { buttons |= TOUCHPAD_FLAG }
        var capabilities = UInt16(LI_CCAP_ANALOG_TRIGGERS)
        if slot.controller.haptics != nil || (slot.controller.isAttachedToDevice && Rumble.deviceSupportsHaptics) {
            capabilities |= UInt16(LI_CCAP_RUMBLE)
        }
        LiSendControllerArrivalEvent(slot.number, mask, Self.controllerType(pad), UInt32(bitPattern: buttons), capabilities)
    }

    private static func controllerType(_ pad: GCExtendedGamepad) -> UInt8 {
        if pad is GCDualSenseGamepad || pad is GCDualShockGamepad { return UInt8(LI_CTYPE_PS) }
        if pad is GCXboxGamepad { return UInt8(LI_CTYPE_XBOX) }
        // MFi controllers like the Razer Kishi have an Xbox-style layout.
        return UInt8(LI_CTYPE_XBOX)
    }

    private func send(_ slot: Slot, _ pad: GCExtendedGamepad) {
        guard isLive() else { return }
        var s = GamepadState()
        func on(_ button: GCControllerButtonInput?, _ flag: Int32) {
            if button?.isPressed == true { s.buttons |= flag }
        }
        on(pad.buttonA, A_FLAG)
        on(pad.buttonB, B_FLAG)
        on(pad.buttonX, X_FLAG)
        on(pad.buttonY, Y_FLAG)
        on(pad.dpad.up, UP_FLAG)
        on(pad.dpad.down, DOWN_FLAG)
        on(pad.dpad.left, LEFT_FLAG)
        on(pad.dpad.right, RIGHT_FLAG)
        on(pad.leftShoulder, LB_FLAG)
        on(pad.rightShoulder, RB_FLAG)
        on(pad.buttonMenu, PLAY_FLAG)
        on(pad.buttonOptions, BACK_FLAG)
        on(pad.buttonHome, SPECIAL_FLAG)
        on(pad.leftThumbstickButton, LS_CLK_FLAG)
        on(pad.rightThumbstickButton, RS_CLK_FLAG)
        if let xbox = pad as? GCXboxGamepad {
            on(xbox.paddleButton1, PADDLE1_FLAG)
            on(xbox.paddleButton2, PADDLE2_FLAG)
            on(xbox.paddleButton3, PADDLE3_FLAG)
            on(xbox.paddleButton4, PADDLE4_FLAG)
            on(xbox.buttonShare, MISC_FLAG)
        }
        if let sense = pad as? GCDualSenseGamepad { on(sense.touchpadButton, TOUCHPAD_FLAG) }
        if let shock = pad as? GCDualShockGamepad { on(shock.touchpadButton, TOUCHPAD_FLAG) }

        s.leftTrigger = Self.trigger(pad.leftTrigger.value)
        s.rightTrigger = Self.trigger(pad.rightTrigger.value)
        s.lx = Self.axis(pad.leftThumbstick.xAxis.value)
        s.ly = Self.axis(pad.leftThumbstick.yAxis.value)
        s.rx = Self.axis(pad.rightThumbstick.xAxis.value)
        s.ry = Self.axis(pad.rightThumbstick.yAxis.value)

        guard s != slot.lastSent else { return }
        slot.lastSent = s
        LiSendMultiControllerEvent(slot.number, mask, s.buttons, s.leftTrigger, s.rightTrigger, s.lx, s.ly, s.rx, s.ry)
    }

    private static func trigger(_ v: Float) -> UInt8 {
        UInt8(max(0, min(255, (v * 255).rounded())))
    }

    /// GameController's −1…1 (up is positive, like XInput) → −32767…32767.
    private static func axis(_ v: Float) -> Int16 {
        Int16(max(-32767, min(32767, (v * 32767).rounded())))
    }
}

// MARK: - Rumble

/// Plays the PC's rumble on the controller's haptics, or the iPhone's own when the controller
/// holds the phone (like a Kishi) and has none of its own.
private final class Rumble {
    static var deviceSupportsHaptics: Bool { CHHapticEngine.capabilitiesForHardware().supportsHaptics }

    private var engine: CHHapticEngine?
    private var player: CHHapticAdvancedPatternPlayer?
    private var playing = false

    init(controller: GCController) {
        if let haptics = controller.haptics {
            engine = haptics.createEngine(withLocality: .default)
        } else if controller.isAttachedToDevice, Self.deviceSupportsHaptics {
            engine = try? CHHapticEngine()
        }
        engine?.isAutoShutdownEnabled = false
        engine?.stoppedHandler = { [weak self] _ in
            self?.player = nil
            self?.playing = false
        }
        engine?.resetHandler = { [weak self] in
            self?.player = nil
            self?.playing = false
        }
    }

    func set(low: UInt16, high: UInt16) {
        guard let engine else { return }
        let strength = Float(max(low, high)) / 65535
        guard strength > 0.01 else {
            stop()
            return
        }
        do {
            if player == nil {
                try engine.start()
                let event = CHHapticEvent(eventType: .hapticContinuous, parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.4),
                ], relativeTime: 0, duration: 30)
                let p = try engine.makeAdvancedPlayer(with: CHHapticPattern(events: [event], parameters: []))
                p.loopEnabled = true
                player = p
            }
            guard let player else { return }
            // The low-frequency motor feels dull, the high-frequency one sharp.
            let total = Float(low) + Float(high)
            let sharpness = total > 0 ? 0.2 + 0.6 * Float(high) / total : 0.4
            try player.sendParameters([
                CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: strength, relativeTime: 0),
                CHHapticDynamicParameter(parameterID: .hapticSharpnessControl, value: sharpness - 0.4, relativeTime: 0),
            ], atTime: CHHapticTimeImmediate)
            if !playing {
                try player.start(atTime: CHHapticTimeImmediate)
                playing = true
            }
        } catch {
            player = nil
            playing = false
        }
    }

    func stop() {
        guard playing else { return }
        try? player?.stop(atTime: CHHapticTimeImmediate)
        playing = false
    }
}
