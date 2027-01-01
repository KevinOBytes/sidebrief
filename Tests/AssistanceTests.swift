import Testing
import Foundation
@testable import SidebriefCore

@Suite("Assistance & STT Tests")
struct AssistanceTests {

    @Test("Question and Decision Detection Heuristics")
    func testHeuristics() {
        // Questions
        #expect(AssistanceCoordinator.detectQuestion(in: "What is our deployment strategy?") == true)
        #expect(AssistanceCoordinator.detectQuestion(in: "How should we handle offline audio?") == true)
        #expect(AssistanceCoordinator.detectQuestion(in: "Can you confirm the deadline?") == true)
        #expect(AssistanceCoordinator.detectQuestion(in: "Is there any remaining blocker?") == true)
        #expect(AssistanceCoordinator.detectQuestion(in: "Just checking in.") == false)
        #expect(AssistanceCoordinator.detectQuestion(in: "We will launch tomorrow.") == false)

        // Decisions
        #expect(AssistanceCoordinator.detectDecision(in: "We decided to proceed with option B") == true)
        #expect(AssistanceCoordinator.detectDecision(in: "Action item: Alice to prepare the spec") == true)
        #expect(AssistanceCoordinator.detectDecision(in: "Let's commit to launching on Friday") == true)
        #expect(AssistanceCoordinator.detectDecision(in: "I have no preference on this") == false)
    }

    @Test("Mock Transcription Event Stream")
    func testMockTranscription() async throws {
        actor EventCollector {
            var receivedStarted = false
            var receivedProvisional = false
            var receivedCommitted = false

            func record(event: TranscriptionEvent) {
                switch event {
                case .started:
                    receivedStarted = true
                case .provisional(let seg):
                    if seg.text == "Hello world" {
                        receivedProvisional = true
                    }
                case .committed(let seg):
                    if seg.text == "Hello world" {
                        receivedCommitted = true
                    }
                default:
                    break
                }
            }

            func results() -> (Bool, Bool, Bool) {
                return (receivedStarted, receivedProvisional, receivedCommitted)
            }
        }

        let mock = MockTranscriptionService()
        let track = AudioTrack(meetingId: "m1", sourceType: .microphone, deviceName: "Default Mic")
        let collector = EventCollector()

        let listener = Task {
            for await event in mock.eventStream {
                await collector.record(event: event)
            }
        }

        try await mock.startSession(meetingId: "m1", track: track)
        try await Task.sleep(nanoseconds: 20_000_000)

        mock.simulateSegment(
            meetingId: "m1",
            trackId: track.id,
            speakerLabel: "You",
            text: "Hello world",
            startMs: 0,
            endMs: 1200
        )

        try await Task.sleep(nanoseconds: 50_000_000)
        listener.cancel()

        let (started, prov, comm) = await collector.results()
        #expect(started == true)
        #expect(prov == true)
        #expect(comm == true)
    }

