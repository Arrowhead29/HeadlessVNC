import Foundation
import CoreGraphics
import CoreVideo

/// RFB encoding numbers (real and pseudo).
enum RFBEncoding {
    static let raw: Int32 = 0
    static let copyRect: Int32 = 1
    static let rre: Int32 = 2
    static let hextile: Int32 = 5
    static let tight: Int32 = 7
    static let zrle: Int32 = 16

    static let desktopConfiguration: Int32 = -222   // TightVNC: framebuffer size + monitor layout
    static let desktopSize: Int32 = -223
    static let lastRect: Int32 = -224
    static let pointerPos: Int32 = -232            // TightVNC: where the PC's own pointer is
    static let cursor: Int32 = -239
    static let extendedDesktopSize: Int32 = -308

    /// Tight JPEG quality pseudo-encoding, level 0 (worst) … 9 (best).
    static func jpegQuality(_ level: Int) -> Int32 { -32 + Int32(max(0, min(9, level))) }
    /// Tight/ZRLE compression level pseudo-encoding, level 0 (fastest) … 9 (smallest).
    static func compressLevel(_ level: Int) -> Int32 { -256 + Int32(max(0, min(9, level))) }
}

/// The only pixel format Headless asks for: 32 bpp, depth 24, little-endian, 0x00RRGGBB.
/// In memory that is B, G, R, X — which maps straight onto a BGRA8 Metal texture.
struct PixelFormat {
    var bitsPerPixel: UInt8 = 32
    var depth: UInt8 = 24
    var bigEndian = false
    var trueColor = true
    var redMax: UInt16 = 255
    var greenMax: UInt16 = 255
    var blueMax: UInt16 = 255
    var redShift: UInt8 = 16
    var greenShift: UInt8 = 8
    var blueShift: UInt8 = 0

    static let bgrx32 = PixelFormat()

    func encoded() -> [UInt8] {
        [
            bitsPerPixel, depth, bigEndian ? 1 : 0, trueColor ? 1 : 0,
            UInt8(redMax >> 8), UInt8(redMax & 0xFF),
            UInt8(greenMax >> 8), UInt8(greenMax & 0xFF),
            UInt8(blueMax >> 8), UInt8(blueMax & 0xFF),
            redShift, greenShift, blueShift,
            0, 0, 0,
        ]
    }
}

/// Stream quality presets mapped to Tight/ZRLE pseudo-encodings.
enum StreamQuality: String, Codable, CaseIterable, Identifiable {
    case lossless
    case balanced
    case low

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lossless: return "Lossless (best on Wi-Fi)"
        case .balanced: return "Balanced"
        case .low: return "Low bandwidth"
        }
    }

    /// nil = don't request JPEG at all, so Tight stays lossless.
    var jpegQuality: Int? {
        switch self {
        case .lossless: return nil
        case .balanced: return 7
        case .low: return 3
        }
    }

    var compressLevel: Int {
        switch self {
        case .lossless: return 1
        case .balanced: return 5
        case .low: return 9
        }
    }
}

struct IntRect: Equatable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int

    var maxX: Int { x + width }
    var maxY: Int { y + height }
    var isEmpty: Bool { width <= 0 || height <= 0 }

    func union(_ other: IntRect) -> IntRect {
        if isEmpty { return other }
        if other.isEmpty { return self }
        let nx = min(x, other.x)
        let ny = min(y, other.y)
        return IntRect(x: nx, y: ny, width: max(maxX, other.maxX) - nx, height: max(maxY, other.maxY) - ny)
    }
}

/// The remote screen's pixels, shared between the protocol thread (writer) and the renderer (reader).
/// Pixels are UInt32 0x00RRGGBB (little-endian B,G,R,X in memory). Row stride == width.
final class Framebuffer {
    private(set) var width = 0
    private(set) var height = 0
    private(set) var pixels: UnsafeMutablePointer<UInt32>
    /// Bumped on every resize so the renderer knows to rebuild its texture.
    private(set) var generation = 0
    /// Each reader (the screen, an external display, Picture in Picture) has its own dirty region.
    private var dirtyByReader: [ObjectIdentifier: IntRect] = [:]
    private var readers: Set<ObjectIdentifier> = []
    private let lock = NSLock()

    init() {
        pixels = .allocate(capacity: 1)
        pixels.initialize(to: 0)
    }

    deinit {
        pixels.deallocate()
    }

    func resize(width: Int, height: Int) {
        lock.lock()
        defer { lock.unlock() }
        let w = max(1, width)
        let h = max(1, height)
        pixels.deallocate()
        pixels = .allocate(capacity: w * h)
        pixels.initialize(repeating: 0, count: w * h)
        self.width = w
        self.height = h
        generation += 1
        let all = IntRect(x: 0, y: 0, width: w, height: h)
        for r in readers { dirtyByReader[r] = all }
    }

    /// Run `body` with exclusive access to the pixels. `stride` is in pixels.
    @inline(__always)
    func withLockedPixels<T>(_ body: (_ pixels: UnsafeMutablePointer<UInt32>, _ stride: Int) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(pixels, width)
    }

    func markDirty(_ rect: IntRect) {
        lock.lock()
        for r in readers { dirtyByReader[r] = dirtyByReader[r].map { $0.union(rect) } ?? rect }
        lock.unlock()
    }

