import Foundation
// zlib comes in through Config/Headless-Bridging-Header.h (#include <zlib.h>) and -lz.

/// A growable raw byte buffer that avoids Array copy-on-write in hot decoder loops.
final class ByteBuffer {
    private(set) var pointer: UnsafeMutablePointer<UInt8>
    private(set) var capacity: Int

    init(capacity: Int = 64 * 1024) {
        self.capacity = max(capacity, 16)
        pointer = .allocate(capacity: self.capacity)
    }

    deinit {
        pointer.deallocate()
    }

    /// Ensures room for `count` bytes. The first `preserving` bytes are kept.
    func reserve(_ count: Int, preserving: Int = 0) {
        guard count > capacity else { return }
        var newCapacity = capacity
        while newCapacity < count { newCapacity *= 2 }
        let newPointer = UnsafeMutablePointer<UInt8>.allocate(capacity: newCapacity)
        if preserving > 0 {
            newPointer.update(from: pointer, count: min(preserving, capacity))
        }
        pointer.deallocate()
        pointer = newPointer
        capacity = newCapacity
    }
}

/// One persistent zlib inflate stream, as used by ZRLE (one per connection) and Tight (four).
/// Each rectangle's compressed chunk ends on a sync-flush boundary, so it can be fully
/// inflated without ending the stream.
final class ZlibStream {
    private var stream = z_stream()
    private var initialized = false
    let output = ByteBuffer(capacity: 256 * 1024)

    deinit {
        if initialized { inflateEnd(&stream) }
    }

    func reset() {
        if initialized {
            inflateEnd(&stream)
            initialized = false
        }
    }

    private func ensureInitialized() throws {
        guard !initialized else { return }
        stream = z_stream()
        let rc = inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard rc == Z_OK else { throw RFBError.protocolError("zlib init failed (\(rc))") }
        initialized = true
    }

    /// Inflates every byte of `input` into `output` and returns the number of bytes produced.
    /// All input is always consumed (including the trailing sync-flush marker) so the stream
    /// stays in step with the server. If `expected` is given, exactly that many bytes must result.
    @discardableResult
    func decompress(_ input: UnsafeRawBufferPointer, expected: Int? = nil) throws -> Int {
        try ensureInitialized()
        guard let inBase = input.baseAddress, input.count > 0 else {
            if let expected, expected != 0 { throw RFBError.protocolError("empty zlib chunk") }
            return 0
        }

        output.reserve((expected ?? input.count * 4) + 1024)
        stream.next_in = UnsafeMutablePointer(mutating: inBase.assumingMemoryBound(to: Bytef.self))
        stream.avail_in = uInt(input.count)

        var produced = 0
        while true {
            if produced == output.capacity {
                output.reserve(output.capacity * 2, preserving: produced)
            }
            let outRoom = output.capacity - produced
            stream.next_out = output.pointer + produced
            stream.avail_out = uInt(outRoom)

            let rc = inflate(&stream, Z_SYNC_FLUSH)
            produced += outRoom - Int(stream.avail_out)

            if rc == Z_STREAM_END { break }
            if rc == Z_BUF_ERROR {
                if stream.avail_in == 0 { break }      // chunk fully consumed
                if stream.avail_out == 0 { continue }  // grow and keep going
                throw RFBError.protocolError("zlib stalled")
            }
            guard rc == Z_OK else {
                throw RFBError.protocolError("zlib error \(rc)")
            }
            if stream.avail_in == 0 && stream.avail_out > 0 { break }
        }

        stream.next_in = nil
        stream.avail_in = 0
        stream.next_out = nil
        stream.avail_out = 0
        if let expected, produced != expected {
            throw RFBError.protocolError("zlib produced \(produced) of \(expected) bytes")
        }
        return produced
    }
}
