import Foundation

/// Bounds-checked cursor over an inflated buffer.
struct ByteCursor {
    let base: UnsafePointer<UInt8>
    let count: Int
    var pos = 0

    init(base: UnsafePointer<UInt8>, count: Int) {
        self.base = base
        self.count = count
    }

    @inline(__always)
    func require(_ n: Int) throws {
        if pos + n > count { throw RFBError.protocolError("compressed data ended early") }
    }

    @inline(__always)
    mutating func u8() throws -> UInt8 {
        try require(1)
        let v = base[pos]
        pos += 1
        return v
    }

    /// ZRLE CPIXEL: the 3 low bytes of a little-endian 0x00RRGGBB pixel (B, G, R).
    @inline(__always)
    mutating func cpixel() throws -> UInt32 {
        try require(3)
        let v = UInt32(base[pos]) | UInt32(base[pos + 1]) << 8 | UInt32(base[pos + 2]) << 16
        pos += 3
        return v
    }

    /// ZRLE run length: 1 + sum of bytes, continuing while a byte is 255.
    @inline(__always)
    mutating func runLength() throws -> Int {
        var length = 1
        while true {
            let b = try u8()
            length += Int(b)
            if b != 255 { break }
        }
        return length
    }
}

final class ZRLEDecoder {
    private let zlib = ZlibStream()
    private let compressed = ByteBuffer()
    private let tile = PixelScratch(capacity: 64 * 64)
    private let palette = PixelScratch(capacity: 128)

    func decode(_ r: RFBReader, _ fb: Framebuffer, _ rect: IntRect) throws {
        let length = Int(try r.u32())
        guard length <= 128 << 20 else { throw RFBError.protocolError("ZRLE chunk too large") }
        compressed.reserve(length)
        try r.read(into: compressed.pointer, count: length)
        let produced = try zlib.decompress(UnsafeRawBufferPointer(start: compressed.pointer, count: length))
        var cursor = ByteCursor(base: UnsafePointer(zlib.output.pointer), count: produced)

        var ty = rect.y
        while ty < rect.maxY {
            let th = min(64, rect.maxY - ty)
            var tx = rect.x
            while tx < rect.maxX {
                let tw = min(64, rect.maxX - tx)
                try decodeTile(&cursor, width: tw, height: th)
                let src = UnsafePointer(tile.pointer)
                fb.withLockedPixels { base, stride in
                    Framebuffer.blit(base, stride: stride, x: tx, y: ty, w: tw, h: th, from: src)
                }
                tx += 64
            }
            ty += 64
        }
        fb.markDirty(rect)
    }

    private func decodeTile(_ c: inout ByteCursor, width tw: Int, height th: Int) throws {
        let total = tw * th
        let out = tile.pointer
        let pal = palette.pointer
        let sub = Int(try c.u8())

        switch sub {
        case 0: // raw CPIXELs
            try c.require(total * 3)
            var p = c.pos
            for i in 0..<total {
                out[i] = UInt32(c.base[p]) | UInt32(c.base[p + 1]) << 8 | UInt32(c.base[p + 2]) << 16
                p += 3
            }
            c.pos = p

        case 1: // solid
            let color = try c.cpixel()
            out.update(repeating: color, count: total)

        case 2...16: // packed palette
            for i in 0..<sub { pal[i] = try c.cpixel() }
            let bits = sub == 2 ? 1 : (sub <= 4 ? 2 : 4)
            let mask = (1 << bits) - 1
            let rowBytes = (tw * bits + 7) / 8
            try c.require(rowBytes * th)
            for y in 0..<th {
                let rowStart = c.pos + y * rowBytes
                for x in 0..<tw {
                    let bitOffset = x * bits
                    let byte = Int(c.base[rowStart + (bitOffset >> 3)])
                    let shift = 8 - bits - (bitOffset & 7)
                    out[y * tw + x] = pal[(byte >> shift) & mask]
                }
            }
            c.pos += rowBytes * th

        case 128: // plain RLE
            var i = 0
            while i < total {
                let color = try c.cpixel()
                let run = try c.runLength()
                guard i + run <= total else { throw RFBError.protocolError("ZRLE run overflow") }
                (out + i).update(repeating: color, count: run)
                i += run
            }

        case 130...255: // palette RLE
            let size = sub - 128
            for i in 0..<size { pal[i] = try c.cpixel() }
            var i = 0
            while i < total {
                let b = Int(try c.u8())
                let color = pal[b & 0x7F]
                if b & 0x80 != 0 {
                    let run = try c.runLength()
                    guard i + run <= total else { throw RFBError.protocolError("ZRLE run overflow") }
                    (out + i).update(repeating: color, count: run)
                    i += run
                } else {
                    out[i] = color
                    i += 1
                }
            }

        default:
            throw RFBError.protocolError("invalid ZRLE subencoding \(sub)")
        }
    }
}
