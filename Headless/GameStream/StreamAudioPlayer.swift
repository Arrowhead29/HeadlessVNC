import AVFoundation
import Foundation

/// Plays the stream's Opus audio: decoded with iOS's built-in Opus decoder and kept to a short
/// queue so sound stays in step with the picture.
final class StreamAudioPlayer {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var outputFormat: AVAudioFormat?
    private var framesPerPacket: AVAudioFrameCount = 480
    private var maxQueued = 8
    private var configObserver: NSObjectProtocol?

    private let lock = NSLock()
    private var queued = 0
    private var running = false

    /// Returns false if this device can't decode the stream's audio (the picture still works).
    func start(sampleRate: Int, channels: Int, samplesPerFrame: Int) -> Bool {
        guard channels > 0, channels <= 2, sampleRate > 0, samplesPerFrame > 0 else { return false }
        var description = AudioStreamBasicDescription(
            mSampleRate: Float64(sampleRate), mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(samplesPerFrame), mBytesPerFrame: 0, mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 0, mReserved: 0)
        guard let input = AVAudioFormat(streamDescription: &description),
              let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate),
                                         channels: AVAudioChannelCount(channels), interleaved: false),
              let converter = AVAudioConverter(from: input, to: output) else { return false }
        self.inputFormat = input
        self.outputFormat = output
        self.converter = converter
        framesPerPacket = AVAudioFrameCount(samplesPerFrame)
        // About 80 ms of sound may wait to play; past that, packets are dropped to catch up.
        maxQueued = max(4, Int(0.08 * Double(sampleRate) / Double(samplesPerFrame)))

        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? session.setPreferredIOBufferDuration(0.005)
        try? session.setActive(true)

        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: output)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            return false
        }
        player.play()
        lock.lock()
        running = true
        queued = 0
        lock.unlock()

        // Headphones plugged in, AirPlay picked, a call ended: the engine stops and needs a restart.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            self?.restart()
        }
        return true
    }

    private func restart() {
        lock.lock()
        let shouldRun = running
        queued = 0
        lock.unlock()
        guard shouldRun, let outputFormat else { return }
        engine.connect(player, to: engine.mainMixerNode, format: outputFormat)
        try? engine.start()
        player.play()
    }

    func stop() {
        lock.lock()
        running = false
        lock.unlock()
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        player.stop()
        engine.stop()
        converter = nil
    }

    /// One Opus packet from the streaming library's audio thread.
    func play(_ data: UnsafeMutablePointer<CChar>?, length: Int32) {
        guard let data, length > 0, let converter, let inputFormat, let outputFormat else { return }
        lock.lock()
        let backlog = queued
        let isRunning = running
        lock.unlock()
        guard isRunning, backlog <= maxQueued else { return }

        let packet = AVAudioCompressedBuffer(format: inputFormat, packetCapacity: 1, maximumPacketSize: Int(length))
        packet.data.copyMemory(from: data, byteCount: Int(length))
        packet.byteLength = UInt32(length)
        packet.packetCount = 1
        packet.packetDescriptions?.pointee = AudioStreamPacketDescription(
            mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(length))

        guard let pcm = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: framesPerPacket * 2) else { return }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: pcm, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return packet
        }
        guard status != .error, pcm.frameLength > 0 else { return }

        lock.lock()
        queued += 1
        lock.unlock()
        player.scheduleBuffer(pcm) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.queued = max(0, self.queued - 1)
            self.lock.unlock()
        }
    }
}
