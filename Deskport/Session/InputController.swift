import UIKit

/// Turns touches on the remote screen into pointer events.
///
/// Trackpad mode: drag moves the pointer, tap = click, two-finger tap = right-click,
/// press-and-hold then drag = click-drag, two-finger drag = scroll, pinch = zoom.
/// Touch mode: tap clicks where you touch, one-finger drag pans the zoomed view,
/// press-and-hold then drag = click-drag, two-finger drag = scroll, pinch = zoom.
final class InputController: NSObject, UIGestureRecognizerDelegate {
    weak var view: RemoteScreenView?
    weak var session: SessionModel?
    var mode: InputMode = .trackpad

    private let tap = UITapGestureRecognizer()
    private let twoFingerTap = UITapGestureRecognizer()
    private let pan = UIPanGestureRecognizer()
    private let scrollPan = UIPanGestureRecognizer()
    private let pinch = UIPinchGestureRecognizer()
    private let hold = UILongPressGestureRecognizer()

    private var scrollRemainder = CGPoint.zero
    private var lastHoldLocation: CGPoint?
    private var lastPinchLocation: CGPoint?
    private var pinching = false

    func install(on view: RemoteScreenView) {
        self.view = view

        tap.numberOfTapsRequired = 1
        tap.numberOfTouchesRequired = 1
        tap.addTarget(self, action: #selector(handleTap(_:)))

        twoFingerTap.numberOfTapsRequired = 1
        twoFingerTap.numberOfTouchesRequired = 2
        twoFingerTap.addTarget(self, action: #selector(handleTwoFingerTap(_:)))

        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        pan.addTarget(self, action: #selector(handlePan(_:)))

        scrollPan.minimumNumberOfTouches = 2
        scrollPan.maximumNumberOfTouches = 2
        scrollPan.addTarget(self, action: #selector(handleScroll(_:)))

        pinch.addTarget(self, action: #selector(handlePinch(_:)))

        hold.minimumPressDuration = 0.35
        hold.allowableMovement = 12
        hold.addTarget(self, action: #selector(handleHold(_:)))

        for g in [tap, twoFingerTap, pan, scrollPan, pinch, hold] as [UIGestureRecognizer] {
            g.delegate = self
            view.addGestureRecognizer(g)
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        (g === scrollPan && other === pinch) || (g === pinch && other === scrollPan)
    }

    // MARK: Helpers

    private func pointUnder(_ g: UIGestureRecognizer) -> CGPoint? {
        guard let view else { return nil }
        return view.framebufferPoint(fromView: g.location(in: view))
    }

    private func moveRelative(by delta: CGPoint, velocity: CGPoint) {
        guard let view, let session else { return }
        let speed = hypot(velocity.x, velocity.y)
        let acceleration = 1 + min(speed / 1400, 1.5)
        let factor = CGFloat(AppSettings.trackpadSpeed) * acceleration / max(view.scale, 0.01)
        var p = session.pointer
        p.x += delta.x * factor
        p.y += delta.y * factor
        session.movePointer(to: p)
        view.ensureVisible(framebufferPoint: session.pointer)
    }

    // MARK: Gestures

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended, let session else { return }
        if mode == .touch, let p = pointUnder(g) {
            session.movePointer(to: p)
        }
        session.click(RFBClient.Button.left)
        Haptics.tap()
    }

    @objc private func handleTwoFingerTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended, let session else { return }
        if mode == .touch, let p = pointUnder(g) {
            session.movePointer(to: p)
        }
        session.click(RFBClient.Button.right)
        Haptics.tap()
    }

    @objc private func handleHold(_ g: UILongPressGestureRecognizer) {
        guard let view, let session else { return }
        let location = g.location(in: view)
        switch g.state {
        case .began:
            if mode == .touch {
                session.movePointer(to: view.framebufferPoint(fromView: location))
            }
            lastHoldLocation = location
            session.setButton(RFBClient.Button.left, down: true)
            Haptics.press()
        case .changed:
            if mode == .touch {
                session.movePointer(to: view.framebufferPoint(fromView: location))
            } else if let last = lastHoldLocation {
                moveRelative(by: CGPoint(x: location.x - last.x, y: location.y - last.y), velocity: .zero)
            }
            lastHoldLocation = location
        default:
            session.setButton(RFBClient.Button.left, down: false)
            lastHoldLocation = nil
        }
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        guard let view else { return }
        let t = g.translation(in: view)
        g.setTranslation(.zero, in: view)
        guard g.state == .changed || g.state == .ended else { return }
        if mode == .touch {
            view.pan(by: t)
        } else {
            moveRelative(by: t, velocity: g.velocity(in: view))
        }
    }

    @objc private func handleScroll(_ g: UIPanGestureRecognizer) {
        guard let view, let session else { return }
        if g.state == .began {
            scrollRemainder = .zero
            if mode == .touch, let p = pointUnder(g) {
                session.movePointer(to: p) // Windows scrolls the window under the pointer
            }
        }
        let t = g.translation(in: view)
        g.setTranslation(.zero, in: view)
        guard !pinching else { return }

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
        session.scroll(dx: natural ? -ticksX : ticksX, dy: natural ? -ticksY : ticksY)
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        guard let view else { return }
        let location = g.location(in: view)
        switch g.state {
        case .began:
            pinching = true
            lastPinchLocation = location
        case .changed:
            if let last = lastPinchLocation, g.numberOfTouches >= 2 {
                view.pan(by: CGPoint(x: location.x - last.x, y: location.y - last.y))
            }
            view.zoom(by: g.scale, around: location)
            g.scale = 1
            lastPinchLocation = location
        default:
            pinching = false
            lastPinchLocation = nil
        }
    }
}
