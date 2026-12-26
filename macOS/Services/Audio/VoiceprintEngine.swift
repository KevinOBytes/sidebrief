import Foundation
import Accelerate

/// Acoustic Voiceprint representation capturing pitch, formant frequency distribution,
/// and timbral dynamics for speaker identification and diarization.
public struct Voiceprint: Codable, Sendable, Hashable {
    public let meanPitchHz: Double
    public let pitchConfidence: Double
    public let spectralCentroidHz: Double
    public let subBandEnergies: [Double]
    public let zeroCrossingRate: Double
    public let sampleDurationSeconds: Double
    public let estimatedGender: String

    public init(
        meanPitchHz: Double,
        pitchConfidence: Double,
        spectralCentroidHz: Double,
        subBandEnergies: [Double],
        zeroCrossingRate: Double,
        sampleDurationSeconds: Double,
        estimatedGender: String
    ) {
        self.meanPitchHz = meanPitchHz
        self.pitchConfidence = pitchConfidence
        self.spectralCentroidHz = spectralCentroidHz
        self.subBandEnergies = subBandEnergies
        self.zeroCrossingRate = zeroCrossingRate
        self.sampleDurationSeconds = sampleDurationSeconds
        self.estimatedGender = estimatedGender
    }

    /// Formatted summary badge (e.g. "124 Hz • Male" or "215 Hz • Female")
    public var summaryBadge: String {
        if pitchConfidence >= 0.35 && meanPitchHz > 50.0 {
            return "\(Int(round(meanPitchHz))) Hz • \(estimatedGender)"
        } else {
            return estimatedGender
        }
    }
}

/// Digital signal processing engine for extracting acoustic voiceprints and matching speakers.
public enum VoiceprintEngine {

    /// Extract an acoustic voiceprint from 16-bit linear PCM audio.
    /// - Parameters:
    ///   - pcmData: Raw 16-bit signed PCM data (mono).
    ///   - sampleRate: Source sample rate (e.g. 48000 or 16000).
    /// - Returns: Extracted `Voiceprint`, or `nil` if insufficient audio.
    public static func extractVoiceprint(from pcmData: Data, sampleRate: Double = 48000.0) -> Voiceprint? {
        guard !pcmData.isEmpty else { return nil }

        let sampleCount = pcmData.count / MemoryLayout<Int16>.size
        guard sampleCount >= 1600 else { return nil } // Minimum 0.1s at 16kHz or 0.033s at 48kHz

        // 1. Read Int16 samples and downsample to 16 kHz if necessary
        var floatSamples: [Float] = []
        floatSamples.reserveCapacity(sampleCount)

        pcmData.withUnsafeBytes { rawPtr in
            guard let int16Ptr = rawPtr.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
            if abs(sampleRate - 48000.0) < 1000.0 {
                // Downsample 48kHz -> 16kHz by taking 3-sample box average
                let targetCount = sampleCount / 3
                for i in 0..<targetCount {
                    let idx = i * 3
                    let s0 = Float(int16Ptr[idx]) / 32768.0
                    let s1 = Float(int16Ptr[idx + 1]) / 32768.0
                    let s2 = Float(int16Ptr[idx + 2]) / 32768.0
                    floatSamples.append((s0 + s1 + s2) / 3.0)
                }
            } else {
                for i in 0..<sampleCount {
                    floatSamples.append(Float(int16Ptr[i]) / 32768.0)
                }
            }
        }

        let targetSampleRate: Double = 16000.0
        let totalSamples = floatSamples.count
        let durationSeconds = Double(totalSamples) / targetSampleRate
        guard totalSamples >= 1600 else { return nil }

        // 2. Fundamental Frequency (F0 / Pitch) via Normalized Autocorrelation
        // Search range: 80 Hz to 350 Hz (typical human conversational pitch)
        // At 16 kHz: 80 Hz = 200 samples lag; 350 Hz = ~46 samples lag
        let minLag = 44  // ~363 Hz
        let maxLag = 200 // 80 Hz

        // Analyze multiple overlapping 40ms windows (640 samples with 320 sample hop)
        let windowSize = 640
        let hopSize = 320
        var windowPitches: [Double] = []
        var windowConfidences: [Double] = []

        var windowStart = 0
        while windowStart + windowSize <= totalSamples {
            let window = Array(floatSamples[windowStart..<(windowStart + windowSize)])

            // Compute energy of window
            var energy: Float = 0
            vDSP_svesq(window, 1, &energy, vDSP_Length(windowSize))
            if energy > 0.05 { // Skip silent windows
                if let (pitch, conf) = estimatePitchInWindow(window, sampleRate: targetSampleRate, minLag: minLag, maxLag: maxLag), conf > 0.30 {
                    windowPitches.append(pitch)
                    windowConfidences.append(conf)
                }
            }
            windowStart += hopSize
        }

        let meanPitch: Double
        let pitchConf: Double
        if !windowPitches.isEmpty {
            meanPitch = windowPitches.reduce(0.0, +) / Double(windowPitches.count)
            pitchConf = windowConfidences.reduce(0.0, +) / Double(windowConfidences.count)
        } else {
            meanPitch = 0.0
            pitchConf = 0.0
        }

        // 3. Gender Estimation based on fundamental frequency distribution
        // Adult male: median ~120 Hz, typical range 85-165 Hz
        // Adult female: median ~210 Hz, typical range 165-270 Hz
        let estimatedGender: String
        if pitchConf >= 0.35 && meanPitch > 50.0 {
            if meanPitch < 165.0 {
                estimatedGender = "Male"
            } else {
                estimatedGender = "Female"
            }
        } else {
            estimatedGender = "Speaker"
        }

        // 4. Spectral Sub-Band Energy & Centroid Analysis
        // Band 0: 80 Hz - 250 Hz (Fundamental / chest resonance)
        // Band 1: 250 Hz - 800 Hz (First formant F1, vowel opening)
        // Band 2: 800 Hz - 2200 Hz (Second formant F2, vocal tract acoustics)
        // Band 3: 2200 Hz - 4500 Hz (Higher formants F3-F4, speaker timbre)
        // Band 4: 4500 Hz - 8000 Hz (Fricatives & high frequency harmonics)
        let subBands = computeSubBandEnergies(floatSamples, sampleRate: targetSampleRate)
        let centroid = computeSpectralCentroid(floatSamples, sampleRate: targetSampleRate)
        let zcr = computeZeroCrossingRate(floatSamples)

        return Voiceprint(
            meanPitchHz: meanPitch,
            pitchConfidence: pitchConf,
            spectralCentroidHz: centroid,
            subBandEnergies: subBands,
            zeroCrossingRate: zcr,
            sampleDurationSeconds: durationSeconds,
            estimatedGender: estimatedGender
        )
    }

