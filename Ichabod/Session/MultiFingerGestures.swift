import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Three- and four-finger gestures shared by the trackpad and the desktop, matching a Windows
/// precision touchpad:
/// - three-finger tap: middle click; three-finger double-tap: zoom in / back out
/// - three-finger swipe up: Task View, down: show desktop, left/right: switch apps
/// - four-finger swipe left/right: switch virtual desktops
/// Any new touch also stops momentum scrolling.
final class MultiFingerGestures: NSObject, UIGestureRecognizerDelegate {
    var session: () -> SessionModel? = { nil }

    private let threeTap = UITapGestureRecognizer()
    private let threeDoubleTap = UITapGestureRecognizer()
    private let threeSwipe = UIPanGestureRecognizer()
    private let fourSwipe = UIPanGestureRecognizer()
    private let touchDown = TouchDownGestureRecognizer()

    func install(on view: UIView) {
        threeDoubleTap.numberOfTouchesRequired = 3
        threeDoubleTap.numberOfTapsRequired = 2
        threeDoubleTap.addTarget(self, action: #selector(handleThreeDoubleTap(_:)))

        threeTap.numberOfTouchesRequired = 3
        threeTap.addTarget(self, action: #selector(handleThreeTap(_:)))
        threeTap.require(toFail: threeDoubleTap)

        threeSwipe.minimumNumberOfTouches = 3
        threeSwipe.maximumNumberOfTouches = 3
        threeSwipe.addTarget(self, action: #selector(handleSwipe(_:)))

        fourSwipe.minimumNumberOfTouches = 4
        fourSwipe.maximumNumberOfTouches = 4
        fourSwipe.addTarget(self, action: #selector(handleSwipe(_:)))

        touchDown.addTarget(self, action: #selector(handleTouchDown(_:)))

        for g in [threeTap, threeDoubleTap, threeSwipe, fourSwipe, touchDown] as [UIGestureRecognizer] {
            g.delegate = self
            view.addGestureRecognizer(g)
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        if g === touchDown || other === touchDown { return true }
        // A third finger can land after a two-finger scroll or pinch has started.
        if g === threeSwipe || g === fourSwipe { return other is UIPinchGestureRecognizer || other is UIPanGestureRecognizer }
        return false
    }

    @objc private func handleTouchDown(_ g: UIGestureRecognizer) {
        if g.state == .began { session()?.stopScrollMomentum() }
    }

    @objc private func handleThreeTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended else { return }
        session()?.click(RFBClient.Button.middle)
        HapticEngine.shared.play(.click)
    }

    @objc private func handleThreeDoubleTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended else { return }
        session()?.toggleQuickZoom()
    }

    @objc private func handleSwipe(_ g: UIPanGestureRecognizer) {
        guard g.state == .ended, let view = g.view, let session = session() else { return }
        let t = g.translation(in: view)
        let v = g.velocity(in: view)
        let horizontal = abs(t.x) > abs(t.y)
        let distance = horizontal ? abs(t.x) : abs(t.y)
        let speed = horizontal ? abs(v.x) : abs(v.y)
        guard distance > 40 || speed > 500 else { return }

        let win = KeySym.superL, ctrl = KeySym.controlL, alt = KeySym.altL, shift = KeySym.shiftL
        if g === fourSwipe {
            guard horizontal else { return }
            // Swipe left to go to the desktop on the right, like Windows.
            session.sendCombo([win, ctrl, t.x < 0 ? KeySym.right : KeySym.left])
        } else if horizontal {
            session.sendCombo(t.x > 0 ? [alt, KeySym.tab] : [alt, shift, KeySym.tab])
        } else if t.y < 0 {
            session.sendCombo([win, KeySym.tab])                    // Task View
        } else {
            session.sendCombo([win, UInt32(UInt8(ascii: "d"))])     // show desktop
        }
    }
}

/// Fires when any finger touches down, without getting in the way of other gestures.
final class TouchDownGestureRecognizer: UIGestureRecognizer {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        state = state == .possible ? .began : .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if numberOfTouches <= touches.count { state = .ended }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .cancelled
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}
