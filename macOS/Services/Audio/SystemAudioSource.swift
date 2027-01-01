import CoreGraphics
@preconcurrency import ScreenCaptureKit

/// Captures what the Mac plays, which is how the other people in a call are heard.
final class SystemAudioSource: NSObject, SCStreamDelegate, SCStreamOutput, @unchecked Sendable {
    enum Problem: LocalizedError {
        case notAllowed
        case noDisplay

        var errorDescription: String? {
            switch self {
            case .notAllowed:
                "Sidebrief can't hear the other people yet. Turn it on in System Settings, Privacy & Security, "
                    + "Screen & System Audio Recording, then reopen Sidebrief."
            case .noDisplay:
                "macOS found no display, which it needs to capture the Mac's audio."
            }
        }
    }

    private let onAudio: @Sendable (Data) -> Void
    private let onProblem: @Sendable (String?) -> Void
    private let queue = DispatchQueue(label: "com.sidebrief.audio.system", qos: .userInitiated)
    private let converter = PCMConverter()
    private let lock = NSLock()
    private var stream: SCStream?
    private var isStopped = false

    init(onAudio: @escaping @Sendable (Data) -> Void, onProblem: @escaping @Sendable (String?) -> Void) {
        self.onAudio = onAudio
        self.onProblem = onProblem
    }

    func start() async throws {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else { throw Problem.notAllowed }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else { throw Problem.noDisplay }

        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = Int(AudioCaptureService.sampleRate)
        configuration.channelCount = 1
        // Only the sound is wanted, but a stream always has a picture, so keep it tiny and slow.
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try await stream.startCapture()

        let isStopped = lock.withLock {
            if !self.isStopped { self.stream = stream }
            return self.isStopped
        }
        if isStopped { try? await stream.stopCapture() }
    }

    func stop() async {
        let stream = lock.withLock {
            defer { self.stream = nil }
            isStopped = true
            return self.stream
        }
        // This fails when the stream has already ended, which is what is wanted.
        try? await stream?.stopCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, let pcm = converter.convert(sampleBuffer) else { return }
        onAudio(pcm)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let isStopped = lock.withLock {
            self.stream = nil
            return self.isStopped
        }
        guard !isStopped else { return }
        onProblem("The Mac's audio stopped. \(error.localizedDescription) Sidebrief keeps trying.")
        Task { await self.restart() }
    }

    private func restart() async {
        for attempt in 1... {
            try? await Task.sleep(for: .seconds(min(attempt, 5)))
            guard !lock.withLock({ isStopped }) else { return }
            do {
                try await start()
                onProblem(nil)
                return
            } catch {
                onProblem("The Mac's audio stopped. \(error.localizedDescription) Sidebrief keeps trying.")
            }
        }
    }
}
