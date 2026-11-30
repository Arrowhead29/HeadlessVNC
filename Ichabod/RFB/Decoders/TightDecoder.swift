import Foundation
import CoreGraphics
import ImageIO

/// Tight encoding (type 7): fill, JPEG, and zlib "basic" compression with copy / palette /
/// gradient filters. Pixels inside Tight data are 3-byte R, G, B ("TPIXEL").
final class TightDecoder {
    private let streams = [ZlibStream(), ZlibStream(), ZlibStream(), ZlibStream()]
    private let compressed = ByteBuffer()
    private let smallData = ByteBuffer(capacity: 64)
    private let pixels = PixelScratch(capacity: 64 * 64)
    private let prevRow = ByteBuffer(capacity: 4096 * 3)
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    @inline(__always)
    private static func rgb(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> UInt32 {
        UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b)
    }

    func decode(_ r: RFBReader, _ fb: Framebuffer, _ rect: IntRect) throws {
        let w = rect.width
        let h = rect.height
        let control = try r.u8()
        for i in 0..<4 where control & (1 << i) != 0 {
            streams[i].reset()
        }
        let type = control >> 4

        if type == 0x08 { // FillCompression
            let c = try r.bytes(3)
            let color = Self.rgb(c[0], c[1], c[2])
            fb.withLockedPixels { base, stride in
                Framebuffer.fill(base, stride: stride, x: rect.x, y: rect.y, w: w, h: h, color: color)
            }
            fb.markDirty(rect)
            return
        }

        if type == 0x09 { // JpegCompression
            let length = try r.compactLength()
            let data = Data(try r.bytes(length))
            try decodeJPEG(data, rect: rect, fb: fb)
            return
        }

        guard type < 0x08 else {
            throw RFBError.protocolError("unsupported Tight compression \(type)")
        }

        // BasicCompression
        let streamID = Int(type & 0x03)
        var filter: UInt8 = 0
        if type & 0x04 != 0 { filter = try r.u8() }

        var palette = [UInt32](repeating: 0, count: 256)
        var paletteSize = 0
        let dataSize: Int
        switch filter {
        case 0: // copy
            dataSize = w * h * 3
        case 1: // palette
            paletteSize = Int(try r.u8()) + 1
            let p = try r.bytes(paletteSize * 3)
            for i in 0..<paletteSize {
                palette[i] = Self.rgb(p[i * 3], p[i * 3 + 1], p[i * 3 + 2])
            }
            dataSize = paletteSize == 2 ? ((w + 7) / 8) * h : w * h
        case 2: // gradient
            dataSize = w * h * 3
        default:
            throw RFBError.protocolError("unknown Tight filter \(filter)")
        }

        let data: UnsafePointer<UInt8>
        if dataSize < 12 {
            smallData.reserve(dataSize)
            try r.read(into: smallData.pointer, count: dataSize)
            data = UnsafePointer(smallData.pointer)
        } else {
            let length = try r.compactLength()
            compressed.reserve(length)
            try r.read(into: compressed.pointer, count: length)
            let stream = streams[streamID]
            try stream.decompress(UnsafeRawBufferPointer(start: compressed.pointer, count: length), expected: dataSize)
            data = UnsafePointer(stream.output.pointer)
        }

        pixels.reserve(w * h)
        let out = pixels.pointer

        switch filter {
        case 1:
            if paletteSize == 2 {
                let rowBytes = (w + 7) / 8
                let c0 = palette[0], c1 = palette[1]
                for y in 0..<h {
                    let row = data + y * rowBytes
                    for x in 0..<w {
                        let bit = (row[x >> 3] >> (7 - UInt8(x & 7))) & 1
                        out[y * w + x] = bit == 0 ? c0 : c1
                    }
                }
            } else {
                for i in 0..<(w * h) {
                    out[i] = palette[Int(data[i])]
                }
            }

        case 2:
            applyGradient(data, width: w, height: h, into: out)

        default:
            var p = 0
            for i in 0..<(w * h) {
                out[i] = Self.rgb(data[p], data[p + 1], data[p + 2])
                p += 3
            }
        }

        let src = UnsafePointer(out)
        fb.withLockedPixels { base, stride in
            Framebuffer.blit(base, stride: stride, x: rect.x, y: rect.y, w: w, h: h, from: src)
        }
        fb.markDirty(rect)
    }

    /// Tight gradient filter: each component is predicted from left + up − up-left (clamped),
    /// and the transmitted byte is the difference.
    private func applyGradient(_ data: UnsafePointer<UInt8>, width w: Int, height h: Int, into out: UnsafeMutablePointer<UInt32>) {
        prevRow.reserve(w * 3)
        let prev = prevRow.pointer
        prev.update(repeating: 0, count: w * 3)
        var pix: (Int, Int, Int) = (0, 0, 0)

        for y in 0..<h {
            let rowData = data + y * w * 3
            // First pixel: prediction is just the pixel above.
            pix.0 = (Int(prev[0]) + Int(rowData[0])) & 0xFF
            pix.1 = (Int(prev[1]) + Int(rowData[1])) & 0xFF
            pix.2 = (Int(prev[2]) + Int(rowData[2])) & 0xFF
            var leftUp = (Int(prev[0]), Int(prev[1]), Int(prev[2]))
            prev[0] = UInt8(pix.0); prev[1] = UInt8(pix.1); prev[2] = UInt8(pix.2)
            out[y * w] = Self.rgb(UInt8(pix.0), UInt8(pix.1), UInt8(pix.2))

            if w > 1 {
                for x in 1..<w {
                    let i = x * 3
                    let up = (Int(prev[i]), Int(prev[i + 1]), Int(prev[i + 2]))
                    var e0 = up.0 + pix.0 - leftUp.0
                    var e1 = up.1 + pix.1 - leftUp.1
                    var e2 = up.2 + pix.2 - leftUp.2
                    e0 = e0 < 0 ? 0 : (e0 > 255 ? 255 : e0)
                    e1 = e1 < 0 ? 0 : (e1 > 255 ? 255 : e1)
                    e2 = e2 < 0 ? 0 : (e2 > 255 ? 255 : e2)
                    pix.0 = (e0 + Int(rowData[i])) & 0xFF
                    pix.1 = (e1 + Int(rowData[i + 1])) & 0xFF
                    pix.2 = (e2 + Int(rowData[i + 2])) & 0xFF
                    leftUp = up
                    prev[i] = UInt8(pix.0); prev[i + 1] = UInt8(pix.1); prev[i + 2] = UInt8(pix.2)
                    out[y * w + x] = Self.rgb(UInt8(pix.0), UInt8(pix.1), UInt8(pix.2))
                }
            }
        }
    }

    private func decodeJPEG(_ data: Data, rect: IntRect, fb: Framebuffer) throws {
        let w = rect.width
        let h = rect.height
        guard w > 0, h > 0 else { return }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else {
            throw RFBError.protocolError("bad JPEG data")
        }
        pixels.reserve(w * h)
        let bitmapInfo = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(data: UnsafeMutableRawPointer(pixels.pointer), width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: w * 4, space: colorSpace,
                                  bitmapInfo: bitmapInfo) else {
            throw RFBError.protocolError("JPEG context")
        }
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let src = UnsafePointer(pixels.pointer)
        fb.withLockedPixels { base, stride in
            Framebuffer.blit(base, stride: stride, x: rect.x, y: rect.y, w: w, h: h, from: src)
        }
        fb.markDirty(rect)
    }
}
