import MetalKit
import UIKit

/// Metal view that shows the remote framebuffer with zoom/pan, plus a client-drawn cursor.
/// Only redraws when something changes (framebuffer update, gesture, cursor move).
final class RemoteScreenView: MTKView {
    private(set) var framebuffer: Framebuffer?
    private var renderer: ScreenRenderer?

    /// Zoom relative to "fit to screen" (1 = whole desktop visible).
    private(set) var zoomLevel: CGFloat = 1
    /// Top-left of the remote desktop in view points.
    private(set) var offset: CGPoint = .zero
    /// Height of the software keyboard overlapping this view, in points.
    /// Fill the area with the desktop (cropping the overflow) instead of fitting it with bars.
    var fillsScreen = false {
        didSet {
            guard fillsScreen != oldValue else { return }
            zoomLevel = 1
            clampOffset()
            setNeedsDisplay()
        }
    }

    var keyboardInset: CGFloat = 0 {
        didSet { clampOffset(); setNeedsDisplay() }
    }
    /// The part of the framebuffer to show (one monitor), in framebuffer pixels. nil = everything.
    var region: CGRect? {
        didSet {
            guard region != oldValue else { return }
            zoomLevel = 1
            clampOffset()
            setNeedsDisplay()
        }
    }
    /// Pointer position in framebuffer pixels.
    var cursorPosition: CGPoint = .zero {
        didSet {
            guard cursorPosition != oldValue else { return }
            if pointerAssist { pointerMoved() }
            setNeedsDisplay()
        }
    }

    /// For a TV across the room: the pointer is drawn bigger, glows briefly when it starts moving
    /// so it's easy to find, and hides after a few seconds still.
    var pointerAssist = false {
        didSet {
            guard pointerAssist != oldValue else { return }
            idleTimer?.invalidate()
            pointerIdleHidden = false
            spotlight.isHidden = !pointerAssist
            setNeedsDisplay()
        }
    }
    /// How much bigger the pointer is drawn with pointer assist.
    static let assistedPointerScale: CGFloat = 2
    private(set) var pointerIdleHidden = false
    private var idleTimer: Timer?
    private var lastPointerMove: CFTimeInterval = 0
    private let spotlight = PointerSpotlight()

