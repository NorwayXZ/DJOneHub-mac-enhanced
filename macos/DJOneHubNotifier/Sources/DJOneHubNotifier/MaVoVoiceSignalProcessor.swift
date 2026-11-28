import Foundation

/// Conditions microphone audio before it is reduced to the modem's 8 kHz
/// telephone channel. The high-pass removes DC/desk rumble; the two cascaded
/// low-pass stages prevent higher-frequency microphone content from aliasing
/// back into the speech band during downsampling.
struct VoiceCaptureConditioner {
    private(set) var sampleRate = 0.0
    private var previousInput: Float = 0
    private var highPassOutput: Float = 0
    private var lowPassStage1: Float = 0
    private var lowPassStage2: Float = 0

    mutating func process(_ samples: [Float], sampleRate: Double) -> [Float] {
        guard sampleRate > 0, !samples.isEmpty else { return [] }
        if self.sampleRate != sampleRate {
            reset(sampleRate: sampleRate)
        }

        let timeStep = 1.0 / sampleRate
        let highPassRC = 1.0 / (2.0 * Double.pi * 80.0)
        let highPassAlpha = Float(highPassRC / (highPassRC + timeStep))
        let lowPassCutoff = min(3_400.0, sampleRate * 0.45)
        let lowPassAlpha = Float(1.0 - exp(-2.0 * Double.pi * lowPassCutoff / sampleRate))

        var output = [Float]()
        output.reserveCapacity(samples.count)
        for sample in samples {
            highPassOutput = highPassAlpha * (highPassOutput + sample - previousInput)
            previousInput = sample
            lowPassStage1 += lowPassAlpha * (highPassOutput - lowPassStage1)
            lowPassStage2 += lowPassAlpha * (lowPassStage1 - lowPassStage2)
            output.append(max(-1, min(1, lowPassStage2)))
        }
        return output
    }

    mutating func reset(sampleRate: Double = 0) {
        self.sampleRate = sampleRate
        previousInput = 0
        highPassOutput = 0
        lowPassStage1 = 0
        lowPassStage2 = 0
    }
}

/// Lightweight 80 Hz high-pass + 10.5 kHz anti-aliasing filter for the wideband
/// 24 kHz AI path: removes DC offset/desk rumble and prevents above-Nyquist
/// aliasing when downsampling 48 kHz mic audio to 24 kHz while preserving crisp
/// speech consonants (s/sh/ch/z/zh/f/th) for accurate accent recognition.
struct WidebandHighPassFilter {
    private(set) var sampleRate = 0.0
    private var previousInput: Float = 0
    private var highPassOutput: Float = 0
    private var lowPassOutput: Float = 0

    mutating func process(_ samples: [Float], sampleRate: Double) -> [Float] {
        guard sampleRate > 0, !samples.isEmpty else { return [] }
        if self.sampleRate != sampleRate {
            reset(sampleRate: sampleRate)
        }
        let timeStep = 1.0 / sampleRate
        let highPassRC = 1.0 / (2.0 * Double.pi * 80.0)
        let alpha = Float(highPassRC / (highPassRC + timeStep))
        let needsLowPass = sampleRate > 25_000.0
        let lpAlpha = needsLowPass ? Float(1.0 - exp(-2.0 * Double.pi * 10_500.0 / sampleRate)) : 1.0
        var output = [Float]()
        output.reserveCapacity(samples.count)
        for sample in samples {
            highPassOutput = alpha * (highPassOutput + sample - previousInput)
            previousInput = sample
            if needsLowPass {
                lowPassOutput += lpAlpha * (highPassOutput - lowPassOutput)
                output.append(max(-1, min(1, lowPassOutput)))
            } else {
                output.append(max(-1, min(1, highPassOutput)))
            }
        }
        return output
    }

    mutating func reset(sampleRate: Double = 0) {
        self.sampleRate = sampleRate
        previousInput = 0
        highPassOutput = 0
        lowPassOutput = 0
    }
}
