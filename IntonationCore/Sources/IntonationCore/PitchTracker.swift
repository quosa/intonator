import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

/// One analysis frame of the pitch track.
public struct PitchFrame: Equatable, Sendable {
    /// Time in seconds of the frame centre, from the start of the stream.
    public var time: Double
    /// Fundamental frequency in Hz, or 0 when the frame is silent.
    public var frequency: Double
    /// 0 ... 1. Periodicity of the frame (1 - YIN aperiodicity). Bow scratch and noise score low.
    public var confidence: Double
    /// Root-mean-square level of the frame.
    public var rms: Double

    public init(time: Double, frequency: Double, confidence: Double, rms: Double) {
        self.time = time
        self.frequency = frequency
        self.confidence = confidence
        self.rms = rms
    }

    public func isVoiced(minConfidence: Double) -> Bool {
        frequency > 0 && confidence >= minConfidence
    }
}

/// Streaming monophonic pitch tracker (YIN, de Cheveigné & Kawahara 2002).
///
/// Feed audio in any chunk size with `process(_:)`; frames come out every `hopSize` samples.
public final class PitchTracker {
    public struct Configuration: Equatable, Sendable {
        public var sampleRate: Double = 48_000
        public var frameSize: Int = 2048
        public var hopSize: Int = 256
        public var minFrequency: Double = 120
        public var maxFrequency: Double = 1800
        public var yinThreshold: Double = 0.15
        /// Frames quieter than this RMS are reported as silent.
        public var silenceRMS: Double = 1e-3

        public init(sampleRate: Double = 48_000, frameSize: Int = 2048, hopSize: Int = 256,
                    minFrequency: Double = 120, maxFrequency: Double = 1800,
                    yinThreshold: Double = 0.15, silenceRMS: Double = 1e-3) {
            self.sampleRate = sampleRate
            self.frameSize = frameSize
            self.hopSize = hopSize
            self.minFrequency = minFrequency
            self.maxFrequency = maxFrequency
            self.yinThreshold = yinThreshold
            self.silenceRMS = silenceRMS
        }
    }

    public let configuration: Configuration
    private var buffer: [Float] = []
    private var consumed: Int = 0            // samples dropped from the front of `buffer` so far
    private var difference: [Float]
    private var cmnd: [Float]
    private let tauMin: Int
    private let tauMax: Int

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        tauMin = max(2, Int(configuration.sampleRate / configuration.maxFrequency))
        tauMax = min(Int(configuration.sampleRate / configuration.minFrequency) + 1, configuration.frameSize / 2)
        difference = [Float](repeating: 0, count: tauMax + 1)
        cmnd = [Float](repeating: 1, count: tauMax + 1)
        buffer.reserveCapacity(configuration.frameSize * 2)
    }

    public func reset() {
        buffer.removeAll(keepingCapacity: true)
        consumed = 0
    }

    /// Appends samples and returns any frames that became complete.
    public func process(_ samples: [Float]) -> [PitchFrame] {
        buffer.append(contentsOf: samples)
        var frames: [PitchFrame] = []
        let n = configuration.frameSize
        var start = 0
        while start + n <= buffer.count {
            frames.append(analyzeFrame(at: start))
            start += configuration.hopSize
        }
        if start > 0 {
            buffer.removeFirst(start)
            consumed += start
        }
        return frames
    }

    /// Convenience: analyse a whole signal from scratch.
    public static func track(_ samples: [Float], configuration: Configuration = Configuration()) -> [PitchFrame] {
        PitchTracker(configuration: configuration).process(samples)
    }

    private func analyzeFrame(at start: Int) -> PitchFrame {
        let n = configuration.frameSize
        let sr = configuration.sampleRate
        let time = Double(consumed + start + n / 2) / sr

        var sumSquares: Float = 0
        buffer.withUnsafeBufferPointer { buf in
            for i in start..<(start + n) { sumSquares += buf[i] * buf[i] }
        }
        let rms = Double((sumSquares / Float(n)).squareRoot())
        if rms < configuration.silenceRMS {
            return PitchFrame(time: time, frequency: 0, confidence: 0, rms: rms)
        }

        let w = n - tauMax
        buffer.withUnsafeBufferPointer { buf in
            let x = buf.baseAddress! + start
            difference.withUnsafeMutableBufferPointer { d in
                d[0] = 0
                for lag in 1...tauMax {
                    #if canImport(Accelerate)
                    var r: Float = 0
                    vDSP_distancesq(x, 1, x + lag, 1, &r, vDSP_Length(w))
                    d[lag] = r
                    #else
                    var acc: Float = 0
                    for j in 0..<w {
                        let delta = x[j] - x[j + lag]
                        acc += delta * delta
                    }
                    d[lag] = acc
                    #endif
                }
            }
        }

        // Cumulative mean normalised difference.
        cmnd[0] = 1
        var running: Float = 0
        for k in 1...tauMax {
            running += difference[k]
            cmnd[k] = running > 0 ? difference[k] * Float(k) / running : 1
        }

        // Absolute threshold: first dip below threshold, then walk down to its minimum.
        var estimate = -1
        var tau = tauMin
        let threshold = Float(configuration.yinThreshold)
        while tau <= tauMax {
            if cmnd[tau] < threshold {
                while tau + 1 <= tauMax && cmnd[tau + 1] < cmnd[tau] { tau += 1 }
                estimate = tau
                break
            }
            tau += 1
        }
        if estimate < 0 {
            var best = tauMin
            for t in tauMin...tauMax where cmnd[t] < cmnd[best] { best = t }
            estimate = best
        }

        // Parabolic interpolation around the minimum.
        var shift: Double = 0
        if estimate >= 1 && estimate < tauMax {
            let a = Double(cmnd[estimate - 1]), b = Double(cmnd[estimate]), c = Double(cmnd[estimate + 1])
            let denom = a - 2 * b + c
            if abs(denom) > 1e-12 { shift = 0.5 * (a - c) / denom }
        }
        let confidence = max(0, 1 - Double(cmnd[estimate]))
        return PitchFrame(time: time, frequency: sr / (Double(estimate) + shift), confidence: confidence, rms: rms)
    }
}