    /// Calculate acoustic similarity score between two voiceprints (0.0 to 1.0).
    /// Scores >= 0.78 indicate high likelihood of being the same speaker.
    public static func similarity(between vp1: Voiceprint, and vp2: Voiceprint) -> Double {
        // 1. Spectral Sub-Band Cosine Similarity
        var dotProduct: Double = 0
        var norm1: Double = 0
        var norm2: Double = 0
        let bandCount = min(vp1.subBandEnergies.count, vp2.subBandEnergies.count)

        for i in 0..<bandCount {
            let b1 = vp1.subBandEnergies[i]
            let b2 = vp2.subBandEnergies[i]
            dotProduct += b1 * b2
            norm1 += b1 * b1
            norm2 += b2 * b2
        }

        let bandsSimilarity: Double
        if norm1 > 0 && norm2 > 0 {
            bandsSimilarity = max(0.0, min(1.0, dotProduct / (sqrt(norm1) * sqrt(norm2))))
        } else {
            bandsSimilarity = 0.5
        }

        // 2. Pitch Similarity
        let pitchSimilarity: Double
        if vp1.pitchConfidence >= 0.35 && vp2.pitchConfidence >= 0.35 && vp1.meanPitchHz > 50 && vp2.meanPitchHz > 50 {
            let pitchDiff = abs(vp1.meanPitchHz - vp2.meanPitchHz)
            // Penalty if pitch spans different genders (>40 Hz difference)
            if vp1.estimatedGender != vp2.estimatedGender && pitchDiff > 45.0 {
                pitchSimilarity = max(0.0, 1.0 - (pitchDiff / 60.0)) * 0.4
            } else {
                pitchSimilarity = max(0.0, 1.0 - (pitchDiff / 90.0))
            }
        } else {
            // Unvoiced/insufficient confidence: neutral weighting
            pitchSimilarity = 0.65
        }

        // 3. Spectral Centroid Similarity
        let centroidDiff = abs(vp1.spectralCentroidHz - vp2.spectralCentroidHz)
        let centroidSimilarity = max(0.0, 1.0 - (centroidDiff / 1800.0))

        // 4. Zero-Crossing Rate Similarity
        let zcrDiff = abs(vp1.zeroCrossingRate - vp2.zeroCrossingRate)
        let zcrSimilarity = max(0.0, 1.0 - (zcrDiff / 0.25))

        // Weighted combination:
        // Spectral sub-bands (45%) + Pitch (35%) + Centroid (12%) + ZCR (8%)
        let totalScore = (bandsSimilarity * 0.45) +
                         (pitchSimilarity * 0.35) +
                         (centroidSimilarity * 0.12) +
                         (zcrSimilarity * 0.08)

        return max(0.0, min(1.0, totalScore))
    }