    /// Reader side: lock, inspect generation + what changed since this reader last looked, unlock.
    /// A reader's first call sees the whole frame as changed.
    func consume<T>(for reader: AnyObject,
                    _ body: (_ pixels: UnsafeMutablePointer<UInt32>, _ width: Int, _ height: Int, _ generation: Int, _ dirty: IntRect?) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        let id = ObjectIdentifier(reader)
        let d: IntRect?
        if readers.insert(id).inserted {
            d = IntRect(x: 0, y: 0, width: width, height: height)
        } else {
            d = dirtyByReader[id]
        }
        dirtyByReader[id] = nil
        return body(pixels, width, height, generation, d)
    }

    /// Stop tracking changes for a reader that has gone away.
    func removeReader(_ reader: AnyObject) {
        lock.lock()
        let id = ObjectIdentifier(reader)
        readers.remove(id)
        dirtyByReader[id] = nil
        videoSerialByReader[id] = nil
        lock.unlock()
    }

    // MARK: Video frames (Sunshine)

    /// The latest decoded video frame (BGRA). When set, readers show it instead of `pixels`.
    private var videoFrame: CVPixelBuffer?
    /// The frame is HDR (PQ-encoded, BT.2020) rather than ordinary SDR.
    private var videoHDR = false
    private var videoSerial = 0
    private var videoSerialByReader: [ObjectIdentifier: Int] = [:]

    func present(videoFrame frame: CVPixelBuffer, hdr: Bool = false) {
        let w = CVPixelBufferGetWidth(frame)
        let h = CVPixelBufferGetHeight(frame)
        lock.lock()
        if w != width || h != height {
            // Keep `pixels` the right size for anything that still reads it.
            pixels.deallocate()
            pixels = .allocate(capacity: max(1, w * h))
            pixels.initialize(repeating: 0xFF00_0000, count: max(1, w * h))
            width = w
            height = h
            generation += 1
        }
        videoFrame = frame
        videoHDR = hdr
        videoSerial += 1
        lock.unlock()
    }

    /// Reader side for video: the latest frame and whether this reader has seen it already.
    func consumeVideo(for reader: AnyObject) -> (frame: CVPixelBuffer, generation: Int, isNew: Bool, hdr: Bool)? {
        lock.lock()
        defer { lock.unlock() }
        guard let videoFrame else { return nil }
        let id = ObjectIdentifier(reader)
        readers.insert(id)
        let isNew = videoSerialByReader[id] != videoSerial
        videoSerialByReader[id] = videoSerial
        return (videoFrame, generation, isNew, videoHDR)
    }

    /// The PC's HDR display range in nits, when it streams HDR.
    var hdrLuminance: (min: Float, max: Float)? {
        get { lock.lock(); defer { lock.unlock() }; return luminance }
        set { lock.lock(); luminance = newValue; lock.unlock() }
    }
    private var luminance: (min: Float, max: Float)?

    /// The latest video frame, if this framebuffer shows video.
    var currentVideoFrame: CVPixelBuffer? {
        lock.lock()
        defer { lock.unlock() }
        return videoFrame
    }

    // MARK: Writers (call inside withLockedPixels)

    @inline(__always)
    static func fill(_ base: UnsafeMutablePointer<UInt32>, stride: Int, x: Int, y: Int, w: Int, h: Int, color: UInt32) {
        guard w > 0, h > 0 else { return }
        for row in 0..<h {
            (base + (y + row) * stride + x).update(repeating: color, count: w)
        }
    }

    /// Copies a tightly packed w×h block of 4-byte pixels (raw bytes) into the framebuffer.
    @inline(__always)
    static func blitBytes(_ base: UnsafeMutablePointer<UInt32>, stride: Int, x: Int, y: Int, w: Int, h: Int, from src: UnsafeRawPointer) {
        guard w > 0, h > 0 else { return }
        let rowBytes = w * 4
        for row in 0..<h {
            UnsafeMutableRawPointer(base + (y + row) * stride + x).copyMemory(from: src + row * rowBytes, byteCount: rowBytes)
        }
    }

    /// Copies a tightly packed w×h block of UInt32 pixels into the framebuffer.
    @inline(__always)
    static func blit(_ base: UnsafeMutablePointer<UInt32>, stride: Int, x: Int, y: Int, w: Int, h: Int, from src: UnsafePointer<UInt32>) {
        guard w > 0, h > 0 else { return }
        for row in 0..<h {
            (base + (y + row) * stride + x).update(from: src + row * w, count: w)
        }
    }
}

/// Reusable UInt32 scratch storage for decoders.
final class PixelScratch {
    private(set) var pointer: UnsafeMutablePointer<UInt32>
    private(set) var capacity: Int

    init(capacity: Int = 64 * 64) {
        self.capacity = max(capacity, 1)
        pointer = .allocate(capacity: self.capacity)
        pointer.initialize(repeating: 0, count: self.capacity)
    }

    deinit {
        pointer.deallocate()
    }

    func reserve(_ count: Int) {
        guard count > capacity else { return }
        var newCapacity = capacity
        while newCapacity < count { newCapacity *= 2 }
        pointer.deallocate()
        pointer = .allocate(capacity: newCapacity)
        pointer.initialize(repeating: 0, count: newCapacity)
        capacity = newCapacity
    }
}

/// One physical monitor inside the remote framebuffer, in framebuffer pixels.
struct RemoteScreen: Hashable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int

    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

/// A cursor shape sent by the server (Cursor pseudo-encoding), as premultiplied BGRA.
struct RemoteCursor {
    let width: Int
    let height: Int
    let hotX: Int
    let hotY: Int
    let pixels: [UInt32]
}
