import AVFoundation
import IntonationCore

/// Microphone → pitch tracker → wait-mode follower. Analysis runs on a background queue;
/// callbacks arrive on the main actor.
final class AudioListener {
    struct Live: Equatable {
        /// Fractional MIDI note being played right now, if the pitch is clear.
        var midi: Double?
        var level: Double
    }

    var onEvents: (@MainActor ([WaitModeFollower.Event]) -> Void)?
    var onLive: (@MainActor (Live) -> Void)?

    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "intonator.analysis", qos: .userInitiated)
    // Only touched on `queue`.
    private var tracker: PitchTracker?
    private var follower: WaitModeFollower?
    private var tuning = Tuning()
    private var minConfidence = 0.8

    static func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    func start(notes: [ExpectedNote], tuning: Tuning, thresholds: GradingThresholds = GradingThresholds()) throws {
        let session = AVAudioSession.sharedInstance()
        // .measurement turns off automatic gain control and noise suppression.
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try session.setActive(true)

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        let sampleRate = format.sampleRate > 0 ? format.sampleRate : 48_000
        var config = PitchTracker.Configuration(sampleRate: sampleRate)
        config.hopSize = max(64, Int((sampleRate * 256 / 48_000).rounded()))     // ~5.3 ms
        let tracker = PitchTracker(configuration: config)
        let follower = WaitModeFollower(notes: notes, tuning: tuning, thresholds: thresholds,
                                        hopSeconds: Double(config.hopSize) / sampleRate)
        queue.sync {
            self.tracker = tracker
            self.follower = follower
            self.tuning = tuning
            self.minConfidence = thresholds.minConfidence
        }

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self, let channels = buffer.floatChannelData else { return }
            let samples = Array(UnsafeBufferPointer(start: channels[0], count: Int(buffer.frameLength)))
            self.queue.async { self.analyze(samples) }
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
        queue.async {
            let events = self.follower?.finish() ?? []
            self.tracker = nil
            self.follower = nil
            if !events.isEmpty { self.deliver(events) }
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func analyze(_ samples: [Float]) {
        guard let tracker, let follower else { return }
        let frames = tracker.process(samples)
        guard !frames.isEmpty else { return }
        let events = follower.process(frames)
        let last = frames[frames.count - 1]
        let live = Live(midi: last.isVoiced(minConfidence: minConfidence) ? tuning.midi(frequency: last.frequency) : nil,
                        level: last.rms)
        let onLive = self.onLive
        Task { @MainActor in onLive?(live) }
        if !events.isEmpty { deliver(events) }
    }

    private func deliver(_ events: [WaitModeFollower.Event]) {
        let onEvents = self.onEvents
        Task { @MainActor in onEvents?(events) }
    }
}
