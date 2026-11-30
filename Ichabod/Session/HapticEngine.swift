import CoreHaptics
import UIKit

/// Crisp, low-latency taps for the keyboard, trackpad and buttons.
///
/// Uses Core Haptics with pre-built players so every key press lands immediately; falls back to
/// UIKit feedback generators on hardware without Core Haptics support.
final class HapticEngine {
    static let shared = HapticEngine()

    enum Kind: CaseIterable {
        /// A key on the PC keyboard: short and sharp.
        case key
        /// A trackpad tap-to-click or a UI button: a firm, clean click.
        case click
        /// Pressing a trackpad button down (or starting a drag).
        case press
        /// Letting a trackpad button go.
        case release

        var intensity: Float {
            switch self {
            case .key: return 0.6
            case .click: return 0.85
            case .press: return 1.0
            case .release: return 0.5
            }
        }

        var sharpness: Float {
            switch self {
            case .key: return 0.9
            case .click: return 0.6
            case .press: return 0.45
            case .release: return 0.35
            }
        }
    }

    let supportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    /// Last Core Haptics problem, for the test screen.
    private(set) var lastError: String?

    var status: String {
        if !supportsHaptics { return "Core Haptics not supported" }
        if let lastError { return "Error: \(lastError)" }
        return running ? "Running" : "Idle"
    }
    private var engine: CHHapticEngine?
    private var running = false
    private var players: [Kind: CHHapticPatternPlayer] = [:]
    private lazy var fallbackLight = UIImpactFeedbackGenerator(style: .light)
    private lazy var fallbackMedium = UIImpactFeedbackGenerator(style: .medium)

    private init() {}

    /// Starts the engine ahead of time so the first tap isn't late.
    func prepare() {
        guard AppSettings.haptics else { return }
        if supportsHaptics {
            try? startIfNeeded()
        } else {
            fallbackLight.prepare()
            fallbackMedium.prepare()
        }
    }

    func play(_ kind: Kind, force: Bool = false) {
        guard force || AppSettings.haptics else { return }
        guard supportsHaptics else {
            playFallback(kind)
            return
        }
        do {
            try startIfNeeded()
            try player(for: kind).start(atTime: CHHapticTimeImmediate)
            lastError = nil
        } catch {
            // Engine was reset (e.g. after the app was in the background): rebuild once.
            players.removeAll()
            running = false
            do {
                try startIfNeeded()
                try player(for: kind).start(atTime: CHHapticTimeImmediate)
                lastError = nil
            } catch {
                lastError = error.localizedDescription
                playFallback(kind)
            }
        }
    }

    /// UIKit's standard feedback, for comparison on the test screen.
    func playUIKit(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.prepare()
        generator.impactOccurred()
    }

    // MARK: Internals

    private func startIfNeeded() throws {
        if engine == nil {
            let e = try CHHapticEngine()
            e.playsHapticsOnly = true
            e.isAutoShutdownEnabled = false
            e.stoppedHandler = { [weak self] _ in
                DispatchQueue.main.async { self?.running = false }
            }
            e.resetHandler = { [weak self] in
                DispatchQueue.main.async {
                    self?.players.removeAll()
                    self?.running = false
                }
            }
            engine = e
        }
        if !running, let engine {
            try engine.start()
            running = true
        }
    }

    private func player(for kind: Kind) throws -> CHHapticPatternPlayer {
        if let p = players[kind] { return p }
        guard let engine else { throw CocoaError(.featureUnsupported) }
        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: kind.intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: kind.sharpness),
            ],
            relativeTime: 0
        )
        let pattern = try CHHapticPattern(events: [event], parameters: [])
        let p = try engine.makePlayer(with: pattern)
        players[kind] = p
        return p
    }

    private func playFallback(_ kind: Kind) {
        switch kind {
        case .key, .release:
            fallbackLight.impactOccurred(intensity: CGFloat(kind.intensity))
        case .click, .press:
            fallbackMedium.impactOccurred(intensity: CGFloat(kind.intensity))
        }
    }
}
