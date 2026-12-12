import Accelerate
import AVFoundation
import AVKit
import CoreMedia
import CoreVideo
import UIKit

/// The view Picture in Picture starts from. It sits behind the desktop, so it's never seen.
final class SampleBufferView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .black
        displayLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

/// Shows the PC's screen in a floating Picture in Picture window and keeps the session
/// connected while you use other apps.
final class PictureInPicture: NSObject {
    static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    let sourceView = SampleBufferView()
    /// Called on the main thread when the floating window opens (true) or closes (false).
    var onActiveChange: ((Bool) -> Void)?
    private(set) var isActive: Bool {
        get { lock.lock(); defer { lock.unlock() }; return active }
        set { lock.lock(); active = newValue; lock.unlock() }
    }

    private var controller: AVPictureInPictureController?
    /// Grabbed on the main thread; frames are queued from a background queue.
    private var videoRenderer: AVSampleBufferVideoRenderer?
    private var possibleObservation: NSKeyValueObservation?
    private let queue = DispatchQueue(label: "headless.pip", qos: .userInteractive)
    private var timer: DispatchSourceTimer?

    // Shared with the frame queue.
    private let lock = NSLock()
    private var framebuffer: Framebuffer?
    private var region: CGRect?
    private var cursor: RemoteCursor?
    private var pointer = CGPoint.zero
    private var needsFrame = true
    private var playing = true
    private var active = false
    /// Sunshine: compressed video is enqueued directly (see `enqueueCompressed`).
    private var compressed = false

    // Frame queue only.
    private var pool: CVPixelBufferPool?
    private var poolSize = (width: 0, height: 0)
    private var formatDescription: CMVideoFormatDescription?

    // MARK: Setup