    /// Extract a 2 to 3 second voiced audio sample from PCM data and wrap in standard WAV format.
    public static func createVoicedSampleWav(from pcmData: Data, sourceSampleRate: Double = 48000.0, targetDuration: Double = 2.5) -> Data? {
        guard !pcmData.isEmpty else { return nil }

        let bytesPerSample = MemoryLayout<Int16>.size
        let totalSamples = pcmData.count / bytesPerSample
        let targetSampleCount = Int(min(Double(totalSamples), sourceSampleRate * targetDuration))
        guard targetSampleCount > 1000 else { return nil }

        // Find window with highest RMS energy to capture clearest speech
        let step = Int(sourceSampleRate * 0.5)
        var bestStartSample = 0
        var bestEnergy: Double = 0

        pcmData.withUnsafeBytes { rawPtr in
            guard let int16Ptr = rawPtr.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }

            var currentStart = 0
            while currentStart + targetSampleCount <= totalSamples {
                var sumSq: Double = 0
                for i in stride(from: 0, to: targetSampleCount, by: 8) {
                    let s = Double(int16Ptr[currentStart + i])
                    sumSq += s * s
                }
                if sumSq > bestEnergy {
                    bestEnergy = sumSq
                    bestStartSample = currentStart
                }
                currentStart += step
            }
        }

        let startByte = bestStartSample * bytesPerSample
        let lengthBytes = targetSampleCount * bytesPerSample
        guard startByte + lengthBytes <= pcmData.count else { return nil }

