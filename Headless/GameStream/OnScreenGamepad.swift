import SwiftUI
import UIKit

/// The on-screen game controller for Sunshine: two sticks, a D-pad, A/B/X/Y, bumpers, triggers,
/// View / Guide / Menu and stick clicks, sent to the PC as an Xbox-style controller.
///
/// Multi-touch is handled here directly (not with gestures) so a thumb can roll across the face
/// buttons or the D-pad, and both sticks work at once. Touches that miss every control fall through
/// to the desktop underneath, which keeps working as a mouse.
final class OnScreenGamepadView: UIView {
    /// The controller's state changed.
    var onChange: ((GamepadState) -> Void)?
    /// The view has the screen to itself (a TV shows the PC, or the bottom half when folded):
    /// controls spread over all of it. Otherwise, in portrait, they keep to the bottom half.
    var dedicated = false {
        didSet { if dedicated != oldValue { setNeedsLayout() } }
    }

    private enum Button: Hashable {
        case flag(Int32)
        case leftTrigger, rightTrigger
    }

    private struct Round {
        let button: Button
        let label: String
        let center: CGPoint
        let radius: CGFloat
        let tint: UIColor
        var control: GamepadControl = .face
    }

    private struct Pill {
        let button: Button
        let label: String
        let symbol: String?
        let rect: CGRect
        let control: GamepadControl
    }

    private let store = GamepadLayoutStore.shared
    /// The area the controls are laid out in (positions are saved relative to it).
    private var controlArea = CGRect.zero
    /// Each control's outline, for dragging in the editor.
    private var controlBounds: [GamepadControl: CGRect] = [:]
    private var controlCenters: [GamepadControl: CGPoint] = [:]
    private var hiddenControls: Set<GamepadControl> = []
    private var faceCluster = (center: CGPoint.zero, radius: CGFloat(0))
    private var opacity: CGFloat = 1
    private var wasEditing = false
    private var editTouch: UITouch?
    private var dragOffset = CGPoint.zero
    private var observer: NSObjectProtocol?

    private var leftStick = (center: CGPoint.zero, radius: CGFloat(0))
    private var rightStick = (center: CGPoint.zero, radius: CGFloat(0))
    private var dpad = (center: CGPoint.zero, radius: CGFloat(0))
    private var face: [Round] = []
    private var smalls: [Round] = []
    private var pills: [Pill] = []

