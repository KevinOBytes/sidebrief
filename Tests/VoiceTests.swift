import AVFoundation
import Foundation
import Testing
@testable import SidebriefCore

/// Hears only how loud a piece is, which is enough to stand for a person here.
private struct LoudnessVoices: VoiceEmbedding {
    func profile(of samples: [Float]) async throws -> [Float] {
        VoiceAudio.loudness(samples) > 0.2 ? [1, 0, 0] : [0, 1, 0]
    }
}

@Suite("Voices")
@MainActor
struct VoiceTests {
    private let store = LocalDatabaseStore(
        databaseURL: FileManager.default.temporaryDirectory.appendingPathComponent("voices-\(UUID().uuidString).sqlite")
    )

    /// Saves a meeting in which each speaker talks for some seconds at a loudness of their own.
    private func record(_ id: String, _ speakers: [(name: String, amplitude: Int16)], seconds: Int = 4) async throws -> [TranscriptSegment] {
        store.saveMeeting(Meeting(id: id, spaceId: "space-work", title: id, state: .completed))
        let track = "system-\(id)"
        let writer = try EncryptedChunkWriter(meetingId: id, trackId: track, streamEpoch: 1)
        var lines: [TranscriptSegment] = []
        for turn in 0..<3 {
            for (index, speaker) in speakers.enumerated() {
                let start = Int64((turn * speakers.count + index) * seconds) * 1_000
                let pcm = Data((0..<48_000 * seconds).flatMap { (sample: Int) -> [UInt8] in
                    let angle = Double(sample) * 2 * Double.pi * 200 / 48_000
                    let value = Int16(Double(speaker.amplitude) * sin(angle))
                    return withUnsafeBytes(of: value.littleEndian) { Array($0) }
                })
                store.saveAudioChunks(try await writer.append(pcm, startMs: Double(start)))
                lines.append(TranscriptSegment(
                    meetingId: id, trackId: track, speakerLabel: speaker.name, text: "Words", startOffsetMs: start, endOffsetMs: start + Int64(seconds) * 1_000
                ))
            }
        }
        store.saveTranscriptSegments(lines)
        return lines
    }

    private func person(_ name: String) -> SpeakerProfile {
        let person = SpeakerProfile(spaceId: "space-work", name: name)
        store.saveSpeakerProfile(person)
        return person
    }

    @Test("A voice is kept only while its switch is on, is encrypted, and is suggested in a later meeting")
    func recognizes() async throws {
        _ = try await record("first", [("Priya", 20_000), ("Lena", 2_000)])
        let (priya, lena) = (person("Priya"), person("Lena"))
        let voices = VoiceLibrary(store: store, model: LoudnessVoices(), secrets: InMemorySecretStorage())
        #expect(voices.matcher(for: [priya, lena]) == nil)

        await voices.setAllowed(true, for: priya)
        #expect(voices.state(of: priya) == .ready && voices.state(of: lena) == .off)
        let sealed = try #require(store.voiceProfiles()[priya.id] ?? nil)
        #expect(sealed.count == 12 + 28 && store.voiceProfiles().count == 1)

        let later = try await record("later", [("Speaker 1", 2_000), ("Speaker 2", 20_000)])
        let match = try #require(voices.matcher(for: [priya, lena]))
        #expect(await match(later.filter { $0.speakerLabel == "Speaker 2" }) == "Priya")
        #expect(await match(later.filter { $0.speakerLabel == "Speaker 1" }) == nil)

        await voices.setAllowed(false, for: priya)
        #expect(store.voiceProfiles().isEmpty && voices.matcher(for: [priya]) == nil)
    }

    @Test("Without a recording the switch waits, and a name that stands for several people makes no profile")
    func refusesBadMaterial() async throws {
        let voices = VoiceLibrary(store: store, model: LoudnessVoices(), secrets: InMemorySecretStorage())
        let new = person("Newcomer")
        await voices.setAllowed(true, for: new)
        #expect(voices.state(of: new) == .waiting(VoiceError.tooLittle.localizedDescription))

        _ = try await record("group", [("Everyone", 20_000), ("Everyone", 2_000)])
        let everyone = person("Everyone")
        await voices.setAllowed(true, for: everyone)
        #expect(voices.state(of: everyone) == .waiting(VoiceError.mixed.localizedDescription))

        _ = try await record("arrival", [("Newcomer", 20_000)])
        await voices.learnMissing(among: [new])
        #expect(voices.state(of: new) == .ready)
        store.deleteSpeakerProfile(id: new.id)
        #expect(store.voiceProfiles()[new.id] == nil)
    }

