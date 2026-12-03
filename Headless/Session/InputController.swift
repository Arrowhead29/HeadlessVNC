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

    private let multiFinger = MultiFingerGestures()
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
            // Mouse and trackpad clicks arrive through the hardware mouse instead.
            g.allowedTouchTypes = InputController.fingerTouchTypes
            view.addGestureRecognizer(g)
        }
        multiFinger.session = { [weak self] in self?.session }
        multiFinger.install(on: view)
    }

    /// Fingers and Apple Pencil, but not a mouse or trackpad pointer.
    static let fingerTouchTypes = [UITouch.TouchType.direct, .pencil].map { NSNumber(value: $0.rawValue) }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        (g === scrollPan && other === pinch) || (g === pinch && other === scrollPan)
    }

    // MARK: Helpers

    private func pointUnder(_ g: UIGestureRecognizer) -> CGPoint? {
        guard let view else { return nil }
        return view.framebufferPoint(fromView: g.location(in: view))
    }

    private func moveRelative(by delta: CGPoint, velocity: CGPoint) {
        session?.movePointerRelative(by: delta, velocity: velocity)
    }

    // MARK: Gestures

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended, let session else { return }
        if mode == .touch, let p = pointUnder(g) {
            session.movePointer(to: p)
        }
        session.click(RFBClient.Button.left)
        HapticEngine.shared.play(.click)
    }

    @objc private func handleTwoFingerTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended, let session else { return }
        if mode == .touch, let p = pointUnder(g) {
            session.movePointer(to: p)
        }
        session.click(RFBClient.Button.right)
        HapticEngine.shared.play(.click)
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
        let began = g.state == .began
        if began, mode == .touch, let p = pointUnder(g) {
            session.movePointer(to: p) // Windows scrolls the window under the pointer
        }
        let t = g.translation(in: view)
        g.setTranslation(.zero, in: view)
        guard !pinching else { return }
        session.scrollGesture(translation: t, began: began)
        if g.state == .ended { session.startScrollMomentum(velocity: g.velocity(in: view)) }
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        guard let view else { return }
        let location = g.location(in: view)
        switch g.state {
        case .began:
            pinching = true
            lastPinchLocation = location
        case .changed:
            // Three or four fingers are a swipe, not a pinch.
            guard g.numberOfTouches == 2 else {
                g.scale = 1
                lastPinchLocation = location
                return
            }
            if let last = lastPinchLocation {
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
