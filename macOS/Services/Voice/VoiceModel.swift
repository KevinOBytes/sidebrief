import CoreML
import CryptoKit
import Foundation

/// Turns speech into a voice profile.
protocol VoiceEmbedding: Sendable {
    /// - Parameter samples: One person's speech at 16 kHz, up to ten seconds.
    func profile(of samples: [Float]) async throws -> [Float]
}

enum VoiceError: LocalizedError, Equatable {
    case download
    case changed
    case model
    case tooLittle
    case mixed

    var errorDescription: String? {
        switch self {
        case .download: "The voice model couldn't be downloaded. Check the connection and try again."
        case .changed: "The downloaded voice model isn't the one Sidebrief expects, so it wasn't used."
        case .model: "The voice model didn't work on this Mac."
        case .tooLittle: "There is no recording with enough of this person yet. Name them in a meeting with a recording, and the profile is made then."
        case .mixed: "The lines with this name seem to hold more than one voice, so no profile was made."
        }
    }
}

/// WeSpeaker ResNet34, a model that was trained to tell voices apart, converted for Apple's Core ML by FluidInference.
/// It is downloaded once, checked against the hashes below, and then runs on this Mac only.
actor VoiceModel: VoiceEmbedding {
    static let shared = VoiceModel()

    struct File: Sendable {
        let path: String
        let sha256: String
    }

    /// One fixed version. A later change at the source can't reach the app.
    static let revision = "7eab74f3463c736418d0eb10296261ae581146c9"
    static let files = [
        File(path: "analytics/coremldata.bin", sha256: "d2b1fcde6121aea3ff0e14c1dc50d09dacb0314a2e89156353c31804230a422f"),
        File(path: "coremldata.bin", sha256: "6feb2472a71fa9d8a84020c85206138a4f6261c565c9884bf518d59dd5838da7"),
        File(path: "metadata.json", sha256: "ddc4858b4051254098015cd0b97080149839d697faf7b036f933190e70b26758"),
        File(path: "model.mil", sha256: "2850f775d6ba659f01f616fed77ce6a45a25de3eb7e4bf3a4b07b658be4e13dd"),
        File(path: "weights/weight.bin", sha256: "34004f6798d35cad7071e2fdc67e63faaa782f53697e1cb49bcb452cf81ae151")
    ]
    private static let name = "wespeaker_v2.mlmodelc"
    private static let samplesNeeded = 160_000

    private let folder: URL
    private let session: URLSession
    private var loading: Task<Loaded, any Error>?

    /// Core ML models may be used from any thread. The actor also uses this one from one place at a time.
    private struct Loaded: @unchecked Sendable { let model: MLModel }

    init(folder: URL? = nil, session: URLSession = .shared) {
        self.folder = folder ?? AppDataLocation.directory.appendingPathComponent("Models", isDirectory: true)
        self.session = session
    }

    func profile(of samples: [Float]) async throws -> [Float] {
        guard !samples.isEmpty else { throw VoiceError.tooLittle }
        let model = try await loaded().model
        // The model takes three voices of ten seconds at once. Only the first place is used, and a short piece is repeated.
        let frames = model.modelDescription.inputDescriptionsByName["mask"]?.multiArrayConstraint?.shape.last?.intValue ?? 589
        let waveform = try MLMultiArray(shape: [3, NSNumber(value: Self.samplesNeeded)], dataType: .float32)
        let mask = try MLMultiArray(shape: [3, NSNumber(value: frames)], dataType: .float32)
        Self.fill(waveform) { $0 < Self.samplesNeeded ? samples[$0 % samples.count] : 0 }
        Self.fill(mask) { $0 < frames ? 1 : 0 }
        let input = try MLDictionaryFeatureProvider(dictionary: ["waveform": waveform, "mask": mask])
        let output = try await model.prediction(from: input)
        guard let result = output.featureValue(for: "embedding")?.multiArrayValue, result.count >= 256,
              let profile = VoiceMatcher.normalized((0..<256).map { result[[0, NSNumber(value: $0)]].floatValue })
        else { throw VoiceError.model }
        return profile
    }

    private static func fill(_ array: MLMultiArray, with value: (Int) -> Float) {
        array.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
            for index in buffer.indices { buffer[index] = value(index) }
        }
    }

    private func loaded() async throws -> Loaded {
        if let loading { return try await loading.value }
        let (folder, session) = (folder, session)
        let task = Task {
            let place = folder.appendingPathComponent(Self.name, isDirectory: true)
            if !Self.isComplete(place) { try await Self.download(to: place, session: session) }
            do { return Loaded(model: try await MLModel.load(contentsOf: place, configuration: MLModelConfiguration())) } catch { throw VoiceError.model }
        }
        loading = task
        do { return try await task.value } catch {
            loading = nil
            throw error
        }
    }

    private static func isComplete(_ place: URL) -> Bool {
        files.allSatisfy { file in
            (try? Data(contentsOf: place.appendingPathComponent(file.path))).map { hash($0) == file.sha256 } ?? false
        }
    }

    private static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// Everything is checked before any of it is put in place.
    private static func download(to place: URL, session: URLSession) async throws {
        let base = URL(string: "https://huggingface.co/FluidInference/speaker-diarization-coreml/resolve/\(revision)/\(name)")!
        let waiting = place.deletingLastPathComponent().appendingPathComponent("\(name).download-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: waiting) }
        for file in files {
            guard let (data, response) = try? await session.data(for: URLRequest(url: base.appending(path: file.path), timeoutInterval: 120)),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { throw VoiceError.download }
            guard hash(data) == file.sha256 else { throw VoiceError.changed }
            let target = waiting.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
        }
        try? FileManager.default.removeItem(at: place)
        try FileManager.default.moveItem(at: waiting, to: place)
    }
}
