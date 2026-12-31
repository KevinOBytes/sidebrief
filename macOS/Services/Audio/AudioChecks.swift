@preconcurrency import AVFoundation
import CoreGraphics
import Speech

/// Shows what Sidebrief may use, and lets the user test it with the same code that records meetings.
@MainActor
final class AudioChecks: ObservableObject {
    @Published private(set) var isMicrophoneAllowed = false
    @Published private(set) var isSystemAudioAllowed = false
    @Published private(set) var isSpeechAllowed = false
    /// macOS shows its question only once for each of these.
    @Published private(set) var canAskForMicrophone = false
    @Published private(set) var canAskForSystemAudio = false
    @Published private(set) var canAskForSpeech = false
    private static let askedForSystemAudio = "asked_for_system_audio"

    /// The level of a running test, or nil when it isn't running.
    @Published private(set) var levels: [AudioSourceType: Float] = [:]
    @Published private(set) var problems: [AudioSourceType: String] = [:]

    private var microphone: MicrophoneSource?
    private var systemAudio: SystemAudioSource?

    init() { refresh() }

    func refresh() {
        isMicrophoneAllowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        isSystemAudioAllowed = CGPreflightScreenCaptureAccess()
        isSpeechAllowed = SFSpeechRecognizer.authorizationStatus() == .authorized
        canAskForMicrophone = AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
        canAskForSpeech = SFSpeechRecognizer.authorizationStatus() == .notDetermined
        // macOS doesn't tell whether it already asked for this one.
        canAskForSystemAudio = !AppDataLocation.defaults.bool(forKey: Self.askedForSystemAudio)
    }

    func askForMicrophone() {
        Task {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            refresh()
        }
    }

    func askForSystemAudio() {
        CGRequestScreenCaptureAccess()
        AppDataLocation.defaults.set(true, forKey: Self.askedForSystemAudio)
        refresh()
    }

    func askForSpeech() {
        Task {
            await SpeechPermission.request()
            refresh()
        }
    }

    func toggleMicrophoneTest() {
        guard microphone == nil else { return stopMicrophoneTest() }
        let source = MicrophoneSource(
            deviceId: AudioCaptureService.chosenMicrophone,
            onAudio: meter(.microphone), onProblem: report(.microphone), onNotice: report(.microphone)
        )
        microphone = source
        problems[.microphone] = nil
        levels[.microphone] = 0
        Task {
            do { try await source.start() } catch {
                problems[.microphone] = error.localizedDescription
                stopMicrophoneTest()
            }
            refresh()
        }
    }

    func toggleSystemAudioTest() {
        guard systemAudio == nil else { return stopSystemAudioTest() }
        let source = SystemAudioSource(onAudio: meter(.systemAudio), onProblem: report(.systemAudio))
        systemAudio = source
        problems[.systemAudio] = nil
        levels[.systemAudio] = 0
        Task {
            do { try await source.start() } catch {
                problems[.systemAudio] = error.localizedDescription
                stopSystemAudioTest()
            }
            refresh()
        }
    }

    func stop() {
        stopMicrophoneTest()
        stopSystemAudioTest()
    }

    private func stopMicrophoneTest() {
        microphone?.stop()
        microphone = nil
        levels[.microphone] = nil
    }

    private func stopSystemAudioTest() {
        let source = systemAudio
        systemAudio = nil
        levels[.systemAudio] = nil
        Task { await source?.stop() }
    }

    private func meter(_ source: AudioSourceType) -> @Sendable (Data) -> Void {
        { [weak self] pcm in
            let level = AudioCaptureService.computeMeterFromPCM16(data: pcm).linearLevel
            Task { @MainActor in
                // A late buffer must not start a stopped meter again.
                if self?.levels[source] != nil { self?.levels[source] = level }
            }
        }
    }

    private func report(_ source: AudioSourceType) -> @Sendable (String?) -> Void {
        { [weak self] problem in Task { @MainActor in self?.problems[source] = problem } }
    }
}

enum SpeechPermission {
    /// Outside the main actor on purpose: the system answers on a thread of its own.
    @discardableResult
    static func request() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }
}
