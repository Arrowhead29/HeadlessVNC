import AVFoundation
import Observation
import Speech
import SwiftUI
import UIKit

/// Push-to-talk typing: listens while the mic button is held, turns speech into text (on this
/// device when it can), and hands the text over to be typed on the computer when it's let go.
@Observable
final class Dictation {
    enum State: Equatable {
        case idle
        case listening
        /// Microphone or speech recognition is turned off for Headless.
        case denied(String)
    }

    private(set) var state: State = .idle
    /// What's been heard so far.
    private(set) var transcript = ""
    /// Loudness, 0…1, for the listening indicator.
    private(set) var level: Float = 0
    /// A quick tap keeps it listening until the mic is tapped again.
    var latched = false

    var isListening: Bool { state == .listening }

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var deliver: ((String) -> Void)?
    @ObservationIgnored private var finishTimer: Timer?
    @ObservationIgnored private var released = false
    @ObservationIgnored private var lastLevelUpdate = Date.distantPast

    // MARK: Start and stop (main thread)

    /// Starts listening. The first time, iOS asks for the microphone and speech recognition;
    /// then the button has to be pressed again.
    func start() {
        guard state != .listening else { return }
        released = false
        Task { @MainActor in
            let (allowed, asked) = await Self.permissions()
            guard allowed else {
                self.state = .denied("Headless needs the microphone and speech recognition to type what you say. Turn them on in Settings.")
                return
            }
            // A permission prompt took the press; or the button was already let go.
            guard !asked, !self.released else { return }
            self.begin()
        }
    }

    /// Stops listening and delivers what was said (once the last words are recognized).
    func stop(deliver: @escaping (String) -> Void) {
        released = true
        latched = false
        guard state == .listening else { return }
        self.deliver = deliver
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        level = 0
        // If the final result is slow, type what was heard so far.
        finishTimer?.invalidate()
        finishTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            self?.finish()
        }
    }

    func cancel() {
        released = true
        latched = false
        deliver = nil
        if state == .listening {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        finish()
    }

    func dismissDenied() {
        if case .denied = state { state = .idle }
    }

    // MARK: Internals

    private func begin() {
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
            state = .denied("Speech recognition isn't available right now. Check your internet connection, or add a dictation language in Settings \u{2192} General \u{2192} Keyboard.")
            return
        }
        let session = AVAudioSession.sharedInstance()
        do {
            // Keeps the computer's sound playing while listening.
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP, .allowAirPlay])
            try session.setActive(true)
        } catch {
            state = .denied("Headless couldn't use the microphone.")
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        self.request = request

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            restoreAudioSession()
            state = .denied("No microphone is available.")
            return
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            request.append(buffer)
            self?.measure(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            restoreAudioSession()
            state = .denied("Headless couldn't start the microphone.")
            return
        }

        transcript = ""
        state = .listening
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let result {
                    self.transcript = result.bestTranscription.formattedString
                    if result.isFinal { self.finish() }
                } else if error != nil, self.deliver != nil {
                    self.finish()
                }
            }
        }
    }

    private func finish() {
        finishTimer?.invalidate()
        finishTimer = nil
        task?.cancel()
        task = nil
        request = nil
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let handler = deliver
        deliver = nil
        if state == .listening { state = .idle }
        level = 0
        restoreAudioSession()
        if let handler, !text.isEmpty { handler(text) }
    }

    /// Back to playback only (what the stream and Picture in Picture use).
    private func restoreAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    private func measure(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        let now = Date()
        guard now.timeIntervalSince(lastLevelUpdate) > 0.05 else { return }
        lastLevelUpdate = now
        var sum: Float = 0
        let n = Int(buffer.frameLength)
        for i in 0..<n { sum += samples[i] * samples[i] }
        let rms = (sum / Float(n)).squareRoot()
        let value = min(1, max(0, (20 * log10(max(rms, 0.000_01)) + 50) / 40))
        DispatchQueue.main.async { [weak self] in self?.level = value }
    }

    /// (allowed, asked): whether both permissions are granted, and whether iOS just asked.
    private static func permissions() async -> (Bool, Bool) {
        var asked = false
        var speech = SFSpeechRecognizer.authorizationStatus()
        if speech == .notDetermined {
            asked = true
            speech = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
        }
        guard speech == .authorized else { return (false, asked) }
        var mic = AVAudioApplication.shared.recordPermission
        if mic == .undetermined {
            asked = true
            mic = await AVAudioApplication.requestRecordPermission() ? .granted : .denied
        }
        return (mic == .granted, asked)
    }
}

// MARK: - UI

/// The mic: hold to talk, or tap once to keep listening until it's tapped again.
struct PushToTalkButton: View {
    let model: SessionModel
    var width: CGFloat = 38
    var height: CGFloat = 36
    var fontSize: CGFloat = 16
    var weight: Font.Weight = .medium
    var tint: Color = .primary
    @State private var pressedAt: Date?

    var body: some View {
        let listening = model.dictation.isListening
        Image(systemName: listening ? "mic.fill" : "mic")
            .font(.system(size: fontSize, weight: weight))
            .foregroundStyle(listening ? Palette.ember : tint)
            .symbolEffect(.pulse, isActive: listening)
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard pressedAt == nil else { return }
                        pressedAt = Date()
                        model.dictationPressBegan()
                    }
                    .onEnded { _ in
                        let held = pressedAt.map { Date().timeIntervalSince($0) } ?? 0
                        pressedAt = nil
                        model.dictationPressEnded(heldFor: held)
                    }
            )
            .accessibilityLabel("Talk to type")
            .accessibilityHint("Hold and speak; what you say is typed on the computer.")
            .accessibilityAddTraits(.isButton)
    }
}

/// What's being heard, shown while listening.
struct DictationBanner: View {
    let dictation: Dictation

    var body: some View {
        switch dictation.state {
        case .listening:
            HStack(spacing: 10) {
                Image(systemName: "waveform")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.ember)
                    .scaleEffect(1 + CGFloat(dictation.level) * 0.35)
                    .animation(.easeOut(duration: 0.1), value: dictation.level)
                VStack(alignment: .leading, spacing: 2) {
                    Text(dictation.transcript.isEmpty ? "Listening\u{2026}" : dictation.transcript)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(3)
                        .truncationMode(.head)
                    if dictation.latched {
                        Text("Tap the mic again to type it")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: 520)
            .glassPanel(cornerRadius: 20)
            .transition(.move(edge: .top).combined(with: .opacity))
        case .denied(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message).font(.subheadline)
                HStack {
                    Button("Open Settings") {
                        dictation.dismissDenied()
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("OK") { dictation.dismissDenied() }
                        .font(.subheadline.weight(.semibold))
                }
            }
            .padding(14)
            .frame(maxWidth: 420)
            .glassPanel(cornerRadius: 20)
            .transition(.move(edge: .top).combined(with: .opacity))
        case .idle:
            EmptyView()
        }
    }
}