    private func pointerMoved() {
        let now = CACurrentMediaTime()
        // Starting to move after a pause: glow so the eye finds it.
        if pointerIdleHidden || now - lastPointerMove > 0.8 { spotlight.pulse() }
        lastPointerMove = now
        pointerIdleHidden = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spotlight.center = viewPoint(fromFramebuffer: cursorPosition)
        CATransaction.commit()
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.pointerIdleHidden = true
            self.setNeedsDisplay()
        }
    }

    init() {
        let device = MTLCreateSystemDefaultDevice()
        super.init(frame: .zero, device: device)
        colorPixelFormat = .bgra8Unorm
        framebufferOnly = true
        enableSetNeedsDisplay = true
        isPaused = true
        spotlight.isHidden = true
        addSubview(spotlight)
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        backgroundColor = .black
        isMultipleTouchEnabled = true
        if let device, let r = ScreenRenderer(device: device, pixelFormat: colorPixelFormat) {
            renderer = r
            delegate = r
        }
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Framebuffer

    func attach(framebuffer: Framebuffer) {
        self.framebuffer = framebuffer
        renderer?.resetTexture()
        zoomLevel = 1
        clampOffset()
        setNeedsDisplay()
    }

    func framebufferDidResize() {
        zoomLevel = 1
        clampOffset()
        setNeedsDisplay()
    }

    func setCursor(_ cursor: RemoteCursor?) {
        renderer?.setCursor(cursor)
        setNeedsDisplay()
    }

    // MARK: Viewport math

    private var fullFramebufferRect: CGRect {
        guard let fb = framebuffer, fb.width > 0 else { return .zero }
        return CGRect(x: 0, y: 0, width: fb.width, height: fb.height)
    }

    /// The framebuffer area actually on screen: the selected monitor, or the whole desktop.
    var visibleRegion: CGRect {
        let full = fullFramebufferRect
        guard let region, region.width > 0, region.height > 0, full.contains(region) else { return full }
        return region
    }

    /// Size of what's displayed (the selected monitor or the whole desktop), in pixels.
    var framebufferSize: CGSize { visibleRegion.size }

    private var safeRect: CGRect {
        bounds.inset(by: safeAreaInsets)
    }

    /// Area not covered by the notch/home indicator or the keyboard.
    var visibleRect: CGRect {
        var r = safeRect
        let covered = max(0, keyboardInset - safeAreaInsets.bottom)
        r.size.height = max(1, r.height - covered)
        return r
    }

    var fitScale: CGFloat {
        let s = framebufferSize
        let r = safeRect
        guard s.width > 0, s.height > 0, r.width > 0, r.height > 0 else { return 1 }
        return fillsScreen
            ? max(r.width / s.width, r.height / s.height)
            : min(r.width / s.width, r.height / s.height)
    }

    /// Points per framebuffer pixel.
    var scale: CGFloat { fitScale * zoomLevel }

    private var maxZoom: CGFloat { max(1, 4 / fitScale) }

    func viewPoint(fromFramebuffer p: CGPoint) -> CGPoint {
        let origin = visibleRegion.origin
        return CGPoint(x: offset.x + (p.x - origin.x) * scale, y: offset.y + (p.y - origin.y) * scale)
    }

    func framebufferPoint(fromView p: CGPoint) -> CGPoint {
        let s = scale
        let r = visibleRegion
        let x = r.minX + (p.x - offset.x) / s
        let y = r.minY + (p.y - offset.y) / s
        return CGPoint(x: min(max(r.minX, x), max(r.minX, r.maxX - 1)),
                       y: min(max(r.minY, y), max(r.minY, r.maxY - 1)))
    }

    func clampOffset() {
        let v = visibleRect
        let size = framebufferSize
        let cw = size.width * scale
        let ch = size.height * scale
        if cw <= v.width {
            offset.x = v.minX + (v.width - cw) / 2
        } else {
            offset.x = min(v.minX, max(v.maxX - cw, offset.x))
        }
        if ch <= v.height {
            offset.y = v.minY + (v.height - ch) / 2
        } else {
            offset.y = min(v.minY, max(v.maxY - ch, offset.y))
        }
    }

    func resetZoom() {
        zoomLevel = 1
        clampOffset()
        setNeedsDisplay()
    }

    func zoom(by factor: CGFloat, around viewAnchor: CGPoint) {
        let s = scale
        let anchor = CGPoint(x: (viewAnchor.x - offset.x) / s, y: (viewAnchor.y - offset.y) / s)
        zoomLevel = min(maxZoom, max(1, zoomLevel * factor))
        offset = CGPoint(x: viewAnchor.x - anchor.x * scale, y: viewAnchor.y - anchor.y * scale)
        clampOffset()
        setNeedsDisplay()
    }

    /// Zoom to an absolute level (1 = fit) with `p` (framebuffer pixels) in the middle, animated.
    func setZoom(_ level: CGFloat, centeredOn p: CGPoint) {
        let target = min(maxZoom, max(1, level))
        let startZoom = zoomLevel
        let startOffset = offset
        // Where we'd end up: the point centred in the visible area, then clamped.
        zoomLevel = target
        let v = visibleRect
        let origin = visibleRegion.origin
        offset = CGPoint(x: v.midX - (p.x - origin.x) * scale, y: v.midY - (p.y - origin.y) * scale)
        clampOffset()
        let endOffset = offset
        zoomLevel = startZoom
        offset = startOffset
        zoomAnimation?.invalidate()
        let animation = ZoomAnimation(duration: 0.28) { [weak self] t in
            guard let self else { return }
            let e = 1 - pow(1 - t, 3) // ease out
            self.zoomLevel = startZoom + (target - startZoom) * e
            self.offset = CGPoint(x: startOffset.x + (endOffset.x - startOffset.x) * e,
                                  y: startOffset.y + (endOffset.y - startOffset.y) * e)
            if t >= 1 { self.clampOffset() }
            self.setNeedsDisplay()
        }
        zoomAnimation = animation
        animation.start()
    }

    private var zoomAnimation: ZoomAnimation?

    func pan(by delta: CGPoint) {
        offset.x += delta.x
        offset.y += delta.y
        clampOffset()
        setNeedsDisplay()
    }

    /// Scrolls the view so a framebuffer point stays on screen (trackpad mode, typing).
    func ensureVisible(framebufferPoint p: CGPoint, margin: CGFloat = 48) {
        let vp = viewPoint(fromFramebuffer: p)
        let v = visibleRect
        let m = min(margin, v.width / 3, v.height / 3)
        let inner = v.insetBy(dx: m, dy: m)
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        if vp.x < inner.minX { dx = inner.minX - vp.x } else if vp.x > inner.maxX { dx = inner.maxX - vp.x }
        if vp.y < inner.minY { dy = inner.minY - vp.y } else if vp.y > inner.maxY { dy = inner.maxY - vp.y }
        if dx != 0 || dy != 0 { pan(by: CGPoint(x: dx, y: dy)) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        clampOffset()
        setNeedsDisplay()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        clampOffset()
        setNeedsDisplay()
    }
}

/// Drives a short animation off the display refresh.
private final class ZoomAnimation: NSObject {
    private let duration: CFTimeInterval
    private let step: (CGFloat) -> Void
    private var link: CADisplayLink?
    private var startTime: CFTimeInterval = 0

    init(duration: CFTimeInterval, step: @escaping (CGFloat) -> Void) {
        self.duration = duration
        self.step = step
    }

    func start() {
        startTime = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func invalidate() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick() {
        let t = min(1, CGFloat((CACurrentMediaTime() - startTime) / duration))
        step(t)
        if t >= 1 { invalidate() }
    }
}

// MARK: - Renderer

private struct QuadVertex {
    var position: SIMD2<Float>
    var uv: SIMD2<Float>
}

final class ScreenRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let screenPipeline: MTLRenderPipelineState
    private let cursorPipeline: MTLRenderPipelineState
    private let linearSampler: MTLSamplerState
    private let nearestSampler: MTLSamplerState

    private var texture: MTLTexture?
    private var textureGeneration = -1
    private var cursorTexture: MTLTexture?
    private var cursor: RemoteCursor?
    /// Drawn when the server hides its cursor or never sends one (e.g. a PC without a mouse).
    private var fallbackCursorTexture: MTLTexture?
    private let fallbackCursorSize = CGSize(width: 24, height: 36)

    init?(device: MTLDevice, pixelFormat: MTLPixelFormat) {
        guard let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { return nil }
        self.device = device
        self.queue = queue

        let screen = MTLRenderPipelineDescriptor()
        screen.vertexFunction = library.makeFunction(name: "quad_vertex")
        screen.fragmentFunction = library.makeFunction(name: "screen_fragment")
        screen.colorAttachments[0].pixelFormat = pixelFormat

        let cursorDesc = MTLRenderPipelineDescriptor()
        cursorDesc.vertexFunction = library.makeFunction(name: "quad_vertex")
        cursorDesc.fragmentFunction = library.makeFunction(name: "cursor_fragment")
        let attachment = cursorDesc.colorAttachments[0]!
        attachment.pixelFormat = pixelFormat
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        attachment.sourceRGBBlendFactor = .one
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha

        guard let sp = try? device.makeRenderPipelineState(descriptor: screen),
              let cp = try? device.makeRenderPipelineState(descriptor: cursorDesc) else { return nil }
        screenPipeline = sp
        cursorPipeline = cp

        func sampler(_ filter: MTLSamplerMinMagFilter) -> MTLSamplerState? {
            let d = MTLSamplerDescriptor()
            d.minFilter = .linear
            d.magFilter = filter
            d.sAddressMode = .clampToEdge
            d.tAddressMode = .clampToEdge
            return device.makeSamplerState(descriptor: d)
        }
        guard let lin = sampler(.linear), let near = sampler(.nearest) else { return nil }
        linearSampler = lin
        nearestSampler = near
        super.init()
        fallbackCursorTexture = makeFallbackCursor()
    }

    /// A classic white arrow with a dark outline, drawn at 3x so it stays crisp.
    private func makeFallbackCursor() -> MTLTexture? {
        let w = Int(fallbackCursorSize.width * 3), h = Int(fallbackCursorSize.height * 3)
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 3, y: -3)
        let arrow = CGMutablePath()
        arrow.move(to: CGPoint(x: 2, y: 2))
        arrow.addLine(to: CGPoint(x: 2, y: 27))
        arrow.addLine(to: CGPoint(x: 8, y: 21))
        arrow.addLine(to: CGPoint(x: 12.5, y: 31))
        arrow.addLine(to: CGPoint(x: 16.5, y: 29.2))
        arrow.addLine(to: CGPoint(x: 12, y: 19.5))
        arrow.addLine(to: CGPoint(x: 20, y: 19.5))
        arrow.closeSubpath()
        ctx.setLineJoin(.round)
        ctx.addPath(arrow)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
        ctx.setLineWidth(1.6)
        ctx.drawPath(using: .fillStroke)
        guard let data = ctx.data else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: w * 4)
        return t
    }

    func resetTexture() {
        texture = nil
        textureGeneration = -1
    }

    func setCursor(_ c: RemoteCursor?) {
        // A shape with no visible pixels means "hidden"; we show our own arrow instead.
        let visible = c.map { $0.pixels.contains { $0 >> 24 != 0 } } ?? false
        cursor = visible ? c : nil
        guard visible, let c, c.width > 0, c.height > 0 else {
            cursorTexture = nil
            return
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: c.width, height: c.height, mipmapped: false)
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { return }
        c.pixels.withUnsafeBytes { buf in
            t.replace(region: MTLRegionMake2D(0, 0, c.width, c.height), mipmapLevel: 0,
                      withBytes: buf.baseAddress!, bytesPerRow: c.width * 4)
        }
        cursorTexture = t
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        view.setNeedsDisplay()
    }

    private func upload(_ fb: Framebuffer) {
        fb.consume(for: self) { pixels, width, height, generation, dirty in
            guard width > 0, height > 0 else { return }
            if texture == nil || generation != textureGeneration {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
                d.usage = .shaderRead
                d.storageMode = .shared
                texture = device.makeTexture(descriptor: d)
                textureGeneration = generation
                texture?.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                                 withBytes: pixels, bytesPerRow: width * 4)
                return
            }
            guard let t = texture, let d = dirty else { return }
            let x = max(0, d.x)
            let y = max(0, d.y)
            let w = min(d.maxX, width) - x
            let h = min(d.maxY, height) - y
            guard w > 0, h > 0 else { return }
            t.replace(region: MTLRegionMake2D(x, y, w, h), mipmapLevel: 0,
                      withBytes: pixels + y * width + x, bytesPerRow: width * 4)
        }
    }

    private func quad(_ r: CGRect, uv: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), in size: CGSize) -> [QuadVertex] {
        func ndc(_ x: CGFloat, _ y: CGFloat) -> SIMD2<Float> {
            SIMD2(Float(x / size.width * 2 - 1), Float(1 - y / size.height * 2))
        }
        let u0 = Float(uv.minX), u1 = Float(uv.maxX), v0 = Float(uv.minY), v1 = Float(uv.maxY)
        return [
            QuadVertex(position: ndc(r.minX, r.minY), uv: SIMD2(u0, v0)),
            QuadVertex(position: ndc(r.minX, r.maxY), uv: SIMD2(u0, v1)),
            QuadVertex(position: ndc(r.maxX, r.minY), uv: SIMD2(u1, v0)),
            QuadVertex(position: ndc(r.maxX, r.maxY), uv: SIMD2(u1, v1)),
        ]
    }

    func draw(in view: MTKView) {
        guard let screen = view as? RemoteScreenView else { return }
        // No GPU work while the app is in the background (Picture in Picture keeps the session
        // alive there); changes pile up in the dirty region and are drawn on return.
        guard UIApplication.shared.applicationState != .background else { return }
        if let fb = screen.framebuffer { upload(fb) }

        guard let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }

        let size = view.bounds.size
        if let texture, size.width > 0, size.height > 0 {
            let s = screen.scale
            let region = screen.visibleRegion
            let rect = CGRect(origin: screen.offset,
                              size: CGSize(width: region.width * s, height: region.height * s))
            let tw = CGFloat(texture.width), th = CGFloat(texture.height)
            let uv = CGRect(x: region.minX / tw, y: region.minY / th, width: region.width / tw, height: region.height / th)
            let verts = quad(rect, uv: uv, in: size)
            encoder.setRenderPipelineState(screenPipeline)
            verts.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
            encoder.setFragmentTexture(texture, index: 0)
            let devicePixelsPerRemotePixel = s * view.contentScaleFactor
            encoder.setFragmentSamplerState(devicePixelsPerRemotePixel >= 1.5 ? nearestSampler : linearSampler, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

            let tip = screen.viewPoint(fromFramebuffer: screen.cursorPosition)
            let assist: CGFloat = screen.pointerAssist ? RemoteScreenView.assistedPointerScale : 1
            var cursorQuad: (texture: MTLTexture, rect: CGRect)?
            if screen.pointerAssist && screen.pointerIdleHidden {
                cursorQuad = nil
            } else if let cursorTexture, let cursor {
                // Keep the pointer legible when the desktop is scaled way down.
                let cs = max(s, 0.75) * assist
                cursorQuad = (cursorTexture, CGRect(x: tip.x - CGFloat(cursor.hotX) * cs, y: tip.y - CGFloat(cursor.hotY) * cs,
                                                    width: CGFloat(cursor.width) * cs, height: CGFloat(cursor.height) * cs))
            } else if let fallbackCursorTexture {
                let pt: CGFloat = 0.62 * assist // points per arrow unit (about 22 pt tall)
                let w = fallbackCursorSize.width * pt, h = fallbackCursorSize.height * pt
                cursorQuad = (fallbackCursorTexture, CGRect(x: tip.x - 2 * pt, y: tip.y - 2 * pt, width: w, height: h))
            }
            if let cursorQuad {
                let cv = quad(cursorQuad.rect, in: size)
                encoder.setRenderPipelineState(cursorPipeline)
                cv.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
                encoder.setFragmentTexture(cursorQuad.texture, index: 0)
                encoder.setFragmentSamplerState(linearSampler, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }
}

/// A soft glow behind the pointer, shown for a moment when it starts moving.
final class PointerSpotlight: UIView {
    private let gradient = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: 150, height: 150))
        isUserInteractionEnabled = false
        alpha = 0
        gradient.type = .radial
        gradient.colors = [UIColor(red: 1, green: 0.62, blue: 0.25, alpha: 0.4).cgColor,
                           UIColor(red: 1, green: 0.62, blue: 0.25, alpha: 0.18).cgColor,
                           UIColor(red: 1, green: 0.62, blue: 0.25, alpha: 0).cgColor]
        gradient.locations = [0, 0.45, 1]
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        gradient.frame = bounds
        layer.addSublayer(gradient)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func pulse() {
        layer.removeAllAnimations()
        transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        alpha = 1
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.transform = .identity
        }
        UIView.animate(withDuration: 0.7, delay: 0.45, options: [.curveEaseIn, .allowUserInteraction]) {
            self.alpha = 0
        }
    }
}
