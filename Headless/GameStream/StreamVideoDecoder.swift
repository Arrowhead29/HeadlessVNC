import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Decodes the stream's H.264 / HEVC frames in hardware into BGRA pixel buffers, which the
/// desktop view, a TV and Picture in Picture all show straight from the GPU.
final class StreamVideoDecoder {
    private let framebuffer: Framebuffer
    private let onFrame: () -> Void

    private let lock = NSLock()
    private var isHEVC = false
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private var parameterSets: [Data] = []
    private var scratch: [UInt8] = []
    private var nalRanges: [Range<Int>] = []

    private var frames: UInt64 = 0
    private var bytes: UInt64 = 0

    init(framebuffer: Framebuffer, onFrame: @escaping () -> Void) {
        self.framebuffer = framebuffer
        self.onFrame = onFrame
    }

    /// Hardware HEVC decoding (every recent iPhone and iPad).
    static var supportsHEVC: Bool { VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) }

    var codecName: String {
        lock.lock()
        defer { lock.unlock() }
        return isHEVC ? "HEVC" : "H.264"
    }

    func counters() -> (frames: UInt64, bytes: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        return (frames, bytes)
    }

    func setup(videoFormat: Int32) {
        lock.lock()
        isHEVC = (videoFormat & 0x0F00) != 0
        tearDownSession()
        format = nil
        parameterSets = []
        lock.unlock()
    }

    func cleanup() {
        lock.lock()
        tearDownSession()
        format = nil
        parameterSets = []
        lock.unlock()
    }

    private func tearDownSession() {
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
        session = nil
    }

    // MARK: Frames (the streaming library's decoder thread)

    /// Returns DR_OK, or DR_NEED_IDR to ask the PC for a fresh key frame.
    func submit(_ unit: UnsafeMutablePointer<DECODE_UNIT>) -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        let du = unit.pointee
        bytes += UInt64(max(0, du.fullLength))

        var vps: [Data] = [], sps: [Data] = [], pps: [Data] = []
        scratch.removeAll(keepingCapacity: true)
        var entry = du.bufferList
        while let e = entry {
            let item = e.pointee
            let length = Int(item.length)
            if length > 0, let data = item.data {
                let raw = UnsafeRawBufferPointer(start: UnsafeRawPointer(data), count: length)
                switch item.bufferType {
                case BUFFER_TYPE_SPS: sps.append(Self.stripStartCode(raw))
                case BUFFER_TYPE_PPS: pps.append(Self.stripStartCode(raw))
                case BUFFER_TYPE_VPS: vps.append(Self.stripStartCode(raw))
                default: scratch.append(contentsOf: raw)
                }
            }
            entry = item.next
        }

        if !sps.isEmpty, !pps.isEmpty, !isHEVC || !vps.isEmpty {
            let sets = isHEVC ? vps + sps + pps : sps + pps
            if sets != parameterSets || format == nil {
                guard let newFormat = makeFormat(sets) else { return DR_NEED_IDR }
                parameterSets = sets
                if format == nil || session == nil || !VTDecompressionSessionCanAcceptFormatDescription(session!, formatDescription: newFormat) {
                    tearDownSession()
                }
                format = newFormat
            }
        }

        guard let format else { return DR_NEED_IDR }
        if session == nil {
            session = makeSession(format)
            guard session != nil else { return DR_NEED_IDR }
        }
        guard let session, let sample = makeSample(format) else { return DR_OK }

        var infoFlags = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [],
                                                       infoFlagsOut: &infoFlags) { [weak self] status, _, image, _, _ in
            guard status == 0, let image, let self else { return }
            self.framebuffer.present(videoFrame: image)
            self.frames += 1
            self.onFrame()
        }
        if status == kVTInvalidSessionErr {
            // iOS takes the hardware decoder away in the background; start over on a key frame.
            tearDownSession()
            return DR_NEED_IDR
        }
        return status == 0 ? DR_OK : DR_NEED_IDR
    }

    // MARK: Building blocks

    private static func stripStartCode(_ raw: UnsafeRawBufferPointer) -> Data {
        var start = 0
        if raw.count >= 4, raw[0] == 0, raw[1] == 0, raw[2] == 0, raw[3] == 1 {
            start = 4
        } else if raw.count >= 3, raw[0] == 0, raw[1] == 0, raw[2] == 1 {
            start = 3
        }
        return Data(raw[start...])
    }

    private func makeFormat(_ sets: [Data]) -> CMVideoFormatDescription? {
        let copies = sets.map { set -> UnsafeMutablePointer<UInt8> in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, set.count))
            set.copyBytes(to: p, count: set.count)
            return p
        }
        defer { copies.forEach { $0.deallocate() } }
        let pointers = copies.map { UnsafePointer($0) }
        let sizes = sets.map { $0.count }
        var description: CMVideoFormatDescription?
        let status: OSStatus
        if isHEVC {
            status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: kCFAllocatorDefault, parameterSetCount: sets.count, parameterSetPointers: pointers,
                parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &description)
        } else {
            status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault, parameterSetCount: sets.count, parameterSetPointers: pointers,
                parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &description)
        }
        return status == 0 ? description : nil
    }

    private func makeSession(_ format: CMVideoFormatDescription) -> VTDecompressionSession? {
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format,
                                                  decoderSpecification: nil, imageBufferAttributes: attributes as CFDictionary,
                                                  outputCallback: nil, decompressionSessionOut: &session)
        guard status == 0, let session else { return nil }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        return session
    }

    /// Annex B (start codes) → length-prefixed NAL units in a sample buffer.
    private func makeSample(_ format: CMVideoFormatDescription) -> CMSampleBuffer? {
        nalRanges.removeAll(keepingCapacity: true)
        let count = scratch.count
        guard count > 3 else { return nil }
        let hevc = isHEVC
        var total = 0
        scratch.withUnsafeBufferPointer { b in
            var i = 0
            var nalStart = -1
            func finish(_ end: Int) {
                guard nalStart >= 0, end > nalStart else { return }
                let header = b[nalStart]
                let type = hevc ? Int((header >> 1) & 0x3F) : Int(header & 0x1F)
                // Parameter sets travel separately; access unit delimiters aren't needed.
                let skip = hevc ? (32...35).contains(type) : (7...9).contains(type)
                if !skip {
                    nalRanges.append(nalStart..<end)
                    total += 4 + (end - nalStart)
                }
            }
            while i + 2 < count {
                if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 {
                    var end = i
                    if end > 0, b[end - 1] == 0 { end -= 1 }
                    finish(end)
                    nalStart = i + 3
                    i += 3
                } else {
                    i += 1
                }
            }
            finish(count)
        }
        guard total > 0 else { return nil }

        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: total,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: total,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == 0,
              let block else { return nil }
        var pointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil,
                                          dataPointerOut: &pointer) == 0, let pointer else { return nil }
        let out = UnsafeMutableRawPointer(pointer)
        var offset = 0
        scratch.withUnsafeBytes { src in
            for r in nalRanges {
                let n = UInt32(r.count).bigEndian
                withUnsafeBytes(of: n) { out.advanced(by: offset).copyMemory(from: $0.baseAddress!, byteCount: 4) }
                offset += 4
                out.advanced(by: offset).copyMemory(from: src.baseAddress!.advanced(by: r.lowerBound), byteCount: r.count)
                offset += r.count
            }
        }

        var sample: CMSampleBuffer?
        var size = total
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                        sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == 0
        else { return nil }
        return sample
    }
}