    func install(in container: UIView) {
        guard Self.isSupported, controller == nil else { return }
        sourceView.frame = container.bounds
        sourceView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.insertSubview(sourceView, at: 0)
        videoRenderer = sourceView.displayLayer.sampleBufferRenderer

        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: sourceView.displayLayer,
                                                                 playbackDelegate: self)
        let pip = AVPictureInPictureController(contentSource: source)
        pip.delegate = self
        pip.requiresLinearPlayback = true
        pip.canStartPictureInPictureAutomaticallyFromInline = AppSettings.autoPictureInPicture
        controller = pip
        startFeeding(fps: 2)
    }

    /// The audio session has to be in playback mode for Picture in Picture. Mixes with other
    /// audio, so music keeps playing.
    func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    func teardown() {
        controller?.stopPictureInPicture()
        timer?.cancel()
        timer = nil
        lock.lock()
        let fb = framebuffer
        framebuffer = nil
        lock.unlock()
        fb?.removeReader(self)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Off while a TV shows the PC (a floating window on the iPhone would just get in the way).
    func updateAutomaticStart(onTV: Bool = false) {
        controller?.canStartPictureInPictureAutomaticallyFromInline = AppSettings.autoPictureInPicture && !onTV
    }

    var isPossible: Bool { controller?.isPictureInPicturePossible ?? false }

    func start() {
        activateAudioSession()
        setNeedsFrame()
        controller?.startPictureInPicture()
    }

    func stop() {
        controller?.stopPictureInPicture()
    }

    // MARK: Inputs (any thread)

    func setFramebuffer(_ fb: Framebuffer?) {
        lock.lock()
        let old = framebuffer
        framebuffer = fb
        needsFrame = true
        lock.unlock()
        if let old, old !== fb { old.removeReader(self) }
    }

    func setRegion(_ r: CGRect?) {
        lock.lock()
        region = r
        needsFrame = true
        lock.unlock()
    }

    func setCursor(_ c: RemoteCursor?) {
        let visible = c.map { $0.pixels.contains { $0 >> 24 != 0 } } ?? false
        lock.lock()
        cursor = visible ? c : nil
        needsFrame = true
        lock.unlock()
    }

    func setPointer(_ p: CGPoint) {
        lock.lock()
        if p != pointer {
            pointer = p
            if active && cursor != nil { needsFrame = true }
        }
        lock.unlock()
    }

    /// Switch between drawing frames here and taking the stream's compressed video.
    func setCompressedSource(_ on: Bool) {
        lock.lock()
        let changed = compressed != on
        compressed = on
        needsFrame = true
        lock.unlock()
        guard changed else { return }
        queue.async { [weak self] in self?.videoRenderer?.flush() }
    }

    /// A compressed H.264 / HEVC frame from the stream (any thread). The floating window decodes
    /// it itself, HDR included, and keeps doing so in the background.
    func enqueueCompressed(_ sample: CMSampleBuffer) {
        lock.lock()
        let on = compressed && playing
        lock.unlock()
        guard on, let renderer = videoRenderer else { return }
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
        }
        renderer.enqueue(sample)
    }

    func setNeedsFrame() {
        lock.lock()
        needsFrame = true
        lock.unlock()
    }

    // MARK: Frames

    private func startFeeding(fps: Int) {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        let interval = 1.0 / Double(fps)
        t.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(4))
        t.setEventHandler { [weak self] in self?.feed() }
        t.resume()
        timer = t
    }

    private func feed() {
        lock.lock()
        let fb = framebuffer
        let region = self.region
        let cursor = self.cursor
        let pointer = self.pointer
        let force = needsFrame
        let playing = self.playing
        let compressed = self.compressed
        needsFrame = false
        lock.unlock()
        guard let fb, playing, !compressed else { return }

        var buffer: CVPixelBuffer?
        if let video = fb.consumeVideo(for: self) {
            // Sunshine: the decoded frame already has the PC's pointer in it.
            if force || video.isNew { buffer = video.frame }
        } else {
            fb.consume(for: self) { pixels, width, height, _, dirty in
                guard width > 1, height > 1, force || dirty != nil else { return }
                buffer = render(pixels: pixels, width: width, height: height, region: region,
                                cursor: cursor, pointer: pointer)
            }
        }
        guard let buffer, let sample = makeSampleBuffer(buffer), let renderer = videoRenderer else { return }
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
        }
        renderer.enqueue(sample)
    }

    /// Copies (and if needed scales down) the visible part of the desktop into a video frame,
    /// with the pointer drawn on top.
    private func render(pixels: UnsafeMutablePointer<UInt32>, width: Int, height: Int, region: CGRect?,
                        cursor: RemoteCursor?, pointer: CGPoint) -> CVPixelBuffer? {
        let full = CGRect(x: 0, y: 0, width: width, height: height)
        var crop = (region ?? full).intersection(full).integral
        if crop.isNull || crop.width < 2 || crop.height < 2 { crop = full }
        let cx = Int(crop.minX), cy = Int(crop.minY), cw = Int(crop.width), ch = Int(crop.height)

        let scale = min(1, 1920 / CGFloat(cw), 1200 / CGFloat(ch))
        let ow = max(2, Int(CGFloat(cw) * scale) & ~1)
        let oh = max(2, Int(CGFloat(ch) * scale) & ~1)

        if pool == nil || poolSize.width != ow || poolSize.height != oh {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: ow,
                kCVPixelBufferHeightKey: oh,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            ]
            var newPool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &newPool)
            pool = newPool
            poolSize = (ow, oh)
            formatDescription = nil
        }
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let out else { return nil }
        CVPixelBufferLockBaseAddress(out, [])
        defer { CVPixelBufferUnlockBaseAddress(out, []) }
        guard let base = CVPixelBufferGetBaseAddress(out) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(out)

        let source = pixels + cy * width + cx
        if ow == cw && oh == ch {
            for row in 0..<oh {
                let dst = (base + row * rowBytes).assumingMemoryBound(to: UInt32.self)
                let src = source + row * width
                for x in 0..<ow { dst[x] = src[x] | 0xFF00_0000 }
            }
        } else {
            var src = vImage_Buffer(data: UnsafeMutableRawPointer(source), height: vImagePixelCount(ch),
                                    width: vImagePixelCount(cw), rowBytes: width * 4)
            var dst = vImage_Buffer(data: base, height: vImagePixelCount(oh), width: vImagePixelCount(ow), rowBytes: rowBytes)
            vImageScale_ARGB8888(&src, &dst, nil, vImage_Flags(kvImageHighQualityResampling))
            for row in 0..<oh {
                let line = (base + row * rowBytes).assumingMemoryBound(to: UInt32.self)
                for x in 0..<ow { line[x] |= 0xFF00_0000 }
            }
        }

        if let cursor {
            // Draw the pointer at its normal size so it stays easy to see in a small window.
            let tipX = Int((pointer.x - crop.minX) * scale) - cursor.hotX
            let tipY = Int((pointer.y - crop.minY) * scale) - cursor.hotY
            for y in 0..<cursor.height {
                let oy = tipY + y
                guard oy >= 0, oy < oh else { continue }
                let line = (base + oy * rowBytes).assumingMemoryBound(to: UInt32.self)
                for x in 0..<cursor.width {
                    let ox = tipX + x
                    guard ox >= 0, ox < ow else { continue }
                    let p = cursor.pixels[y * cursor.width + x]
                    if p >> 24 != 0 { line[ox] = p | 0xFF00_0000 }
                }
            }
        }
        return out
    }

    private func makeSampleBuffer(_ buffer: CVPixelBuffer) -> CMSampleBuffer? {
        if formatDescription == nil || !CMVideoFormatDescriptionMatchesImageBuffer(formatDescription!, imageBuffer: buffer) {
            var description: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &description)
            formatDescription = description
        }
        guard let formatDescription else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: formatDescription,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}

// MARK: - Picture in Picture delegates

extension PictureInPicture: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        isActive = true
        setNeedsFrame()
        startFeeding(fps: 30)
        onActiveChange?(true)
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        isActive = false
        startFeeding(fps: 2)
        onActiveChange?(false)
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        isActive = false
        startFeeding(fps: 2)
        onActiveChange?(false)
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }
}

extension PictureInPicture: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        lock.lock()
        self.playing = playing
        needsFrame = true
        lock.unlock()
        controller.invalidatePlaybackState()
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        // Live content: no scrubber.
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !playing
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}
