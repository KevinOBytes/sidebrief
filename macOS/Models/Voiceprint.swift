import Foundation

/// How a voice sounded, as earlier versions saved it with a person. Nothing is compared with it any more. It is read
/// and written so that saving a person doesn't delete it.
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
}
