import GameController
import UIKit

/// A Bluetooth (or USB) mouse or trackpad: its movement, buttons and wheel go straight to the PC.
final class HardwareMouse {
    /// Pointer movement in mouse units (y down), button changes, and wheel notches (positive = down/right).
    var onMove: ((CGPoint) -> Void)?
    var onButton: ((UInt8, Bool) -> Void)?
    var onScroll: ((Int, Int) -> Void)?
    /// A mouse connected or disconnected.
    var onConnectionChange: ((Bool) -> Void)?

    private var observers: [NSObjectProtocol] = []
    private var scrollRemainder = CGPoint.zero
    private(set) var isConnected = false

    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .GCMouseDidConnect, object: nil, queue: .main) { [weak self] note in
            guard let mouse = note.object as? GCMouse else { return }
            self?.attach(mouse)
        })
        observers.append(center.addObserver(forName: .GCMouseDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        })
        refresh()
    }

    func stop() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        for mouse in GCMouse.mice() { detach(mouse) }
        isConnected = false
    }

    private func refresh() {
        let mice = GCMouse.mice()
        mice.forEach(attach)
        let connected = !mice.isEmpty
        if connected != isConnected {
            isConnected = connected
            onConnectionChange?(connected)
        }
    }

    private func attach(_ mouse: GCMouse) {
        mouse.handlerQueue = .main
        guard let input = mouse.mouseInput else { return }
        input.mouseMovedHandler = { [weak self] _, dx, dy in
            // Game controller axes point up; the screen's point down.
            self?.onMove?(CGPoint(x: CGFloat(dx), y: CGFloat(-dy)))
        }
        input.leftButton.pressedChangedHandler = { [weak self] _, _, pressed in
            self?.onButton?(RFBClient.Button.left, pressed)
        }
        input.rightButton?.pressedChangedHandler = { [weak self] _, _, pressed in
            self?.onButton?(RFBClient.Button.right, pressed)
        }
        input.middleButton?.pressedChangedHandler = { [weak self] _, _, pressed in
            self?.onButton?(RFBClient.Button.middle, pressed)
        }
        input.scroll.valueChangedHandler = { [weak self] _, x, y in
            self?.scrolled(x: CGFloat(x), y: CGFloat(y))
        }
        if !isConnected {
            isConnected = true
            onConnectionChange?(true)
        }
    }

    private func detach(_ mouse: GCMouse) {
        guard let input = mouse.mouseInput else { return }
        input.mouseMovedHandler = nil
        input.leftButton.pressedChangedHandler = nil
        input.rightButton?.pressedChangedHandler = nil
        input.middleButton?.pressedChangedHandler = nil
        input.scroll.valueChangedHandler = nil
    }

    /// Wheel values arrive as deltas (about 1 per notch); turn them into whole notches.
    private func scrolled(x: CGFloat, y: CGFloat) {
        guard x != 0 || y != 0 else { return }
        let speed = CGFloat(max(0.25, AppSettings.scrollSpeed))
        scrollRemainder.x += x * speed
        scrollRemainder.y += y * speed
        let ticksX = Int(scrollRemainder.x.rounded(.towardZero))
        let ticksY = Int(scrollRemainder.y.rounded(.towardZero))
        scrollRemainder.x -= CGFloat(ticksX)
        scrollRemainder.y -= CGFloat(ticksY)
        guard ticksX != 0 || ticksY != 0 else { return }
        // Wheel up (positive y) scrolls up.
        onScroll?(ticksX, -ticksY)
    }
}
