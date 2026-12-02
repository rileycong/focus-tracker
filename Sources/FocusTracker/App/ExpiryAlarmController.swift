import AppKit
import AVFoundation

/// Injectable media-output player used by the shared focus/break alarm.
/// Production uses `AVAudioPlayer`; tests provide a hardware-free spy.
@MainActor
public protocol ExpiryAlarmPlaying: AnyObject {
    func play() throws
    func stop()
}

public enum ExpiryAlarmPlayerError: Error, Equatable {
    case playbackFailed
}

public enum ExpiryAlarmDismissalPolicy: Equatable, Sendable {
    case onFocusBack
    case explicitAcknowledgment
}

enum ExpiryAlarmDiagnosticEvent: Equatable {
    case started(ExpiryAlarmDismissalPolicy)
    case mediaPlayed
    case playbackFailed(String)
    case fallback
    case activation(ExpiryAlarmDismissalPolicy?)
    case stopped
}

/// Separate from async model actions: one cancellable repeating cadence.
@MainActor
public protocol ExpiryAlarmCadenceScheduling: AnyObject {
    func schedule(every interval: TimeInterval, _ pulse: @escaping @MainActor () -> Void)
    func cancel()
}

@MainActor
public final class TimerExpiryAlarmCadenceScheduler: ExpiryAlarmCadenceScheduling {
    private var timer: Timer?
    public init() {}
    public func schedule(every interval: TimeInterval, _ pulse: @escaping @MainActor () -> Void) {
        cancel()
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { pulse() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    public func cancel() {
        timer?.invalidate()
        timer = nil
    }
    isolated deinit { timer?.invalidate() }
}

/// One bounded `AVAudioPlayer` backed by a deterministic in-memory WAV. Media
/// output is intentionally used instead of the often-muted system alert
/// channel. No package, generated file, or notification permission is needed.
@MainActor
public final class AVAudioExpiryAlarmPlayer: ExpiryAlarmPlaying {
    private var player: AVAudioPlayer?

    public init() {}

    public func play() throws {
        let player: AVAudioPlayer
        if let existing = self.player {
            player = existing
        } else {
            let created = try AVAudioPlayer(data: Self.beepWAV())
            created.volume = 0.8
            created.prepareToPlay()
            self.player = created
            player = created
        }
        player.currentTime = 0
        guard player.play() else { throw ExpiryAlarmPlayerError.playbackFailed }
    }

    public func stop() {
        player?.stop()
        player?.currentTime = 0
    }

    /// 160 ms, 880 Hz, mono unsigned 8-bit PCM at 8 kHz.
    private static func beepWAV() -> Data {
        let sampleRate: UInt32 = 8_000
        let sampleCount = 1_280
        var samples = [UInt8](repeating: 128, count: sampleCount)
        for index in samples.indices {
            let envelope = min(1.0, Double(index) / 80.0)
                * min(1.0, Double(sampleCount - index) / 120.0)
            let wave = sin(2 * Double.pi * 880 * Double(index) / Double(sampleRate))
            samples[index] = UInt8(clamping: Int(128 + 76 * envelope * wave))
        }

        var data = Data()
        func appendASCII(_ value: String) { data.append(contentsOf: value.utf8) }
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        appendASCII("RIFF")
        appendLE(UInt32(36 + samples.count))
        appendASCII("WAVEfmt ")
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(UInt16(1))
        appendLE(sampleRate)
        appendLE(sampleRate)
        appendLE(UInt16(1))
        appendLE(UInt16(8))
        appendASCII("data")
        appendLE(UInt32(samples.count))
        data.append(contentsOf: samples)
        return data
    }
}

/// Shared focus/break expiry alarm: an immediate media-output beep followed
/// by one beep per second, plus the app focus-back watch. Start/stop are
/// idempotent and own exactly one player, timer, and notification observer.
/// Any player setup or playback failure falls back to `NSSound.beep()`.
@MainActor
public final class ExpiryAlarmController: NSObject {
    public static let beepInterval: TimeInterval = 1.0

    private let player: any ExpiryAlarmPlaying
    private let fallbackBeep: () -> Void
    private let isAppActiveProvider: () -> Bool
    private let cadence: any ExpiryAlarmCadenceScheduling
    private var generation = UUID()
    public private(set) var activePolicy: ExpiryAlarmDismissalPolicy?

    public private(set) var isAlarming = false
    public var onStateChange: ((Bool) -> Void)?
    public var onFocusBack: (() -> Void)?
    var onDiagnosticEvent: ((ExpiryAlarmDiagnosticEvent) -> Void)?

    public init(
        player: (any ExpiryAlarmPlaying)? = nil,
        fallbackBeep: @escaping () -> Void = { NSSound.beep() },
        isAppActive: @escaping () -> Bool = { NSApplication.shared.isActive },
        cadence: (any ExpiryAlarmCadenceScheduling)? = nil
    ) {
        self.player = player ?? AVAudioExpiryAlarmPlayer()
        self.fallbackBeep = fallbackBeep
        self.isAppActiveProvider = isAppActive
        self.cadence = cadence ?? TimerExpiryAlarmCadenceScheduler()
        super.init()
    }

    public var isAppActive: Bool { isAppActiveProvider() }

    public func start(policy: ExpiryAlarmDismissalPolicy = .onFocusBack) {
        guard !isAlarming else { return }
        activePolicy = policy
        let generation = UUID()
        self.generation = generation
        isAlarming = true
        onDiagnosticEvent?(.started(policy))
        onStateChange?(true)
        playAlarmPulse()
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleDidBecomeActive),
            name: NSApplication.didBecomeActiveNotification, object: nil)
        cadence.schedule(every: Self.beepInterval) { [weak self] in
            guard let self, self.isAlarming, self.generation == generation else { return }
            self.playAlarmPulse()
        }
    }

    public func stop() {
        guard isAlarming else { return }
        isAlarming = false
        activePolicy = nil
        generation = UUID()
        NotificationCenter.default.removeObserver(
            self, name: NSApplication.didBecomeActiveNotification, object: nil)
        cadence.cancel()
        player.stop()
        onStateChange?(false)
        onDiagnosticEvent?(.stopped)
    }

    /// Internal deterministic cadence seam: tests trigger repeats directly,
    /// avoiding sleeps and audio hardware.
    func playAlarmPulse() {
        guard isAlarming else { return }
        do {
            try player.play()
            onDiagnosticEvent?(.mediaPlayed)
        } catch {
            onDiagnosticEvent?(.playbackFailed(String(describing: error)))
            fallbackBeep()
            onDiagnosticEvent?(.fallback)
        }
    }

    @objc private func handleDidBecomeActive() {
        onDiagnosticEvent?(.activation(activePolicy))
        guard isAlarming, activePolicy == .onFocusBack else { return }
        stop()
        onFocusBack?()
    }

    isolated deinit {
        cadence.cancel()
        NotificationCenter.default.removeObserver(self)
        player.stop()
    }
}