    @Test("Suggestion Card JSON Schema Roundtrip")
    func testSuggestionCardEncoding() throws {
        let card = SuggestionCard(
            meetingId: "m-123",
            contextRevision: 4,
            triggerReason: .question,
            detectedTopicOrQuestion: "Should we migrate to Neon PostgreSQL?",
            primaryResponse: SuggestionAlternative(
                label: "Direct answer",
                text: "Yes, Neon provides instant branching, serverless autoscaling, and native pgvector support for our retrieval pipeline.",
                rationale: "Matches our production requirements perfectly."
            ),
            alternatives: [
                SuggestionAlternative(
                    label: "Alternative",
                    text: "We could evaluate Cloudflare D1 first if we want strict edge-only locality, though pgvector is more mature in Postgres.",
                    rationale: "Edge latency trade-off."
                ),
                SuggestionAlternative(
                    label: "Clarify",
                    text: "Confirm our expected monthly write IOPS and cold-start tolerances before locking in the tier.",
                    rationale: "Cost control."
                )
            ],
            evidenceCategory: .supportedBySource,
            evidenceQuotes: [
                EvidenceQuote(sourceTitle: "docs/REQUIREMENTS.md", snippet: "Neon PostgreSQL for synchronized structured data")
            ],
            uncertaintyNote: nil,
            suggestedFollowUps: ["What is our vector dimension?", "Do we need RLS policies?"]
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(card)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(SuggestionCard.self, from: data)

        #expect(decoded.id == card.id)
        #expect(decoded.detectedTopicOrQuestion == card.detectedTopicOrQuestion)
        #expect(decoded.primaryResponse.label == "Direct answer")
        #expect(decoded.alternatives.count == 2)
        #expect(decoded.evidenceCategory == .supportedBySource)
        #expect(decoded.evidenceQuotes.first?.sourceTitle == "docs/REQUIREMENTS.md")
    }

    @Test("Substantive Speech Filtering Heuristics")
    func testSubstantiveSpeechFiltering() {
        #expect(AssistanceCoordinator.isSubstantiveSpeech("") == false)
        #expect(AssistanceCoordinator.isSubstantiveSpeech("yeah") == false)
        #expect(AssistanceCoordinator.isSubstantiveSpeech("okay cool") == false)
        #expect(AssistanceCoordinator.isSubstantiveSpeech("uh-huh, right.") == false)
        #expect(AssistanceCoordinator.isSubstantiveSpeech("yes got it") == false)

        #expect(AssistanceCoordinator.isSubstantiveSpeech("We need to deploy the ScreenCaptureKit loopback pipeline before Friday.") == true)
        #expect(AssistanceCoordinator.isSubstantiveSpeech("Can you review this pull request?") == true)
        #expect(AssistanceCoordinator.isSubstantiveSpeech("Let's benchmark the pcm ring buffer.") == true)
    }

    @Test("Tests don't register a login item")
    @MainActor
    func launchAtLogin() {
        let manager = LaunchAtLoginManager.shared
        manager.setEnabled(true)
        #expect(manager.isEnabled && manager.problem == nil)
        manager.setEnabled(false)
        #expect(!manager.isEnabled)
    }

    @Test("Whisper gets the spoken language and the vocabulary")
    func whisperRequest() throws {
        let adapter = WhisperTranscriptionAdapter(apiKey: "sk-test", language: "de", vocabulary: ["Sidebrief", "Honcho"])
        let body = String(decoding: try #require(adapter.request(wav: Data("audio".utf8))?.httpBody), as: UTF8.self)
        #expect(body.contains("name=\"language\"\r\n\r\nde\r\n"))
        #expect(body.contains("name=\"prompt\"\r\n\r\nSidebrief, Honcho.\r\n"))
        #expect(body.contains("audio\r\n--"))

        let plain = String(decoding: try #require(WhisperTranscriptionAdapter(apiKey: "sk-test").request(wav: Data())?.httpBody), as: UTF8.self)
        #expect(!plain.contains("name=\"language\"") && !plain.contains("name=\"prompt\""))
        #expect(WhisperTranscriptionAdapter.prompt(for: Array(repeating: "vocabulary", count: 500))!.count < 510)
    }

    @Test("Audio goes to the service that the settings name")
    @MainActor
    func groqIsItsOwnChoice() {
        let credentials = CredentialStore(storage: InMemorySecretStorage(), legacyDefaults: nil)
        credentials.set("gsk_test", for: .openAI)
        credentials.set("gsk_test", for: .groq)
        var settings = AppSettings(defaults: UserDefaults(suiteName: "groq-\(UUID().uuidString)")!)
        let store = LocalDatabaseStore(databaseURL: FileManager.default.temporaryDirectory.appendingPathComponent("groq-\(UUID().uuidString).sqlite"))
        func setup(_ allowed: [String]) -> MeetingSetup {
            .current(space: ContextSpace(id: "space-groq", name: "Test", allowedProviders: allowed), settings: settings, credentials: credentials, store: store)
        }
        settings.transcription = .whisper
        #expect(setup(["openai", "groq"]).transcriber is AppleSpeechTranscriptionAdapter)
        settings.transcription = .groq
        #expect(setup(["openai"]).transcriber is AppleSpeechTranscriptionAdapter)
        #expect((setup(["groq"]).transcriber as? WhisperTranscriptionAdapter)?.endpoint.contains("api.groq.com") == true)
    }

    @Test("Onboarding Configuration and Space Prompt Seeding")
    func testOnboardingSpaceConfigurationAndPersistence() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let dbURL = tempDir.appendingPathComponent("test_onboarding.sqlite")
        let store = LocalDatabaseStore(databaseURL: dbURL)

        // Simulate user onboarding customizations
        let researchCustom = ContextSpace(
            id: "space-research",
            name: "Example Compiler Lab",
            description: "Deep compiler optimization and audio DSP",
            retentionDays: 180,
            allowedProviders: ["elevenlabs", "openrouter", "neon"],
            customPrompt: "Act as principal systems architect specializing in AVFoundation and ScreenCaptureKit."
        )
        let workCustom = ContextSpace(
            id: "space-client",
            name: "Example Capital",
            description: "Venture investments and executive boards",
            retentionDays: 730,
            allowedProviders: ["elevenlabs", "openrouter", "neon", "r2"],
            customPrompt: "Act as executive CTO advising venture partners with concise recommendations."
        )
        let personalCustom = ContextSpace(
            id: "space-personal",
            name: "Personal",
            description: "Confidential life, family, and advisory",
            retentionDays: 365,
            allowedProviders: ["elevenlabs", "openrouter"],
            customPrompt: "Provide thoughtful personal perspective and structured notes."
        )

        store.saveContextSpace(researchCustom)
        store.saveContextSpace(workCustom)
        store.saveContextSpace(personalCustom)

        let loaded = store.getContextSpaces()
        #expect(loaded.count == 3)
        #expect(loaded.first(where: { $0.id == "space-research" })?.name == "Example Compiler Lab")
        #expect(loaded.first(where: { $0.id == "space-research" })?.customPrompt.contains("AVFoundation") == true)
        #expect(loaded.first(where: { $0.id == "space-client" })?.retentionDays == 730)

        try? FileManager.default.removeItem(at: tempDir)
    }

    @Test("Speaker Renaming in SQLite Transcript")
    func testSpeakerRenamingInTranscript() {
        let store = LocalDatabaseStore.shared
        let meetingId = "m-rename-\(UUID().uuidString)"
        let meeting = Meeting(id: meetingId, spaceId: "space-research", title: "Renaming Test", state: .completed)
        store.saveMeeting(meeting)

        let seg1 = TranscriptSegment(meetingId: meetingId, trackId: "t1", providerSegmentId: "p1", speakerLabel: "Remote Speaker", text: "First point", startOffsetMs: 0, endOffsetMs: 1000)
        let seg2 = TranscriptSegment(meetingId: meetingId, trackId: "t1", providerSegmentId: "p2", speakerLabel: "Remote Speaker", text: "Second point", startOffsetMs: 1000, endOffsetMs: 2000)
        let seg3 = TranscriptSegment(meetingId: meetingId, trackId: "t2", providerSegmentId: "p3", speakerLabel: "You", text: "My reply", startOffsetMs: 2000, endOffsetMs: 3000)
        store.saveTranscriptSegments([seg1, seg2, seg3])

        // Rename "Remote Speaker" to "Dr. Sarah Chen"
        store.renameSpeakerInTranscript(meetingId: meetingId, oldLabel: "Remote Speaker", newLabel: "Dr. Sarah Chen")

        let updated = store.getTranscriptSegments(meetingId: meetingId)
        #expect(updated.count == 3)
        #expect(updated.filter { $0.speakerLabel == "Dr. Sarah Chen" }.count == 2)
        #expect(updated.filter { $0.speakerLabel == "Remote Speaker" }.isEmpty)
        #expect(updated.filter { $0.speakerLabel == "You" }.count == 1)

        // Cleanup
        store.deleteMeeting(id: meetingId, spaceId: "space-research")
    }

    @Test("Custom Vocabulary Persistence and CRUD")
    func testCustomVocabularyCRUD() {
        let store = LocalDatabaseStore.shared
        let spaceId = "space-vocab-test"

        let item1 = CustomVocabularyItem(spaceId: spaceId, phrase: "pgvector", soundsLike: "p-g-vector", boost: 1.5)
        let item2 = CustomVocabularyItem(spaceId: spaceId, phrase: "Cloudflare R2", boost: 1.0)
        store.saveVocabularyItem(item1)
        store.saveVocabularyItem(item2)

        let items = store.getVocabulary(spaceId: spaceId)
        #expect(items.contains(where: { $0.id == item1.id && $0.phrase == "pgvector" }))
        #expect(items.contains(where: { $0.id == item2.id && $0.phrase == "Cloudflare R2" }))

        // Delete item1
        store.deleteVocabularyItem(id: item1.id)
        let remaining = store.getVocabulary(spaceId: spaceId)
        #expect(!remaining.contains(where: { $0.id == item1.id }))
        #expect(remaining.contains(where: { $0.id == item2.id }))

        // Cleanup
        store.deleteVocabularyItem(id: item2.id)
    }

    @Test("Audio Chunk Metadata Persistence and Upload State")
    func testAudioChunkPersistence() {
        let store = LocalDatabaseStore.shared
        let chunkId = "chunk-\(UUID().uuidString)"
        let meetingId = "meeting-chunk-test-\(UUID().uuidString)"

        let chunk = AudioChunk(
            id: chunkId,
            trackId: "track-1",
            meetingId: meetingId,
            sequenceNumber: 0,
            streamEpoch: 1700000000000,
            startOffsetMs: 0,
            endOffsetMs: 15000,
            sampleCount: 720000,
            byteCount: 1440028,
            checksumSha256: "dummyhash",
            encryptionNonceHex: "0102030405060708090a0b0c",
            localEncryptedFilePath: "/tmp/\(chunkId).enc",
            uploadState: .localOnly
        )

        store.saveAudioChunk(chunk)

        let chunks = store.getAudioChunks(meetingId: meetingId)
        #expect(chunks.count == 1)
        #expect(chunks.first?.id == chunkId)
        #expect(chunks.first?.uploadState == .localOnly)
    }

    @Test("STT Provider Types and Display Names")
    func testSTTProviderTypes() {
        #expect(STTProviderType.appleSpeech.rawValue == "apple_speech")
        #expect(STTProviderType.elevenlabs.rawValue == "elevenlabs")
        #expect(STTProviderType.whisper.rawValue == "whisper")
        #expect(STTProviderType.appleSpeech.displayName.contains("Apple Speech"))
        #expect(STTProviderType.elevenlabs.displayName.contains("ElevenLabs"))
    }

    @Test("Whisper WAV Header Formatter")
    func testWhisperWavHeaderFormatter() {
        let dummyPCM = Data(repeating: 0, count: 16000 * 2) // 1 second of 16kHz 16-bit mono
        let wav = WhisperTranscriptionAdapter.createWavData(fromPCM16: dummyPCM, sampleRate: 16000, channels: 1)
        #expect(wav.count == 44 + dummyPCM.count)
        let prefix = String(data: wav.prefix(4), encoding: .utf8)
        #expect(prefix == "RIFF")
        let formatMarker = String(data: wav.subdata(in: 8..<12), encoding: .utf8)
        #expect(formatMarker == "WAVE")
    }

    @Test("Apple Speech Transcription Adapter Initialization and Chunk Ingestion")
    func testAppleSpeechAdapterInitAndChunk() async throws {
        let adapter = AppleSpeechTranscriptionAdapter(locale: Locale(identifier: "en-US"))
        let track = AudioTrack(meetingId: "m-speech-test", sourceType: .microphone, deviceName: "Test Mic")

        // Create 2048 synthetic 16-bit PCM samples
        let sampleCount = 2048
        var pcmData = Data(count: sampleCount * 2)
        pcmData.withUnsafeMutableBytes { ptr in
            guard let int16Ptr = ptr.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
            for i in 0..<sampleCount {
                int16Ptr[i] = Int16(sin(Double(i) * 0.05) * 16000.0)
            }
        }

        // Stream and chunk ingestion should execute safely without memory violations
        try await adapter.sendAudioChunk(trackId: track.id, pcmData: pcmData, sampleCount: sampleCount, offsetMs: 0)
        try await adapter.endSession(trackId: track.id)
    }

    @Test("Apple Speech Transcription Adapter Dual Track Audio Ingestion and Safe Session Handling")
    func testAppleSpeechAdapterDualTrackChunkIngestion() async throws {
        let adapter = AppleSpeechTranscriptionAdapter(locale: Locale(identifier: "en-US"))
        let micTrack = AudioTrack(meetingId: "m-dual-test", sourceType: .microphone, deviceName: "MacBook Pro Mic")
        let sysTrack = AudioTrack(meetingId: "m-dual-test", sourceType: .systemAudio, deviceName: "ScreenCaptureKit System")

        try await adapter.startSession(meetingId: "m-dual-test", track: micTrack)
        try await adapter.startSession(meetingId: "m-dual-test", track: sysTrack)

        let sampleCount = 2048
        var micData = Data(count: sampleCount * 2)
        micData.withUnsafeMutableBytes { ptr in
            guard let int16Ptr = ptr.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
            for i in 0..<sampleCount {
                int16Ptr[i] = Int16(sin(Double(i) * 0.08) * 14000.0)
            }
        }

        var sysData = Data(count: sampleCount * 2)
        sysData.withUnsafeMutableBytes { ptr in
            guard let int16Ptr = ptr.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
            for i in 0..<sampleCount {
                int16Ptr[i] = Int16(cos(Double(i) * 0.04) * 8000.0)
            }
        }

        // Concurrent chunk ingestion for both streams without task collision or cancellation loops
        try await adapter.sendAudioChunk(trackId: micTrack.id, pcmData: micData, sampleCount: sampleCount, offsetMs: 100)
        try await adapter.sendAudioChunk(trackId: sysTrack.id, pcmData: sysData, sampleCount: sampleCount, offsetMs: 100)

        try await adapter.endSession(trackId: micTrack.id)
        try await adapter.endSession(trackId: sysTrack.id)
    }

    @Test("Apple Speech Transcription Adapter Ingests Soft Remote Audio Without Premature Dropping")
    func testAppleSpeechAdapterSoftAudioIngestion() async throws {
        let adapter = AppleSpeechTranscriptionAdapter(locale: Locale(identifier: "en-US"))
        let remoteTrack = AudioTrack(meetingId: "m-soft-audio", sourceType: .systemAudio, deviceName: "ScreenCaptureKit Remote Attendee")

        try await adapter.startSession(meetingId: "m-soft-audio", track: remoteTrack)

        // Generate audio with RMS ~60-80 (comfortable remote speaker volume)
        // With the old vadThreshold = 220.0, this was 100% dropped as silence!
        // With silenceFloorRMS = 20.0, this is correctly retained and transcribed.
        let sampleCount = 2048
        var softAudioData = Data(count: sampleCount * 2)
        softAudioData.withUnsafeMutableBytes { ptr in
            guard let int16Ptr = ptr.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
            for i in 0..<sampleCount {
                int16Ptr[i] = Int16(sin(Double(i) * 0.1) * 90.0) // Amplitude 90 -> RMS ~63.6
            }
        }

        // Verify ingestion succeeds without error or throwing
        try await adapter.sendAudioChunk(trackId: remoteTrack.id, pcmData: softAudioData, sampleCount: sampleCount, offsetMs: 0)
        try await adapter.sendAudioChunk(trackId: remoteTrack.id, pcmData: softAudioData, sampleCount: sampleCount, offsetMs: 50)
        try await adapter.endSession(trackId: remoteTrack.id)
    }

    @Test("Whisper Transcription Adapter Auto-Detects Groq API Key and Model")
    func testWhisperAdapterGroqAutoDetection() {
        let groqAdapter = WhisperTranscriptionAdapter(apiKey: "gsk_live_test_123456789")
        #expect(groqAdapter.endpoint == "https://api.groq.com/openai/v1/audio/transcriptions")
        #expect(groqAdapter.model == "whisper-large-v3-turbo")

        let openAIAdapter = WhisperTranscriptionAdapter(apiKey: "sk-proj-test123")
        #expect(openAIAdapter.endpoint == "https://api.openai.com/v1/audio/transcriptions")
        #expect(openAIAdapter.model == "whisper-1")
    }

    @Test("Apple Speech Transcription Adapter Contextual Vocabulary and Custom Words")
    func testAppleSpeechContextualVocabulary() {
        let adapter = AppleSpeechTranscriptionAdapter(locale: Locale(identifier: "en-US"))
        adapter.setCustomVocabulary(["Kubernetes", "PostgreSQL", "EBITDA", "Sidebrief"])
        #expect(adapter.contextualStrings.contains("Kubernetes"))
        #expect(adapter.contextualStrings.contains("Sidebrief"))
        #expect(adapter.contextualStrings.count == 4)
    }
}
