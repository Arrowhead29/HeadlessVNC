import Foundation

/// Raw, CopyRect, RRE and Hextile — the uncompressed encodings.
enum BasicDecoders {
    static func raw(_ r: RFBReader, _ fb: Framebuffer, _ rect: IntRect, scratch: ByteBuffer) throws {
        let count = rect.width * rect.height * 4
        scratch.reserve(count)
        try r.read(into: scratch.pointer, count: count)
        let src = UnsafeRawPointer(scratch.pointer)
        fb.withLockedPixels { base, stride in
            Framebuffer.blitBytes(base, stride: stride, x: rect.x, y: rect.y, w: rect.width, h: rect.height, from: src)
        }
        fb.markDirty(rect)
    }

    static func copyRect(_ r: RFBReader, _ fb: Framebuffer, _ rect: IntRect) throws {
        let sx = Int(try r.u16())
        let sy = Int(try r.u16())
        guard sx + rect.width <= fb.width, sy + rect.height <= fb.height else {
            throw RFBError.protocolError("CopyRect source outside screen")
        }
        fb.withLockedPixels { base, stride in
            let rowBytes = rect.width * 4
            // Copy rows in an order that's safe when source and destination overlap.
            let rows: [Int] = sy < rect.y ? Array((0..<rect.height).reversed()) : Array(0..<rect.height)
            for row in rows {
                let src = UnsafeRawPointer(base + (sy + row) * stride + sx)
                let dst = UnsafeMutableRawPointer(base + (rect.y + row) * stride + rect.x)
                dst.copyMemory(from: src, byteCount: rowBytes) // memmove semantics
            }
        }
        fb.markDirty(rect)
    }

    static func rre(_ r: RFBReader, _ fb: Framebuffer, _ rect: IntRect, scratch: ByteBuffer) throws {
        let count = Int(try r.u32())
        guard count <= rect.width * rect.height else { throw RFBError.protocolError("RRE subrect count") }
        let background = try r.pixel()
        let bytes = count * 12
        scratch.reserve(bytes)
        try r.read(into: scratch.pointer, count: bytes)
        let p = scratch.pointer
        fb.withLockedPixels { base, stride in
            Framebuffer.fill(base, stride: stride, x: rect.x, y: rect.y, w: rect.width, h: rect.height, color: background)
            for i in 0..<count {
                let o = i * 12
                let color = UInt32(p[o]) | UInt32(p[o + 1]) << 8 | UInt32(p[o + 2]) << 16 | UInt32(p[o + 3]) << 24
                let sx = Int(p[o + 4]) << 8 | Int(p[o + 5])
                let sy = Int(p[o + 6]) << 8 | Int(p[o + 7])
                let sw = min(Int(p[o + 8]) << 8 | Int(p[o + 9]), rect.width - sx)
                let sh = min(Int(p[o + 10]) << 8 | Int(p[o + 11]), rect.height - sy)
                guard sw > 0, sh > 0 else { continue }
                Framebuffer.fill(base, stride: stride, x: rect.x + sx, y: rect.y + sy, w: sw, h: sh, color: color)
            }
        }
        fb.markDirty(rect)
    }

    static func hextile(_ r: RFBReader, _ fb: Framebuffer, _ rect: IntRect, scratch: ByteBuffer) throws {
        var background: UInt32 = 0
        var foreground: UInt32 = 0
        var ty = rect.y
        while ty < rect.maxY {
            let th = min(16, rect.maxY - ty)
            var tx = rect.x
            while tx < rect.maxX {
                let tw = min(16, rect.maxX - tx)
                let sub = try r.u8()
                if sub & 0x01 != 0 {
                    // Raw tile
                    let count = tw * th * 4
                    scratch.reserve(count)
                    try r.read(into: scratch.pointer, count: count)
                    let src = UnsafeRawPointer(scratch.pointer)
                    fb.withLockedPixels { base, stride in
                        Framebuffer.blitBytes(base, stride: stride, x: tx, y: ty, w: tw, h: th, from: src)
                    }
                } else {
                    if sub & 0x02 != 0 { background = try r.pixel() }
                    if sub & 0x04 != 0 { foreground = try r.pixel() }
                    var subrects = 0
                    let coloured = sub & 0x10 != 0
                    if sub & 0x08 != 0 { subrects = Int(try r.u8()) }
                    let bytesEach = coloured ? 6 : 2
                    if subrects > 0 {
                        scratch.reserve(subrects * bytesEach)
                        try r.read(into: scratch.pointer, count: subrects * bytesEach)
                    }
                    let p = scratch.pointer
                    let bg = background
                    let fg = foreground
                    fb.withLockedPixels { base, stride in
                        Framebuffer.fill(base, stride: stride, x: tx, y: ty, w: tw, h: th, color: bg)
                        var o = 0
                        for _ in 0..<subrects {
                            var color = fg
                            if coloured {
                                color = UInt32(p[o]) | UInt32(p[o + 1]) << 8 | UInt32(p[o + 2]) << 16 | UInt32(p[o + 3]) << 24
                                o += 4
                            }
                            let xy = Int(p[o])
                            let wh = Int(p[o + 1])
                            o += 2
                            let sx = xy >> 4
                            let sy = xy & 0x0F
                            let sw = min((wh >> 4) + 1, tw - sx)
                            let sh = min((wh & 0x0F) + 1, th - sy)
                            guard sw > 0, sh > 0 else { continue }
                            Framebuffer.fill(base, stride: stride, x: tx + sx, y: ty + sy, w: sw, h: sh, color: color)
                        }
                    }
                }
                tx += 16
            }
            ty += 16
        }
        fb.markDirty(rect)
    }
}