    @Test("A name is suggested only for a close voice that is clearly closer than the next person")
    func strictMatching() {
        func voice(_ angle: Float) -> [Float] { [cos(angle), sin(angle)] }
        let people = [(name: "A", profile: voice(0)), (name: "B", profile: voice(1.5))]
        #expect(VoiceMatcher.best(for: voice(0.2), among: people) == "A")
        #expect(VoiceMatcher.best(for: voice(0.75), among: people) == nil)
        #expect(VoiceMatcher.best(for: voice(-1.2), among: people) == nil)
        #expect(VoiceMatcher.best(for: voice(0), among: []) == nil)
    }

    @Test("Sound that 16 kHz can't hold is filtered out and the voice stays")
    func downsamples() {
        func tone(_ hertz: Double) -> [Float] { (0..<48_000).map { Float(0.5 * sin(Double($0) * 2 * .pi * hertz / 48_000)) } }
        let voice = VoiceAudio.downsample(tone(300))
        #expect(abs(voice.count - 16_000) < 40)
        #expect(abs(VoiceAudio.loudness(voice) - 0.3535) < 0.02)
        #expect(VoiceAudio.loudness(VoiceAudio.downsample(tone(12_000))) < 0.01)
    }

    @Test("A suggestion waits for the user, and naming the speaker ends it")
    func suggestsInMeeting() async throws {
        let transcriber = LateTranscriber()
        let live = LiveMeeting(audio: FakeAudio(), store: store)
        var setup = MeetingSetup(
            space: ContextSpace(id: "space-test", name: "Test"),
            settings: AppSettings(defaults: UserDefaults(suiteName: "voices-\(UUID().uuidString)")!),
            assistant: MeetingAssistant(provider: .openrouter, apiKey: "", liveModel: "m", summaryModel: "m"), transcriber: transcriber
        )
        setup.matchVoice = { lines in lines.first?.speakerLabel == "Speaker 1" ? "Priya" : nil }
        await live.start(setup)
        let id = try #require(live.meeting?.id)
        for (index, speaker) in ["Speaker 1", "Speaker 2"].enumerated() {
            var said = line("A long line", track: "system-\(id)", at: Int64(index) * 10_000, id: "l\(index)", speaker: "Others")
            said.endOffsetMs = said.startOffsetMs + 8_000
            transcriber.input.yield(.committed(segment: said))
            said.speakerLabel = speaker
            transcriber.input.yield(.relabeled(segmentId: said.id, segments: [said]))
        }
        #expect(await eventually { live.voiceSuggestions == ["Speaker 1": "Priya"] })
        #expect(live.segments.contains { $0.speakerLabel == "Speaker 1" })
        live.renameSpeaker("Speaker 1", to: "Priya")
        #expect(live.voiceSuggestions.isEmpty)
        await live.stop()
    }

    /// Downloads the real model. Run it with `SIDEBRIEF_VOICE_MODEL=1 swift test --filter realModel`.
    @Test("The real model tells the Mac's own voices apart", .enabled(if: ProcessInfo.processInfo.environment["SIDEBRIEF_VOICE_MODEL"] != nil))
    func realModel() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("voice-model-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = VoiceModel(folder: folder)
        let texts = [
            "The export button ships on Friday, and Priya tests the large files before we tell the customers about it.",
            "I would rather wait for the numbers from finance, because the budget for the next quarter isn't approved yet."
        ]
        var profiles: [(voice: String, vectors: [[Float]])] = []
        for voice in ["Samantha", "Daniel", "Karen", "Moira", "Rishi"] {
            var vectors: [[Float]] = []
            for (index, text) in texts.enumerated() {
                let file = folder.appendingPathComponent("\(voice)-\(index).wav")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let say = Process()
                say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
                say.arguments = ["-v", voice, "-o", file.path, "--data-format=LEI16@16000", text]
                try say.run()
                say.waitUntilExit()
                guard say.terminationStatus == 0, let audio = try? AVAudioFile(forReading: file),
                      let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)) else { continue }
                try audio.read(into: buffer)
                let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: min(160_000, Int(buffer.frameLength))))
                if !samples.isEmpty { vectors.append(try await model.profile(of: samples)) }
            }
            if vectors.count == 2 { profiles.append((voice, vectors)) }
        }
        try #require(profiles.count >= 2)
        for a in profiles {
            print("VOICE \(a.voice) with itself \(VoiceMatcher.similarity(a.vectors[0], a.vectors[1]))")
            #expect(VoiceMatcher.similarity(a.vectors[0], a.vectors[1]) >= VoiceMatcher.alike, "\(a.voice)")
            for b in profiles where b.voice > a.voice {
                let other = VoiceMatcher.similarity(a.vectors[0], b.vectors[1])
                print("VOICE \(a.voice) with \(b.voice) \(other)")
                #expect(other < VoiceMatcher.alike, "\(a.voice) and \(b.voice)")
            }
        }
    }
}