    private var stickTouches: [UITouch: Bool] = [:] // true = left stick
    private var leftOffset = CGPoint.zero
    private var rightOffset = CGPoint.zero
    private var buttonTouches: [UITouch: Set<Button>] = [:]
    private var pressed: Set<Button> = []
    private var lastSent = GamepadState()
    private let haptics = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        contentMode = .redraw
        accessibilityLabel = "On-screen game controller"
        observer = NotificationCenter.default.addObserver(forName: GamepadLayoutStore.didChange, object: nil,
                                                          queue: .main) { [weak self] _ in
            self?.layoutChanged()
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private var editing: Bool { store.isEditing }

    private func layoutChanged() {
        if editing != wasEditing {
            wasEditing = editing
            // Nothing is sent to the PC while arranging.
            if editing { releaseAll() }
            editTouch = nil
        }
        setNeedsLayout()
        setNeedsDisplay()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Lets go of everything (when the controller is hidden).
    func releaseAll() {
        stickTouches.removeAll()
        buttonTouches.removeAll()
        leftOffset = .zero
        rightOffset = .zero
        update()
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutControls()
        setNeedsDisplay()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    private func layoutControls() {
        var area = bounds
        if let window {
            let safe = window.bounds.inset(by: window.safeAreaInsets)
            area = convert(safe, from: window).intersection(bounds)
            if area.isNull || area.isEmpty { area = bounds }
        }
        area = area.insetBy(dx: 10, dy: 8)
        let portrait = area.height > area.width
        if portrait && !dedicated {
            // Over the desktop in portrait: keep to the bottom, under the picture.
            let height = min(area.height, max(320, area.height * 0.5))
            area = CGRect(x: area.minX, y: area.maxY - height, width: area.width, height: height)
        }

        controlArea = area
        if store.editingPortrait != portrait { store.editingPortrait = portrait }
        let layout = store.active
        opacity = editing ? 1 : CGFloat(layout.opacity)

        let unit = min(area.width / 2, area.height)
        func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { max(lo, min(hi, v)) }
        let stickR = clamp(unit * 0.2, 40, 82)
        let faceR = clamp(unit * 0.075, 20, 34)
        let dpadR = clamp(unit * 0.16, 34, 66)
        let pillW = clamp(unit * 0.17, 46, 74)
        let pillH = clamp(unit * 0.09, 28, 40)

        hiddenControls = []
        controlBounds = [:]
        controlCenters = [:]
        /// The saved spot and size for a control, or its standard spot.
        func place(_ control: GamepadControl, _ standard: CGPoint) -> (center: CGPoint, scale: CGFloat) {
            let p = layout.placement(control, portrait: portrait)
            if p.hidden { hiddenControls.insert(control) }
            var center = standard
            if let x = p.x, let y = p.y {
                center = CGPoint(x: area.minX + CGFloat(x) * area.width, y: area.minY + CGFloat(y) * area.height)
            }
            controlCenters[control] = center
            return (center, CGFloat(p.scale))
        }
        func circleBounds(_ c: CGPoint, _ r: CGFloat) -> CGRect {
            CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
        }

        // Standard spots. Left: stick above, D-pad lower and inward (Xbox layout). Right: mirrored
        // with the face buttons above and the right stick lower and inward.
        let stickY = area.maxY - dpadR * 2.2 - stickR * 1.6

        let ls = place(.leftStick, CGPoint(x: area.minX + stickR * 1.25, y: stickY))
        leftStick = (ls.center, stickR * ls.scale)
        controlBounds[.leftStick] = circleBounds(ls.center, stickR * ls.scale)

        let dp = place(.dpad, CGPoint(x: area.minX + stickR * 1.25 + dpadR * 1.6, y: area.maxY - dpadR * 1.15))
        dpad = (dp.center, dpadR * dp.scale)
        controlBounds[.dpad] = circleBounds(dp.center, dpadR * dp.scale)

        let rs = place(.rightStick, CGPoint(x: area.maxX - stickR * 2.65, y: area.maxY - stickR * 1.05))
        rightStick = (rs.center, stickR * rs.scale)
        controlBounds[.rightStick] = circleBounds(rs.center, stickR * rs.scale)

        let fc = place(.face, CGPoint(x: area.maxX - stickR * 1.25, y: stickY))
        let fr = faceR * fc.scale
        let gap = fr * 1.6
        faceCluster = (fc.center, gap + fr)
        controlBounds[.face] = circleBounds(fc.center, gap + fr)
        let faceCenter = fc.center
        face = [
            Round(button: .flag(Y_FLAG), label: "Y", center: CGPoint(x: faceCenter.x, y: faceCenter.y - gap),
                  radius: fr, tint: UIColor(red: 0.95, green: 0.82, blue: 0.3, alpha: 1)),
            Round(button: .flag(X_FLAG), label: "X", center: CGPoint(x: faceCenter.x - gap, y: faceCenter.y),
                  radius: fr, tint: UIColor(red: 0.36, green: 0.63, blue: 0.95, alpha: 1)),
            Round(button: .flag(B_FLAG), label: "B", center: CGPoint(x: faceCenter.x + gap, y: faceCenter.y),
                  radius: fr, tint: UIColor(red: 0.95, green: 0.4, blue: 0.38, alpha: 1)),
            Round(button: .flag(A_FLAG), label: "A", center: CGPoint(x: faceCenter.x, y: faceCenter.y + gap),
                  radius: fr, tint: UIColor(red: 0.42, green: 0.83, blue: 0.42, alpha: 1)),
        ]

        // Stick clicks sit by their sticks unless moved.
        let smallR = faceR * 0.82
        let l3 = place(.l3, CGPoint(x: leftStick.center.x + leftStick.radius * 1.15,
                                    y: leftStick.center.y - leftStick.radius * 0.95))
        let r3 = place(.r3, CGPoint(x: rightStick.center.x - rightStick.radius * 1.15,
                                    y: rightStick.center.y - rightStick.radius * 0.95))
        smalls = [
            Round(button: .flag(LS_CLK_FLAG), label: "L3", center: l3.center, radius: smallR * l3.scale,
                  tint: .white, control: .l3),
            Round(button: .flag(RS_CLK_FLAG), label: "R3", center: r3.center, radius: smallR * r3.scale,
                  tint: .white, control: .r3),
        ]
        for small in smalls { controlBounds[small.control] = circleBounds(small.center, small.radius) }

        let top = area.minY + pillH / 2
        let bottom = area.maxY - pillH * 0.6
        let pillSpecs: [(GamepadControl, Button, String, String?, CGPoint)] = [
            (.lt, .leftTrigger, "LT", nil, CGPoint(x: area.minX + pillW / 2, y: top)),
            (.lb, .flag(LB_FLAG), "LB", nil, CGPoint(x: area.minX + pillW * 1.5 + 10, y: top)),
            (.rb, .flag(RB_FLAG), "RB", nil, CGPoint(x: area.maxX - pillW * 1.5 - 10, y: top)),
            (.rt, .rightTrigger, "RT", nil, CGPoint(x: area.maxX - pillW / 2, y: top)),
            (.view, .flag(BACK_FLAG), "View", "rectangle.on.rectangle", CGPoint(x: area.midX - pillW - 12, y: bottom)),
            (.guide, .flag(SPECIAL_FLAG), "Guide", "logo.xbox", CGPoint(x: area.midX, y: bottom)),
            (.menu, .flag(PLAY_FLAG), "Menu", "line.3.horizontal", CGPoint(x: area.midX + pillW + 12, y: bottom)),
        ]
        pills = pillSpecs.map { control, button, label, symbol, standard in
            let spot = place(control, standard)
            let w = pillW * spot.scale, h = pillH * spot.scale
            let rect = CGRect(x: spot.center.x - w / 2, y: spot.center.y - h / 2, width: w, height: h)
            controlBounds[control] = rect
            return Pill(button: button, label: label, symbol: symbol, rect: rect, control: control)
        }
    }

    // MARK: Hit testing

    /// Only the controls take touches; the rest of the screen stays the desktop.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        // While arranging, the whole screen belongs to the editor.
        if editing { return true }
        return stickAt(point) != nil || !buttons(at: point).isEmpty
    }

    private func shows(_ control: GamepadControl) -> Bool {
        !hiddenControls.contains(control)
    }

    private func stickAt(_ p: CGPoint) -> Bool? {
        if shows(.leftStick), distance(p, leftStick.center) <= leftStick.radius * 1.3 { return true }
        if shows(.rightStick), distance(p, rightStick.center) <= rightStick.radius * 1.3 { return false }
        return nil
    }

    private func buttons(at p: CGPoint) -> Set<Button> {
        for pill in pills where shows(pill.control) && pill.rect.insetBy(dx: -6, dy: -6).contains(p) {
            return [pill.button]
        }
        for small in smalls where shows(small.control) && distance(p, small.center) <= small.radius * 1.2 {
            return [small.button]
        }
        // Face buttons: the nearest one, so a thumb can roll between them.
        if shows(.face), let nearest = face.min(by: { distance(p, $0.center) < distance(p, $1.center) }),
           distance(p, nearest.center) <= nearest.radius * 1.4 {
            return [nearest.button]
        }
        // D-pad: eight directions by angle, with a small dead center.
        let d = distance(p, dpad.center)
        if shows(.dpad), d <= dpad.radius * 1.25, d >= dpad.radius * 0.18 {
            let angle = atan2(-(p.y - dpad.center.y), p.x - dpad.center.x) // up is positive
            let sector = Int(((angle + .pi / 8) / (.pi / 4)).rounded(.down) + 8) % 8
            let map: [[Int32]] = [[RIGHT_FLAG], [RIGHT_FLAG, UP_FLAG], [UP_FLAG], [UP_FLAG, LEFT_FLAG],
                                  [LEFT_FLAG], [LEFT_FLAG, DOWN_FLAG], [DOWN_FLAG], [DOWN_FLAG, RIGHT_FLAG]]
            return Set(map[sector].map { Button.flag($0) })
        }
        return []
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if editing {
            editBegan(touches)
            return
        }
        for touch in touches {
            let p = touch.location(in: self)
            let hit = buttons(at: p)
            if hit.isEmpty, let isLeft = stickAt(p) {
                // One finger per stick.
                if !stickTouches.values.contains(isLeft) {
                    stickTouches[touch] = isLeft
                    moveStick(isLeft, to: p)
                }
            } else {
                buttonTouches[touch] = hit
            }
        }
        update()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if editing {
            editMoved(touches)
            return
        }
        for touch in touches {
            let p = touch.location(in: self)
            if let isLeft = stickTouches[touch] {
                moveStick(isLeft, to: p)
            } else if buttonTouches[touch] != nil {
                buttonTouches[touch] = buttons(at: p)
            }
        }
        update()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        end(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        end(touches)
    }

    private func end(_ touches: Set<UITouch>) {
        if let editTouch, touches.contains(editTouch) {
            self.editTouch = nil
            store.commit()
        }
        if editing { return }
        for touch in touches {
            if let isLeft = stickTouches.removeValue(forKey: touch) {
                if isLeft { leftOffset = .zero } else { rightOffset = .zero }
            }
            buttonTouches[touch] = nil
        }
        update()
    }

    // MARK: Arranging

    /// The control under a point (the smallest one, so stick clicks win over sticks).
    private func control(at p: CGPoint) -> GamepadControl? {
        controlBounds
            .filter { $0.value.insetBy(dx: -10, dy: -10).contains(p) }
            .min { $0.value.width * $0.value.height < $1.value.width * $1.value.height }?
            .key
    }

    private func editBegan(_ touches: Set<UITouch>) {
        guard editTouch == nil, let touch = touches.first else { return }
        let p = touch.location(in: self)
        guard let control = control(at: p), let center = controlCenters[control] else {
            store.selected = nil
            return
        }
        editTouch = touch
        dragOffset = CGPoint(x: center.x - p.x, y: center.y - p.y)
        store.selected = control
        haptics.impactOccurred(intensity: 0.5)
    }

    private func editMoved(_ touches: Set<UITouch>) {
        guard let editTouch, touches.contains(editTouch), let control = store.selected,
              controlArea.width > 0, controlArea.height > 0 else { return }
        let p = editTouch.location(in: self)
        let center = CGPoint(x: p.x + dragOffset.x, y: p.y + dragOffset.y)
        store.move(control, toX: Double((center.x - controlArea.minX) / controlArea.width),
                   y: Double((center.y - controlArea.minY) / controlArea.height))
    }

    private func moveStick(_ isLeft: Bool, to p: CGPoint) {
        let stick = isLeft ? leftStick : rightStick
        var offset = CGPoint(x: p.x - stick.center.x, y: p.y - stick.center.y)
        let length = hypot(offset.x, offset.y)
        if length > stick.radius {
            offset = CGPoint(x: offset.x / length * stick.radius, y: offset.y / length * stick.radius)
        }
        if isLeft { leftOffset = offset } else { rightOffset = offset }
    }

    private func update() {
        let nowPressed = buttonTouches.values.reduce(into: Set<Button>()) { $0.formUnion($1) }
        if !nowPressed.subtracting(pressed).isEmpty { haptics.impactOccurred(intensity: 0.6) }
        pressed = nowPressed

        var state = GamepadState()
        for button in pressed {
            switch button {
            case .flag(let flag): state.buttons |= flag
            case .leftTrigger: state.leftTrigger = 255
            case .rightTrigger: state.rightTrigger = 255
            }
        }
        func axis(_ v: CGFloat, _ r: CGFloat) -> Int16 {
            guard r > 0 else { return 0 }
            return Int16(max(-32767, min(32767, (v / r * 32767).rounded())))
        }
        state.lx = axis(leftOffset.x, leftStick.radius)
        state.ly = axis(-leftOffset.y, leftStick.radius)
        state.rx = axis(rightOffset.x, rightStick.radius)
        state.ry = axis(-rightOffset.y, rightStick.radius)

        setNeedsDisplay()
        guard state != lastSent else { return }
        lastSent = state
        onChange?(state)
    }

    // MARK: Drawing

    override func draw(_ rect: CGRect) {
        if editing {
            // Dim the desktop so it's clear the controller is being arranged.
            UIColor.black.withAlphaComponent(0.45).setFill()
            UIBezierPath(rect: bounds).fill()
        }
        draw(.leftStick, .rightStick, .dpad, .face, .l3, .r3, .lt, .lb, .rb, .rt, .view, .guide, .menu, hidden: false)
        if editing {
            draw(.leftStick, .rightStick, .dpad, .face, .l3, .r3, .lt, .lb, .rb, .rt, .view, .guide, .menu, hidden: true)
            if let selected = store.selected, let box = controlBounds[selected] {
                let outline = UIBezierPath(roundedRect: box.insetBy(dx: -6, dy: -6), cornerRadius: 12)
                outline.lineWidth = 2
                outline.setLineDash([6, 4], count: 2, phase: 0)
                UIColor(red: 1, green: 0.55, blue: 0.2, alpha: 1).setStroke()
                outline.stroke()
            }
        }
    }

    /// Draws the controls that are (or, in the editor, aren't) hidden.
    private func draw(_ controls: GamepadControl..., hidden: Bool) {
        let wanted = Set(controls.filter { hiddenControls.contains($0) == hidden })
        guard !wanted.isEmpty else { return }
        // Hidden controls show faintly in the editor, so they can be found and brought back.
        let k = hidden ? 0.3 : opacity
        let base = UIColor.white.withAlphaComponent(0.1 * k)
        let line = UIColor.white.withAlphaComponent(0.38 * k)
        let lit = UIColor.white.withAlphaComponent(0.42 * max(k, 0.6))
        let ink = UIColor.white.withAlphaComponent(0.85 * k)

        func circle(_ c: CGPoint, _ r: CGFloat, fill: UIColor, stroke: UIColor?) {
            let path = UIBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            fill.setFill()
            path.fill()
            if let stroke {
                stroke.setStroke()
                path.lineWidth = 1.5
                path.stroke()
            }
        }

        func label(_ text: String, in box: CGRect, size: CGFloat, color: UIColor) {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: size, weight: .bold),
                .foregroundColor: color,
            ]
            let s = text as NSString
            let measured = s.size(withAttributes: attributes)
            s.draw(at: CGPoint(x: box.midX - measured.width / 2, y: box.midY - measured.height / 2), withAttributes: attributes)
        }

        // Sticks
        let sticks = [(GamepadControl.leftStick, leftStick, leftOffset), (.rightStick, rightStick, rightOffset)]
        for (control, stick, offset) in sticks where wanted.contains(control) {
            circle(stick.center, stick.radius, fill: base, stroke: line)
            let held = offset != .zero
            circle(CGPoint(x: stick.center.x + offset.x, y: stick.center.y + offset.y), stick.radius * 0.48,
                   fill: held ? lit : UIColor.white.withAlphaComponent(0.24 * k), stroke: line)
        }

        // D-pad
        if wanted.contains(.dpad) {
        let r = dpad.radius
        let arm = r * 0.62
        let directions: [(Int32, CGRect)] = [
            (UP_FLAG, CGRect(x: dpad.center.x - arm / 2, y: dpad.center.y - r, width: arm, height: r - arm / 2)),
            (DOWN_FLAG, CGRect(x: dpad.center.x - arm / 2, y: dpad.center.y + arm / 2, width: arm, height: r - arm / 2)),
            (LEFT_FLAG, CGRect(x: dpad.center.x - r, y: dpad.center.y - arm / 2, width: r - arm / 2, height: arm)),
            (RIGHT_FLAG, CGRect(x: dpad.center.x + arm / 2, y: dpad.center.y - arm / 2, width: r - arm / 2, height: arm)),
        ]
        let hub = CGRect(x: dpad.center.x - arm / 2, y: dpad.center.y - arm / 2, width: arm, height: arm)
        base.setFill()
        UIBezierPath(rect: hub).fill()
        for (flag, box) in directions {
            let path = UIBezierPath(roundedRect: box, cornerRadius: arm * 0.22)
            (pressed.contains(.flag(flag)) ? lit : base).setFill()
            path.fill()
            line.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
        }

        // Face buttons
        for b in face where wanted.contains(.face) {
            let isDown = pressed.contains(b.button)
            circle(b.center, b.radius, fill: isDown ? b.tint.withAlphaComponent(0.55) : base, stroke: line)
            label(b.label, in: CGRect(x: b.center.x - b.radius, y: b.center.y - b.radius, width: b.radius * 2, height: b.radius * 2),
                  size: b.radius * 0.85, color: isDown ? .white : b.tint.withAlphaComponent(0.9 * k))
        }

        // Stick clicks
        for b in smalls where wanted.contains(b.control) {
            circle(b.center, b.radius, fill: pressed.contains(b.button) ? lit : base, stroke: line)
            label(b.label, in: CGRect(x: b.center.x - b.radius, y: b.center.y - b.radius, width: b.radius * 2, height: b.radius * 2),
                  size: b.radius * 0.62, color: ink)
        }

        // Bumpers, triggers, View / Guide / Menu
        for pill in pills where wanted.contains(pill.control) {
            let path = UIBezierPath(roundedRect: pill.rect, cornerRadius: pill.rect.height / 2)
            (pressed.contains(pill.button) ? lit : base).setFill()
            path.fill()
            line.setStroke()
            path.lineWidth = 1.5
            path.stroke()
            if let symbol = pill.symbol,
               let image = UIImage(systemName: symbol,
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: pill.rect.height * 0.42, weight: .semibold))?
                .withTintColor(ink, renderingMode: .alwaysOriginal) {
                let size = image.size
                image.draw(in: CGRect(x: pill.rect.midX - size.width / 2, y: pill.rect.midY - size.height / 2,
                                      width: size.width, height: size.height))
            } else {
                label(pill.label, in: pill.rect, size: pill.rect.height * 0.42, color: ink)
            }
        }
    }
}

/// The on-screen controller as a SwiftUI view, for the bottom half when folded like a laptop.
struct OnScreenGamepadRepresentable: UIViewRepresentable {
    let model: SessionModel

    func makeUIView(context: Context) -> OnScreenGamepadView {
        let view = OnScreenGamepadView()
        view.dedicated = true
        view.onChange = { [weak model] state in model?.sendOnScreenGamepad(state) }
        return view
    }

    func updateUIView(_ view: OnScreenGamepadView, context: Context) {}

    static func dismantleUIView(_ view: OnScreenGamepadView, coordinator: ()) {
        view.releaseAll()
    }
}
