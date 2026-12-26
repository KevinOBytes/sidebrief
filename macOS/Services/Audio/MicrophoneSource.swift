@preconcurrency import AVFoundation

/// Captures the default microphone, and starts again when the user plugs in another one.
final class MicrophoneSource: @unchecked Sendable {
    enum Problem: LocalizedError {
        case notAllowed
        case noMicrophone

        var errorDescription: String? {
            switch self {
            case .notAllowed:
                "Sidebrief isn't allowed to use the microphone. Turn it on in System Settings, Privacy & Security, Microphone."
            case .noMicrophone:
                "No microphone was found."
            }
        }
    }

    private let onAudio: @Sendable (Data) -> Void
    private let onProblem: @Sendable (String?) -> Void
    /// Engine changes happen here, one at a time.
    private let queue = DispatchQueue(label: "com.sidebrief.audio.microphone", qos: .userInitiated)
    private var engine: AVAudioEngine?
    private var observer: (any NSObjectProtocol)?
    private var isStopped = false

    init(onAudio: @escaping @Sendable (Data) -> Void, onProblem: @escaping @Sendable (String?) -> Void) {
        self.onAudio = onAudio
        self.onProblem = onProblem
    }

    func start() async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Problem.notAllowed }
        try queue.sync { try startEngine() }
    }

    func stop() {
        queue.sync {
            isStopped = true
            stopEngine()
        }
    }

    private func startEngine() throws {
        stopEngine()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Problem.noMicrophone }

        let converter = PCMConverter()
        input.installTap(onBus: 0, bufferSize: 2_048, format: format) { [onAudio] buffer, _ in
            if let pcm = converter.convert(buffer) { onAudio(pcm) }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine
        // macOS stops the engine when the input device changes, for example when headphones connect.
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            self?.queue.async { [weak self] in self?.restart(attempt: 1) }
        }
    }

    private func restart(attempt: Int) {
        guard !isStopped else { return }
        do {
            try startEngine()
            onProblem(nil)
        } catch {
            onProblem("The microphone stopped. \(error.localizedDescription) Sidebrief keeps trying.")
            queue.asyncAfter(deadline: .now() + min(Double(attempt), 5)) { [weak self] in
                self?.restart(attempt: attempt + 1)
            }
        }
    }

    private func stopEngine() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }
}