        let subData = pcmData.subdata(in: startByte..<(startByte + lengthBytes))
        return createWavData(fromPCM16: subData, sampleRate: Int(sourceSampleRate), channels: 1)
    }

    /// Create standard RIFF WAV container for linear 16-bit PCM.
    public static func createWavData(fromPCM16 pcmData: Data, sampleRate: Int, channels: Int) -> Data {
        var header = Data()
        let byteRate = sampleRate * channels * 2
        let blockAlign = channels * 2
        let dataSize = UInt32(pcmData.count)
        let chunkSize = 36 + dataSize

        header.append("RIFF".data(using: .ascii)!)
        header.append(contentsOf: withUnsafeBytes(of: chunkSize.littleEndian) { Array($0) })
        header.append("WAVE".data(using: .ascii)!)
        header.append("fmt ".data(using: .ascii)!)
        header.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian) { Array($0) }) // Subchunk1Size (16 for PCM)
        header.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { Array($0) })  // AudioFormat (1 for PCM)
        header.append(contentsOf: withUnsafeBytes(of: UInt16(channels).littleEndian) { Array($0) })
        header.append(contentsOf: withUnsafeBytes(of: UInt32(sampleRate).littleEndian) { Array($0) })
        header.append(contentsOf: withUnsafeBytes(of: UInt32(byteRate).littleEndian) { Array($0) })
        header.append(contentsOf: withUnsafeBytes(of: UInt16(blockAlign).littleEndian) { Array($0) })
        header.append(contentsOf: withUnsafeBytes(of: UInt16(16).littleEndian) { Array($0) }) // BitsPerSample
        header.append("data".data(using: .ascii)!)
        header.append(contentsOf: withUnsafeBytes(of: dataSize.littleEndian) { Array($0) })

        return header + pcmData
    }

    // MARK: - Private DSP Helpers

    private static func estimatePitchInWindow(_ samples: [Float], sampleRate: Double, minLag: Int, maxLag: Int) -> (Double, Double)? {
        let n = samples.count
        guard n > maxLag else { return nil }

        // Compute autocorrelation values for lags between minLag and maxLag
        var maxR: Float = -1.0
        var bestLag = minLag

        // Reference energy
        var e0: Float = 0
        vDSP_svesq(samples, 1, &e0, vDSP_Length(n))
        guard e0 > 1e-4 else { return nil }

        samples.withUnsafeBufferPointer { buffer in
            guard let start = buffer.baseAddress else { return }
            for lag in minLag...maxLag {
                let count = vDSP_Length(n - lag)
                var dot: Float = 0
                vDSP_dotpr(start, 1, start + lag, 1, &dot, count)

                var eLag: Float = 0
                vDSP_svesq(start + lag, 1, &eLag, count)

                if eLag > 1e-5 {
                    let normR = dot / sqrt(e0 * eLag)
                    if normR > maxR {
                        maxR = normR
                        bestLag = lag
                    }
                }
            }
        }

        guard maxR > 0.25 else { return nil }

        // Parabolic interpolation around peak lag for fine pitch resolution
        let pitchHz = sampleRate / Double(bestLag)
        return (pitchHz, Double(maxR))
    }

    private static let windowSize = 1_024
    /// Read-only after it is made, so every thread can share it.
    nonisolated(unsafe) private static let transform = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(windowSize), .FORWARD)!

    /// Starts of up to eight windows with speech, spread over the whole clip. One window at the start
    /// often holds only silence or a breath, which made two clips of the same voice look different.
    private static func voicedWindows(in samples: [Float]) -> [Int] {
        let lastStart = samples.count - windowSize
        guard lastStart > 0 else { return [0] }
        let candidates = min(16, max(2, samples.count / (windowSize / 2)))
        let voiced = (0..<candidates)
            .map { $0 * lastStart / (candidates - 1) }
            .filter { start in
                let energy = samples[start..<(start + windowSize)].reduce(Float(0)) { $0 + $1 * $1 }
                return (energy / Float(windowSize)).squareRoot() > 0.005
            }
        guard voiced.count > 8 else { return voiced.isEmpty ? [0] : voiced }
        return (0..<8).map { voiced[$0 * (voiced.count - 1) / 7] }
    }

    /// The strength of each frequency in one window, for bins 1 to 511.
    static func magnitudes(_ window: [Float]) -> [Double] {
        let silent = [Float](repeating: 0, count: windowSize)
        var real = silent
        var imaginary = silent
        vDSP_DFT_Execute(transform, window, silent, &real, &imaginary)
        return (1..<(windowSize / 2)).map { bin in
            Double((real[bin] * real[bin] + imaginary[bin] * imaginary[bin]).squareRoot())
        }
    }

    /// How the energy is divided over five frequency bands between 80 and 8,000 Hz.
    private static func computeSubBandEnergies(_ samples: [Float], sampleRate: Double) -> [Double] {
        let even = [Double](repeating: 0.2, count: 5)
        guard samples.count >= windowSize else { return even }
        let bands: [Range<Double>] = [80..<250, 250..<800, 800..<2_200, 2_200..<4_500, 4_500..<8_000]
        var hann = [Float](repeating: 0, count: windowSize)
        vDSP_hann_window(&hann, vDSP_Length(windowSize), Int32(vDSP_HANN_NORM))

        var energies = [Double](repeating: 0, count: 5)
        for start in voicedWindows(in: samples) {
            let window = zip(samples[start..<(start + windowSize)], hann).map { $0 * $1 }
            for (index, magnitude) in magnitudes(window).enumerated() {
                let frequency = Double(index + 1) * sampleRate / Double(windowSize)
                if let band = bands.firstIndex(where: { $0.contains(frequency) }) {
                    energies[band] += magnitude * magnitude
                }
            }
        }
        let total = energies.reduce(0, +)
        return total > 1e-6 ? energies.map { $0 / total } : even
    }

    private static func computeSpectralCentroid(_ samples: [Float], sampleRate: Double) -> Double {
        guard samples.count >= windowSize else { return 1500.0 }
        var weightedSum: Double = 0
        var total: Double = 0
        for start in voicedWindows(in: samples) {
            for (index, magnitude) in magnitudes(Array(samples[start..<(start + windowSize)])).enumerated() {
                weightedSum += Double(index + 1) * sampleRate / Double(windowSize) * magnitude
                total += magnitude
            }
        }
        return total > 1e-4 ? weightedSum / total : 1500.0
    }

    private static func computeZeroCrossingRate(_ samples: [Float]) -> Double {
        guard samples.count > 1 else { return 0.0 }
        var crossings = 0
        for i in 1..<samples.count {
            if (samples[i] >= 0 && samples[i - 1] < 0) || (samples[i] < 0 && samples[i - 1] >= 0) {
                crossings += 1
            }
        }
        return Double(crossings) / Double(samples.count - 1)
    }
}
