import Foundation

/// Helpers for 16-bit mono samples, the format the app records and streams.
enum PCM16 {
    /// Root mean square on the 0 to 32,768 scale.
    static func rms(_ pcm: Data) -> Double {
        let count = pcm.count / MemoryLayout<Int16>.size
        guard count > 0 else { return 0 }
        let sum = pcm.withUnsafeBytes { raw in
            (0..<count).reduce(0.0) { sum, index in
                let sample = Double(raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))
                return sum + sample * sample
            }
        }
        return (sum / Double(count)).squareRoot()
    }
}
